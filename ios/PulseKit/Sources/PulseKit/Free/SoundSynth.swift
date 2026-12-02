import Foundation
import AVFoundation

/// Background sounds made on the device (no downloads): each recipe renders a few minutes of
/// audio into a file whose end blends into its start, so it loops with no audible seam.
public struct AmbientSound: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let blurb: String
    public let symbol: String
    public let colors: (String, String)
    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    public func hash(into h: inout Hasher) { h.combine(id) }

    public static let all: [AmbientSound] = [
        .init(id: "rain", name: "Rain", blurb: "Steady rain on a roof", symbol: "cloud.rain.fill", colors: ("#3a6186", "#1c2b3a")),
        .init(id: "heavyrain", name: "Heavy rain", blurb: "Downpour, no thunder", symbol: "cloud.heavyrain.fill", colors: ("#2b4a6f", "#0f1c2b")),
        .init(id: "storm", name: "Thunderstorm", blurb: "Rain with distant thunder", symbol: "cloud.bolt.rain.fill", colors: ("#41295a", "#2f0743")),
        .init(id: "ocean", name: "Ocean waves", blurb: "Slow waves on the shore", symbol: "water.waves", colors: ("#1a8fa8", "#0b3d52")),
        .init(id: "stream", name: "Forest stream", blurb: "Water over stones", symbol: "drop.fill", colors: ("#2e8b57", "#0f3d2e")),
        .init(id: "wind", name: "Wind", blurb: "Gusts through open country", symbol: "wind", colors: ("#7f8c8d", "#2c3e50")),
        .init(id: "fire", name: "Fireplace", blurb: "Crackling logs", symbol: "flame.fill", colors: ("#e96443", "#6b1d0b")),
        .init(id: "fan", name: "Fan", blurb: "Box fan on low", symbol: "fanblades.fill", colors: ("#5d6d7e", "#1b2631")),
        .init(id: "cabin", name: "Airplane cabin", blurb: "Cruising at 35,000 ft", symbol: "airplane", colors: ("#2c3e50", "#4ca1af")),
        .init(id: "train", name: "Night train", blurb: "Rails and rumble", symbol: "tram.fill", colors: ("#373b44", "#1b1d22")),
        .init(id: "crickets", name: "Summer night", blurb: "Crickets in the grass", symbol: "moon.stars.fill", colors: ("#141e30", "#243b55")),
        .init(id: "birds", name: "Morning birds", blurb: "Birdsong and a light breeze", symbol: "bird.fill", colors: ("#f7b733", "#4a7c2a")),
        .init(id: "underwater", name: "Underwater", blurb: "Deep and muffled, with bubbles", symbol: "bubbles.and.sparkles.fill", colors: ("#1d4e89", "#06152b")),
        .init(id: "heartbeat", name: "Heartbeat", blurb: "Slow and calm", symbol: "heart.fill", colors: ("#8e2443", "#2b0a14")),
        .init(id: "bowls", name: "Singing bowls", blurb: "Bowls struck now and then", symbol: "circle.circle.fill", colors: ("#c79081", "#5b3a29")),
        .init(id: "space", name: "Deep space", blurb: "A soft, drifting drone", symbol: "sparkles", colors: ("#0f0c29", "#302b63")),
        .init(id: "focus", name: "Focus waves", blurb: "Alpha binaural tone (headphones)", symbol: "brain.head.profile", colors: ("#4e54c8", "#1a1d5a")),
        .init(id: "white", name: "White noise", blurb: "Bright, even hiss", symbol: "waveform", colors: ("#bdc3c7", "#5d6d7e")),
        .init(id: "pink", name: "Pink noise", blurb: "Softer, like steady rain", symbol: "waveform.path", colors: ("#ee9ca7", "#7d3c52")),
        .init(id: "brown", name: "Brown noise", blurb: "Deep, like a distant waterfall", symbol: "waveform.path.ecg", colors: ("#8e6e53", "#2e1f14")),
    ]

    /// Where the rendered loop lives (inside LibraryStore.extraDir).
    public var relativePath: String { "sounds/\(id)-v1.m4a" }
}

