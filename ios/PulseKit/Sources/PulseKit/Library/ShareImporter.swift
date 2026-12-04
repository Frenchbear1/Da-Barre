#if os(iOS)
import Foundation

/// Reads a Da Barre share (.zip or folder made by "Share playlists" / "Send to phone" on Windows or the web app):
/// manifest.json (playlists, folders, likes, lyrics, song info) plus the song files.
/// Songs you already have are matched by title, artist and length instead of being copied twice.
public enum ShareImporter {
    public struct Result: Sendable {
        public var playlists = 0; public var added = 0; public var matched = 0; public var missing = 0
        /// Sound settings that came with the share (the app applies them).
        public var settings: SoundSettings?
    }
    /// EQ, crossfade, speed… from the PC.
    public struct SoundSettings: Codable, Sendable {
        public var speed: Double?; public var keepPitch: Bool?; public var crossfade: Double?; public var fadePause: Bool?
        public var leveler: Bool?; public var eqOn: Bool?; public var eq: [Double]?; public var preamp: Double?; public var eqPreset: String?
    }
    public enum Failure: LocalizedError {
        case notShare
        public var errorDescription: String? { "That isn't a Da Barre share file." }
    }

    struct Manifest: Decodable {
        struct PL: Decodable { var name: String; var desc: String?; var path: [String]?; var cover: String?; var tracks: [String] }
        struct Folder: Decodable { var name: String; var path: [String]?; var cover: String? }
        struct Track: Decodable {
            var title: String?; var artist: String?; var album: String?; var duration: Double?
            var liked: Double?; var lyrics: String?; var file: String?; var url: String?
            var cover: String?; var plays: Int?; var last: Double?
        }
        var folders: [Folder]?
        var playlists: [PL]
        var tracks: [String: Track]
        var settings: SoundSettings?
    }

    /// Minimal ZIP reader for "stored" (uncompressed) entries, streaming from disk.
    struct Zip {
        struct Entry { var offset: UInt64; var size: UInt64 }
        let handle: FileHandle
        var entries: [String: Entry] = [:]

        init(_ url: URL) throws {
            handle = try FileHandle(forReadingFrom: url)
            let total = try handle.seekToEnd()
            let tailLen = min(total, 70_000)
            try handle.seek(toOffset: total - tailLen)
            let tail = handle.readData(ofLength: Int(tailLen))
            var p = tail.count - 22
            while p >= 0 && tail.u32(p) != 0x06054b50 { p -= 1 }
            guard p >= 0 else { throw Failure.notShare }
            let count = Int(tail.u16(p + 10)), dsize = Int(tail.u32(p + 12)), doff = UInt64(tail.u32(p + 16))
            try handle.seek(toOffset: doff)
            let d = handle.readData(ofLength: dsize)
            var q = 0
            for _ in 0..<count {
                guard q + 46 <= d.count, d.u32(q) == 0x02014b50 else { break }
                let size = UInt64(d.u32(q + 20)), nl = Int(d.u16(q + 28)), xl = Int(d.u16(q + 30)), cl = Int(d.u16(q + 32))
                let lho = UInt64(d.u32(q + 42))
                let name = String(decoding: d.subdata(in: (q + 46)..<(q + 46 + nl)), as: UTF8.self)
                entries[name] = Entry(offset: lho, size: size)
                q += 46 + nl + xl + cl
            }
        }

        private func dataStart(_ e: Entry) throws -> UInt64 {
            try handle.seek(toOffset: e.offset)
            let h = handle.readData(ofLength: 30)
            guard h.count == 30, h.u32(0) == 0x04034b50 else { throw Failure.notShare }
            return e.offset + 30 + UInt64(h.u16(26)) + UInt64(h.u16(28))
        }

        func data(_ name: String) throws -> Data? {
            guard let e = entries[name] else { return nil }
            try handle.seek(toOffset: try dataStart(e))
            return handle.readData(ofLength: Int(e.size))
        }

        func extract(_ name: String, to dest: URL) throws {
            guard let e = entries[name] else { return }
            try handle.seek(toOffset: try dataStart(e))
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            let out = try FileHandle(forWritingTo: dest)
            defer { try? out.close() }
            var left = e.size
            while left > 0 {
                let chunk = handle.readData(ofLength: Int(min(left, 4 << 20)))
                if chunk.isEmpty { break }
                out.write(chunk); left -= UInt64(chunk.count)
            }
        }
    }

