#if os(iOS)
import Foundation
import Compression

/// Spotify's "Download your data" export (the zip, or the folder it unzips to).
/// Listening history becomes play counts, Last played and Recently played; Liked Songs are hearted;
/// playlists are rebuilt from the songs you have. Files Da Barre doesn't use are skipped.
/// The history is kept in a small file so songs added later get their plays on the next scan.
public struct SpotifyData: Codable, Sendable {
    public struct Play: Codable, Sendable { public var title: String; public var artist: String; public var count: Int; public var ms: Double; public var last: Date? }
    public var plays: [String: Play] = [:]
    /// How many of each song's plays are already in Da Barre's counts (re-importing never doubles up).
    public var applied: [String: Int] = [:]
    /// Listening time per artist (ms), keyed by normalized name.
    public var artistMs: [String: Double] = [:]
    public var streams = 0
    public var ms: Double = 0
    public var importedAt: Date?
    public var taste: String?

    static var url: URL { AppGroup.libraryURL.deletingLastPathComponent().appendingPathComponent("spotify-data.json") }
    public static func load() -> SpotifyData? { JSONFile.read(SpotifyData.self, from: url) }
    func save() { if let d = try? JSONFile.encoder.encode(self) { try? d.write(to: Self.url, options: .atomic) } }
}

public enum SpotifyDataImporter {
    public struct Result: Sendable {
        public var streams = 0, songsWithPlays = 0, plays = 0, liked = 0, playlists = 0, playlistSongs = 0, missing = 0
        /// Totals, whether or not they changed anything this time (re-imports change nothing new).
        public var historySongs = 0, historyFound = 0, likedTotal = 0, likedFound = 0, playlistTotal = 0
        public var used: [String] = [], skipped: [String] = []
        public var notFoundLiked: [String] = []
        public var summary: String {
            var parts: [String] = []
            if streams > 0 { parts.append("\(historyFound.formatted()) of \(historySongs.formatted()) played songs found") }
            if likedTotal > 0 { parts.append("\(likedFound.formatted()) of \(likedTotal.formatted()) liked songs found") }
            if playlists > 0 { parts.append("\(playlists) playlist\(playlists == 1 ? "" : "s")") }
            if !skipped.isEmpty { parts.append("skipped \(skipped.count) file\(skipped.count == 1 ? "" : "s") Da Barre doesn't use") }
            return parts.isEmpty ? "Nothing Da Barre uses was in there" : parts.joined(separator: " · ")
        }
    }
    public enum Failure: LocalizedError { case unreadable
        public var errorDescription: String? { "That isn't a Spotify data export (zip or folder)." }
    }

    struct Track: Sendable { var title: String; var artist: String }
    struct Parsed: Sendable {
        var data = SpotifyData()
        var liked: [Track] = []
        var playlists: [(name: String, tracks: [Track])] = []
        var used: [String] = [], skipped: [String] = []
    }

    static func key(_ title: String, _ artist: String) -> String { ShareImporter.fingerprint(title, artist) }

    // MARK: Reading

