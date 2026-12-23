#if os(iOS)
import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// Pulse's playback engine: the native counterpart of js/player.js.
///
/// Audio graph (AVAudioEngine):
///
///     deck A (AVAudioPlayerNode) ─┐
///                                 ├─> deckMixer ─> varispeed ─> timePitch ─> EQ (10 bands) ─> leveler ─> mainMixer ─> output
///     deck B (AVAudioPlayerNode) ─┘
///
/// - Two decks so the next song can fade in while the current one fades out (crossfade 0-12 s).
/// - With crossfade off, the next file is scheduled on the *same* deck right behind the current
///   one, which AVAudioPlayerNode plays back sample-accurately: gapless albums stay gapless.
/// - Speed 0.5-2x: `timePitch.rate` keeps pitch ("pitch lock"), `varispeed.rate` changes it like a
///   tape. Only one of them is ever != 1.
/// - Position is measured in the *player node's* timeline (before the rate units), so it's the
///   position in the song no matter the speed.
/// - Every scheduled segment carries a generation number. Stopping a node (seek, skip) fires the
///   completion handlers of what was scheduled; stale generations are ignored so a seek is never
///   mistaken for "song ended".
@MainActor @Observable
public final class PlayerEngine {
    public static let shared = PlayerEngine()

    // MARK: Public state (observed by SwiftUI, CarPlay, widgets)

    public private(set) var currentSongID: SongID?
    public private(set) var isPlaying = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var queue = PlayQueue()
    public private(set) var abLoop: ABLoop?
    public private(set) var sleepTimer: SleepTimer = .off
    public private(set) var lastError: String? { didSet { if let lastError { onError?(lastError) } } }
    /// Something the user should know (a song that won't open, no connection).
    @ObservationIgnored public var onError: ((String) -> Void)?
    public private(set) var outputName = "iPhone"

    public var settings: PlaybackSettings {
        didSet {
            guard settings != oldValue else { return }
            applySettings()
            settingsStore.save(settings)
            if settings.speed != oldValue.speed { publishNowPlaying(positionOnly: true) }
        }
    }

    public var currentSong: Song? { library?.song(currentSongID) }

    /// Fires on track change / play state change / queue change (debounce on the receiving end).
    @ObservationIgnored public var onStateChange: ((StateChange) -> Void)?
    public enum StateChange { case track, playState, queue, position }

    // MARK: Private

