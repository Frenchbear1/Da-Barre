import Foundation
import AVFoundation

/// Noise and nature sounds made live, sample by sample (nothing streamed or stored).
/// Plays alongside music, with its own volume and an optional stop timer for sleep.
@MainActor @Observable
final class NoiseGenerator {
    static let shared = NoiseGenerator()

    enum Kind: String, CaseIterable, Identifiable {
        case white, pink, brown, rain, storm, ocean, stream, wind, fan, cabin, fire, night
        var id: String { rawValue }
        /// Shown on the tile: big title + small line under it.
        var title: String {
            switch self {
            case .white: "White"; case .pink: "Pink"; case .brown: "Brown"
            case .rain: "Rain"; case .storm: "Thunder"; case .ocean: "Ocean"; case .stream: "Stream"; case .wind: "Wind"
            case .fan: "Fan"; case .cabin: "Airplane"; case .fire: "Campfire"; case .night: "Crickets"
            }
        }
        var subtitle: String {
            switch self {
            case .white, .pink, .brown: "noise"
            case .rain: "steady rain"; case .storm: "storm"; case .ocean: "waves"; case .stream: "brook"; case .wind: "gusts"
            case .fan: "box fan"; case .cabin: "cabin"; case .fire: "crackling"; case .night: "summer night"
            }
        }
        var name: String {
            switch self {
            case .white, .pink, .brown: rawValue.capitalized + " noise"
            case .storm: "Thunderstorm"; case .ocean: "Ocean waves"; case .cabin: "Airplane cabin"
            default: title
            }
        }
        var symbol: String {
            switch self {
            case .white, .pink, .brown: "waveform"
            case .rain: "cloud.rain.fill"; case .storm: "cloud.bolt.rain.fill"; case .ocean: "water.waves"; case .stream: "drop.fill"
            case .wind: "wind"; case .fan: "fan.fill"; case .cabin: "airplane"; case .fire: "flame.fill"; case .night: "moon.stars.fill"
            }
        }
        var blurb: String {
            switch self {
            case .white: "Bright and even. Masks voices and clatter."
            case .pink: "Softer, like steady rain. Good for sleep."
            case .brown: "Deep rumble, like a distant waterfall."
            case .rain: "Rain on a roof, with drops you can pick out."
            case .storm: "Heavy rain with thunder rolling in now and then."
            case .ocean: "Waves that swell, break and wash back, each one different."
            case .stream: "A bubbling brook over stones."
            case .wind: "Wind that gusts and wanders."
            case .fan: "A steady box fan with a faint motor hum."
            case .cabin: "The deep, even rumble of a plane at cruise."
            case .fire: "A low fire with crackles and the odd pop."
            case .night: "Crickets on a still summer night."
            }
        }
        var colors: (String, String) {
            switch self {
            case .white: ("#e5e7eb", "#6b7280"); case .pink: ("#f472b6", "#831843"); case .brown: ("#b45309", "#422006")
            case .rain: ("#60a5fa", "#1e3a8a"); case .storm: ("#6366f1", "#1e1b4b"); case .ocean: ("#22d3ee", "#0c4a6e")
            case .stream: ("#34d399", "#065f46"); case .wind: ("#cbd5e1", "#334155"); case .fan: ("#94a3b8", "#1f2937")
            case .cabin: ("#93c5fd", "#312e81"); case .fire: ("#fb923c", "#7c2d12"); case .night: ("#a78bfa", "#0f172a")
            }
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

/// Sound maths, touched only by the audio thread (plus two plain values set from the UI).
/// Everything is made live: filtered noise for the beds, plus little synthesized events on top
/// (rain drops, stream bubbles, fire crackles, thunder, cricket chirps). Same code as the
/// prototype used to tune the levels, so every sound sits at about the same loudness.
final class NoiseState: @unchecked Sendable {
    var kind: NoiseGenerator.Kind = .pink { didSet { if kind != oldValue { pending = true } } }
    var target: Float = 0
    var fadeSeconds: Float = 0.5
    private var gain: Float = 0
    private var pending = true
    private let synth = AmbientSynth()

    @inline(__always) func next() -> (Float, Float) {
        if pending { pending = false; synth.setup(kind) }
        let step = 1 / (max(0.05, fadeSeconds) * 44_100)
        if gain < target { gain = min(target, gain + step) } else if gain > target { gain = max(target, gain - step) }
        if gain == 0 { return (0, 0) }
        synth.tick()
        return (synth.out(0) * gain, synth.out(1) * gain)
    }
}

/// Topology-preserving state-variable filter (lowpass / bandpass / highpass).
struct SVF {
    var ic1: Float = 0, ic2: Float = 0, a1: Float = 0, a2: Float = 0, a3: Float = 0, k: Float = 1
    mutating func set(_ fc: Float, _ q: Float) {
        let g = tan(Float.pi * min(fc, 44_100 * 0.45) / 44_100)
        k = 1 / q; a1 = 1 / (1 + g * (g + k)); a2 = g * a1; a3 = g * a2
    }
    enum Mode { case lp, bp, hp }
    @inline(__always) mutating func run(_ v0: Float, _ m: Mode) -> Float {
        let v3 = v0 - ic2, v1 = a1 * ic1 + a2 * v3, v2 = ic2 + a2 * ic1 + a3 * v3
        ic1 = 2 * v1 - ic1; ic2 = 2 * v2 - ic2
        switch m { case .lp: return v2; case .bp: return v1; case .hp: return v0 - k * v1 - v2 }
    }
}

final class AmbientSynth {
    typealias Kind = NoiseGenerator.Kind
    private static let sr: Float = 44_100
    private static let nv = 24
    private struct Osc { var amp: Float = 0, dec: Float = 0, ph: Float = 0, f: Float = 0, df: Float = 0 }
    private struct Burst { var amp: Float = 0, dec: Float = 0 }
    private struct Chan {
        var b: (Float, Float, Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0, 0, 0)
        var brown: Float = 0
        var f1 = SVF(), f2 = SVF(), f3 = SVF(), th = SVF()
        var osc = [Osc](repeating: Osc(), count: AmbientSynth.nv)
        var bur = [Burst](repeating: Burst(), count: AmbientSynth.nv)
    }
    private var kind: Kind = .pink
    private var ch = [Chan(), Chan()]
    private var n = 0
    private var seed: UInt64 = 0x9E3779B97F4A7C15
    // ocean
    private var wavePh: Float = 0, wavePer: Float = 9
    // thunder
    private var thT: Float = 0, thDur: Float = 0, thAt = [Float](repeating: 0, count: 5), thAmp = [Float](repeating: 0, count: 5), thN = 0
    // wind / fire
    private var wFc: Float = 500, wFcT: Float = 500, wG: Float = 0.6, wGT: Float = 0.6
    private var flick: Float = 1, flickT: Float = 1
    // crickets
    private var crT = [Float](repeating: 0, count: 3), crPer = [Float](repeating: 0, count: 3), crF = [Float](repeating: 0, count: 3)
    private var crPan = [Float](repeating: 0, count: 3), crPh = [Float](repeating: 0, count: 3)

    @inline(__always) private func rnd() -> Float {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        return Float(seed % 2_000_001) / 1_000_000 - 1
    }
    @inline(__always) private func urnd() -> Float { (rnd() + 1) * 0.5 }

    private var gainK: Float = 1
    func setup(_ k: Kind) {
        kind = k
        gainK = Self.gainOf[k] ?? 1
        ch = [Chan(), Chan()]
        n = 0; wavePh = 0; wavePer = 9; thDur = 0; wFc = 500; wFcT = 500; wG = 0.6; wGT = 0.6; flick = 1; flickT = 1
        for c in 0..<2 {
            switch k {
            case .rain, .storm: ch[c].f1.set(500, 0.7); ch[c].f2.set(k == .storm ? 7000 : 9000, 0.7); ch[c].f3.set(180, 0.7)
            case .ocean: ch[c].f1.set(600, 0.7); ch[c].f2.set(2500, 0.7)
            case .stream: ch[c].f1.set(900, 0.6); ch[c].f2.set(300, 0.7)
            case .wind: ch[c].f1.set(500, 2); ch[c].f2.set(200, 0.7)
            case .fan: ch[c].f1.set(1200, 0.7); ch[c].f2.set(60, 0.7)
            case .cabin: ch[c].f1.set(380, 0.7); ch[c].f2.set(1000, 0.7); ch[c].f3.set(40, 0.7)
            case .fire: ch[c].f1.set(260, 0.7); ch[c].f2.set(1800, 0.7)
            case .night: ch[c].f1.set(900, 0.7)
            default: break
            }
            ch[c].th.set(160, 0.7)
        }
        for i in 0..<3 { crPer[i] = 0.55 + 0.3 * urnd(); crT[i] = urnd(); crF[i] = 4200 + 600 * urnd(); crPan[i] = urnd(); crPh[i] = 0 }
    }

    @inline(__always) private func pink(_ c: Int, _ w: Float) -> Float {
        var b = ch[c].b
        b.0 = 0.99886 * b.0 + w * 0.0555179; b.1 = 0.99332 * b.1 + w * 0.0750759; b.2 = 0.96900 * b.2 + w * 0.1538520
        b.3 = 0.86650 * b.3 + w * 0.3104856; b.4 = 0.55000 * b.4 + w * 0.5329522; b.5 = -0.7616 * b.5 - w * 0.0168980
        let p = b.0 + b.1 + b.2 + b.3 + b.4 + b.5 + b.6 + w * 0.5362
        b.6 = w * 0.115926
        ch[c].b = b
        return p * 0.11
    }
    @inline(__always) private func brown(_ c: Int, _ w: Float) -> Float { ch[c].brown = (ch[c].brown + 0.02 * w) / 1.02; return ch[c].brown * 3.5 }

    private func spawnOsc(_ c: Int, _ amp: Float, _ f: Float, _ df: Float, _ decSec: Float) {
        for i in 0..<Self.nv where ch[c].osc[i].amp < 1e-4 {
            ch[c].osc[i] = Osc(amp: amp, dec: exp(-1 / (decSec * Self.sr)), ph: 0, f: f, df: df); return
        }
    }
    private func spawnBurst(_ c: Int, _ amp: Float, _ decSec: Float) {
        for i in 0..<Self.nv where ch[c].bur[i].amp < 1e-4 { ch[c].bur[i] = Burst(amp: amp, dec: exp(-1 / (decSec * Self.sr))); return }
    }
    @inline(__always) private func runOsc(_ c: Int) -> Float {
        var s: Float = 0
        for i in 0..<Self.nv where ch[c].osc[i].amp >= 1e-4 {
            var o = ch[c].osc[i]
            s += o.amp * sin(o.ph)
            o.ph += 2 * .pi * o.f / Self.sr; if o.ph > 2 * .pi { o.ph -= 2 * .pi }
            o.f += o.df; o.amp *= o.dec
            ch[c].osc[i] = o
        }
        return s
    }
    @inline(__always) private func runBurst(_ c: Int) -> Float {
        var s: Float = 0
        for i in 0..<Self.nv where ch[c].bur[i].amp >= 1e-4 { s += ch[c].bur[i].amp * rnd(); ch[c].bur[i].amp *= ch[c].bur[i].dec }
        return s
    }

    /// Once per frame: the slow controls (wave cycle, thunder, gusts, fire flicker).
    func tick() {
        n &+= 1
        let sr = Self.sr
        if kind == .ocean { wavePh += 1 / (wavePer * sr); if wavePh >= 1 { wavePh -= 1; wavePer = 7 + 6 * urnd() } }
        if kind == .storm {
            if thDur <= 0 && urnd() < 1 / (28 * sr) {
                thT = 0; thDur = 6 + 6 * urnd(); thN = 2 + Int(urnd() * 3)
                for i in 0..<thN { thAt[i] = (i > 0 ? thAt[i - 1] + 0.4 + 1.6 * urnd() : 0); thAmp[i] = (0.5 + 0.5 * urnd()) * (i > 0 ? 0.7 : 1) }
            }
            if thDur > 0 { thT += 1 / sr; if thT > thDur { thDur = 0 } }
        }
        guard n & 63 == 0 else { return }
        switch kind {
        case .wind:
            if urnd() < 64 / (2.5 * sr) { wFcT = 220 + 900 * urnd() * urnd(); wGT = 0.25 + 0.75 * urnd() }
            wFc += (wFcT - wFc) * 0.004; wG += (wGT - wG) * 0.003
            ch[0].f1.set(wFc, 2.2); ch[1].f1.set(wFc * 1.07, 2.2)
        case .fire:
            if urnd() < 64 / (0.35 * sr) { flickT = 0.6 + 0.4 * urnd() }
            flick += (flickT - flick) * 0.02
        case .ocean:
            let e = waveEnv(wavePh)
            for c in 0..<2 { ch[c].f1.set(250 + 2200 * e * e, 0.7) }
        default: break
        }
    }

    @inline(__always) private func waveEnv(_ p0: Float) -> Float {
        let p = p0 >= 1 ? p0 - 1 : p0
        return p < 0.45 ? sin(p / 0.45 * .pi * 0.5) : exp(-(p - 0.45) * 4.5)
    }
    private func thunderEnv() -> Float {
        guard thDur > 0 else { return 0 }
        var e: Float = 0
        for i in 0..<thN { let t = thT - thAt[i]; if t >= 0 { e += thAmp[i] * (1 - exp(-t / 0.12)) * exp(-t / 1.6) } }
        return e * min(1, (thDur - thT) / 0.5)
    }

    private static let gainOf: [Kind: Float] = [.white: 1, .pink: 0.75, .brown: 0.7, .rain: 1.45, .storm: 0.75, .ocean: 1.5,
                                                 .stream: 2.2, .wind: 1.1, .fan: 1.15, .cabin: 1.05, .fire: 1.7, .night: 5]
    /// Leaves everything under 0.8 alone and rounds off peaks (thunder, big crackles).
    @inline(__always) private func soft(_ x: Float) -> Float {
        let a = abs(x); if a < 0.8 { return x }
        return (0.8 + 0.2 * tanh((a - 0.8) / 0.2)) * (x < 0 ? -1 : 1)
    }
    @inline(__always) func out(_ c: Int) -> Float { soft(sample(c) * gainK) }

    private func sample(_ c: Int) -> Float {
        let w = rnd(), sr = Self.sr
        switch kind {
        case .white: return w * 0.25
        case .pink: return pink(c, w)
        case .brown: return brown(c, w)
        case .rain, .storm:
            let storm = kind == .storm
            let hiss = ch[c].f2.run(ch[c].f1.run(pink(c, w), .hp), .lp) * (storm ? 0.55 : 0.32)
            if urnd() < (storm ? 700 : 180) / sr { let a = urnd(); spawnOsc(c, a * a * a * (storm ? 0.35 : 0.45), 1800 + 4200 * urnd(), 0, 0.002 + 0.006 * urnd()) }
            if urnd() < (storm ? 40 : 14) / sr { spawnBurst(c, 0.06 + 0.12 * urnd(), 0.012) }
            let body = ch[c].f3.run(brown(c, rnd()), .lp) * (storm ? 0.25 : 0.08)
            let th = storm ? ch[c].th.run(brown(c, rnd()) * 4, .lp) * thunderEnv() * 1.4 : 0
            return hiss + runOsc(c) + runBurst(c) * 0.5 + body + th
        case .ocean:
            let e = waveEnv(wavePh + (c == 1 ? 0.035 : 0))
            let roar = ch[c].f1.run(brown(c, w) * 0.7 + pink(c, rnd()) * 0.5, .lp) * (0.15 + 0.85 * e)
            let wash = ch[c].f2.run(pink(c, rnd()), .hp) * e * e * 0.35
            return (roar + wash) * 0.9
        case .stream:
            if urnd() < 260 / sr {   // bubbles (van den Doel): short sines that rise as they fade
                let f0 = 350 * pow(5, urnd()), d = 0.043 * f0 + 0.0014 * pow(f0, 1.5), a = urnd()
                spawnOsc(c, a * a * 0.12, f0, f0 * 0.1 * d / sr, 1 / d)
            }
            let bed = ch[c].f1.run(pink(c, w), .bp) * 0.18 + ch[c].f2.run(brown(c, rnd()), .lp) * 0.08
            return bed + runOsc(c)
        case .wind:
            return ch[c].f1.run(w, .bp) * 0.5 * wG + ch[c].f2.run(brown(c, rnd()), .lp) * (0.3 + 0.5 * wG)
        case .fan:
            let t = Float(n) / sr
            let air = ch[c].f1.run(pink(c, w), .lp) * 0.55 + brown(c, rnd()) * 0.35
            return air * (1 + 0.05 * sin(2 * .pi * 19 * t)) + 0.012 * sin(2 * .pi * 120 * t) + 0.006 * sin(2 * .pi * 240 * t)
        case .cabin:
            let t = Float(n) / sr
            let rumble = ch[c].f1.run(brown(c, w) * 0.8 + pink(c, rnd()) * 0.6, .lp) * 0.9
            return ch[c].f3.run(rumble, .hp) + ch[c].f2.run(pink(c, rnd()), .bp) * 0.06 + 0.008 * sin(2 * .pi * 92 * t)
        case .fire:
            let roar = ch[c].f1.run(brown(c, w), .lp) * 0.55 * flick
            let r = urnd()
            if r < 9 / sr { let a = urnd(); spawnBurst(c, 0.15 + 0.6 * a * a * a, 0.0007 + 0.002 * urnd()) }
            else if r < 9.6 / sr { spawnOsc(c, 0.25 + 0.25 * urnd(), 140 + 160 * urnd(), 0, 0.018) }
            return roar + ch[c].f2.run(runBurst(c), .hp) + runOsc(c) * 0.8
        case .night:
            var o = ch[c].f1.run(pink(c, w), .lp) * 0.05
            for i in 0..<3 {
                if c == 0 {
                    crT[i] += 1 / sr; if crT[i] > crPer[i] { crT[i] -= crPer[i] }
                    crPh[i] += 2 * .pi * crF[i] / sr; if crPh[i] > 2 * .pi { crPh[i] -= 2 * .pi }
                }
                var env: Float = 0
                for k in 0..<4 { let u = crT[i] - Float(k) * 0.024; if u >= 0 && u < 0.016 { env = sin(u / 0.016 * .pi) } }
                let pan = c == 0 ? 1 - crPan[i] : crPan[i]
                o += env * sin(crPh[i]) * 0.045 * (0.4 + 0.6 * pan)
            }
            return o
        }
    }
}
