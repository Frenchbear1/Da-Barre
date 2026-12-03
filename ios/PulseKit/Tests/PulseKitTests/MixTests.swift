#if os(iOS)
import XCTest
import AVFoundation
@testable import PulseKit

/// Mix: the analyzer finds tempo + key on generated beats, ordering chains them, and the engine really hands off.
@MainActor
final class MixTests: XCTestCase {
    /// kick on every beat, noise snare on 2 and 4, a held chord
    static func beats(bpm: Double, midi: [Double], seconds: Double, rate: Double = 22_050, intro: Double = 0) -> [Float] {
        let n = Int(seconds * rate), P = 60 / bpm
        var x = [Float](repeating: 0, count: n)
        var rng = SystemRandomNumberGenerator()
        for i in 0..<n {
            let t = Double(i) / rate
            guard t >= intro else { continue }
            let tt = t - intro, bt = tt.truncatingRemainder(dividingBy: P), beat = Int(tt / P)
            var v = 0.0
            for m in midi { v += 0.07 * sin(2 * .pi * 440 * pow(2, (m - 69) / 12) * t) }
            v += 0.6 * exp(-bt * 25) * sin(2 * .pi * (50 * bt + 100 * (1 - exp(-bt * 40)) / 40))
            if beat % 2 == 1 { v += 0.2 * exp(-bt * 35) * (Double.random(in: -1...1, using: &rng)) }
            x[i] = Float(max(-1, min(1, v)))
        }
        return x
    }

    func testAnalyzerFindsTempoAndKey() {
        let cases: [(Double, [Double], String)] = [(128, [60, 63, 67], "5A"), (96, [67, 71, 74], "9B"), (122, [57, 60, 64], "8A")]
        for (bpm, chord, key) in cases {
            let r = MixAnalyzer.analyze(pcm: Self.beats(bpm: bpm, midi: chord, seconds: 30, intro: 2), sampleRate: 22_050)
            print("MIX-DIAG bpm=\(bpm) -> \(r.bpm) key=\(key) -> \(r.key) b0=\(r.b0) start=\(r.s)")
            let fit = MixCore.tempoFit(bpm, r.bpm)
            XCTAssertLessThan(fit.pct, 1.5, "tempo \(bpm) read as \(r.bpm)")
            XCTAssertEqual(r.key, key)
            XCTAssertEqual(r.s, 2, accuracy: 0.1)
            // first beat lands on the grid (within 30 ms)
            let P = 60 / bpm * (r.bpm < bpm * 0.75 ? 2 : r.bpm > bpm * 1.5 ? 0.5 : 1)
            let off = (r.b0 - 2).truncatingRemainder(dividingBy: P)
            XCTAssertLessThan(min(off, P - off), 0.03, "beat grid off by \(off)")
        }
    }

    func testOrderingChainsHalfAndDoubleTime() {
        func a(_ bpm: Double, _ key: String) -> MixAnalysis { MixAnalysis(bpm: bpm, b0: 0.5, key: key, kn: "", st: 0.8, e: -10, ei: -10, eo: -10, s: 0, x: 200, d: 200) }
        let info: [String: MixAnalysis] = ["a": a(158, "10B"), "b": a(76, "10B"), "c": a(73, "6A"), "d": a(74, "11B"), "e": a(145, "6A"), "f": a(120, "1A")]
        let order = MixCore.order(["a", "b", "c", "d", "e", "f"], info: { info[$0] })
        XCTAssertEqual(order.first, "a")
        XCTAssertEqual(order, ["a", "b", "d", "c", "e", "f"])
        let tr = MixCore.resolve(info["a"], info["b"], saved: nil)
        XCTAssertTrue(tr.beatmatch)
        XCTAssertEqual(tr.tempo.ratio, 2)
        let c = MixCore.curves(tr, at: 1)
        XCTAssertEqual(c.in, DeckValues.neutral)
    }

    private func write(_ x: [Float], to url: URL, rate: Double = 22_050) throws {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(x.count))!
        buf.frameLength = AVAudioFrameCount(x.count)
        for i in 0..<x.count { buf.floatChannelData![0][i] = x[i] }
        try file.write(from: buf)
    }

    func testEngineHandsOff() async throws {
        let docs = LibraryStore.documentsURL.appendingPathComponent("mixtest")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try write(Self.beats(bpm: 124, midi: [60, 63, 67], seconds: 16), to: docs.appendingPathComponent("mix-a.wav"))
        try write(Self.beats(bpm: 122, midi: [55, 58, 62], seconds: 16), to: docs.appendingPathComponent("mix-b.wav"))
        let library = LibraryStore.shared
        await library.load()
        await library.rescan(rootID: LibraryRoot.documentsID)
        let ids = library.db.songs.values.filter { $0.fileName.hasPrefix("mix-") }.sorted { $0.fileName < $1.fileName }.map(\.id)
        XCTAssertEqual(ids.count, 2)
        let store = MixStore.shared
        store.analyze(ids, library: library)
        let t0 = Date()
        while !ids.allSatisfy({ store.info($0) != nil }) && store.remaining(ids) > 0 && Date().timeIntervalSince(t0) < 90 { try await Task.sleep(nanoseconds: 250_000_000) }
        print("MIX-DIAG analysis took \(Date().timeIntervalSince(t0)) s; a=\(String(describing: store.info(ids[0]))) b=\(String(describing: store.info(ids[1]))) failed=\(store.failed)")
        XCTAssertNotNil(store.info(ids[0])); XCTAssertNotNil(store.info(ids[1]))

        let player = PlayerEngine.shared
        player.attach(library: library)
        player.mixPlanner = { a, b, dur in
            let tr = MixCore.resolve(store.info(a), store.info(b), saved: MixSaved(p: .blend))
            var t = MixCore.timing(store.info(a), store.info(b), tr, durationA: dur)
            t.duration = min(t.duration, 4)
            return MixPlan(outAt: min(t.outAt, 6), inAt: t.inAt, duration: t.duration, transition: tr)
        }
        player.mixSourceID = "mixtest"
        player.play(ids, startingAt: 0, from: PlaybackSource(kind: .mix, label: "Mix", reference: "mixtest"), shuffle: false)
        player.setOutputMeter(true)
        XCTAssertTrue(player.isMixing)
        try await Task.sleep(nanoseconds: 8_000_000_000)
        print("MIX-DIAG current=\(player.currentSongID ?? "-") time=\(player.currentTime) peak=\(player.outputPeak) error=\(player.lastError ?? "none")")
        XCTAssertEqual(player.currentSongID, ids[1], "mix didn't hand off to the next song")
        XCTAssertGreaterThan(player.outputPeak, 0.01)
        try await Task.sleep(nanoseconds: 3_000_000_000)
        XCTAssertTrue(player.isPlaying)
        player.pause()
        player.mixPlanner = nil
    }
}
#endif
