import Foundation

/// Times a song's real lyrics by what was actually heard in it.
///
/// Speech recognition hears the whole song, start to finish, with a time for every word, but gets
/// words wrong over music. Online lyrics have the right words but may belong to a shorter version
/// (extended, live or worship versions repeat choruses, add bridges and spontaneous parts).
/// So each online line is searched for in the heard words, anywhere in the song, as many times as
/// it was sung; confident matches use the online words at the heard time. What was heard but
/// matches no online line (ad-libs, extra parts) is kept as heard.
public enum LyricsAligner {
    public typealias Word = (text: String, time: Double)

    /// LRC text, or nil when too little was heard to be useful.
    public static func align(heard: [Word], reference: String?) -> String? {
        let words = heard.map { (norm: normWord($0.text), raw: $0.text, time: $0.time) }.filter { !$0.norm.isEmpty }
        guard words.count >= 12 else { return nil }
        let refLines = referenceLines(reference)
        var out: [(Double, String)] = []
        var used = [Bool](repeating: false, count: words.count)

        if !refLines.isEmpty {
            // Every place each line could have been sung, with how well it matches.
            struct Cand { let line: Int; let first: Int; let last: Int; let score: Double }
            var cands: [Cand] = []
            for (li, line) in refLines.enumerated() {
                let m = line.tokens.count
                guard m > 0 else { continue }
                let need = m <= 2 ? 1.0 : m <= 4 ? 0.75 : 0.6
                for start in 0..<words.count {
                    let end = min(words.count, start + m + 2)
                    guard end - start >= max(1, m - 1) else { break }
                    let (lcs, first, last) = match(line.tokens, words[start..<end].map(\.norm))
                    guard first == 0 else { continue }          // each place counted once, starting on a matching word
                    let score = Double(lcs) / Double(m)
                    if score >= need { cands.append(Cand(line: li, first: start, last: start + last, score: score + Double(m) * 0.01)) }
                }
            }
            // Best matches first; each heard word belongs to one line.
            for c in cands.sorted(by: { $0.score > $1.score }) where !(c.first...c.last).contains(where: { used[$0] }) {
                for i in c.first...c.last { used[i] = true }
                out.append((words[c.first].time, refLines[c.line].text))
            }
        }

        // Heard but not in the online lyrics: keep it, grouped at pauses.
        var group: [(String, Double)] = []
        func flush() {
            if group.count >= (refLines.isEmpty ? 1 : 3) {
                let text = group.map(\.0).joined(separator: " ")
                out.append((group[0].1, text.prefix(1).uppercased() + text.dropFirst()))
            }
            group = []
        }
        for (i, w) in words.enumerated() {
            if used[i] { flush(); continue }
            if let last = group.last, w.time - last.1 > 1.1 || group.count >= 8 { flush() }
            group.append((w.raw, w.time))
        }
        flush()

        guard !out.isEmpty else { return nil }
        return out.sorted { $0.0 < $1.0 }.map { t, text in
            let m = Int(t) / 60, s = t - Double(m * 60)
            return String(format: "[%02d:%05.2f] ", m, s) + text
        }.joined(separator: "\n")
    }

    struct RefLine { let text: String; let tokens: [String] }

    /// Online lyrics as lines (timestamps and section labels like [Chorus] removed, repeats once).
    static func referenceLines(_ text: String?) -> [RefLine] {
        guard let text else { return [] }
        var seen = Set<String>(), out: [RefLine] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"<\d+:\d+(\.\d+)?>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let tokens = line.split(whereSeparator: { $0.isWhitespace || $0 == "-" }).map { normWord(String($0)) }.filter { !$0.isEmpty }
            guard !tokens.isEmpty, seen.insert(tokens.joined(separator: " ")).inserted else { continue }
            out.append(RefLine(text: line, tokens: tokens))
        }
        return out
    }

    static func normWord(_ w: String) -> String {
        let folded = w.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Same word, allowing the small slips recognition makes ("your"/"you're", "praise"/"praises").
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let short = min(a.count, b.count)
        if short >= 4 && (a.hasPrefix(b) || b.hasPrefix(a)) { return true }
        if short >= 3 && abs(a.count - b.count) <= 1 { return distance(a, b) <= (short >= 6 ? 2 : 1) }
        return false
    }

    /// Longest common subsequence of a line and some heard words: (length, first heard index, last heard index).
    static func match(_ line: [String], _ heard: [String]) -> (Int, Int, Int) {
        let n = line.count, m = heard.count
        guard n > 0, m > 0 else { return (0, -1, -1) }
        var dp = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in 1...n { for j in 1...m {
            dp[i][j] = same(line[i - 1], heard[j - 1]) ? dp[i - 1][j - 1] + 1 : max(dp[i - 1][j], dp[i][j - 1])
        } }
        // Walk back to find which heard words were matched.
        var i = n, j = m, first = -1, last = -1
        while i > 0 && j > 0 {
            if same(line[i - 1], heard[j - 1]) && dp[i][j] == dp[i - 1][j - 1] + 1 {
                if last < 0 { last = j - 1 }
                first = j - 1; i -= 1; j -= 1
            } else if dp[i - 1][j] >= dp[i][j - 1] { i -= 1 } else { j -= 1 }
        }
        return (dp[n][m], first, last)
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) }
            prev = cur
        }
        return prev[b.count]
    }
}