    /// Every .json file in the zip or folder, by file name.
    static func jsonFiles(_ url: URL) throws -> [(String, Data)] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { throw Failure.unreadable }
        if isDir.boolValue {
            var out: [(String, Data)] = []
            let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
            while let f = e?.nextObject() as? URL {
                if f.pathExtension.lowercased() == "json", let d = try? Data(contentsOf: f) { out.append((f.lastPathComponent, d)) }
            }
            return out
        }
        if url.pathExtension.lowercased() == "json" { return [(url.lastPathComponent, try Data(contentsOf: url))] }
        return try unzipJSON(try Data(contentsOf: url, options: .mappedIfSafe))
    }

    /// Small ZIP reader for stored and deflated entries (Spotify's zip is deflated).
    static func unzipJSON(_ d: Data) throws -> [(String, Data)] {
        let b = [UInt8](d)
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard b.count > 22 else { throw Failure.unreadable }
        var eocd = -1
        var i = b.count - 22
        while i >= max(0, b.count - 70_000) { if u32(i) == 0x06054b50 { eocd = i; break }; i -= 1 }
        guard eocd >= 0 else { throw Failure.unreadable }
        let count = u16(eocd + 10)
        var q = u32(eocd + 16)
        var out: [(String, Data)] = []
        for _ in 0..<count {
            guard q + 46 <= b.count, u32(q) == 0x02014b50 else { break }
            let method = u16(q + 10), csize = u32(q + 20), usize = u32(q + 24)
            let nl = u16(q + 28), xl = u16(q + 30), cl = u16(q + 32), lho = u32(q + 42)
            let name = String(decoding: b[(q + 46)..<(q + 46 + nl)], as: UTF8.self)
            q += 46 + nl + xl + cl
            let file = (name as NSString).lastPathComponent
            guard file.lowercased().hasSuffix(".json"), !name.hasPrefix("__MACOSX"), !file.hasPrefix("._") else { continue }
            guard lho + 30 <= b.count, u32(lho) == 0x04034b50 else { continue }
            let start = lho + 30 + u16(lho + 26) + u16(lho + 28)
            guard start + csize <= b.count else { continue }
            let raw = Data(b[start..<(start + csize)])
            if method == 0 { out.append((file, raw)) }
            else if method == 8, let x = inflate(raw, size: usize) { out.append((file, x)) }
        }
        return out
    }

    static func inflate(_ src: Data, size: Int) -> Data? {
        guard size > 0 else { return Data() }
        var dst = Data(count: size)
        let n = dst.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
            src.withUnsafeBytes { (s: UnsafeRawBufferPointer) in
                compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, size,
                                          s.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n == size ? dst : nil
    }

    static func parse(_ files: [(String, Data)]) -> Parsed {
        var p = Parsed()
        let fmt = DateFormatter(); fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.timeZone = TimeZone(identifier: "UTC"); fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let iso = ISO8601DateFormatter()
        func stream(_ t: String?, _ a: String?, _ ms: Double, _ when: Date?) {
            guard let t, let a, !t.isEmpty, !a.isEmpty else { return }
            p.data.streams += 1; p.data.ms += ms
            let k = key(t, a)
            var x = p.data.plays[k] ?? SpotifyData.Play(title: t, artist: a, count: 0, ms: 0, last: nil)
            x.ms += ms
            if ms >= 30_000 { x.count += 1 }
            if let when, when > (x.last ?? .distantPast) { x.last = when }
            p.data.plays[k] = x
            p.data.artistMs[TextNormalizer.norm(a), default: 0] += ms
        }
        for (name, data) in files {
            guard let json = try? JSONSerialization.jsonObject(with: data) else { p.skipped.append(name); continue }
            let lower = name.lowercased()
            if lower.hasPrefix("streaminghistory_music"), let rows = json as? [[String: Any]] {
                for r in rows { stream(r["trackName"] as? String, r["artistName"] as? String, (r["msPlayed"] as? NSNumber)?.doubleValue ?? 0, (r["endTime"] as? String).flatMap(fmt.date(from:))) }
            } else if lower.hasPrefix("streaming_history_audio") || lower.hasPrefix("endsong"), let rows = json as? [[String: Any]] {
                for r in rows { stream(r["master_metadata_track_name"] as? String, r["master_metadata_album_artist_name"] as? String, (r["ms_played"] as? NSNumber)?.doubleValue ?? 0, (r["ts"] as? String).flatMap(iso.date(from:))) }
            } else if lower == "yourlibrary.json", let o = json as? [String: Any], let tracks = o["tracks"] as? [[String: Any]] {
                p.liked = tracks.compactMap { t in (t["track"] as? String).map { Track(title: $0, artist: t["artist"] as? String ?? "") } }
            } else if lower.hasPrefix("playlist"), lower.hasSuffix(".json"), let o = json as? [String: Any], let lists = o["playlists"] as? [[String: Any]] {
                for l in lists {
                    let items = (l["items"] as? [[String: Any]] ?? []).compactMap { i -> Track? in
                        guard let t = i["track"] as? [String: Any], let n = t["trackName"] as? String else { return nil }
                        return Track(title: n, artist: t["artistName"] as? String ?? "")
                    }
                    if let n = l["name"] as? String, !items.isEmpty { p.playlists.append((n, items)) }
                }
            } else if lower == "tasteprofile.json", let o = json as? [String: Any], let tp = o["tasteProfile"] as? [String: Any], let s = tp["musicalIdentity"] as? String {
                p.data.taste = s.replacingOccurrences(of: "**", with: "")
            } else { p.skipped.append(name); continue }
            p.used.append(name)
        }
        return p
    }

    // MARK: Applying

    /// Reads the export off the main thread, then applies it to the library.
    @MainActor
    public static func importData(from url: URL, into library: LibraryStore) async throws -> Result {
        let parsed = try await Task.detached(priority: .userInitiated) { () throws -> Parsed in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return parse(try jsonFiles(url))
        }.value
        guard !parsed.used.isEmpty else { throw Failure.unreadable }

        var res = Result(streams: parsed.data.streams, used: parsed.used, skipped: parsed.skipped)
        // merge with an earlier import (same export again doesn't double up)
        var store = SpotifyData.load() ?? SpotifyData()
        for (k, x) in parsed.data.plays {
            if var y = store.plays[k] {
                y.count = max(y.count, x.count); y.ms = max(y.ms, x.ms)
                if let l = x.last, l > (y.last ?? .distantPast) { y.last = l }
                store.plays[k] = y
            } else { store.plays[k] = x }
        }
        for (k, v) in parsed.data.artistMs { store.artistMs[k] = max(store.artistMs[k] ?? 0, v) }
        store.streams = max(store.streams, parsed.data.streams); store.ms = max(store.ms, parsed.data.ms)
        if let t = parsed.data.taste { store.taste = t }
        store.importedAt = Date()

        let idx = index(library)
        let (songs, plays, found) = apply(&store, to: library, idx: idx)
        res.songsWithPlays = songs; res.plays = plays
        res.historySongs = parsed.data.plays.count; res.historyFound = found
        store.save()

        library.mutate { db in
            res.likedTotal = parsed.liked.count
            // Spotify lists Liked Songs newest first: keep that order in Da Barre's Liked Songs
            let base = Date()
            for (i, t) in parsed.liked.enumerated() {
                guard let id = idx.find(t.title, t.artist) else { res.notFoundLiked.append("\(t.title) — \(t.artist)"); continue }
                res.likedFound += 1
                if db.liked[id] == nil { db.liked[id] = base.addingTimeInterval(-Double(i)); res.liked += 1 }
            }
            guard !parsed.playlists.isEmpty else { return }
            let folderID = db.folders.values.first { $0.name == "Spotify" && $0.parentID == nil }?.id ?? db.createFolder(named: "Spotify").id
            for (name, tracks) in parsed.playlists {
                let ids = tracks.compactMap { idx.find($0.title, $0.artist) }
                res.playlistTotal += tracks.count
                res.missing += tracks.count - ids.count
                guard !ids.isEmpty else { continue }
                if let existing = db.playlists.values.first(where: { $0.name == name && $0.parentID == folderID }) {
                    res.playlistSongs += db.addSongs(ids, toPlaylist: existing.id)
                } else {
                    let p = db.createPlaylist(named: name, in: folderID, songIDs: ids)
                    res.playlistSongs += p.songIDs.count
                }
                res.playlists += 1
            }
        }
        return res
    }

    /// After a scan: songs that weren't there at import time pick up their Spotify plays.
    @MainActor
    public static func reapply(_ library: LibraryStore) {
        guard var store = SpotifyData.load() else { return }
        let (songs, _, _) = apply(&store, to: library, idx: index(library))
        if songs > 0 { store.save() }
    }

    /// Finds library songs for Spotify's title + artist: exact, then cleaned-up titles ("(Official Video)", "feat."…),
    /// then any credited artist, then the title alone when only one song in the library has it.
    struct Index {
        var byKey: [String: SongID] = [:]
        struct Hit { var id: SongID; var artist: String }
        var byTitle: [String: Hit?] = [:]   // nil value = more than one song has this title
        subscript(_ k: String) -> SongID? { byKey[k] }
        static func titleKeys(_ t: String) -> [String] { Array(Set(OnlineLyrics.titleVariants(t).map { TextNormalizer.norm($0) }.filter { !$0.isEmpty })) }
        static func artistKeys(_ a: String) -> [String] {
            var out = [TextNormalizer.norm(TextNormalizer.primaryArtist(a))]
            for v in OnlineLyrics.artistVariants(a) { let n = TextNormalizer.norm(v); if !n.isEmpty, !out.contains(n) { out.append(n) } }
            return out
        }
        func find(_ title: String, _ artist: String) -> SongID? {
            if let id = byKey[key(title, artist)] { return id }
            let ts = Self.titleKeys(title)
            for t in ts { for a in Self.artistKeys(artist) { if let id = byKey[t + "|" + a] { return id } } }
            // title alone: only if it's unique here and the artists overlap (e.g. "Hillsong Young & Free - Topic"),
            // or the file has no artist tag
            let a = TextNormalizer.norm(TextNormalizer.primaryArtist(artist))
            let first = a.split(separator: " ").first.map(String.init) ?? a
            for t in ts {
                guard let hit = byTitle[t], let h = hit else { continue }
                let fa = h.artist.replacingOccurrences(of: " ", with: ""), sa = a.replacingOccurrences(of: " ", with: "")
                if h.artist.isEmpty || h.artist == "unknown artist" || (first.count >= 3 && h.artist.contains(first)) || (!sa.isEmpty && (fa.contains(sa) || sa.contains(fa))) { return h.id }
            }
            return nil
        }
    }

    @MainActor
    static func index(_ library: LibraryStore) -> Index {
        var idx = Index()
        for s in library.db.songs.values {
            let k = key(s.title, s.displayArtist); if idx.byKey[k] == nil { idx.byKey[k] = s.id }
            let ts = Index.titleKeys(s.title)
            for t in ts {
                for a in Index.artistKeys(s.displayArtist) where idx.byKey[t + "|" + a] == nil { idx.byKey[t + "|" + a] = s.id }
                if let have = idx.byTitle[t] { if have?.id != s.id { idx.byTitle[t] = .some(nil) } }
                else { idx.byTitle[t] = Index.Hit(id: s.id, artist: TextNormalizer.norm(s.artist)) }
            }
        }
        return idx
    }

    @MainActor
    static func apply(_ store: inout SpotifyData, to library: LibraryStore, idx: Index) -> (songs: Int, plays: Int, found: Int) {
        var songs = 0, plays = 0, found = 0
        var touched: [SongID] = []
        var counts: [(SongID, Int, String, Int)] = []
        var lasts: [(SongID, Date)] = []
        for (k, x) in store.plays {
            guard let id = idx.find(x.title, x.artist) else { continue }
            found += 1
            let add = x.count - (store.applied[k] ?? 0)
            if add > 0 { counts.append((id, add, k, x.count)); plays += add; songs += 1 }
            if let l = x.last { lasts.append((id, l)) }
        }
        let current = library.db.lastPlayed
        lasts = lasts.filter { $0.1 > (current[$0.0] ?? .distantPast) }
        guard !counts.isEmpty || !lasts.isEmpty else { return (0, 0, found) }
        for c in counts { store.applied[c.2] = c.3 }
        library.mutate { db in
            for (id, add, _, _) in counts { db.playCounts[id, default: 0] += add }
            for (id, l) in lasts { db.lastPlayed[id] = l; touched.append(id) }
            if !touched.isEmpty {
                let all = Array(Set(db.history + touched)).filter { db.songs[$0] != nil }
                db.history = Array(all.sorted { (db.lastPlayed[$0] ?? .distantPast) > (db.lastPlayed[$1] ?? .distantPast) }.prefix(300))
            }
        }
        return (songs, plays, found)
    }
}
#endif
