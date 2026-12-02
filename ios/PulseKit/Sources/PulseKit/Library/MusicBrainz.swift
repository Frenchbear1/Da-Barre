import Foundation

/// MusicBrainz (https://musicbrainz.org/ws/2/) for song info, Cover Art Archive for covers.
/// Follows MusicBrainz's rules: fmt=json, a descriptive User-Agent, at most one request a second.
public actor MusicBrainz {
    public static let shared = MusicBrainz()
    public static let userAgent = "DaBarre/1.0 ( https://github.com/Frenchbear1/Da-Barre )"

    public struct Match: Sendable, Equatable {
        public var recordingID: String
        public var title: String
        public var artist: String
        public var artistID: String?
        public var album: String?
        public var releaseID: String?
        public var releaseGroupID: String?
        public var year: Int
        public var genres: [String]
    }

    private var nextSlot = Date.distantPast

    /// Waits for the next 1-per-second slot. The slot is claimed before sleeping, so overlapping
    /// callers line up instead of firing together.
    private func takeSlot() async {
        let slot = max(Date(), nextSlot)
        nextSlot = slot.addingTimeInterval(1.05)
        let wait = slot.timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    private func get(_ path: String, _ items: [URLQueryItem]) async -> [String: Any]? {
        var c = URLComponents(string: "https://musicbrainz.org/ws/2/" + path)!
        c.queryItems = items + [.init(name: "fmt", value: "json")]
        guard let url = c.url else { return nil }
        for attempt in 0..<2 {
            await takeSlot()
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return nil }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 503 && attempt == 0 { nextSlot = Date().addingTimeInterval(2); continue }   // asked to slow down
            guard code == 200 else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        return nil
    }

    private static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: " ").replacingOccurrences(of: "\"", with: " ") + "\""
    }

    /// Finds the recording; prefers official albums/singles, the closest length, the earliest release.
    public func lookup(title: String, artist: String, album: String?, duration: Double) async -> Match? {
        guard !title.isEmpty else { return nil }
        var query = "recording:\(Self.q(title))"
        if !artist.isEmpty { query += " AND artist:\(Self.q(artist))" }
        var tries = [query]
        if let album, !album.isEmpty { tries.insert(query + " AND release:\(Self.q(album))", at: 0) }
        for qs in tries {
            guard let j = await get("recording/", [.init(name: "query", value: qs), .init(name: "limit", value: "8")]),
                  let recs = j["recordings"] as? [[String: Any]], !recs.isEmpty else { continue }
            let scored = recs.compactMap { r -> (Double, [String: Any])? in
                let score = Double((r["score"] as? Int) ?? 0)
                guard score >= 80 else { return nil }
                var s = score
                if duration > 0, let len = r["length"] as? Double { s -= min(40, abs(len / 1000 - duration)) }
                return (s, r)
            }.sorted { $0.0 > $1.0 }
            guard let rec = scored.first?.1, let id = rec["id"] as? String else { continue }
            let credit = (rec["artist-credit"] as? [[String: Any]])?.first
            let artistObj = credit?["artist"] as? [String: Any]
            let releases = (rec["releases"] as? [[String: Any]]) ?? []
            func rank(_ r: [String: Any]) -> (Int, String) {
                let group = r["release-group"] as? [String: Any]
                let type = (group?["primary-type"] as? String) ?? ""
                let secondary = (group?["secondary-types"] as? [String]) ?? []
                var p = 0
                if (r["status"] as? String) != "Official" { p += 4 }
                if type != "Album" && type != "Single" && type != "EP" { p += 2 }
                if secondary.contains("Compilation") { p += 3 }
                if let album, !album.isEmpty, TextNormalizer.norm((r["title"] as? String) ?? "") == TextNormalizer.norm(album) { p -= 6 }
                return (p, (r["date"] as? String) ?? "9999")
            }
            let best = releases.min { rank($0) < rank($1) }
            let year = Int(((best?["date"] as? String) ?? "").prefix(4)) ?? 0
            let tags = ((rec["tags"] as? [[String: Any]]) ?? []).sorted { (($0["count"] as? Int) ?? 0) > (($1["count"] as? Int) ?? 0) }
                .compactMap { $0["name"] as? String }
            return Match(recordingID: id, title: (rec["title"] as? String) ?? title,
                         artist: (credit?["name"] as? String) ?? artist, artistID: artistObj?["id"] as? String,
                         album: best?["title"] as? String, releaseID: best?["id"] as? String,
                         releaseGroupID: (best?["release-group"] as? [String: Any])?["id"] as? String,
                         year: year, genres: Self.genreNames(tags))
        }
        return nil
    }

    /// The artist's genres (MusicBrainz's curated list), most voted first.
    public func artistGenres(_ artistID: String) async -> [String] {
        guard let j = await get("artist/\(artistID)", [.init(name: "inc", value: "genres")]) else { return [] }
        let g = ((j["genres"] as? [[String: Any]]) ?? []).sorted { (($0["count"] as? Int) ?? 0) > (($1["count"] as? Int) ?? 0) }
        return g.compactMap { ($0["name"] as? String)?.capitalized }
    }

    /// Front cover from the Cover Art Archive (release first, then its release group).
    public nonisolated func cover(releaseID: String?, releaseGroupID: String?) async -> Data? {
        var urls: [URL] = []
        if let r = releaseID { urls.append(URL(string: "https://coverartarchive.org/release/\(r)/front")!) }
        if let g = releaseGroupID { urls.append(URL(string: "https://coverartarchive.org/release-group/\(g)/front")!) }
        for u in urls {
            var req = URLRequest(url: u, timeoutInterval: 25)
            req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 1000 { return data }
        }
        return nil
    }

    /// Keeps tags that read like genres ("worship", "pop rock"), not "seen live" or "2014".
    private static func genreNames(_ tags: [String]) -> [String] {
        let junk = ["seen live", "favorite", "favourite", "awesome", "love", "male vocalists", "female vocalists", "american", "british"]
        return tags.filter { t in t.count > 2 && t.rangeOfCharacter(from: .decimalDigits) == nil && !junk.contains(t.lowercased()) }
            .prefix(3).map { $0.capitalized }
    }
}
