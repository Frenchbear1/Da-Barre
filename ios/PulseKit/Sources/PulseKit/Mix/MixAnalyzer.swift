#if os(iOS)
import Foundation
import Accelerate
import AVFoundation

/// Tempo, beat grid, key (Camelot), loudness and where the sound starts/ends. Port of js/mixworker.js.
public enum MixAnalyzer {
    public enum Failure: Error { case unreadable, tooLong }
    public static let sampleRate: Double = 11_025

    /// Decode a file to mono 22 050 Hz and analyze it. Slow-ish (a second or two per song): call off the main actor.
    public static func analyze(url: URL) throws -> MixAnalysis {
        let file = try AVAudioFile(forReading: url)
        let inFmt = file.processingFormat
        if Double(file.length) / inFmt.sampleRate > 1500 { throw Failure.tooLong }
        guard let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: inFmt, to: outFmt),
              let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: 32_768),
              let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: 32_768) else { throw Failure.unreadable }
        conv.downmix = true
        var pcm = [Float](); pcm.reserveCapacity(Int(Double(file.length) * sampleRate / inFmt.sampleRate) + 32_768)
        final class Flag { var done = false }
        let eof = Flag()
        while true {
            outBuf.frameLength = 0
            var err: NSError?
            let status = conv.convert(to: outBuf, error: &err) { _, st in
                if eof.done { st.pointee = .endOfStream; return nil }
                do { try file.read(into: inBuf, frameCount: 32_768) } catch { eof.done = true; st.pointee = .endOfStream; return nil }
                if inBuf.frameLength == 0 { eof.done = true; st.pointee = .endOfStream; return nil }
                st.pointee = .haveData; return inBuf
            }
            if outBuf.frameLength > 0, let p = outBuf.floatChannelData?[0] { pcm.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(outBuf.frameLength))) }
            if status == .endOfStream || status == .error { break }
        }
        guard pcm.count > Int(sampleRate * 2) else { throw Failure.unreadable }
        return analyze(pcm: pcm, sampleRate: sampleRate)
    }

    /// Loudest sample per column for `length` seconds starting at `from` (for drawing the real waveform of a handoff).
    public static func peaks(url: URL, from: TimeInterval, length: TimeInterval, columns: Int) -> [Float] {
        guard columns > 0, let file = try? AVAudioFile(forReading: url) else { return [] }
        let fmt = file.processingFormat, sr = fmt.sampleRate
        let start = AVAudioFramePosition(max(0, from) * sr)
        guard start < file.length else { return [Float](repeating: 0, count: columns) }
        let count = AVAudioFrameCount(min(Double(file.length - start), max(0.05, length) * sr))
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: count) else { return [] }
        file.framePosition = start
        do { try file.read(into: buf, frameCount: count) } catch { return [] }
        let n = Int(buf.frameLength), per = max(1, Int(max(0.05, length) * sr) / columns)
        var out = [Float](repeating: 0, count: columns)
        guard let ch = buf.floatChannelData else { return out }
        for c in 0..<Int(fmt.channelCount) {
            let p = ch[c]
            for col in 0..<columns {
                let a = col * per, b = min(n, a + per)
                guard a < b else { continue }
                var m: Float = 0
                vDSP_maxmgv(p + a, 1, &m, vDSP_Length(b - a))
                if m > out[col] { out[col] = m }
            }
        }
        return out
    }

    // Krumhansl–Kessler key profiles; pitch class (C = 0) -> Camelot number
    static let major: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    static let minor: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
    static let camMajor = [8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1]
    static let camMinor = [5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10]
    static let names = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    /// Magnitude spectrum of real input (length n, power of two) via Accelerate's DFT.
    final class Spectrum {
        let n: Int
        let setup: vDSP_DFT_Setup
        var inR, inI, outR, outI: [Float]
        let window: [Float]
        init(_ n: Int) {
            self.n = n
            setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD)!
            let z = [Float](repeating: 0, count: n)
            inR = z; inI = z; outR = z; outI = z
            window = (0..<n).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(n - 1)) }
        }
        deinit { vDSP_DFT_DestroySetup(setup) }
        /// fills `mag` (n/2) with |X[k]| for frame starting at `offset`
        func magnitudes(_ x: UnsafeBufferPointer<Float>, offset: Int, into mag: inout [Float]) {
            for i in 0..<n { inR[i] = x[offset + i] * window[i] }
            vDSP_DFT_Execute(setup, inR, inI, &outR, &outI)
            for k in 0..<(n / 2) { mag[k] = (outR[k] * outR[k] + outI[k] * outI[k]).squareRoot() }
        }
    }

    static func pearson(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / 12, mb = b.reduce(0, +) / 12
        var n = 0.0, da = 0.0, db = 0.0
        for i in 0..<12 { let x = a[i] - ma, y = b[i] - mb; n += x * y; da += x * x; db += y * y }
        return n / max((da * db).squareRoot(), 1e-12)
    }

    public static func analyze(pcm x: [Float], sampleRate sr: Double) -> MixAnalysis {
        x.withUnsafeBufferPointer { analyze($0, sr) }
    }

    static func analyze(_ x: UnsafeBufferPointer<Float>, _ sr: Double) -> MixAnalysis {
        let N = x.count, dur = Double(N) / sr
        // ---- loudness per 20 ms; where sound starts and ends ----
        let rh = Int((sr * 0.02).rounded()), nr = N / rh
        var rms = [Float](repeating: 0, count: nr); var peak: Float = 1e-9
        for f in 0..<nr { var s: Float = 0; vDSP_svesq(x.baseAddress! + f * rh, 1, &s, vDSP_Length(rh)); rms[f] = (s / Float(rh)).squareRoot(); peak = max(peak, rms[f]) }
        let thr = max(peak * 0.01, 0.003)
        var s0 = 0; while s0 < nr && rms[s0] < thr { s0 += 1 }
        var s1 = nr - 1; while s1 > s0 && rms[s1] < thr { s1 -= 1 }
        let start = Double(s0) * 0.02, end = min(dur, Double(s1 + 1) * 0.02)
        func segE(_ a: Int, _ b: Int) -> Double {
            let a = max(s0, a), b = min(s1, b); var q = 0.0, c = 0
            if a <= b { for f in a...b { q += Double(rms[f] * rms[f]); c += 1 } }
            return 20 * log10((q / Double(max(c, 1))).squareRoot() + 1e-9)
        }
        let loud = segE(s0, s1), eIn = segE(s0, s0 + 1500), eOut = segE(s1 - 1500, s1)

        // ---- onset strength: log spectral flux, 100 frames/s (plus a kick-weighted copy for the grid) ----
        let W = sr > 16_000 ? 1024 : 512, hop = Int((sr / 100).rounded()), fps = sr / Double(hop)
        let nf = max(0, (N - W) / hop)
        let spec = Spectrum(W)
        var mag = [Float](repeating: 0, count: W / 2), prev = [Float](repeating: 0, count: W / 2)
        var on = [Float](repeating: 0, count: nf), lowOn = [Float](repeating: 0, count: nf)
        let maxBin = min(W / 2, Int((8000 / (sr / Double(W))).rounded())), lowBin = max(2, Int((160 / (sr / Double(W))).rounded()))
        for f in 0..<nf {
            spec.magnitudes(x, offset: f * hop, into: &mag)
            var flux: Float = 0, lf: Float = 0
            for k in 1..<maxBin { let m = log1p(100 * mag[k]); let d = m - prev[k]; if d > 0 { flux += d; if k < lowBin { lf += d } }; prev[k] = m }
            on[f] = flux; lowOn[f] = lf
        }
        let ma = Int((fps * 0.4).rounded())
        var sm = [Float](repeating: 0, count: nf)
        do { var acc: Float = 0; for i in 0..<nf { acc += on[i]; if i >= ma { acc -= on[i - ma] }; sm[i] = acc / Float(min(i + 1, ma)) } }
        for i in 0..<nf { let v = on[i] - sm[min(nf - 1, i + ma / 2)]; on[i] = v > 0 ? v : 0 }
        let sOn = on.reduce(0, +), sLo = lowOn.reduce(0, +)
        let kw: Float = sLo > 0 ? sOn / sLo * 1.5 : 0
        var grid = [Float](repeating: 0, count: nf); for i in 0..<nf { grid[i] = on[i] + lowOn[i] * kw }

        func sample(_ a: [Float], _ p: Double) -> Double {
            let i = Int(p), f = p - Double(i)
            return i >= 0 && i + 1 < a.count ? Double(a[i]) * (1 - f) + Double(a[i + 1]) * f : 0
        }
        func ac(_ lag: Double) -> Double {
            var s = 0.0; let lim = nf - Int(lag.rounded(.up)) - 1; var i = 0
            while i < lim { s += Double(on[i]) * sample(on, Double(i) + lag); i += 2 }
            return s
        }
        var best = 120.0, bestS = -1.0
        var bpmC = 70.0
        while bpmC <= 180 {
            let L = 60 * fps / bpmC
            let prior = exp(-0.5 * pow(log2(bpmC / 120) / 0.9, 2))
            let sc = (ac(L) + 0.5 * ac(2 * L) + 0.25 * ac(L / 2)) * prior
            if sc > bestS { bestS = sc; best = bpmC }
            bpmC += 0.5
        }
        var fine = best, phase = 0.0, top = -1.0
        var bb = best - 1.2
        while bb <= best + 1.2 {
            let P = 60 * fps / bb; var ph = 0.0
            while ph < P {
                var s = 0.0, t = ph; while t < Double(nf) { s += sample(grid, t); t += P }
                if s > top { top = s; fine = bb; phase = ph }
                ph += 1
            }
            bb += 0.05
        }
        let bpm = (fine * 10).rounded() / 10, period = 60 / bpm
        var beat0 = (phase + Double(W) / 2 / Double(hop)) / fps + 0.012
        if beat0 < start - 0.03 { beat0 += ceil((start - beat0) / period) * period }
        var onBeat = 0.0; let all = Double(sOn), P = 60 * fps / bpm
        do { var t = phase; while t < Double(nf) { onBeat += max(sample(on, t - 1), sample(on, t), sample(on, t + 1)); t += P } }
        let steady = max(0, min(1, (onBeat / max(all, 1e-9)) * P / 3))

        // ---- key: chroma from a long FFT matched to major/minor profiles ----
        let KW = sr > 16_000 ? 8192 : 4096, kspec = Spectrum(KW), binHz = sr / Double(KW)
        var kmag = [Float](repeating: 0, count: KW / 2)
        var pcOf = [Int](repeating: -1, count: KW / 2)
        let lo = Int((60 / binHz).rounded(.up)), hi = min(KW / 2 - 1, Int(2100 / binHz))
        for k in lo...hi { let midi = 69 + 12 * log2(Double(k) * binHz / 440); let r = midi.rounded(); if abs(midi - r) < 0.35 { pcOf[k] = ((Int(r) % 12) + 12) % 12 } }
        var chroma = [Double](repeating: 0, count: 12)
        let kStart = Int(start * sr), kEnd = Int(end * sr) - KW
        if kEnd > kStart {
            let step = max(KW / 2, (kEnd - kStart) / 700)
            var o = kStart; var c = [Double](repeating: 0, count: 12)
            while o < kEnd {
                kspec.magnitudes(x, offset: o, into: &kmag)
                for p in 0..<12 { c[p] = 0 }; var tot = 0.0
                for k in lo...hi { let p = pcOf[k]; if p < 0 { continue }; let m = Double(kmag[k]); c[p] += m; tot += m }
                if tot > 0 { for p in 0..<12 { chroma[p] += (c[p] / tot).squareRoot() } }
                o += step
            }
        }
        var kBest = -2.0, key = 0, isMinor = false
        for r in 0..<12 {
            let rot = { (prof: [Double]) in (0..<12).map { prof[($0 - r + 12) % 12] } }
            let a = pearson(chroma, rot(major)), b = pearson(chroma, rot(minor))
            if a > kBest { kBest = a; key = r; isMinor = false }
            if b > kBest { kBest = b; key = r; isMinor = true }
        }
        let cam = "\(isMinor ? camMinor[key] : camMajor[key])\(isMinor ? "A" : "B")"
        func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        return MixAnalysis(bpm: bpm, b0: (beat0 * 1000).rounded() / 1000, key: cam, kn: names[key] + (isMinor ? "m" : ""),
                           st: r2(steady), e: (loud * 10).rounded() / 10, ei: (eIn * 10).rounded() / 10, eo: (eOut * 10).rounded() / 10,
                           s: r2(start), x: r2(end), d: r2(dur))
    }
}
#endif