public enum SoundSynth {
    nonisolated(unsafe) public static var seconds = 180   // tests render shorter loops
    private static let fade = 4
    private static let sr = 44_100.0

    /// Renders the sound to `url` if it isn't there yet. Runs off the main thread.
    public static func render(_ sound: AmbientSound, to url: URL) async throws {
        if FileManager.default.fileExists(atPath: url.path) { return }
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".m4a")
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sr,
                                           AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
            let file = try AVAudioFile(forWriting: tmp, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let fmt = file.processingFormat
            var v = Voice(sound.id)
            let chunk = Int(sr)                              // 1 s per write
            let fadeN = fade * chunk
            // Hold the first `fade` seconds; write the rest; then blend the extra tail into the held start.
            var headL = [Float](repeating: 0, count: fadeN), headR = headL
            for i in 0..<fadeN { (headL[i], headR[i]) = v.next() }
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(chunk))!
            let total = (seconds + fade) * chunk
            var n = fadeN
            while n < total {
                let count = min(chunk, total - n)
                let L = buf.floatChannelData![0], R = buf.floatChannelData![1]
                for i in 0..<count {
                    var (l, r) = v.next()
                    let pos = n + i - seconds * chunk          // >= 0 inside the tail
                    if pos >= 0 {
                        let k = Float(pos) / Float(fadeN)
                        l = l * (1 - k) + headL[pos] * k
                        r = r * (1 - k) + headR[pos] * k
                    }
                    L[i] = tanhf(l * v.gain); R[i] = tanhf(r * v.gain)
                }
                buf.frameLength = AVAudioFrameCount(count)
                try file.write(from: buf)
                n += count
            }
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: tmp, to: url)
        }.value
    }
}

// MARK: - DSP

private struct RNG {
    var s: UInt64 = 0x9E3779B97F4A7C15
    mutating func next() -> Float { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Float(s >> 40) / Float(1 << 24) * 2 - 1 }
    mutating func unit() -> Float { (next() + 1) * 0.5 }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * unit() }
}

private struct OnePole {            // low-pass; high-pass = x - lp(x)
    var y: Float = 0
    mutating func lp(_ x: Float, _ cutoff: Float) -> Float {
        let a = 1 - expf(-2 * .pi * cutoff / 44_100); y += a * (x - y); return y
    }
}

private struct BandPass {           // RBJ biquad
    var b0: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0, x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
    init(_ f: Float, q: Float) { set(f, q: q) }
    mutating func set(_ f: Float, q: Float) {
        let w = 2 * Float.pi * f / 44_100, alpha = sinf(w) / (2 * q), a0 = 1 + alpha
        b0 = alpha / a0; b2 = -alpha / a0; a1 = -2 * cosf(w) / a0; a2 = (1 - alpha) / a0
    }
    mutating func run(_ x: Float) -> Float {
        let y = b0 * x + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y; return y
    }
}

private struct Pink {
    var b0: Float = 0, b1: Float = 0, b2: Float = 0, b3: Float = 0, b4: Float = 0, b5: Float = 0, b6: Float = 0
    mutating func run(_ w: Float) -> Float {
        b0 = 0.99886 * b0 + w * 0.0555179; b1 = 0.99332 * b1 + w * 0.0750759; b2 = 0.969 * b2 + w * 0.153852
        b3 = 0.8665 * b3 + w * 0.3104856; b4 = 0.55 * b4 + w * 0.5329522; b5 = -0.7616 * b5 - w * 0.016898
        let o = (b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362) * 0.11; b6 = w * 0.115926; return o
    }
}

private struct Brown {
    var y: Float = 0
    mutating func run(_ w: Float) -> Float { y = (y + 0.02 * w) / 1.02; return y * 3.5 }
}