    @ObservationIgnored private weak var library: LibraryStore?
    @ObservationIgnored private let settingsStore = SettingsStore<PlaybackSettings>(key: "pulse.playback")
    @ObservationIgnored private let session = AudioSessionController()
    @ObservationIgnored private let nowPlaying = NowPlayingController()

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let decks = [Deck(), Deck()]
    @ObservationIgnored private var active = 0
    @ObservationIgnored private let deckMixer = AVAudioMixerNode()
    @ObservationIgnored private let varispeed = AVAudioUnitVarispeed()
    @ObservationIgnored private let timePitch = AVAudioUnitTimePitch()
    @ObservationIgnored private let eq = AVAudioUnitEQ(numberOfBands: EQBands.frequencies.count)
    @ObservationIgnored private let leveler = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_DynamicsProcessor,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))

    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var fadeTimer: Timer?
    @ObservationIgnored private var crossfading = false
    @ObservationIgnored private var countedPlay = false
    @ObservationIgnored private var artworkImage: UIImage?
    @ObservationIgnored private var configObserver: NSObjectProtocol?
    @ObservationIgnored private var userVolumeScale: Float = 1   // pause/play fades and sleep fade

    private var deck: Deck { decks[active] }
    private var otherDeck: Deck { decks[1 - active] }

    /// One AVAudioPlayerNode plus what it is currently playing.
    final class Deck {
        let node = AVAudioPlayerNode()
        /// Mix effects, per song: format adapter -> tempo (beat-match) -> bass / mid / treble / high-pass / low-pass
        let adapter = AVAudioMixerNode()
        let tempo = AVAudioUnitTimePitch()
        let fx = AVAudioUnitEQ(numberOfBands: 5)
        var file: AVAudioFile?
        var songID: SongID?
        /// Frame in the file where the current segment started (seek target).
        var segmentStart: AVAudioFramePosition = 0
        /// Player-timeline sample time at which the current segment started.
        var sampleBase: AVAudioFramePosition = 0
        var generation = 0
        /// Next song already scheduled behind the current one for gapless playback.
        var gaplessNext: (songID: SongID, file: AVAudioFile)?
        /// Playing just the start of a free song while the rest downloads (see playHeadThenRest).
        var partial = false
        /// Streaming: how far into the growing file has been scheduled.
        var partialEnd: AVAudioFramePosition = 0
        /// Position cached while paused/stopped (playerTime is unreliable then).
        var frozenTime: TimeInterval = 0

        var sampleRate: Double { file?.processingFormat.sampleRate ?? 44_100 }
        var fileDuration: TimeInterval { file.map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0 }

        func position(isRunning: Bool) -> TimeInterval {
            guard let file else { return 0 }
            guard isRunning, node.isPlaying, let nt = node.lastRenderTime, let pt = node.playerTime(forNodeTime: nt) else {
                return frozenTime
            }
            let t = Double(segmentStart) / file.processingFormat.sampleRate + Double(pt.sampleTime - sampleBase) / pt.sampleRate
            return min(max(0, t), fileDuration)
        }
    }

    // MARK: - Setup

    public init() {
        settings = SettingsStore<PlaybackSettings>(key: "pulse.playback").load(or: PlaybackSettings())
        buildGraph()
        session.onEvent = { [weak self] e in self?.handleSessionEvent(e) }
        session.configure()
        outputName = session.currentOutputName
        nowPlaying.register(.init(
            play: { [weak self] in self?.play() },
            pause: { [weak self] in self?.pause() },
            toggle: { [weak self] in self?.togglePlayPause() },
            next: { [weak self] in self?.next() },
            previous: { [weak self] in self?.previous() },
            seek: { [weak self] t in self?.seek(to: t) },
            setShuffle: { [weak self] on in self?.setShuffle(on) },
            setRepeat: { [weak self] m in self?.setRepeat(m) },
            setRate: { [weak self] r in self?.settings.speed = min(max(r, 0.5), 2) },
            like: { [weak self] v in self?.setLikedCurrent(v) }))
        queue.repeatMode = settings.repeatMode
    }

    /// Connect to the library (needed to resolve songs to files). Restores the last session.
    public func attach(library: LibraryStore) {
        self.library = library
        if let s = library.db.session, let current = s.currentSongID, library.song(current) != nil {
            queue = s.queue
            queue.prune { library.song($0) != nil }
            load(current, autoplay: false, startAt: s.position)
        }
        if playWhenReady { playWhenReady = false; play() }
    }

    private func buildGraph() {
        for d in decks { [d.node, d.adapter, d.tempo, d.fx].forEach { engine.attach($0) } }
        [deckMixer, varispeed, timePitch, eq, leveler].forEach { engine.attach($0) }

        let hwRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let fmt = AVAudioFormat(standardFormatWithSampleRate: hwRate > 0 ? hwRate : 44_100, channels: 2)
        for (i, d) in decks.enumerated() {
            engine.connect(d.node, to: d.adapter, format: fmt)
            engine.connect(d.adapter, to: d.tempo, format: fmt)
            engine.connect(d.tempo, to: d.fx, format: fmt)
            engine.connect(d.fx, to: deckMixer, fromBus: 0, toBus: i, format: fmt)
            let b = d.fx.bands
            b[0].filterType = .lowShelf; b[0].frequency = 200
            b[1].filterType = .parametric; b[1].frequency = 1000; b[1].bandwidth = 1.5
            b[2].filterType = .highShelf; b[2].frequency = 3500
            b[3].filterType = .highPass; b[3].frequency = 10; b[3].bandwidth = 0.5
            b[4].filterType = .lowPass; b[4].frequency = 20_000; b[4].bandwidth = 0.5
            resetFX(d)
        }
        engine.connect(deckMixer, to: varispeed, format: fmt)
        engine.connect(varispeed, to: timePitch, format: fmt)
        engine.connect(timePitch, to: eq, format: fmt)
        engine.connect(eq, to: leveler, format: fmt)
        engine.connect(leveler, to: engine.mainMixerNode, format: fmt)

        for (i, band) in eq.bands.enumerated() {
            band.frequency = EQBands.frequencies[i]
            band.filterType = i == 0 ? .lowShelf : (i == eq.bands.count - 1 ? .highShelf : .parametric)
            band.bandwidth = 1.25   // octaves; ~Q 1.1 like the web BiquadFilters
            band.bypass = false
        }
        // Gentle "volume leveler" settings, close to the web DynamicsCompressor (-20 dB, 3.5:1).
        let au = leveler.audioUnit
        AudioUnitSetParameter(au, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, -20, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 6, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, 0.01, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, 0.3, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_OverallGain, kAudioUnitScope_Global, 0, 2, 0)

        engine.prepare()
        applySettings()

        // Output hardware changed sample rate/channels (e.g. AirPods connected): the engine stops
        // itself and must be restarted, re-scheduling from where we were.
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recoverEngine() }
        }
    }

    private func startEngineIfNeeded() -> Bool {
        guard !engine.isRunning else { return true }
        session.activate()
        do { try engine.start(); return true } catch {
            lastError = "Couldn't start audio: \(error.localizedDescription)"
            return false
        }
    }

    /// Re-open the current song at the last known position (the 10 Hz tick keeps currentTime fresh).
    private func recoverEngine() {
        let wasPlaying = isPlaying
        isPlaying = false
        stopTicker()
        guard let id = currentSongID else { return }
        if streaming {   // still streaming in: keep the download, restart what's here
            isPlaying = wasPlaying
            if deck.partial, !isBuffering { reopenPartial(at: currentTime) }
            if wasPlaying, startEngineIfNeeded() { startTicker(); if deck.partial { deck.node.play() } }
            return
        }
        load(id, autoplay: wasPlaying, startAt: currentTime)
    }

    public func isAmbientSound(_ id: SongID) -> Bool {
        guard let s = library?.song(id) else { return false }
        return s.rootID == LibraryStore.extraRootID && s.relativePath.hasPrefix("sounds/")
    }

    // MARK: - Downloading free songs

    /// True while a free song is downloading before it can start.
    public private(set) var isBuffering = false

    public nonisolated static func download(_ remote: URL, to dest: URL) async -> Bool {
        guard let (tmp, resp) = try? await URLSession.shared.download(from: remote),
              let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { return false }
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        return (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil
    }

    @ObservationIgnored private var remoteFetches: [SongID: Task<Bool, Never>] = [:]
    @ObservationIgnored private var stream: StreamDownload?
    /// Share of the streaming song that has arrived (nil = the server didn't say how big it is).
    @ObservationIgnored private var streamFraction: Double?
    /// Skipped to a part of a streaming song that hasn't arrived yet.
    @ObservationIgnored private var pendingSeek: TimeInterval?
    /// Changes with every load, so late callbacks from an earlier one are ignored.
    @ObservationIgnored private var loadToken = 0
    /// The song on the active deck is still coming in.
    private var streaming: Bool { stream != nil && (deck.partial || deck.file == nil) }
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var gaplessMiss: SongID?
    /// One download per song, however many times it's asked for.
    private func fetchRemote(_ id: SongID, _ remote: URL, to url: URL) -> Task<Bool, Never> {
        if let t = remoteFetches[id] { return t }
        let t = Task.detached(priority: .userInitiated) { await Self.download(remote, to: url) }
        remoteFetches[id] = t
        Task { _ = await t.value; self.remoteFetches[id] = nil }
        return t
    }

    /// How much of a still-downloading file can be played. An MP3's header gives the length of the WHOLE
    /// song, so trust the share of bytes that have arrived, not the file's own idea of its length. The last
    /// few frames are left out: the final one may be incomplete.
    private func arrived(_ f: AVAudioFile) -> AVAudioFramePosition {
        var n = f.length
        if let p = streamFraction, p < 1, let total = currentSong?.duration, total > 0 {
            n = min(n, AVAudioFramePosition(total * p * f.processingFormat.sampleRate))
        }
        return n - 4096
    }

    /// Restart what has arrived of a streaming song at `time` (seek, route change, resume after a pause).
    private func reopenPartial(at time: TimeInterval) {
        let d = deck
        stop(d)
        schedule(d, from: time, to: d.partialEnd)
        currentTime = time; d.frozenTime = time
    }

    private func startPartial(_ id: SongID, file: AVAudioFile, song: Song, autoplay: Bool) {
        let d = deck
        stop(d)
        resetFX(d)
        if !otherDeck.node.isPlaying { [timePitch, varispeed, eq, leveler, d.tempo, d.fx, d.adapter].forEach { $0.reset() } }
        connect(d, for: file)
        d.file = file; d.songID = id; d.partial = true
        duration = song.duration > 0 ? song.duration : d.fileDuration
        countedPlay = false
        abLoop = nil
        artworkImage = library?.artwork.image(for: song.artworkKey, size: .large)
        d.partialEnd = arrived(file)
        schedule(d, from: 0, to: d.partialEnd)
        currentTime = 0; d.frozenTime = 0
        if autoplay { play() } else { publishNowPlaying() }
        onStateChange?(.track)
    }

    /// More of a streaming song arrived: queue the new part right behind what's scheduled. If playback
    /// already ran dry, carry on from where it stopped.
    private func extendPartial(_ id: SongID, part: URL) {
        let d = deck
        guard d.partial, d.songID == id, let f = try? AVAudioFile(forReading: part) else { return }
        let usable = arrived(f)
        guard usable > d.partialEnd + 4096 else { return }
        if isBuffering {
            // ran out (or the user skipped ahead of the download): carry on once that point is here
            let rate = f.processingFormat.sampleRate
            let at = pendingSeek ?? Double(d.partialEnd) / rate
            d.file = f
            d.partialEnd = usable
            guard at * rate < Double(usable) - rate else { return }
            pendingSeek = nil
            isBuffering = false
            reopenPartial(at: at)
            if isPlaying, startEngineIfNeeded() { d.node.play() }
            publishNowPlaying(positionOnly: true)
            onStateChange?(.playState)
            return
        }
        d.generation += 1
        let gen = d.generation
        let from = d.partialEnd
        let count = AVAudioFrameCount(usable - from)
        let played = AVAudioFrameCount(max(0, usable - d.segmentStart))
        d.file = f
        d.partialEnd = usable
        d.node.scheduleSegment(f, startingFrame: from, frameCount: count, at: nil, completionCallbackType: .dataPlayedBack) { [weak self, weak d] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let d { self?.segmentFinished(d, generation: gen, frames: played) } } }
        }
    }

    /// The whole file arrived while its start is playing: queue the rest right behind it on the same
    /// player (same format, so it continues sample for sample), or pick up where the start ran out.
    private func finishPartial(_ id: SongID, url: URL) {
        let d = deck
        guard d.partial, d.songID == id, let head = d.file, let full = try? AVAudioFile(forReading: url),
              full.processingFormat.sampleRate == head.processingFormat.sampleRate,
              full.processingFormat.channelCount == head.processingFormat.channelCount else {
            if deck.songID == id { let t = deck.position(isRunning: engine.isRunning); deck.partial = false; load(id, autoplay: isPlaying, startAt: pendingSeek ?? t) }
            return
        }
        d.partial = false
        let scheduled = d.partialEnd > 0 ? d.partialEnd : head.length
        if isBuffering || !d.node.isPlaying && isPlaying {
            // the start already ran out: carry on from there
            isBuffering = false
            load(id, autoplay: isPlaying, startAt: pendingSeek ?? Double(scheduled) / head.processingFormat.sampleRate)
            return
        }
        d.generation += 1          // the start's "finished" callback no longer means the song ended
        let gen = d.generation
        let from = min(scheduled, full.length)
        let rest = AVAudioFrameCount(max(0, full.length - from))
        let played = AVAudioFrameCount(max(0, full.length - d.segmentStart))
        d.file = full
        duration = d.fileDuration
        guard rest > 0 else { return }
        d.node.scheduleSegment(full, startingFrame: from, frameCount: rest, at: nil, completionCallbackType: .dataPlayedBack) { [weak self, weak d] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let d { self?.segmentFinished(d, generation: gen, frames: played) } } }
        }
    }

    /// Fetch the next free song in the background so it starts without a wait.
    private func prefetchNextExtra(after id: SongID) {
        guard let library, let nextID = queue.peekNext(current: id), let next = library.song(nextID),
              let remote = next.remoteURL, let url = library.fileURL(for: next),
              !FileManager.default.fileExists(atPath: url.path) else { return }
        _ = fetchRemote(nextID, remote, to: url)
    }

    // MARK: - App closing

    /// The app was swiped away: stop, and take Da Barre out of the Dynamic Island / Lock Screen
    /// instead of leaving a dead player there.
    public func shutdown() {
        persistPosition()
        decks.forEach { stop($0) }
        engine.stop()
        isPlaying = false
        // Stay the "Now Playing" app (paused), so AirPods / Control Center can bring Da Barre back
        // and resume where you left off.
        nowPlaying.updatePosition(elapsed: currentTime, rate: 0, isPlaying: false)
        MPNowPlayingInfoCenter.default().playbackState = .paused
        session.deactivate()
    }

    /// Show `text` (e.g. the current lyric line) instead of the artist on the system Now Playing card;
    /// nil puts the artist back.
    public func setNowPlayingSubtitle(_ text: String?) {
        guard text != nowPlaying.subtitle else { return }
        let pos = deck.position(isRunning: engine.isRunning)
        nowPlaying.setSubtitle(text, fallback: currentSong?.displayArtist ?? "", elapsed: pos, rate: settings.speed, isPlaying: isPlaying)
    }

    // MARK: - Output meter (diagnostics, tests)

    /// Loudest sample leaving the engine since the meter was turned on (0 = silence).
    public private(set) var outputPeak: Float = 0
    @ObservationIgnored private var meterOn = false
    /// Taps the main mixer and records the peak level; used by tests to prove sound comes out.
    public func setOutputMeter(_ on: Bool) {
        let mixer = engine.mainMixerNode
        if on == meterOn { return }
        meterOn = on
        if on {
            outputPeak = 0
            mixer.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buf, _ in
                guard let ch = buf.floatChannelData else { return }
                var peak: Float = 0
                for c in 0..<Int(buf.format.channelCount) {
                    for i in 0..<Int(buf.frameLength) { peak = max(peak, abs(ch[c][i])) }
                }
                DispatchQueue.main.async { MainActor.assumeIsolated { if let self, peak > self.outputPeak { self.outputPeak = peak } } }
            }
        } else {
            mixer.removeTap(onBus: 0)
        }
    }

    // MARK: - Settings -> graph

    private func applySettings() {
        let s = settings
        let speed = min(max(s.speed, PlaybackSettings.speedRange.lowerBound), PlaybackSettings.speedRange.upperBound)
        timePitch.rate = s.keepPitch ? speed : 1
        varispeed.rate = s.keepPitch ? 1 : speed
        for (i, band) in eq.bands.enumerated() {
            band.gain = s.eqEnabled ? (s.eqGains.indices.contains(i) ? s.eqGains[i] : 0) : 0
        }
        eq.globalGain = s.eqEnabled ? s.preamp : 0
        leveler.bypass = !s.leveler
        applyVolume()
        if queue.repeatMode != s.repeatMode { queue.repeatMode = s.repeatMode; invalidateGapless() }
        if queue.shuffle != s.shuffle { queue.setShuffle(s.shuffle, artistOf: artistOf); invalidateGapless(); onStateChange?(.queue) }
        nowPlaying.syncModes(shuffle: s.shuffle, repeatMode: s.repeatMode, liked: library?.isLiked(currentSongID) ?? false)
    }

    private func applyVolume() {
        let base = settings.muted ? 0 : pow(min(max(settings.volume, 0), 1), 1.6) // same curve as the web app
        engine.mainMixerNode.outputVolume = base * userVolumeScale * sleepTimer.fadeFactor()
    }

    public func setEQPreset(_ name: String) {
        guard let g = EQBands.gains(forPreset: name) else { return }
        settings.eqGains = g; settings.eqPreset = name; settings.eqEnabled = true
    }

    // MARK: - Starting playback

    /// Play `ids` starting at `index` (web playList()).
    public func play(_ ids: [SongID], startingAt index: Int = 0, from source: PlaybackSource?, shuffle: Bool? = nil) {
        guard let library else { return }
        let valid = ids.filter { library.song($0) != nil }
        guard !valid.isEmpty else { return }
        if let shuffle { settings.shuffle = shuffle }
        // the tapped row, even when the same song is in the list twice
        let startIdx = index < ids.count && library.song(ids[index]) != nil ? ids[..<index].filter { library.song($0) != nil }.count : 0
        guard let first = queue.start(valid, at: startIdx, source: source, shuffle: settings.shuffle,
                                      randomStart: settings.shuffle && index == 0 && shuffle == true,
                                      artistOf: artistOf) else { return }
        queue.repeatMode = settings.repeatMode
        load(first, autoplay: true)
        onStateChange?(.queue)
    }

    private func artistOf(_ id: SongID) -> String? { library?.song(id)?.primaryArtist }

    /// Open the file and schedule it on the active deck.
    private func load(_ id: SongID, autoplay: Bool, startAt: TimeInterval = 0) {
        cancelCrossfade()
        gaplessMiss = nil
        loadToken += 1
        let token = loadToken
        pendingSeek = nil
        guard let library, let song = library.song(id), let url = library.fileURL(for: song) else {
            loadFailed("That song's file isn't available.", token: token, skip: autoplay)
            return
        }
        // Free music: ONE download that streams into a file; playback starts after ~3 s of audio has
        // arrived and each new chunk is queued right behind what's playing (no second "head" request
        // competing for the same slow connection).
        if !FileManager.default.fileExists(atPath: url.path), let remote = song.remoteURL {
            stream?.cancel(); stream = nil
            // The old song stops now (it used to play on under the new title), and `isPlaying` is what the
            // user wants: pausing while it loads really means it stays paused when the audio arrives.
            stop(deck)
            resetFX(deck)
            deck.partial = false; deck.file = nil; deck.songID = nil; deck.frozenTime = startAt
            currentSongID = id
            currentTime = startAt
            duration = song.duration
            abLoop = nil
            isBuffering = true
            isPlaying = autoplay
            pausedAt = nil
            artworkImage = library.artwork.image(for: song.artworkKey, size: .large)
            if autoplay { idleStop?.invalidate(); idleStop = nil; _ = startEngineIfNeeded(); startTicker() }
            publishNowPlaying()
            onStateChange?(.track)
            if let t = remoteFetches[id] {
                // already downloading in the background (prefetch): just wait for it
                Task { [weak self] in
                    let ok = await t.value
                    guard let self, self.loadToken == token else { return }
                    let resume = self.isPlaying
                    self.isBuffering = false
                    if ok { self.load(id, autoplay: resume, startAt: startAt) }
                    else { self.loadFailed("Couldn't download “\(song.title)”. Check your connection.", token: token, skip: resume) }
                }
                return
            }
            let part = url.deletingLastPathComponent().appendingPathComponent(".part-" + url.lastPathComponent)
            var lastSize = 0
            stream = StreamDownload(remote, to: part, final: url, progress: { [weak self] bytes, total in
                guard let self, self.loadToken == token else { return }
                self.streamFraction = total > 0 ? Double(bytes) / Double(total) : nil
                if self.deck.partial, self.deck.songID == id {
                    if bytes - lastSize >= 96_000 { lastSize = bytes; self.extendPartial(id, part: part) }
                } else if self.isBuffering, bytes >= 48_000, startAt < 1, let file = try? AVAudioFile(forReading: part), self.arrived(file) > 4096 {
                    lastSize = bytes
                    self.isBuffering = false
                    self.startPartial(id, file: file, song: song, autoplay: self.isPlaying)
                }
            }, done: { [weak self] ok in
                guard let self, self.loadToken == token else { return }
                self.stream = nil
                self.streamFraction = nil
                if !ok {
                    let dry = self.isBuffering
                    self.isBuffering = false
                    // part of it is playing: let that finish, then move on
                    if !dry, self.deck.partial, self.deck.node.isPlaying { self.deck.partial = false; self.lastError = "Lost the connection while loading “\(song.title)”."; return }
                    self.loadFailed("Couldn't download “\(song.title)”. Check your connection.", token: token, skip: self.isPlaying)
                    return
                }
                if self.deck.partial, self.deck.songID == id { self.finishPartial(id, url: url) }
                else if self.isBuffering { let resume = self.isPlaying; self.isBuffering = false; self.load(id, autoplay: resume, startAt: startAt) }
            })
            return
        }
        stream?.cancel(); stream = nil
        streamFraction = nil
        isBuffering = false
        prefetchNextExtra(after: id)
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch {
            loadFailed("Couldn't open \(song.fileName).", token: token, skip: autoplay && queue.peekNext(current: id) != id)
            return
        }
        failures = 0
        let d = deck
        let sameSong = d.songID == id
        stop(d)
        resetFX(d)
        d.partial = false
        // Flush what the effects still hold of the old song (time-pitch keeps a buffer), so a skip
        // never lets a scrap of the previous song slip in after the new one starts.
        if !otherDeck.node.isPlaying { [timePitch, varispeed, eq, leveler, d.tempo, d.fx, d.adapter].forEach { $0.reset() } }
        connect(d, for: file)
        d.file = file
        d.songID = id
        currentSongID = id
        if isMixing, let r = mixRate?(id), abs(r - 1) > 0.001 { d.tempo.bypass = false; d.tempo.rate = Float(r) }
        duration = d.fileDuration
        // Re-opened part-way (resuming after a pause, AirPods switching, relaunch): that play was already
        // counted, and an A-B loop stays. Resuming used to add another play every time.
        countedPlay = startAt > 30 || (duration > 0 && startAt > duration * 0.5)
        if !(sameSong && startAt > 0) { abLoop = nil }
        artworkImage = library.artwork.image(for: song.artworkKey, size: .large)
        schedule(d, from: startAt)
        currentTime = startAt
        d.frozenTime = startAt
        if autoplay { play() } else { publishNowPlaying() }
        onStateChange?(.track)
    }

    /// A song couldn't be opened: say so and move on, but give up after a few in a row (offline, a missing
    /// folder) instead of racing through the whole queue. Ignored if something else was picked meanwhile.
    private func loadFailed(_ message: String, token: Int, skip: Bool) {
        lastError = message
        failures += 1
        guard skip, failures < 4 else {
            failures = 0
            if skip || !deck.node.isPlaying { pause() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated { if let self, self.loadToken == token { self.next() } }
        }
    }

    /// Reconnect a deck if the file's format (sample rate / channels) differs from the connection;
    /// AVAudioPlayerNode requires them to match. Reconnecting a mixer input is legal while running.
    private func connect(_ d: Deck, for file: AVAudioFile) {
        let current = d.node.outputFormat(forBus: 0)
        let want = file.processingFormat
        if current.sampleRate != want.sampleRate || current.channelCount != want.channelCount {
            engine.disconnectNodeOutput(d.node)
            engine.connect(d.node, to: d.adapter, format: want)
        }
    }

    private func schedule(_ d: Deck, from time: TimeInterval, to end: AVAudioFramePosition? = nil) {
        guard let file = d.file else { return }
        d.generation += 1
        let gen = d.generation
        let last = min(end ?? file.length, file.length)
        let start = max(0, min(AVAudioFramePosition(time * file.processingFormat.sampleRate), last - AVAudioFramePosition(0.05 * file.processingFormat.sampleRate)))
        let frames = AVAudioFrameCount(max(0, last - start))
        d.segmentStart = start
        d.sampleBase = 0 // the node's timeline restarts at 0 after stop()
        d.gaplessNext = nil
        guard frames > 0 else { return }
        d.node.scheduleSegment(file, startingFrame: start, frameCount: frames, at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self, weak d] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if let d { self?.segmentFinished(d, generation: gen, frames: frames) } }
            }
        }
    }

    private func stop(_ d: Deck) {
        d.generation += 1   // invalidate pending completion callbacks before stop() fires them
        d.node.stop()
        d.gaplessNext = nil
    }

    // MARK: - Transport

    public func play() {
        guard currentSongID != nil else {
            // Launched in the background by AirPods / Control Center before the library is loaded:
            // play as soon as the last session is restored.
            if library == nil || library?.isLoaded == false { playWhenReady = true; return }
            // Nothing loaded: shuffle everything (web behaviour when pressing play on an empty player).
            if let all = library?.db.songs.keys, !all.isEmpty { play(Array(all), from: .allSongs, shuffle: true) }
            return
        }
        idleStop?.invalidate(); idleStop = nil
        let wasRunning = engine.isRunning
        // Paused for more than a moment (AirPods, Lock Screen, after the app was put to sleep): iOS may
        // have quietly stopped the engine's output while it still reports "running", so the old
        // "resume the paused node" path played nothing. Re-activate the session and re-open the song
        // where it was, which is what skipping did (and why skipping always worked).
        let stale = pausedAt.map { Date().timeIntervalSince($0) > 1.5 } ?? false
        pausedAt = nil
        _ = session.activate()
        guard startEngineIfNeeded() else { return }
        if streaming || isBuffering {
            // still downloading: never start the download over, just say "play" (and restart what's here)
            if deck.partial, !isBuffering, !wasRunning || stale { reopenPartial(at: currentTime) }
        } else if !wasRunning || stale || deck.file == nil, let id = currentSongID, !crossfading { load(id, autoplay: true, startAt: currentTime); return }
        rampTimer?.invalidate()
        userVolumeScale = settings.fadeOnPause ? 0.0001 : 1
        applyVolume()
        if deck.file != nil { deck.node.play() }
        isPlaying = true
        startTicker()
        if settings.fadeOnPause { ramp(to: 1, over: 0.18) }
        publishNowPlaying()
        onStateChange?(.playState)
    }

    public func pause() {
        guard isPlaying else { return }
        cancelCrossfade()
        if !isBuffering { currentTime = deck.position(isRunning: engine.isRunning) }
        deck.frozenTime = currentTime
        isPlaying = false
        let finish = { [weak self] in
            guard let self, !self.isPlaying else { return }
            self.decks.forEach { $0.node.pause() }
            self.stopTicker()
        }
        if settings.fadeOnPause { ramp(to: 0.0001, over: 0.16, then: finish) } else { finish() }
        pausedAt = Date()
        // Paused a while: stop the engine so the phone isn't rendering silence (battery) and iOS can
        // let the app sleep. Da Barre stays the Now Playing app; play() re-opens the song where it was.
        idleStop?.invalidate()
        idleStop = Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isPlaying, !self.isBuffering else { return }
                self.persistPosition()
                // stop(d), not node.stop(): it invalidates the "song finished" callbacks first. A bare
                // stop fired them, so a paused song looked finished and the NEXT one started playing.
                self.decks.forEach { self.stop($0) }
                self.engine.stop()
            }
        }
        publishNowPlaying(positionOnly: true)
        onStateChange?(.playState)
    }

    public func togglePlayPause() { isPlaying ? pause() : play() }

    public func next() {
        guard let id = queue.advance(manual: true, current: currentSongID) else { endOfQueue(); return }
        load(id, autoplay: true)
        onStateChange?(.queue)
    }

    /// Back restarts the song when >3 s in (or at the very start of the list), else goes back.
    public func previous() {
        if currentTime > 3 { seek(to: 0); return }
        guard let id = queue.retreat() else { seek(to: 0); return }
        load(id, autoplay: true)
        onStateChange?(.queue)
    }

    public func seek(to time: TimeInterval) {
        guard currentSongID != nil else { return }
        cancelCrossfade()
        let t = min(max(0, time), max(0, duration - 0.25))
        let wasPlaying = isPlaying
        if streaming || isBuffering {
            guard deck.partial, let f = deck.file else { return }   // nothing here to move around in yet
            if t * f.processingFormat.sampleRate > Double(deck.partialEnd) - f.processingFormat.sampleRate {
                // ahead of the download: wait there until it arrives
                stop(deck)
                pendingSeek = t; isBuffering = true
                currentTime = t; deck.frozenTime = t
                publishNowPlaying(positionOnly: true)
                onStateChange?(.position)
                return
            }
            pendingSeek = nil; isBuffering = false
            reopenPartial(at: t)
        } else {
            stop(deck)
            schedule(deck, from: t)
        }
        currentTime = t
        deck.frozenTime = t
        if wasPlaying, startEngineIfNeeded() { deck.node.play() }
        publishNowPlaying(positionOnly: true)
        onStateChange?(.position)
    }

    public func seek(by delta: TimeInterval) { seek(to: currentTime + delta) }

    public func setShuffle(_ on: Bool) { settings.shuffle = on }
    public func toggleShuffle() { settings.shuffle.toggle() }
    public func setRepeat(_ m: RepeatMode) { settings.repeatMode = m }
    public func cycleRepeat() { settings.repeatMode = settings.repeatMode.next }
    public func setVolume(_ v: Float) { settings.volume = min(max(v, 0), 1); settings.muted = false }

    private func endOfQueue() {
        pause()
        seek(to: 0)
        onStateChange?(.track)
    }

    // MARK: - Queue editing (Up Next)

    public func playNext(_ ids: [SongID]) { queue.playNext(ids); invalidateGapless(); onStateChange?(.queue) }
    public func addToQueue(_ ids: [SongID]) { queue.addToQueue(ids); invalidateGapless(); onStateChange?(.queue) }
    public func removeFromUpNext(at offsets: IndexSet) { queue.removeUpNext(at: offsets); invalidateGapless(); onStateChange?(.queue) }
    public func moveUpNext(from: IndexSet, to: Int) { queue.moveUpNext(from: from, to: to); invalidateGapless(); onStateChange?(.queue) }
    public func removeFromUpcoming(at offsets: IndexSet) { queue.removeUpcoming(at: offsets); invalidateGapless(); onStateChange?(.queue) }
    public func moveUpcoming(from: IndexSet, to: Int) { queue.moveUpcoming(from: from, to: to); invalidateGapless(); onStateChange?(.queue) }
    public func clearUpNext() { queue.clearUpNext(); invalidateGapless(); onStateChange?(.queue) }
    public func jumpToUpNext(_ index: Int) { if let id = queue.jump(toUpNextIndex: index) { load(id, autoplay: true); onStateChange?(.queue) } }
    public func jumpToContext(orderPosition p: Int) { if let id = queue.jump(toOrderPosition: p) { load(id, autoplay: true); onStateChange?(.queue) } }

    // MARK: - A-B loop

    /// First tap sets A, second sets B, third clears.
    public func cycleABLoop() {
        switch abLoop {
        case nil: abLoop = ABLoop(start: currentTime)
        case let l? where l.end == nil:
            if currentTime > l.start + 0.5 { abLoop?.end = currentTime; invalidateGapless() } else { abLoop = nil }
        default: abLoop = nil
        }
    }
    public func clearABLoop() { abLoop = nil }

    // MARK: - Sleep timer

    public func setSleepTimer(minutes: Int?) {
        sleepTimer = minutes.map { .at(Date().addingTimeInterval(TimeInterval($0) * 60)) } ?? .off
        applyVolume()
    }
    public func setSleepAtEndOfSong() {
        sleepTimer = .endOfSong
        invalidateGapless(force: true)   // a follower queued in the last 8 s would play straight past the timer
    }

    private func sleepFire() {
        // Start the pause from the faded level: clearing the timer first jumped back to full volume for a
        // moment, right as you were falling asleep.
        userVolumeScale *= sleepTimer.fadeFactor()
        sleepTimer = .off
        applyVolume()
        pause()
    }

    // MARK: - Likes

    public func setLikedCurrent(_ v: Bool) {
        guard let id = currentSongID else { return }
        library?.setLiked(id, v)
        nowPlaying.syncModes(shuffle: settings.shuffle, repeatMode: settings.repeatMode, liked: v)
        onStateChange?(.track)
    }

    public func toggleLikeCurrent() -> Bool? {
        guard let id = currentSongID, let library else { return nil }
        let v = !library.isLiked(id)
        setLikedCurrent(v)
        return v
    }

    // MARK: - Tick (10 Hz while playing): position, play counting, preload, crossfade, A-B, sleep

    private func startTicker() {
        guard ticker == nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)   // keep ticking while the user scrolls
        ticker = t
    }
    private func stopTicker() { ticker?.invalidate(); ticker = nil }

    private func tick() {
        guard isPlaying else { return }
        if isBuffering { return }   // waiting for the download: the position stands still
        let t = deck.position(isRunning: engine.isRunning)
        currentTime = t
        let d = duration

        // Count a play after 30 s or half the song (web parity).
        if !countedPlay, let id = currentSongID, t > 30 || (d > 0 && t > d * 0.5) {
            countedPlay = true
            library?.recordPlay(id)
        }

        // A-B loop (100 ms resolution is plenty for practice loops).
        if let l = abLoop, let end = l.end, t >= end { seek(to: l.start); return }

        // Sleep timer.
        switch sleepTimer {
        case .at(let end):
            if Date() >= end { sleepFire(); return }
            applyVolume()
        case .endOfSong:
            if d > 0 && d - t < 0.3 { sleepFire(); return }
        case .off: break
        }

        guard d > 0, abLoop?.end == nil, sleepTimer != .endOfSong else { return }
        if mixActive { mixTick(t); return }
        let remaining = d - t
        let xf = settings.crossfade
        if xf > 0 {
            if remaining <= xf && !crossfading && settings.repeatMode != .one { startCrossfade(seconds: min(xf, remaining)) }
        } else if remaining < 8 && deck.gaplessNext == nil {
            scheduleGaplessNext()
        }
    }

    /// Queue the next file behind the current one on the same deck (sample-accurate, no gap).
    private func scheduleGaplessNext() {
        guard let library, let nextID = queue.peekNext(current: currentSongID), nextID != currentSongID, nextID != gaplessMiss, !deck.partial else { return }
        guard let song = library.song(nextID), let url = library.fileURL(for: song),
              let file = try? AVAudioFile(forReading: url), let cur = deck.file,
              file.processingFormat == cur.processingFormat else { gaplessMiss = nextID; return } // different format: normal switch at the end (don't re-open it 10x a second)
        let d = deck
        let gen = d.generation
        d.gaplessNext = (nextID, file)
        d.node.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { [weak self, weak d] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if let d { self?.segmentFinished(d, generation: gen, frames: AVAudioFrameCount(file.length)) } }
            }
        }
    }

    /// The queue changed after the next song was pre-scheduled: re-schedule the current song from
    /// where it is (one tiny re-buffer) so the wrong song doesn't follow.
    private func invalidateGapless(force: Bool = false) {
        guard let pending = deck.gaplessNext, force || pending.songID != queue.peekNext(current: currentSongID) else { return }
        let wasPlaying = isPlaying
        let t = deck.position(isRunning: engine.isRunning)
        stop(deck)
        schedule(deck, from: t)
        if wasPlaying, startEngineIfNeeded() { deck.node.play() }
    }

    private func segmentFinished(_ d: Deck, generation: Int, frames: AVAudioFrameCount) {
        guard d === deck, generation == d.generation else { return }  // stale: seek/skip/crossfade
        // Only the start of a free song was here and the rest hasn't arrived: wait for it.
        if d.partial { isBuffering = true; onStateChange?(.playState); return }
        if let next = d.gaplessNext {
            // The gapless follower is already playing: just move the bookkeeping over.
            _ = queue.advance(manual: false, current: currentSongID)
            // The finished segment occupied `frames` samples of the node's timeline (same format,
            // so file frames == player samples); the follower starts right after, at file frame 0.
            d.sampleBase += AVAudioFramePosition(frames)
            d.segmentStart = 0
            d.file = next.file
            d.songID = next.songID
            d.gaplessNext = nil
            currentSongID = next.songID
            duration = d.fileDuration
            currentTime = 0          // the new song starts at 0 (not the end of the last one) everywhere: CarPlay, Lock Screen, widgets
            countedPlay = false
            artworkImage = library?.artwork.image(for: library?.song(next.songID)?.artworkKey, size: .large)
            publishNowPlaying()
            onStateChange?(.track)
            onStateChange?(.queue)
            return
        }
        trackEnded()
    }

    private func trackEnded() {
        if sleepTimer == .endOfSong { sleepFire(); return }
        if settings.repeatMode == .one, let id = currentSongID { load(id, autoplay: true); return }
        // Background sounds loop until you pick something else (their files are made to loop seamlessly).
        if let id = currentSongID, isAmbientSound(id) { load(id, autoplay: true); return }
        guard let id = queue.advance(manual: false, current: currentSongID) else { endOfQueue(); return }
        load(id, autoplay: true)
        onStateChange?(.queue)
    }

    // MARK: - Crossfade

    private func startCrossfade(seconds: TimeInterval) {
        if let id = currentSongID, isAmbientSound(id) { return }
        guard engine.isRunning, let library, let nextID = queue.peekNext(current: currentSongID), let song = library.song(nextID),
              let url = library.fileURL(for: song), let file = try? AVAudioFile(forReading: url) else { return }
        _ = queue.advance(manual: false, current: currentSongID)
        crossfading = true
        let from = deck, to = otherDeck
        stop(to)
        resetFX(to)
        connect(to, for: file)
        to.file = file; to.songID = nextID; to.partial = false
        to.node.volume = 0
        schedule(to, from: 0)
        to.node.play()
        active = 1 - active
        currentSongID = nextID
        duration = to.fileDuration
        currentTime = 0          // not the old song's position (that made the bar start part-way through)
        countedPlay = false
        artworkImage = library.artwork.image(for: song.artworkKey, size: .large)
        publishNowPlaying()
        onStateChange?(.track)
        onStateChange?(.queue)

        let began = Date()
        fadeTimer?.invalidate()
        let t = Timer(timeInterval: 0.03, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                let p = Float(min(1, Date().timeIntervalSince(began) / max(0.05, seconds)))
                // equal-power curve so the middle of the fade doesn't dip
                to.node.volume = sin(p * .pi / 2)
                from.node.volume = cos(p * .pi / 2)
                if p >= 1 {
                    timer.invalidate()
                    self?.stop(from); from.node.volume = 1; to.node.volume = 1
                    self?.crossfading = false
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        fadeTimer = t
    }

    private func cancelCrossfade() {
        mixPlanKey = nil
        guard crossfading else { return }
        fadeTimer?.invalidate(); fadeTimer = nil
        rateTimer?.invalidate(); rateTimer = nil
        stop(otherDeck)
        decks.forEach { $0.node.volume = 1; resetFX($0) }
        crossfading = false
    }

    // MARK: - Mix: DJ-style handoffs (plans come from MixStore)

    /// Returns the plan for handing off from one song to the next (given the outgoing song's length).
    @ObservationIgnored public var mixPlanner: ((SongID, SongID, TimeInterval) -> MixPlan?)?
    /// The playlist being played as a mix.
    @ObservationIgnored public var mixSourceID: String?
    /// Steady-tempo mixes: the speed each song plays at to stay on the beat.
    @ObservationIgnored public var mixRate: ((SongID) -> Double)?
    @ObservationIgnored private var mixPlanKey: String?
    @ObservationIgnored private var mixPlanValue: MixPlan?
    @ObservationIgnored private var rateTimer: Timer?

    /// True while playing a playlist as a mix.
    public var isMixing: Bool { queue.source?.kind == .mix && queue.source?.reference == mixSourceID && mixPlanner != nil }
    private var mixActive: Bool { isMixing && settings.repeatMode != .one && abLoop == nil && sleepTimer != .endOfSong }
    /// Call after a transition was edited so the next handoff uses it.
    public func invalidateMixPlan() {
        mixPlanKey = nil
        // the current song's mix tempo (a restored session loads before the mix is hooked back up)
        if isMixing, !isPlaying, !crossfading, let id = deck.songID, let r = mixRate?(id), abs(r - 1) > 0.001, deck.tempo.bypass {
            deck.tempo.bypass = false; deck.tempo.rate = Float(r)
        }
        if !crossfading { invalidateGapless() }
    }

    /// The mix's list changed (another mode, tempo, edits): keep playing the current song and continue
    /// from the new list, no need to tap a song again.
    public func replaceContext(_ ids: [SongID], source: PlaybackSource) {
        guard !ids.isEmpty else { return }
        queue.replaceContext(ids, current: currentSongID, source: source)
        mixPlanKey = nil
        if !crossfading { invalidateGapless() }
        onStateChange?(.queue)
        saveSession()
    }

    private func mixPlan(_ a: SongID, _ b: SongID) -> MixPlan? {
        let k = a + ">" + b
        if k != mixPlanKey { mixPlanKey = k; mixPlanValue = mixPlanner?(a, b, duration) }
        return mixPlanValue
    }

    private func mixTick(_ t: TimeInterval) {
        guard !crossfading, let cur = currentSongID, let next = queue.peekNext(current: cur), next != cur,
              let plan = mixPlan(cur, next) else { return }
        // start a touch early and let the engine place the next song exactly on the beat
        let lead = 0.35
        if t >= plan.outAt - lead { startMix(plan, next: next, delay: max(0, (plan.outAt - t) / Double(max(0.25, settings.speed)))) }
    }

    private func resetFX(_ d: Deck) {
        let b = d.fx.bands
        b[0].gain = 0; b[1].gain = 0; b[2].gain = 0
        b[3].frequency = 10; b[4].frequency = 20_000
        b.forEach { $0.bypass = true }
        d.tempo.rate = 1; d.tempo.bypass = true
    }

    private func applyFX(_ d: Deck, _ v: DeckValues) {
        d.node.volume = v.g
        let b = d.fx.bands
        b[0].gain = v.low; b[1].gain = v.mid; b[2].gain = v.high
        b[0].bypass = v.low == 0; b[1].bypass = v.mid == 0; b[2].bypass = v.high == 0
        b[3].frequency = max(10, v.hp); b[3].bypass = v.hp <= 11
        let nyq = Float(d.sampleRate / 2 - 200)
        b[4].frequency = min(nyq, max(20, v.lp)); b[4].bypass = v.lp >= 19_000
    }

    private func startMix(_ plan: MixPlan, next nextID: SongID, delay: TimeInterval) {
        guard engine.isRunning, let library, let song = library.song(nextID), let url = library.fileURL(for: song),
              let file = try? AVAudioFile(forReading: url) else {
            // can't open the next song: forget the plan and let the song end normally
            mixPlanKey = (currentSongID ?? "") + ">" + nextID; mixPlanValue = nil; return
        }
        _ = queue.advance(manual: false, current: currentSongID)
        crossfading = true
        let from = deck, to = otherDeck, tr = plan.transition
        stop(to)
        resetFX(to)
        connect(to, for: file)
        to.file = file; to.songID = nextID; to.partial = false
        let first = MixCore.curves(tr, at: 0)
        applyFX(to, first.in); applyFX(from, first.out)
        if tr.beatmatch, abs(tr.rate - 1) > 0.001 { to.tempo.bypass = false; to.tempo.rate = Float(tr.rate) }
        schedule(to, from: plan.inAt)
        // sample-accurate start: `delay` seconds after the outgoing deck's last render
        if delay > 0.005, let lr = from.node.lastRenderTime, lr.isHostTimeValid {
            to.node.play(at: AVAudioTime(hostTime: lr.hostTime + AVAudioTime.hostTime(forSeconds: delay)))
        } else { to.node.play() }
        active = 1 - active
        currentSongID = nextID
        duration = to.fileDuration
        currentTime = plan.inAt
        to.frozenTime = plan.inAt
        countedPlay = false
        artworkImage = library.artwork.image(for: song.artworkKey, size: .large)
        publishNowPlaying()
        onStateChange?(.track)
        onStateChange?(.queue)

        let began = Date().addingTimeInterval(delay)
        let D = max(0.04, plan.duration)
        fadeTimer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let p = Date().timeIntervalSince(began) / D
                if p < 0 { return }
                let c = MixCore.curves(tr, at: min(1, p))
                self.applyFX(from, c.out); self.applyFX(to, c.in)
                if p >= 1 {
                    timer.invalidate()
                    self.stop(from); from.node.volume = 1; self.resetFX(from)
                    to.node.volume = 1
                    self.crossfading = false
                    if !tr.hold { self.easeTempoBack(to) }
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        fadeTimer = t
    }

    /// After a beat-matched handoff the song is running slightly fast or slow: drift it back over a few bars.
    private func easeTempoBack(_ d: Deck) {
        guard !d.tempo.bypass, abs(d.tempo.rate - 1) > 0.0005 else { resetTempo(d); return }
        let r0 = d.tempo.rate, began = Date()
        rateTimer?.invalidate()
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, d === self.deck else { timer.invalidate(); return }
                let u = Float(min(1, Date().timeIntervalSince(began) / 8))
                d.tempo.rate = r0 + (1 - r0) * u
                if u >= 1 { timer.invalidate(); self.resetTempo(d) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        rateTimer = t
    }
    private func resetTempo(_ d: Deck) { d.tempo.rate = 1; d.tempo.bypass = true }

    /// Short volume ramps for fade-on-pause.
    private func ramp(to target: Float, over seconds: TimeInterval, then done: (() -> Void)? = nil) {
        rampTimer?.invalidate()   // a new press wins over a fade still running
        let startVal = userVolumeScale
        let began = Date()
        let t = Timer(timeInterval: 0.016, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let p = Float(min(1, Date().timeIntervalSince(began) / seconds))
                self.userVolumeScale = startVal + (target - startVal) * p
                self.applyVolume()
                if p >= 1 { timer.invalidate(); self.rampTimer = nil; done?() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        rampTimer = t
    }
    @ObservationIgnored private var rampTimer: Timer?

    // MARK: - Audio session events

    private func handleSessionEvent(_ e: AudioSessionController.Event) {
        switch e {
        case .interruptionBegan:
            if isPlaying { pause(); resumeAfterInterruption = true }
        case .interruptionEnded(let shouldResume):
            if shouldResume && resumeAfterInterruption { play() }
            resumeAfterInterruption = false
        case .oldDeviceUnavailable:
            pause()
            outputName = session.currentOutputName
        case .routeChanged:
            outputName = session.currentOutputName
        case .mediaServicesReset:
            // Rare (the system audio daemon restarted). Apple's guidance is to rebuild every audio
            // object; this scaffold restarts the existing engine and reloads the song, which covers
            // most cases. If testing shows silence after a reset, recreate `engine` + nodes here.
            engine.stop()
            engine.reset()
            recoverEngine()
        }
    }
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var playWhenReady = false
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var idleStop: Timer?

    // MARK: - Now Playing / persistence

    private func publishNowPlaying(positionOnly: Bool = false) {
        let rate = settings.speed
        if positionOnly {
            nowPlaying.updatePosition(elapsed: currentTime, rate: rate, isPlaying: isPlaying)
        } else {
            let upcoming = queue.upNext.count + queue.upcoming(max: 500).count
            nowPlaying.update(song: currentSong, artwork: artworkImage, elapsed: currentTime, duration: duration,
                              rate: rate, isPlaying: isPlaying, queueIndex: 0, queueCount: upcoming + 1)
            nowPlaying.syncModes(shuffle: settings.shuffle, repeatMode: settings.repeatMode,
                                 liked: library?.isLiked(currentSongID) ?? false)
        }
        saveSession()
    }

    private func saveSession() {
        guard let library else { return }
        let s = PlaybackSession(queue: queue, currentSongID: currentSongID, position: currentTime)
        if library.db.session != s { library.mutate { $0.session = s } }
    }

    /// Call when the app goes to the background so the exact position is saved.
    public func persistPosition() {
        if isPlaying { currentTime = deck.position(isRunning: engine.isRunning) }
        saveSession()
    }

    /// Snapshot for widgets / Live Activity / watch.
    public func snapshot(artworkFile: String?) -> NowPlayingSnapshot {
        guard let song = currentSong else { return .empty }
        let accent = AccentPalette.tuned(library?.accentHex(forArtwork: song.artworkKey) ?? AccentPalette.defaultHex).hex
        let upNextSongs = (queue.upNext + queue.upcoming(max: 5).map(\.id)).prefix(5).compactMap { library?.song($0) }
        return NowPlayingSnapshot(songID: song.id, title: song.title, artist: song.displayArtist, album: song.album,
                                  isPlaying: isPlaying, isLiked: library?.isLiked(song.id) ?? false,
                                  elapsed: currentTime, duration: duration, capturedAt: Date(),
                                  rate: Double(settings.speed), accentHex: accent,
                                  sourceLabel: queue.source?.label, upNextTitles: upNextSongs.map(\.title), artworkFile: artworkFile,
                                  upNextArtists: upNextSongs.map(\.displayArtist))
    }
}

// MARK: - Commands used by Siri, Shortcuts, widgets, Live Activity, CarPlay and the watch
// (the app's PlaybackCommandHandling implementation forwards here).

extension PlayerEngine {
    public func nextTrack() { next() }
    public func previousTrack() { previous() }

    public func playLibraryItem(id: String, shuffle: Bool) -> Bool {
        guard let library else { return false }
        let ids: [SongID]
        let source: PlaybackSource
        if id == LibrarySnapshot.likedSongsID {
            ids = library.likedSongIDs; source = PlaybackSource(kind: .liked, label: "Liked Songs")
        } else if let p = library.db.playlists[id] {
            ids = library.db.songIDs(in: .playlist(id)); source = PlaybackSource(kind: .playlist, label: p.name, reference: id)
            library.noteOpened(.playlist(id))
        } else if let f = library.db.folders[id] {
            ids = library.db.songIDs(in: .folder(id)); source = PlaybackSource(kind: .folder, label: f.name, reference: id)
            library.noteOpened(.folder(id))
        } else { return false }
        guard !ids.isEmpty else { return false }
        play(ids, startingAt: 0, from: source, shuffle: shuffle ? true : nil)
        return true
    }
}

/// Downloads a file straight into `part`, reporting progress as bytes arrive, then moves it to `final`.
final class StreamDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Tests serve files from here.
    nonisolated(unsafe) static var protocolClasses: [AnyClass]?
    private var session: URLSession!
    private var handle: FileHandle?
    private var bytes = 0
    private let part: URL, final: URL
    private let progress: @MainActor (Int, Int) -> Void
    private var total = 0
    private let done: @MainActor (Bool) -> Void
    private var failed = false

    init(_ remote: URL, to part: URL, final: URL, progress: @escaping @MainActor (Int, Int) -> Void, done: @escaping @MainActor (Bool) -> Void) {
        self.part = part; self.final = final; self.progress = progress; self.done = done
        super.init()
        let fm = FileManager.default
        try? fm.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: part)
        fm.createFile(atPath: part.path, contents: nil)
        handle = try? FileHandle(forWritingTo: part)
        let cfg = URLSessionConfiguration.default
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let p = Self.protocolClasses { cfg.protocolClasses = p }
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session.dataTask(with: remote).resume()
    }

    func cancel() { failed = true; session.invalidateAndCancel(); try? handle?.close(); handle = nil; try? FileManager.default.removeItem(at: part) }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        total = max(0, Int(response.expectedContentLength))
        completionHandler((200..<300).contains(code) ? .allow : .cancel)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !failed, let handle else { return }
        do { try handle.write(contentsOf: data) } catch { return }
        bytes += data.count
        let n = bytes, of = total
        Task { @MainActor in self.progress(n, of) }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close(); handle = nil
        var ok = error == nil && !failed && bytes > 0 && (total == 0 || bytes >= total)
        if ok {
            let fm = FileManager.default
            try? fm.removeItem(at: final)
            ok = (try? fm.moveItem(at: part, to: final)) != nil
        }
        s.finishTasksAndInvalidate()
        if failed { return }
        if !ok { try? FileManager.default.removeItem(at: part) }
        let result = ok
        Task { @MainActor in self.done(result) }
    }
}
#endif
