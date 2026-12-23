import Foundation
import AVFoundation
import MediaPlayer
import WidgetKit
import PulseKit

/// Plays synced songs on the watch itself (Bluetooth headphones, or the speaker on models that
/// allow it). Deliberately simpler than the phone's engine: no EQ / crossfade - just a queue.
@MainActor @Observable
final class WatchPlayer {
    static let shared = WatchPlayer()

    private(set) var queue: [WatchSyncManifest.Item] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var playlistName: String?
    private(set) var accentHex = AccentPalette.defaultHex
    /// Shown on the player when the watch couldn't get an audio route (no headphones connected to it).
    private(set) var notice: String?
    private(set) var playlistID: String?
    var repeatMode: RepeatMode = .off
    func cycleRepeat() { repeatMode = repeatMode.next }
    var current: WatchSyncManifest.Item? { queue.indices.contains(index) ? queue[index] : nil }
    var isActive: Bool { current != nil }

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var commandsRegistered = false

    private init() {
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? AVPlayerItem) === self.player.currentItem else { return }
                self.advance(autoplay: true)
            }
        }
        // Siri, a call or AirPods going away pause the audio on their own: show that, so the button isn't
        // stuck the wrong way round and needs two taps.
        let nc = NotificationCenter.default
        systemObservers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let opts = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == .began { if self.isPlaying { self.interrupted = true; self.pause() } }
                else if type == .ended { if self.interrupted, opts.contains(.shouldResume) { self.resume() }; self.interrupted = false }
            }
        })
        systemObservers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let lost = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated { if lost, let self, self.isPlaying { self.pause() } }
        })
    }
    @ObservationIgnored private var systemObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var interrupted = false

    // MARK: Control

    func play(_ manifest: WatchSyncManifest, startAt songID: SongID? = nil, shuffle: Bool = false) {
        var items = WatchStorage.shared.availableItems(in: manifest)
        guard !items.isEmpty else { return }
        if shuffle { items.shuffle() }
        queue = items
        index = songID.flatMap { id in items.firstIndex { $0.id == id } } ?? 0
        playlistName = manifest.name
        playlistID = manifest.id
        accentHex = manifest.accentHex
        WatchSessionManager.shared.device = .watch
        registerRemoteCommands()
        activate { [weak self] in self?.load(autoplay: true) }
    }

    /// watchOS routes long-form audio to Bluetooth; activating may show the system route picker. AirPods
    /// that were just on the iPhone can take a moment to move over, so a failed activation is retried
    /// once before telling you what's wrong (instead of silently not playing).
    private func activate(retry: Bool = true, then: @escaping @MainActor () -> Void) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        notice = nil
        session.activate(options: []) { [weak self] ok, _ in
            Task { @MainActor in
                guard let self else { return }
                if ok { self.notice = nil; then(); return }
                if retry {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self.activate(retry: false, then: then)
                } else {
                    self.isPlaying = false
                    self.notice = "Connect AirPods or headphones to this watch, then press play"
                    self.publish()
                }
            }
        }
    }

    func togglePlayPause() { isPlaying ? pause() : resume() }

    /// Every downloaded song, shuffled.
    func playAllDownloads() {
        let st = WatchStorage.shared
        var seen = Set<SongID>()
        let items = st.manifests.flatMap { st.availableItems(in: $0) }.filter { seen.insert($0.id).inserted }
        guard !items.isEmpty else { return }
        play(WatchSyncManifest(id: "all-downloads", name: "All downloads", accentHex: AccentPalette.defaultHex, items: items), shuffle: true)
    }

    /// Songs after the current one.
    var upNext: [WatchSyncManifest.Item] { queue.indices.contains(index + 1) ? Array(queue[(index + 1)...]) : [] }

    func jump(to id: SongID) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        index = i; load(autoplay: true)
    }

    /// Shuffles what's left after the current song.
    func shuffleRest() {
        guard index + 1 < queue.count else { return }
        queue.replaceSubrange((index + 1)..., with: queue[(index + 1)...].shuffled())
    }

    func setVolume(_ v: Float) { player.volume = max(0, min(1, v)) }

    var elapsed: Double { let t = player.currentTime().seconds; return t.isFinite ? t : 0 }

    /// 0...1 through the current song.
    var progress: Double {
        let t = player.currentTime().seconds, d = current?.duration ?? 0
        return d > 0 && t.isFinite ? min(1, t / d) : 0
    }

    func resume() {
        guard current != nil else { return }
        activate { [weak self] in
            guard let self else { return }
            if self.player.currentItem == nil { self.load(autoplay: true); return }
            self.player.play(); self.isPlaying = true; self.publish()
        }
    }

    func pause() { player.pause(); isPlaying = false; publish() }

    func next() { manualSkip = true; advance(autoplay: isPlaying); manualSkip = false }

    func previous() {
        if player.currentTime().seconds > 3 { player.seek(to: .zero); publish(); return }
        index = max(0, index - 1); load(autoplay: isPlaying)
    }

    func stop() {
        player.pause(); player.replaceCurrentItem(with: nil)
        queue = []; index = 0; isPlaying = false; playlistName = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false)
        publish()
    }

    // MARK: Private

    @ObservationIgnored private var manualSkip = false
    private func advance(autoplay: Bool) {
        guard !queue.isEmpty else { return }
        if repeatMode == .one && !manualSkip { load(autoplay: autoplay); return }
        if index + 1 < queue.count { index += 1; load(autoplay: autoplay) }
        else { index = 0; load(autoplay: repeatMode == .all && autoplay) }
    }

    private func load(autoplay: Bool) {
        guard let item = current, let url = WatchStorage.shared.files[item.id] else {
            // File removed since the queue was built - skip it.
            if index + 1 < queue.count { index += 1; load(autoplay: autoplay) } else { pause() }
            return
        }
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        if autoplay { player.play() }
        isPlaying = autoplay
        publish()
    }

    private func registerRemoteCommands() {
        guard !commandsRegistered else { return }
        commandsRegistered = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.resume() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.togglePlayPause() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.previous() }; return .success }
    }

    /// Now Playing info for the system (and NowPlayingView), plus the complication snapshot.
    private func publish() {
        guard let item = current else {
            // Nothing local: let the complication fall back to what the phone is playing.
            WatchComplicationBridge.publish(WatchSessionManager.shared.phoneNowPlaying)
            return
        }
        let elapsed = player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyArtist: item.artist,
            MPMediaItemPropertyPlaybackDuration: item.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count
        ]
        WatchComplicationBridge.publish(NowPlayingSnapshot(songID: item.id, title: item.title, artist: item.artist,
                                                           isPlaying: isPlaying, elapsed: elapsed, duration: item.duration,
                                                           accentHex: accentHex, sourceLabel: playlistName.map { "On Watch · \($0)" }))
    }
}

/// The complication reads the watch's own App Group container (separate from the phone's).
enum WatchComplicationBridge {
    @MainActor private static var last: NowPlayingSnapshot?

    @MainActor static func publish(_ snap: NowPlayingSnapshot?) {
        let snap = snap ?? .empty
        let changed = last?.songID != snap.songID || last?.isPlaying != snap.isPlaying
        last = snap
        snap.save()
        if changed { WidgetCenter.shared.reloadAllTimelines() }
    }
}