/// A short decaying burst (rain drop, crackle, click).
private struct Burst {
    var env: Float = 0, decay: Float = 0.99, pan: Float = 0
    mutating func fire(_ amp: Float, seconds: Float, pan p: Float) { env = amp; decay = expf(-1 / (seconds * 44_100)); pan = p }
    mutating func step() -> Float { let e = env; env *= decay; return e }
}

/// A sine "note" with pitch glide and decay (birds, bubbles, bowls, thumps).
private struct Tone {
    var phase: Float = 0, freq: Float = 0, glide: Float = 1, env: Float = 0, decay: Float = 0.999, pan: Float = 0
    mutating func fire(_ f: Float, glideTo: Float, seconds: Float, amp: Float, pan p: Float) {
        freq = f; glide = powf(glideTo / f, 1 / (seconds * 44_100)); env = amp; decay = expf(-4 / (seconds * 44_100)); pan = p; phase = 0
    }
    mutating func step() -> Float {
        guard env > 0.0002 else { return 0 }
        phase += 2 * .pi * freq / 44_100; if phase > 2 * .pi { phase -= 2 * .pi }
        freq *= glide; let o = sinf(phase) * env; env *= decay; return o
    }
}

private struct Voice {
    let kind: String
    var gain: Float = 1
    var rng = RNG()
    var pinkL = Pink(), pinkR = Pink(), brownL = Brown(), brownR = Brown()
    var lpL = OnePole(), lpR = OnePole(), lp2L = OnePole(), lp2R = OnePole(), hpL = OnePole(), hpR = OnePole()
    var bpL = BandPass(3200, q: 1.4), bpR = BandPass(3200, q: 1.4)
    var t: Int = 0
    var countdown: Int = 0, countdown2: Int = 0, countdown3: Int = 0
    var drops = [Burst](repeating: Burst(), count: 6), dropIx = 0
    var rumble = Burst()
    var tones = [Tone](repeating: Tone(), count: 8), toneIx = 0
    var slow: Float = 0.5, slowTarget: Float = 0.5     // random walk for wind/stream
    var wavePhase: Float = 0, waveLen: Float = 9, wavePeak: Float = 1
    var phases = [Float](repeating: 0, count: 6)
    var seq = 0