    /// A share is either one .zip or a plain folder (manifest.json + audio/…), e.g. dropped in with
    /// Apple Devices or downloaded song by song over Wi-Fi.
    enum Source {
        case zip(Zip)
        case folder(URL, move: Bool)

        init(_ url: URL, move: Bool) throws {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                self = .folder(url, move: move)
            } else { self = .zip(try Zip(url)) }
        }

        func data(_ name: String) throws -> Data? {
            switch self {
            case .zip(let z): return try z.data(name)
            case .folder(let u, _): return try? Data(contentsOf: u.appendingPathComponent(name))
            }
        }
        func has(_ name: String) -> Bool {
            switch self {
            case .zip(let z): return z.entries[name] != nil
            case .folder(let u, _): return FileManager.default.fileExists(atPath: u.appendingPathComponent(name).path)
            }
        }
        func extract(_ name: String, to dest: URL) throws {
            switch self {
            case .zip(let z): try z.extract(name, to: dest)
            case .folder(let u, let move):
                let src = u.appendingPathComponent(name)
                if move, (try? FileManager.default.moveItem(at: src, to: dest)) != nil { return }
                try FileManager.default.copyItem(at: src, to: dest)
            }
        }
    }

    /// True for a Da Barre share (.zip or folder with a manifest), e.g. one copied in over the cable.
    public static func isShare(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            guard let d = try? Data(contentsOf: url.appendingPathComponent("manifest.json")) else { return false }
            return (try? JSONDecoder().decode(Manifest.self, from: d)) != nil
        }
        guard url.pathExtension.lowercased() == "zip", let z = try? Zip(url) else { return false }
        return z.entries["manifest.json"] != nil
    }

    static func fingerprint(_ title: String, _ artist: String) -> String {
        TextNormalizer.norm(OnlineLyrics.titleVariants(title).last ?? title) + "|" + TextNormalizer.norm(TextNormalizer.primaryArtist(artist))
    }

    static func safe(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
        let t = s.components(separatedBy: bad).joined().trimmingCharacters(in: .whitespaces)
        return String((t.isEmpty ? "Untitled" : t).prefix(70))
    }
}

extension LibraryStore {
    /// Imports a share: copies new songs into "From your PC", recreates playlists and folders,
    /// applies likes and lyrics.
    /// Which songs of a share this device doesn't have yet: [manifest key: file path in the share].
    /// Used over Wi-Fi so only those are downloaded.
    public func missingShareFiles(_ manifest: Data) -> [String: String]? {
        guard let m = try? JSONDecoder().decode(ShareImporter.Manifest.self, from: manifest) else { return nil }
        var idx: [String: [Song]] = [:]
        for s in db.songs.values { idx[ShareImporter.fingerprint(s.title, s.displayArtist), default: []].append(s) }
        var out: [String: String] = [:]
        for (key, t) in m.tracks {
            guard let file = t.file else { continue }
            let cands = idx[ShareImporter.fingerprint(t.title ?? "", t.artist ?? "")] ?? []
            let d = t.duration ?? 0
            let have = cands.contains { d == 0 || abs($0.duration - d) < 6 }
            if !have { out[key] = file }
        }
        // Covers of playlists, folders and the new songs come too.
        for p in m.playlists { if let c = p.cover, !c.hasPrefix("data:") { out["cover:" + c] = c } }
        for f in m.folders ?? [] { if let c = f.cover, !c.hasPrefix("data:") { out["cover:" + c] = c } }
        for (key, t) in m.tracks where out[key] != nil { if let c = t.cover, !c.hasPrefix("data:") { out["cover:" + c] = c } }
        return out
    }

