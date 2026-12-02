#if os(iOS)
import Foundation
import Speech
import AVFoundation

/// Listens to the song file on the iPhone (on-device speech recognition, nothing uploaded) and
/// times every word. LyricsAligner then swaps in the real words from online lyrics where they match.
public enum LyricsRecognizer {
    /// Recognized lines as LRC (no reference lyrics).
    public static func transcribe(_ url: URL, duration: Double) async -> String? {
        guard let words = await words(in: url) else { return nil }
        return lrc(from: words)
    }

    /// Listens to the whole song, start to finish, in short overlapping pieces (each one timed from
    /// its place in the song, so long and extended songs stay in step). `progress` 0...1.
    public static func words(in url: URL, progress: (@Sendable (Double) -> Void)? = nil) async -> [(String, Double)]? {
        guard await authorized() else { return nil }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer(),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { return nil }
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let inFormat = file.processingFormat
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else { return nil }
        let rate = inFormat.sampleRate
        let total = Double(file.length) / rate
        let piece = 24.0, overlap = 2.0
        var words: [(String, Double)] = []
        var start = 0.0
        while start < total {
            if Task.isCancelled { return nil }
            let from = max(0, start - overlap)
            let to = min(total, start + piece)
            guard let pcm = read(file, from: from, to: to, rate: rate, converter: converter, out: outFormat) else { break }
            let heard = await recognize(pcm, with: recognizer)
            // Keep each word once: this piece owns [start - 1, next start - 1).
            let lo = start == 0 ? 0 : start - 1, hi = to >= total ? .infinity : to - 1
            for (w, t) in heard { let at = from + t; if at >= lo && at < hi { words.append((w, at)) } }
            start = to
            progress?(min(1, start / max(1, total)))
        }
        return words
    }

    private static func read(_ file: AVAudioFile, from: Double, to: Double, rate: Double,
                             converter: AVAudioConverter, out: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount((to - from) * rate)
        guard frames > 0, let src = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return nil }
        file.framePosition = AVAudioFramePosition(from * rate)
        guard (try? file.read(into: src, frameCount: frames)) != nil, src.frameLength > 0 else { return nil }
        let cap = AVAudioFrameCount(Double(src.frameLength) * out.sampleRate / rate) + 1024
        guard let dst = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: cap) else { return nil }
        converter.reset()
        var fed = false
        var err: NSError?
        converter.convert(to: dst, error: &err) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true; status.pointee = .haveData; return src
        }
        return err == nil && dst.frameLength > 0 ? dst : nil
    }

    private static func recognize(_ pcm: AVAudioPCMBuffer, with recognizer: SFSpeechRecognizer) async -> [(String, Double)] {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(iOS 16, *) { request.addsPunctuation = false }
        request.append(pcm)
        request.endAudio()
        return await withCheckedContinuation { cont in
            let collector = Collector()
            var task: SFSpeechRecognitionTask?
            task = recognizer.recognitionTask(with: request) { result, error in
                if let result { collector.update(result.bestTranscription.segments.map { ($0.substring, $0.timestamp) }) }
                if error != nil || result?.isFinal == true {
                    _ = task
                    if collector.finish() { cont.resume(returning: collector.words) }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 45) {
                task?.cancel()
                if collector.finish() { cont.resume(returning: collector.words) }
            }
        }
    }

    private static func authorized() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        default: return false
        }
    }

    /// Recognition restarts its segment list after long pauses; keep every utterance.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var committed: [(String, Double)] = []
        private var current: [(String, Double)] = []
        private var done = false
        func update(_ segs: [(String, Double)]) {
            lock.lock(); defer { lock.unlock() }
            if segs.count < current.count { committed += current }   // a new utterance started
            current = segs
        }
        var words: [(String, Double)] { lock.lock(); defer { lock.unlock() }; return committed + current }
        func finish() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    /// Groups words into lines at pauses (or every ~8 words) as LRC.
    static func lrc(from words: [(String, Double)]) -> String? {
        guard words.count >= 15 else { return nil }   // instrumental or nothing intelligible
        var lines: [(Double, [String])] = []
        var lastTime = -10.0
        for (w, t) in words {
            if lines.isEmpty || t - lastTime > 1.1 || (lines.last?.1.count ?? 0) >= 8 { lines.append((t, [w])) }
            else { lines[lines.count - 1].1.append(w) }
            lastTime = t
        }
        return lines.map { t, ws in
            let m = Int(t) / 60, s = t - Double(m * 60)
            let text = ws.joined(separator: " ")
            return String(format: "[%02d:%05.2f] ", m, s) + text.prefix(1).uppercased() + text.dropFirst()
        }.joined(separator: "\n")
    }
}
#endif