    init(_ kind: String) {
        self.kind = kind
        rng.s ^= kind.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 } | 1
        gain = ["white": 0.55, "pink": 0.9, "brown": 0.6, "focus": 1, "space": 1.2, "bowls": 1.1, "heartbeat": 1.3][kind] ?? 1
    }

    private mutating func noise() -> (Float, Float) { (rng.next(), rng.next()) }

    private mutating func dropsStep(rate: ClosedRange<Float>, amp: ClosedRange<Float>, len: Float) -> (Float, Float) {
        if countdown <= 0 {
            drops[dropIx].fire(rng.range(amp.lowerBound, amp.upperBound), seconds: rng.range(len * 0.6, len * 1.4), pan: rng.next())
            dropIx = (dropIx + 1) % drops.count
            countdown = Int(rng.range(rate.lowerBound, rate.upperBound) * 44_100)
        }
        countdown -= 1
        var l: Float = 0, r: Float = 0
        for i in drops.indices {
            let e = drops[i].step(); if e < 0.0005 { continue }
            let w = rng.next() * e
            l += w * (1 - drops[i].pan) * 0.5; r += w * (1 + drops[i].pan) * 0.5
        }
        return (bpL.run(l), bpR.run(r))
    }

    private mutating func tonesStep() -> (Float, Float) {
        var l: Float = 0, r: Float = 0
        for i in tones.indices { let o = tones[i].step(); l += o * (1 - tones[i].pan) * 0.5; r += o * (1 + tones[i].pan) * 0.5 }
        return (l, r)
    }

    private mutating func fireTone(_ f: Float, _ to: Float, _ s: Float, _ a: Float, _ p: Float) {
        tones[toneIx].fire(f, glideTo: to, seconds: s, amp: a, pan: p); toneIx = (toneIx + 1) % tones.count
    }

    mutating func next() -> (Float, Float) {
        t += 1
        let (wl, wr) = noise()
        switch kind {
        case "white": return (wl * 0.5, wr * 0.5)
        case "pink": return (pinkL.run(wl), pinkR.run(wr))
        case "brown": return (brownL.run(wl), brownR.run(wr))

        case "rain", "heavyrain", "storm":
            let heavy = kind != "rain"
            let pl = pinkL.run(wl), pr = pinkR.run(wr)
            let bedL = lpL.lp(pl - hpL.lp(pl, 350), heavy ? 9000 : 6500), bedR = lpR.lp(pr - hpR.lp(pr, 350), heavy ? 9000 : 6500)
            if t % 4410 == 0 { slowTarget = rng.range(0.75, 1) }
            slow += (slowTarget - slow) * 0.0002
            let (dl, dr) = dropsStep(rate: heavy ? 0.006...0.05 : 0.02...0.16, amp: heavy ? 0.2...0.5 : 0.25...0.6, len: 0.012)
            var l = bedL * (heavy ? 1.3 : 0.9) * slow + dl * 0.8, r = bedR * (heavy ? 1.3 : 0.9) * slow + dr * 0.8
            if kind == "storm" {
                if countdown2 <= 0 { rumble.fire(rng.range(0.8, 1.6), seconds: rng.range(4, 8), pan: rng.next() * 0.5); countdown2 = Int(rng.range(14, 38) * 44_100) }
                countdown2 -= 1
                let e = rumble.step(), b = brownL.run(wl)
                let th = lp2L.lp(b, 110) * e * 3
                l += th * (1 - rumble.pan * 0.5); r += th * (1 + rumble.pan * 0.5)
            }
            return (l, r)

        case "ocean":
            let p = Float(t) / 44_100
            if p >= wavePhase + waveLen { wavePhase = p; waveLen = rng.range(7, 13); wavePeak = rng.range(0.7, 1.1) }
            let x = (p - wavePhase) / waveLen
            let env = (x < 0.45 ? x / 0.45 : 1 - (x - 0.45) / 0.55) * wavePeak * 0.85 + 0.15
            let bl = brownL.run(wl), br = brownR.run(wr), pl = pinkL.run(wl), pr = pinkR.run(wr)
            let cut = 250 + 900 * env
            return (lpL.lp(bl * 0.5 + pl * 0.6, cut) * env * 1.6, lpR.lp(br * 0.5 + pr * 0.6, cut * 0.95) * env * 1.6)

        case "stream":
            if t % 2205 == 0 { slowTarget = rng.range(0.4, 1) }
            slow += (slowTarget - slow) * 0.002
            if t % 9000 == 0 { bpL.set(rng.range(900, 2600), q: 0.9); bpR.set(rng.range(900, 2600), q: 0.9) }
            if countdown <= 0 { fireTone(rng.range(350, 900), rng.range(900, 1800), rng.range(0.02, 0.06), rng.range(0.05, 0.15), rng.next()); countdown = Int(rng.range(0.02, 0.2) * 44_100) }
            countdown -= 1
            let (tl, tr) = tonesStep()
            return (bpL.run(wl) * 0.9 * slow + lpL.lp(pinkL.run(wl), 1200) * 0.4 + tl, bpR.run(wr) * 0.9 * slow + lpR.lp(pinkR.run(wr), 1200) * 0.4 + tr)

        case "wind":
            if t % 22_050 == 0 { slowTarget = rng.range(0.2, 1) }
            slow += (slowTarget - slow) * 0.00004
            let cut = 180 + 1100 * slow
            return (lpL.lp(brownL.run(wl), cut) * (0.5 + slow), lpR.lp(brownR.run(wr), cut * 1.05) * (0.5 + slow))

        case "fire":
            let base = lpL.lp(brownL.run(wl), 400) * 0.5
            if countdown <= 0 {
                let big = rng.unit() < 0.08
                drops[dropIx].fire(big ? rng.range(0.7, 1.1) : rng.range(0.15, 0.5), seconds: big ? 0.012 : 0.003, pan: rng.next() * 0.8)
                dropIx = (dropIx + 1) % drops.count
                countdown = Int(rng.range(0.015, 0.25) * 44_100)
            }
            countdown -= 1
            var l: Float = 0, r: Float = 0
            for i in drops.indices { let e = drops[i].step(); if e < 0.0005 { continue }; let w = rng.next() * e; l += w * (1 - drops[i].pan); r += w * (1 + drops[i].pan) }
            let hl = l - hpL.lp(l, 1500), hr = r - hpR.lp(r, 1500)
            return (base + hl * 0.6, base + hr * 0.6)

        case "fan":
            phases[0] += 2 * .pi * 120 / 44_100
            let hum = sinf(phases[0]) * 0.02
            return (lpL.lp(pinkL.run(wl), 900) * 0.9 + lp2L.lp(brownL.run(wl), 200) * 0.4 + hum,
                    lpR.lp(pinkR.run(wr), 900) * 0.9 + lp2R.lp(brownR.run(wr), 200) * 0.4 + hum)

        case "cabin":
            phases[0] += 2 * .pi * 97 / 44_100; phases[1] += 2 * .pi * 0.11 / 44_100
            let drone = sinf(phases[0]) * 0.035 * (1 + 0.3 * sinf(phases[1]))
            let pl = pinkL.run(wl), pr = pinkR.run(wr)
            return (lpL.lp(brownL.run(wl), 320) * 0.9 + (pl - hpL.lp(pl, 2500)) * 0.12 + drone,
                    lpR.lp(brownR.run(wr), 320) * 0.9 + (pr - hpR.lp(pr, 2500)) * 0.12 + drone)

        case "train":
            let rum = lpL.lp(brownL.run(wl), 140) * 1.1, rumR = lpR.lp(brownR.run(wr), 140) * 1.1
            if countdown <= 0 {
                drops[0].fire(0.9, seconds: 0.03, pan: -0.3)
                countdown2 = Int(0.13 * 44_100)
                countdown = Int(rng.range(1.0, 1.15) * 44_100)
            }
            countdown -= 1
            if countdown2 > 0 { countdown2 -= 1; if countdown2 == 0 { drops[1].fire(0.75, seconds: 0.03, pan: 0.3) } }
            var l: Float = 0, r: Float = 0
            for i in 0..<2 { let e = drops[i].step(); if e < 0.0005 { continue }; let w = rng.next() * e; l += w * (1 - drops[i].pan); r += w * (1 + drops[i].pan) }
            return (rum + lp2L.lp(l, 900), rumR + lp2R.lp(r, 900))

        case "crickets":
            let bedL = lpL.lp(pinkL.run(wl), 600) * 0.25, bedR = lpR.lp(pinkR.run(wr), 600) * 0.25
            var l = bedL, r = bedR
            // three crickets, each chirping 3 pulses at its own rhythm
            let periods: [Int] = [30_870, 36_160, 42_340], pans: [Float] = [-0.7, 0.2, 0.75], freqs: [Float] = [4600, 4300, 4900]
            for c in 0..<3 {
                let local = (t + c * 9_100) % periods[c]
                let pulse = local / 1_323, inPulse = local % 1_323
                if pulse < 3 && inPulse < 660 {
                    phases[c] += 2 * .pi * freqs[c] / 44_100
                    let env = sinf(Float(inPulse) / 660 * .pi)
                    let o = sinf(phases[c]) * env * 0.12
                    l += o * (1 - pans[c]) * 0.5; r += o * (1 + pans[c]) * 0.5
                }
            }
            return (l, r)

        case "birds":
            let windL = lpL.lp(brownL.run(wl), 500) * 0.3, windR = lpR.lp(brownR.run(wr), 500) * 0.3
            if countdown <= 0 {
                if seq <= 0 { seq = Int(rng.range(2, 7)); slow = rng.range(2200, 4800); slowTarget = rng.next() }
                let up = rng.unit() < 0.5
                fireTone(slow, slow * (up ? 1.35 : 0.7), rng.range(0.07, 0.18), rng.range(0.08, 0.18), slowTarget)
                seq -= 1
                countdown = Int((seq > 0 ? rng.range(0.09, 0.22) : rng.range(0.8, 3.5)) * 44_100)
            }
            countdown -= 1
            let (tl, tr) = tonesStep()
            return (windL + tl, windR + tr)

        case "underwater":
            if t % 22_050 == 0 { slowTarget = rng.range(0.6, 1) }
            slow += (slowTarget - slow) * 0.0001
            if countdown <= 0 { fireTone(rng.range(250, 600), rng.range(700, 1400), rng.range(0.04, 0.1), rng.range(0.05, 0.14), rng.next()); countdown = Int(rng.range(0.05, 0.9) * 44_100) }
            countdown -= 1
            let (tl, tr) = tonesStep()
            return (lpL.lp(brownL.run(wl), 380 * slow) * 1.4 + lp2L.lp(tl, 1800), lpR.lp(brownR.run(wr), 380 * slow) * 1.4 + lp2R.lp(tr, 1800))

        case "heartbeat":
            let womb = lpL.lp(brownL.run(wl), 220) * 0.35
            let beat = 44_100 * 60 / 62
            let local = t % beat
            if local == 0 { fireTone(58, 40, 0.18, 0.9, 0) }
            if local == Int(0.28 * 44_100) { fireTone(48, 36, 0.2, 0.65, 0) }
            let (tl, _) = tonesStep()
            return (womb + tl, womb + tl)

        case "bowls":
            if countdown <= 0 {
                let base: Float = [196, 220, 261.6, 293.7, 329.6, 392][Int(rng.unit() * 5.99)]
                let p = rng.next() * 0.6, len = rng.range(9, 14)
                for (k, m) in [Float(1), 2.71, 5.15].enumerated() {
                    fireTone(base * m, base * m * 0.999, len / Float(k + 1), 0.22 / Float(k + 1), p)
                    fireTone(base * m * 1.004, base * m * 1.003, len / Float(k + 1), 0.16 / Float(k + 1), -p)
                }
                countdown = Int(rng.range(6, 13) * 44_100)
            }
            countdown -= 1
            let (tl, tr) = tonesStep()
            return (tl + lpL.lp(pinkL.run(wl), 300) * 0.05, tr + lpR.lp(pinkR.run(wr), 300) * 0.05)

        case "space":
            let f: [Float] = [55, 82.4, 110.3, 164.6, 220.8]
            var l: Float = 0, r: Float = 0
            for i in 0..<5 {
                phases[i] += 2 * .pi * f[i] / 44_100; if phases[i] > 2 * .pi { phases[i] -= 2 * .pi }
                let lfo = 0.5 + 0.5 * sinf(Float(t) / 44_100 * (0.03 + Float(i) * 0.017) + Float(i))
                let o = sinf(phases[i]) * lfo * (0.12 / Float(i + 1).squareRoot())
                l += o * (i % 2 == 0 ? 1 : 0.6); r += o * (i % 2 == 0 ? 0.6 : 1)
            }
            return (l + lpL.lp(brownL.run(wl), 250) * 0.15, r + lpR.lp(brownR.run(wr), 250) * 0.15)

        case "focus":
            phases[0] += 2 * .pi * 200 / 44_100; phases[1] += 2 * .pi * 210 / 44_100
            if phases[0] > 2 * .pi { phases[0] -= 2 * .pi }; if phases[1] > 2 * .pi { phases[1] -= 2 * .pi }
            return (sinf(phases[0]) * 0.18 + pinkL.run(wl) * 0.12, sinf(phases[1]) * 0.18 + pinkR.run(wr) * 0.12)

        default: return (pinkL.run(wl), pinkR.run(wr))
        }
    }
}