    /// `move`: files in a share folder may be moved instead of copied (the folder is deleted afterwards).
    public func importShare(_ zipURL: URL, move: Bool = false, progress: ((String) -> Void)? = nil) async throws -> ShareImporter.Result {
        let scoped = zipURL.startAccessingSecurityScopedResource()
        defer { if scoped { zipURL.stopAccessingSecurityScopedResource() } }
        let zip = try ShareImporter.Source(zipURL, move: move)
        guard let mdata = try zip.data("manifest.json"),
              let m = try? JSONDecoder().decode(ShareImporter.Manifest.self, from: mdata) else { throw ShareImporter.Failure.notShare }
        var result = ShareImporter.Result()

        // Songs that are the share's own files (if a scan picked them up) don't count as "already have".
        let sharePath = zipURL.standardizedFileURL.path + "/"
        func index() -> [String: [Song]] {
            var idx: [String: [Song]] = [:]
            for s in db.songs.values {
                if let f = fileURL(for: s), f.standardizedFileURL.path.hasPrefix(sharePath) { continue }
                idx[ShareImporter.fingerprint(s.title, s.displayArtist), default: []].append(s)
            }
            return idx
        }
        func find(_ t: ShareImporter.Manifest.Track, in idx: [String: [Song]]) -> Song? {
            let cands = idx[ShareImporter.fingerprint(t.title ?? "", t.artist ?? "")] ?? []
            let d = t.duration ?? 0
            return cands.min { abs($0.duration - d) < abs($1.duration - d) }.flatMap { d == 0 || abs($0.duration - d) < 6 ? $0 : nil }
        }

        // 1. Copy the songs we don't have yet, tidied into On My iPhone › Da Barre › Music › Artist › Album.
        //    (Kept on this iPhone: files there are always ready to play and never removed to save space.)
        var idx = index()
        let targetRoot = LibraryRoot.documentsID
        let music = Self.documentsURL.appendingPathComponent("Music", isDirectory: true)
        // Keep the share's description too: Da Barre › Imports.
        let imports = Self.documentsURL.appendingPathComponent("Imports", isDirectory: true)
        try? FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day()) + " " + ShareImporter.safe(m.playlists.count == 1 ? m.playlists[0].name : m.playlists.isEmpty ? "songs" : "\(m.playlists.count) playlists")
        try? mdata.write(to: imports.appendingPathComponent(stamp + ".json"))
        var copied = 0
        for (n, (_, t)) in m.tracks.sorted(by: { $0.key < $1.key }).enumerated() {
            guard let file = t.file, zip.has(file), find(t, in: idx) == nil else { continue }
            progress?("Copying songs… \(n + 1) of \(m.tracks.count)")
            let ext = (file as NSString).pathExtension.isEmpty ? "mp3" : (file as NSString).pathExtension
            let artist = ShareImporter.safe(TextNormalizer.primaryArtist(t.artist ?? "").isEmpty ? "Unknown Artist" : TextNormalizer.primaryArtist(t.artist ?? ""))
            let album = ShareImporter.safe((t.album ?? "").isEmpty ? "Singles" : t.album!)
            let folder = music.appendingPathComponent(artist, isDirectory: true).appendingPathComponent(album, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = ShareImporter.safe(t.title ?? "Song")
            var dest = folder.appendingPathComponent(name + "." + ext)
            var k = 2
            while FileManager.default.fileExists(atPath: dest.path) { dest = folder.appendingPathComponent("\(name) \(k).\(ext)"); k += 1 }
            try zip.extract(file, to: dest)
            copied += 1
        }
        if copied > 0 {
            progress?("Adding \(copied) songs to your library…")
            while scan != nil { try? await Task.sleep(for: .milliseconds(300)) }   // let a running scan finish first
            await rescan(rootID: targetRoot)
        }
        result.added = copied
        idx = index()

        // 2. Match every song, apply likes and lyrics.
        var ids: [String: SongID] = [:]
        for (key, t) in m.tracks {
            if let s = find(t, in: idx) { ids[key] = s.id } else { result.missing += 1 }
        }
        result.matched = ids.count - copied
        progress?("Making playlists…")
        // Covers come as a file in the share ("covers/x.jpg") or inline (data: URL).
        var stored: [String: (key: String, info: ArtworkInfo)] = [:]
        func cover(_ ref: String?) -> (key: String, info: ArtworkInfo)? {
            guard let ref, !ref.isEmpty else { return nil }
            if let hit = stored[ref] { return hit }
            var data: Data?
            if ref.hasPrefix("data:"), let comma = ref.firstIndex(of: ",") { data = Data(base64Encoded: String(ref[ref.index(after: comma)...])) }
            else { data = try? zip.data(ref) }
            guard let data, let s = artwork.store(data) else { return nil }
            stored[ref] = s
            return s
        }
        var covers: [String: (key: String, info: ArtworkInfo)] = [:]
        for pl in m.playlists { if let c = cover(pl.cover) { covers[pl.name + "|" + (pl.path ?? []).joined(separator: "/")] = c } }
        var folderCovers: [String: (key: String, info: ArtworkInfo)] = [:]
        for f in m.folders ?? [] { if let c = cover(f.cover) { folderCovers[((f.path ?? []) + [f.name]).joined(separator: "/")] = c } }
        var songCovers: [SongID: (key: String, info: ArtworkInfo)] = [:]
        // Songs without a cover (or whose cover file went missing) get the share's.
        for (key, t) in m.tracks {
            guard let id = ids[key] else { continue }
            let k = db.songs[id]?.artworkKey
            if k == nil || !artwork.exists(k!), let c = cover(t.cover) { songCovers[id] = c }
        }
        mutate(reindex: true) { db in
            for (key, t) in m.tracks {
                guard let id = ids[key] else { continue }
                if let l = t.liked, db.liked[id] == nil { db.liked[id] = l > 0 ? Date(timeIntervalSince1970: l / 1000) : Date() }
                if let lyr = t.lyrics, !lyr.isEmpty, db.lyrics[id] == nil { db.lyrics[id] = lyr }
                if let p = t.plays, p > (db.playCounts[id] ?? 0) { db.playCounts[id] = p }
                if let l = t.last, l > 0 {
                    let d = Date(timeIntervalSince1970: l / 1000)
                    if (db.lastPlayed[id] ?? .distantPast) < d { db.lastPlayed[id] = d }
                }
                if let c = songCovers[id] { db.artwork[c.key] = c.info; db.songs[id]?.artworkKey = c.key }
            }
            // Folders (including empty ones and their covers), outermost first.
            func folderID(_ path: [String]) -> String? {
                var parent: String?
                for name in path {
                    if let f = db.folders.values.first(where: { $0.name == name && $0.parentID == parent }) { parent = f.id }
                    else { parent = db.createFolder(named: name, in: parent).id }
                }
                return parent
            }
            for f in (m.folders ?? []).sorted(by: { ($0.path ?? []).count < ($1.path ?? []).count }) {
                let full = (f.path ?? []) + [f.name]
                if let id = folderID(full), let c = folderCovers[full.joined(separator: "/")],
                   db.folders[id]?.artworkKey.map({ !artwork.exists($0) }) ?? true {
                    db.artwork[c.key] = c.info
                    db.folders[id]?.artworkKey = c.key
                }
            }
            for pl in m.playlists {
                // Folders: reuse ones with the same name in the same place.
                var parent: String?
                for name in pl.path ?? [] {
                    if let f = db.folders.values.first(where: { $0.name == name && $0.parentID == parent }) { parent = f.id }
                    else { parent = db.createFolder(named: name, in: parent).id }
                }
                let songs = pl.tracks.compactMap { ids[$0] }
                let pid: String
                if let existing = db.playlists.values.first(where: { $0.name == pl.name && $0.parentID == parent }) {
                    pid = existing.id
                    // Keep what's already there (an older share brought in again mustn't undo later edits);
                    // add the share's songs that are missing, in the share's order.
                    let have = Set(existing.songIDs)
                    db.playlists[pid]?.songIDs = existing.songIDs.isEmpty ? songs : existing.songIDs + songs.filter { !have.contains($0) }
                    db.playlists[pid]?.updated = Date()
                } else {
                    pid = db.createPlaylist(named: pl.name, in: parent, songIDs: songs).id
                }
                if let d = pl.desc, !d.isEmpty { db.playlists[pid]?.summary = d }
                if let art = covers[pl.name + "|" + (pl.path ?? []).joined(separator: "/")],
                   db.playlists[pid]?.artworkKey.map({ !artwork.exists($0) }) ?? true {
                    db.artwork[art.key] = art.info
                    db.playlists[pid]?.artworkKey = art.key
                }
            }
        }
        result.playlists = m.playlists.count
        result.settings = m.settings
        return result
    }
}

private extension Data {
    func u16(_ i: Int) -> UInt16 { UInt16(self[startIndex + i]) | UInt16(self[startIndex + i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
}
#endif
