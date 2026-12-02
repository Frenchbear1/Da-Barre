import Foundation
import AVFoundation

/// White, pink and brown noise made live, sample by sample (nothing streamed or stored).
/// Plays alongside music, with its own volume and an optional stop timer for sleep.
@MainActor @Observable
final class NoiseGenerator {
    static let shared = NoiseGenerator()

    enum Kind: String, CaseIterable, Identifiable {
        case white, pink, brown
        var id: String { rawValue }
        var name: String { rawValue.capitalized + " noise" }
        var blurb: String {
            switch self {
            case .white: "Bright and even. Masks voices and clatter."
            case .pink: "Softer, like steady rain. Good for sleep."
            case .brown: "Deep rumble, like a distant waterfall."
            }
        }
        var colors: (String, String) {
            switch self { case .white: ("#e5e7eb", "#6b7280"); case .pink: ("#f472b6", "#831843"); case .brown: ("#b45309", "#422006") }
        }
    }

    private(set) var playing: Kind?
    var volume: Float = (UserDefaults.standard.object(forKey: "noise.volume") as? Float) ?? 0.6 {
        didSet { state.target = playing == nil ? 0 : volume; UserDefaults.standard.set(volume, forKey: "noise.volume") }
    }
    /// When the timer stops the noise (fades out over 20 s).
    private(set) var stopAt: Date?

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let state = NoiseState()
    @ObservationIgnored private var node: AVAudioSourceNode?
    @ObservationIgnored private var timer: Task<Void, Never>?

    func toggle(_ kind: Kind) { playing == kind ? stop() : start(kind) }

    func start(_ kind: Kind) {
        state.kind = kind
        if node == nil {
            let n = Self.makeNode(state)
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
            engine.attach(n)
            engine.connect(n, to: engine.mainMixerNode, format: fmt)
            node = n
        }
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback { try? session.setCategory(.playback, mode: .default) }   // music keeps its lock-screen controls
        try? session.setActive(true)
        if !engine.isRunning { try? engine.start() }
        playing = kind
        state.target = volume
    }

    func stop() {
        playing = nil
        stopAt = nil
        timer?.cancel()
        state.target = 0
        let engine = engine
        Task { try? await Task.sleep(for: .milliseconds(600)); if self.playing == nil { engine.pause() } }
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
            state.fadeSeconds = 20
            state.target = 0
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            state.fadeSeconds = 0.5
            stop()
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

/// Noise maths, touched only by the audio thread (plus two plain values set from the UI).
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
        case .white:
            return w * 0.25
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
        }
    }
}
