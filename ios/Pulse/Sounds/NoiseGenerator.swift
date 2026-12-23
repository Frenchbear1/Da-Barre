import Foundation
import AVFoundation

/// Offline sounds that start instantly: white/pink/brown noise made live, sample by sample, and
/// real recordings of rain, waves, fire and more that ship inside the app (public domain, CC0 and
/// CC BY, credited in Settings › About), looped seamlessly.
/// Plays alongside music, with its own volume and an optional stop timer for sleep.
@MainActor @Observable
final class NoiseGenerator {
    static let shared = NoiseGenerator()

    enum Kind: String, CaseIterable, Identifiable {
        case rain, storm, ocean, stream, wind, fire, night, birds, boat, city, cafe, white, pink, brown
        var id: String { rawValue }
        /// Generated live (noise) vs a bundled recording.
        var isGenerated: Bool { self == .white || self == .pink || self == .brown }
        var title: String {
            switch self {
            case .white: "White"; case .pink: "Pink"; case .brown: "Brown"
            case .rain: "Rain"; case .storm: "Thunder"; case .ocean: "Ocean"; case .stream: "Stream"; case .wind: "Wind"
            case .fire: "Campfire"; case .night: "Crickets"; case .birds: "Birds"; case .boat: "Boat"; case .city: "City"; case .cafe: "Café"
            }
        }
        var subtitle: String {
            switch self {
            case .white, .pink, .brown: "noise"
            case .rain: "steady rain"; case .storm: "storm"; case .ocean: "waves"; case .stream: "brook"; case .wind: "gusts"
            case .fire: "crackling"; case .night: "summer night"; case .birds: "morning"; case .boat: "on the water"
            case .city: "street"; case .cafe: "chatter"
            }
        }
        var name: String {
            switch self {
            case .white, .pink, .brown: rawValue.capitalized + " noise"
            case .storm: "Thunderstorm"; case .ocean: "Ocean waves"; case .cafe: "Coffee shop"
            default: title
            }
        }
        var symbol: String {
            switch self {
            case .white, .pink, .brown: "waveform"
            case .rain: "cloud.rain.fill"; case .storm: "cloud.bolt.rain.fill"; case .ocean: "water.waves"; case .stream: "drop.fill"
            case .wind: "wind"; case .fire: "flame.fill"; case .night: "moon.stars.fill"; case .birds: "bird.fill"
            case .boat: "sailboat.fill"; case .city: "building.2.fill"; case .cafe: "cup.and.saucer.fill"
            }
        }
        var blurb: String {
            switch self {
            case .white: "Bright and even. Masks voices and clatter."
            case .pink: "Softer, like steady rain. Good for sleep."
            case .brown: "Deep rumble, like a distant waterfall."
            case .rain: "Steady rain. Recording by alex36917 (CC BY)."
            case .storm: "Rain with rolling thunder. Recording by Digifish Music (CC BY)."
            case .ocean: "Waves on the shore. Recording by Luftrum (CC BY)."
            case .stream: "A brook over stones. Recording by gluckose (CC0)."
            case .wind: "Wind in the open. Recording by Felix Blume (CC0)."
            case .fire: "A crackling fireplace. Recording by ezwa (public domain)."
            case .night: "Crickets at night. Recording by Lisa Redfern (public domain)."
            case .birds: "Birdsong in the morning. Recording by kvgarlic (CC0)."
            case .boat: "Water lapping a boat. Recording by Falcet (CC0)."
            case .city: "A city street. Recording by gezortenplotz (CC BY)."
            case .cafe: "Coffee-shop chatter. Recording by stephan (public domain)."
            }
        }
        var colors: (String, String) {
            switch self {
            case .white: ("#e5e7eb", "#6b7280"); case .pink: ("#f472b6", "#831843"); case .brown: ("#b45309", "#422006")
            case .rain: ("#60a5fa", "#1e3a8a"); case .storm: ("#6366f1", "#1e1b4b"); case .ocean: ("#22d3ee", "#0c4a6e")
            case .stream: ("#34d399", "#065f46"); case .wind: ("#cbd5e1", "#334155"); case .fire: ("#fb923c", "#7c2d12")
            case .night: ("#a78bfa", "#0f172a"); case .birds: ("#facc15", "#365314"); case .boat: ("#38bdf8", "#164e63")
            case .city: ("#a1a1aa", "#27272a"); case .cafe: ("#d6a77a", "#4a2c17")
            }
        }
        var fileURL: URL? { isGenerated ? nil : Bundle.main.url(forResource: "ambient-" + rawValue, withExtension: "m4a") }
    }

