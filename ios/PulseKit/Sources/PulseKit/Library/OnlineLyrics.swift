import Foundation

/// Lyrics from LRCLIB (lrclib.net): free, no account, no ads; most songs have time-synced lines.
/// Results (and misses) are cached on disk so each song is looked up once.
public enum OnlineLyrics {
    private static let dir: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    private struct Hit: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    private static func key(_ song: Song) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in "\(song.title.lowercased())|\(song.displayArtist.lowercased())".utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 36)
    }

    /// Cached text, "" when we already know there are none, nil when never looked up (or the miss is old).
    public static func cached(for song: Song) -> String? {
        let f = dir.appendingPathComponent(key(song) + ".lrc")
        if let t = try? String(contentsOf: f, encoding: .utf8) { return t }
        let miss = dir.appendingPathComponent(key(song) + ".none")
        if let d = (try? miss.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           Date().timeIntervalSince(d) < 7 * 86_400 { return "" }
        return nil
    }

    /// Looks the song up; returns LRC (synced) or plain text, or nil.
    public static func fetch(for song: Song) async -> String? {
        if let c = cached(for: song) { return c.isEmpty ? nil : c }
        let title = clean(song.title), artist = TextNormalizer.primaryArtist(song.displayArtist)
        guard !title.isEmpty else { return nil }
        var best: Hit?
        // 1. Exact lookup (title + artist + duration).
        var q = URLComponents(string: "https://lrclib.net/api/get")!
        q.queryItems = [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist)]
        if !song.album.isEmpty { q.queryItems?.append(.init(name: "album_name", value: song.album)) }
        if song.duration > 0 { q.queryItems?.append(.init(name: "duration", value: String(Int(song.duration.rounded())))) }
        if let h: Hit = await get(q.url) { best = h }
        // 2. Search, picking the closest duration with synced lyrics.
        if best?.syncedLyrics == nil {
            var s = URLComponents(string: "https://lrclib.net/api/search")!
            s.queryItems = [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist)]
            if let hits: [Hit] = await get(s.url), !hits.isEmpty {
                let scored = hits.filter { $0.instrumental != true }.sorted { a, b in
                    let da = abs((a.duration ?? 0) - song.duration), db = abs((b.duration ?? 0) - song.duration)
                    if (a.syncedLyrics != nil) != (b.syncedLyrics != nil) { return a.syncedLyrics != nil }
                    return da < db
                }
                if let top = scored.first, song.duration == 0 || abs((top.duration ?? song.duration) - song.duration) < 12 { best = top }
            }
        }
        let text = best?.syncedLyrics?.nilIfBlank ?? best?.plainLyrics?.nilIfBlank
        if let text {
            try? text.write(to: dir.appendingPathComponent(key(song) + ".lrc"), atomically: true, encoding: .utf8)
        } else {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(key(song) + ".none").path, contents: Data())
        }
        return text
    }

    /// "Song (feat. X) - Live" -> "Song - Live" style cleanup that LRCLIB matches better.
    private static func clean(_ t: String) -> String {
        t.replacingOccurrences(of: #"\s*[\(\[](feat|ft|with)\.?[^\)\]]*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
         .replacingOccurrences(of: #"\s*[\(\[](official|lyric|audio|video|hd|hq)[^\)\]]*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
         .trimmingCharacters(in: .whitespaces)
    }

    private static func get<T: Decodable>(_ url: URL?) async -> T? {
        guard let url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("DaBarre/1.0 (https://github.com/Frenchbear1/Da-Barre)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

private extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}
