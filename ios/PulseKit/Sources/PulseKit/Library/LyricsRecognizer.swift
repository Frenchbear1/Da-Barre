#if os(iOS)
import Foundation
import Speech

/// Last resort when no lyrics exist anywhere online: listen to the song file on the iPhone
/// (on-device speech recognition, nothing uploaded) and turn the words into time-synced lines.
/// Singing over instruments is harder than speech, so the result is labelled as recognized.
public enum LyricsRecognizer {
    public static func transcribe(_ url: URL, duration: Double) async -> String? {
        guard await authorized() else { return nil }
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        else if duration > 60 { return nil }   // the server version stops after a minute
        request.taskHint = .dictation
        if #available(iOS 16, *) { request.addsPunctuation = false }

        let words: [(String, Double)] = await withCheckedContinuation { cont in
            let collector = Collector()
            var task: SFSpeechRecognitionTask?
            task = recognizer.recognitionTask(with: request) { result, error in
                if let result { collector.update(result.bestTranscription.segments.map { ($0.substring, $0.timestamp) }) }
                if error != nil || result?.isFinal == true {
                    _ = task
                    if collector.finish() { cont.resume(returning: collector.words) }
                }
            }
            // Safety net: never hang the lyrics screen forever.
            DispatchQueue.global().asyncAfter(deadline: .now() + max(90, duration * 1.5)) {
                task?.cancel()
                if collector.finish() { cont.resume(returning: collector.words) }
            }
        }
        return lrc(from: words)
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