    private(set) var playing: Kind?
    var volume: Float = (UserDefaults.standard.object(forKey: "noise.volume") as? Float) ?? 0.6 {
        didSet { if playing != nil { fade(to: volume, over: 0.15) }; UserDefaults.standard.set(volume, forKey: "noise.volume") }
    }
    /// When the timer stops the sound (fades out over 20 s).
    private(set) var stopAt: Date?

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let state = NoiseState()
    @ObservationIgnored private var node: AVAudioSourceNode?
    @ObservationIgnored private let player = AVAudioPlayerNode()
    @ObservationIgnored private var playerAttached = false
    @ObservationIgnored private var loopFile: AVAudioFile?
    @ObservationIgnored private var loopGen = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var ramp: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// Calls, alarms and headphone changes stop the audio engine: pick the sound back up afterwards, and stop
    /// (like any music app) when headphones are pulled out instead of blasting the speaker.
    private func observe() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.revive() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let ended = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
            MainActor.assumeIsolated { if ended { self?.revive() } }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let lost = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated { if lost, self?.playing != nil { self?.stop() } }
        })
    }
    private func revive() {
        guard let k = playing, !engine.isRunning || (!k.isGenerated && !player.isPlaying) else { return }
        start(k)
    }

    func toggle(_ kind: Kind) { playing == kind ? stop() : start(kind) }

    func start(_ kind: Kind) {
        observe()
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback { try? session.setCategory(.playback, mode: .default) }   // music keeps its lock-screen controls
        try? session.setActive(true)
        if kind.isGenerated {
            stopLoop()
            if node == nil {
                let n = Self.makeNode(state)
                engine.attach(n)
                engine.connect(n, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!)
                node = n
            }
            state.kind = kind
        } else {
            state.target = 0
            guard let url = kind.fileURL, let file = try? AVAudioFile(forReading: url) else { return }
            if !playerAttached { engine.attach(player); playerAttached = true }
            stopLoop()
            engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)
            loopFile = file
            player.volume = 0
        }
        if !engine.isRunning { try? engine.start() }
        // starting the player on a stopped engine crashes the app (e.g. during a phone call)
        guard engine.isRunning else { stopLoop(); playing = nil; return }
        if !kind.isGenerated { loopGen += 1; scheduleLoop(gen: loopGen); scheduleLoop(gen: loopGen); player.play() }
        playing = kind
        fade(to: volume, over: 0.5)
    }

    func stop() {
        playing = nil
        stopAt = nil
        timer?.cancel()
        fade(to: 0, over: 0.5)
        let engine = engine
        Task { try? await Task.sleep(for: .milliseconds(650)); if self.playing == nil { self.stopLoop(); engine.pause() } }
    }

    /// Stop after `minutes` (nil = keep going).
    func setTimer(minutes: Int?) {
        timer?.cancel()
        guard let minutes else { stopAt = nil; return }
        let at = Date().addingTimeInterval(Double(minutes) * 60)
        stopAt = at
        timer = Task {
            try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSinceNow - 20)))
            guard !Task.isCancelled else { return }
            fade(to: 0, over: 20)
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            stop()
        }
    }

    // MARK: Recordings

    /// Two copies queued back to back; each time one is used up another goes on the end, so the
    /// loop never has a gap (the files are made to loop seamlessly).
    private func scheduleLoop(gen: Int) {
        guard let f = loopFile, gen == loopGen else { return }
        player.scheduleFile(f, at: nil, completionCallbackType: .dataConsumed) { [weak self] _ in
            Task { @MainActor in self?.scheduleLoop(gen: gen) }
        }
    }

    private func stopLoop() {
        loopGen += 1                  // the stop below fires the completions; they must not re-queue
        if playerAttached { player.stop() }
        loopFile = nil
    }

    // MARK: Volume

    private func fade(to target: Float, over seconds: Float) {
        // generated noise fades on the audio thread
        state.fadeSeconds = seconds
        state.target = playing?.isGenerated == true ? target : 0
        // recordings: step the player's volume
        ramp?.cancel()
        guard playerAttached else { return }
        let goal = playing?.isGenerated == false ? target : 0
        let from = player.volume, steps = max(1, Int(seconds * 30))
        ramp = Task {
            for i in 1...steps {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled else { return }
                player.volume = from + (goal - from) * Float(i) / Float(steps)
            }
        }
    }

    /// Built outside the main actor: the block runs on the real-time audio thread.
    nonisolated private static func makeNode(_ state: NoiseState) -> AVAudioSourceNode {
        AVAudioSourceNode { _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for f in 0..<Int(frameCount) {
                let (l, r) = state.next()
                if buffers.count > 0, let p = buffers[0].mData?.assumingMemoryBound(to: Float.self) { p[f] = l }
                if buffers.count > 1, let p = buffers[1].mData?.assumingMemoryBound(to: Float.self) { p[f] = r }
            }
            return noErr
        }
    }
}

/// Noise maths, touched only by the audio thread (plus plain values set from the UI).
final class NoiseState: @unchecked Sendable {
    var kind: NoiseGenerator.Kind = .pink
    var target: Float = 0
    var fadeSeconds: Float = 0.5
    private var gain: Float = 0
    private var seed: UInt64 = 0x9E3779B97F4A7C15
    // Pink (Paul Kellet's filter), per channel
    private var b: [[Float]] = [[0, 0, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0]]
    private var brown: [Float] = [0, 0]

    @inline(__always) private func white() -> Float {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        return Float(seed % 2_000_001) / 1_000_000 - 1
    }

    @inline(__always) func next() -> (Float, Float) {
        let step = 1 / (max(0.05, fadeSeconds) * 44_100)
        if gain < target { gain = min(target, gain + step) } else if gain > target { gain = max(target, gain - step) }
        if gain == 0 { return (0, 0) }
        return (sample(0) * gain, sample(1) * gain)
    }

    @inline(__always) private func sample(_ c: Int) -> Float {
        let w = white()
        switch kind {
        case .pink:
            b[c][0] = 0.99886 * b[c][0] + w * 0.0555179
            b[c][1] = 0.99332 * b[c][1] + w * 0.0750759
            b[c][2] = 0.96900 * b[c][2] + w * 0.1538520
            b[c][3] = 0.86650 * b[c][3] + w * 0.3104856
            b[c][4] = 0.55000 * b[c][4] + w * 0.5329522
            b[c][5] = -0.7616 * b[c][5] - w * 0.0168980
            let p = b[c][0] + b[c][1] + b[c][2] + b[c][3] + b[c][4] + b[c][5] + b[c][6] + w * 0.5362
            b[c][6] = w * 0.115926
            return p * 0.09
        case .brown:
            brown[c] = (brown[c] + 0.02 * w) / 1.02
            return brown[c] * 2.6
        default:
            return w * 0.25
        }
    }
}
