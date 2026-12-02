#if os(iOS)
import Foundation

/// Reads a Da Barre share (.zip made by "Share playlists" / "Send to phone" on Windows or the web app):
/// manifest.json (playlists, folders, likes, lyrics, song info) plus the song files.
/// Songs you already have are matched by title, artist and length instead of being copied twice.
public enum ShareImporter {
    public struct Result: Sendable { public var playlists = 0; public var added = 0; public var matched = 0; public var missing = 0 }
    public enum Failure: LocalizedError {
        case notShare
        public var errorDescription: String? { "That isn't a Da Barre share file." }
    }

    struct Manifest: Decodable {
        struct PL: Decodable { var name: String; var desc: String?; var path: [String]?; var cover: String?; var tracks: [String] }
        struct Track: Decodable {
            var title: String?; var artist: String?; var album: String?; var duration: Double?
            var liked: Double?; var lyrics: String?; var file: String?; var url: String?
        }
        var playlists: [PL]
        var tracks: [String: Track]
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

    /// True for a Da Barre share (.zip with a manifest), e.g. one copied in over the cable.
    public static func isShare(_ url: URL) -> Bool {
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
    public func importShare(_ zipURL: URL, progress: ((String) -> Void)? = nil) async throws -> ShareImporter.Result {
        let scoped = zipURL.startAccessingSecurityScopedResource()
        defer { if scoped { zipURL.stopAccessingSecurityScopedResource() } }
        let zip = try ShareImporter.Zip(zipURL)
        guard let mdata = try zip.data("manifest.json"),
              let m = try? JSONDecoder().decode(ShareImporter.Manifest.self, from: mdata) else { throw ShareImporter.Failure.notShare }
        var result = ShareImporter.Result()

        func index() -> [String: [Song]] {
            var idx: [String: [Song]] = [:]
            for s in db.songs.values { idx[ShareImporter.fingerprint(s.title, s.displayArtist), default: []].append(s) }
            return idx
        }
        func find(_ t: ShareImporter.Manifest.Track, in idx: [String: [Song]]) -> Song? {
            let cands = idx[ShareImporter.fingerprint(t.title ?? "", t.artist ?? "")] ?? []
            let d = t.duration ?? 0
            return cands.min { abs($0.duration - d) < abs($1.duration - d) }.flatMap { d == 0 || abs($0.duration - d) < 6 ? $0 : nil }
        }

        // 1. Copy the songs we don't have yet.
        var idx = index()
        // Into iCloud Drive when it's on, so your iPad gets the songs too.
        let base = Self.iCloudDocumentsURL ?? Self.documentsURL
        let targetRoot = Self.iCloudDocumentsURL != nil ? LibraryRoot.iCloudID : LibraryRoot.documentsID
        let folder = base.appendingPathComponent("From your PC", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var copied = 0
        for (n, (_, t)) in m.tracks.sorted(by: { $0.key < $1.key }).enumerated() {
            guard let file = t.file, find(t, in: idx) == nil else { continue }
            progress?("Copying songs… \(n + 1) of \(m.tracks.count)")
            let ext = (file as NSString).pathExtension.isEmpty ? "mp3" : (file as NSString).pathExtension
            var dest = folder.appendingPathComponent(ShareImporter.safe("\(t.artist ?? "") - \(t.title ?? "Song")") + "." + ext)
            var k = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                dest = folder.appendingPathComponent(ShareImporter.safe("\(t.artist ?? "") - \(t.title ?? "Song") \(k)") + "." + ext); k += 1
            }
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
        var covers: [String: (key: String, info: ArtworkInfo)] = [:]
        for pl in m.playlists {
            if let c = pl.cover, let comma = c.firstIndex(of: ","), let data = Data(base64Encoded: String(c[c.index(after: comma)...])),
               let stored = artwork.store(data) { covers[pl.name + "|" + (pl.path ?? []).joined(separator: "/")] = stored }
        }
        mutate(reindex: true) { db in
            for (key, t) in m.tracks {
                guard let id = ids[key] else { continue }
                if let l = t.liked, db.liked[id] == nil { db.liked[id] = l > 0 ? Date(timeIntervalSince1970: l / 1000) : Date() }
                if let lyr = t.lyrics, !lyr.isEmpty, db.lyrics[id] == nil { db.lyrics[id] = lyr }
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
                    db.playlists[pid]?.songIDs = songs
                    db.playlists[pid]?.updated = Date()
                } else {
                    pid = db.createPlaylist(named: pl.name, in: parent, songIDs: songs).id
                }
                if let d = pl.desc, !d.isEmpty { db.playlists[pid]?.summary = d }
                if let art = covers[pl.name + "|" + (pl.path ?? []).joined(separator: "/")] {
                    db.artwork[art.key] = art.info
                    db.playlists[pid]?.artworkKey = art.key
                }
            }
        }
        result.playlists = m.playlists.count
        return result
    }
}

private extension Data {
    func u16(_ i: Int) -> UInt16 { UInt16(self[startIndex + i]) | UInt16(self[startIndex + i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
}
#endif
