import Foundation

/// Finds lyrics for songs that have none of their own, trying hard before giving up:
///   1. LRCLIB exact match (title, artist, album, length), then without album/length
///   2. LRCLIB search with cleaned-up titles ("I Surrender - Live" -> "I Surrender") and each artist
///   3. LRCLIB free-text search ("title artist")
///   4. lyrics.ovh (plain words)
/// Synced (time-stamped) results with a matching length win; plain words are the fallback.
/// Results and misses are cached on disk, so each song is looked up once (misses retried after a week).
public enum OnlineLyrics {
    public struct Found: Sendable { public var text: String; public var source: String }

    static let dir: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lyrics", isDirectory: true)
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

    static func key(_ song: Song) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in "\(song.title.lowercased())|\(song.displayArtist.lowercased())".utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 36)
    }

    /// Cached result; `.some(nil)` when we already know there are none.
    public static func cached(for song: Song) -> Found?? {
        let k = key(song)
        if let t = try? String(contentsOf: dir.appendingPathComponent(k + ".lrc"), encoding: .utf8) {
            let src = (try? String(contentsOf: dir.appendingPathComponent(k + ".src"), encoding: .utf8)) ?? "LRCLIB"
            return .some(Found(text: t, source: src))
        }
        let miss = dir.appendingPathComponent(k + ".none")
        if let d = (try? miss.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           Date().timeIntervalSince(d) < 7 * 86_400 { return .some(nil) }
        return nil
    }

    public static func store(_ found: Found?, for song: Song) {
        let k = key(song)
        if let found {
            try? found.text.write(to: dir.appendingPathComponent(k + ".lrc"), atomically: true, encoding: .utf8)
            try? found.source.write(to: dir.appendingPathComponent(k + ".src"), atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(k + ".none"))
        } else {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(k + ".none").path, contents: Data())
        }
    }

    /// Listened-to (timed by on-device recognition) already, with the current method.
    public static func listened(_ song: Song) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(key(song) + ".heard2").path) }
    public static func markListened(_ song: Song) { FileManager.default.createFile(atPath: dir.appendingPathComponent(key(song) + ".heard2").path, contents: Data()) }
    /// The online words kept for timing by listening (what's shown may be replaced by the timed version).
    public static func reference(for song: Song) -> String? { try? String(contentsOf: dir.appendingPathComponent(key(song) + ".ref"), encoding: .utf8) }
    public static func storeReference(_ text: String, for song: Song) { try? text.write(to: dir.appendingPathComponent(key(song) + ".ref"), atomically: true, encoding: .utf8) }

    /// Searches every source (no cache read/write; LibraryStore does that).
    public static func search(for song: Song) async -> Found? {
        let titles = titleVariants(song.title)
        let artists = artistVariants(song.displayArtist)
        guard let mainTitle = titles.first else { return nil }
        let mainArtist = artists.first ?? ""
        var hits: [Hit] = []

        // 1. Exact lookups.
        for (album, length) in [(song.album, true), ("", true), ("", false)] {
            var q = URLComponents(string: "https://lrclib.net/api/get")!
            q.queryItems = [.init(name: "track_name", value: mainTitle), .init(name: "artist_name", value: mainArtist)]
            if !album.isEmpty && !song.albumIsGuess { q.queryItems?.append(.init(name: "album_name", value: album)) }
            else if !album.isEmpty { continue }
            if length && song.duration > 0 { q.queryItems?.append(.init(name: "duration", value: String(Int(song.duration.rounded())))) }
            if let h: Hit = await get(q.url) { hits.append(h); if good(h, song, synced: true) { break } }
        }
        if let best = pick(hits, song, needSynced: true) { return best }

        // 2. Searches with every title/artist variant.
        searchLoop: for t in titles {
            for a in artists.isEmpty ? [""] : artists {
                var s = URLComponents(string: "https://lrclib.net/api/search")!
                s.queryItems = [.init(name: "track_name", value: t)]
                if !a.isEmpty { s.queryItems?.append(.init(name: "artist_name", value: a)) }
                if let found: [Hit] = await get(s.url) { hits += found }
                if pick(hits, song, needSynced: true) != nil { break searchLoop }
            }
        }
        if let best = pick(hits, song, needSynced: true) { return best }

        // 3. Free text.
        var f = URLComponents(string: "https://lrclib.net/api/search")!
        f.queryItems = [.init(name: "q", value: "\(mainTitle) \(mainArtist)")]
        if let found: [Hit] = await get(f.url) {
            hits += found.filter { h in artists.isEmpty || artists.contains { a in TextNormalizer.norm(h.artistName ?? "").contains(TextNormalizer.norm(a)) } }
        }
        if let best = pick(hits, song, needSynced: true) ?? pick(hits, song, needSynced: false) { return best }

        // 4. lyrics.ovh (plain words).
        for a in artists.prefix(2) {
            for t in titles.prefix(2) {
                let path = "https://api.lyrics.ovh/v1/\(a.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? a)/\(t.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? t)"
                struct Ovh: Decodable { let lyrics: String? }
                if let o: Ovh = await get(URL(string: path)), let w = o.lyrics {
                    let text = w.replacingOccurrences(of: #"^Paroles de la chanson.*\n"#, with: "", options: .regularExpression)
                        .replacingOccurrences(of: "\r", with: "")
                        .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.count > 40 { return Found(text: text, source: "lyrics.ovh") }
                }
            }
        }
        return nil
    }

    private static func good(_ h: Hit, _ song: Song, synced: Bool) -> Bool {
        guard h.instrumental != true else { return false }
        if synced {
            guard h.syncedLyrics?.nilIfBlank != nil else { return false }
            return song.duration == 0 || h.duration == nil || abs((h.duration ?? 0) - song.duration) < 4
        }
        return h.plainLyrics?.nilIfBlank != nil || h.syncedLyrics?.nilIfBlank != nil
    }

    private static func pick(_ hits: [Hit], _ song: Song, needSynced: Bool) -> Found? {
        let ok = hits.filter { good($0, song, synced: needSynced) }
        let best = ok.min { abs(($0.duration ?? song.duration) - song.duration) < abs(($1.duration ?? song.duration) - song.duration) }
        guard let best else { return nil }
        if needSynced, let s = best.syncedLyrics?.nilIfBlank { return Found(text: s, source: "LRCLIB") }
        // A different-length version: show the words without (wrong) timing.
        if let p = best.plainLyrics?.nilIfBlank { return Found(text: p, source: "LRCLIB") }
        if let s = best.syncedLyrics?.nilIfBlank {
            return Found(text: s.replacingOccurrences(of: #"\[\d+:\d+(\.\d+)?\]\s?"#, with: "", options: .regularExpression), source: "LRCLIB")
        }
        return nil
    }

    /// "I Surrender (feat. X) - Live [Official Audio]" -> ["I Surrender - Live", "I Surrender"]
    static func titleVariants(_ t: String) -> [String] {
        var out: [String] = []
        func add(_ s: String) { let v = s.trimmingCharacters(in: .whitespaces); if !v.isEmpty && !out.contains(v) { out.append(v) } }
        let noFeat = t.replacingOccurrences(of: #"\s*[\(\[](feat|ft|with|prod)\.?[^\)\]]*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s*[\(\[](official|lyric|lyrics|audio|video|visualizer|hd|hq)[^\)\]]*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
        add(noFeat)
        add(noFeat.replacingOccurrences(of: #"\s*[-–]\s*(live|acoustic|remaster(ed)?|radio edit|single version|mono|stereo|version|edit|demo)\b.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
                  .replacingOccurrences(of: #"\s*[\(\[][^\)\]]*(live|acoustic|remaster|version|edit|demo|mix)[^\)\]]*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive]))
        add(noFeat.components(separatedBy: " - ").first ?? noFeat)
        add(t)
        return out
    }

    static func artistVariants(_ a: String) -> [String] {
        let parts = a.components(separatedBy: CharacterSet(charactersIn: ",;&/"))
            .flatMap { $0.components(separatedBy: " feat. ") }.flatMap { $0.components(separatedBy: " ft. ") }
            .flatMap { $0.components(separatedBy: " x ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out: [String] = []
        for p in parts where !out.contains(p) { out.append(p) }
        return Array(out.prefix(3))
    }

    private static func get<T: Decodable>(_ url: URL?) async -> T? {
        guard let url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("DaBarre/1.0 ( https://github.com/Frenchbear1/Da-Barre )", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}
