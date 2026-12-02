import Foundation
import UIKit
import PulseKit

/// Free, ad-free music you're allowed to stream:
///  - ccMixter, sorted by the community's ranking (the best-rated tracks first)
///  - Jamendo (via Openverse), filtered by genre *tags*, not words in the title
///  - Internet Archive netlabel albums, filtered by genre *subject*, most downloaded first
struct FreeTrack: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var url: URL
    var cover: URL?
    var license: String
    var genre: String
}

struct FreeAlbum: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var cover: URL?
}

enum FreeGenre: String, CaseIterable, Identifiable {
    case chill, lofi, piano, acoustic, ambient, worship, jazz, classical, cinematic, electronic, indie, folk, pop, rock, hiphop, instrumental
    var id: String { rawValue }
    var label: String {
        switch self { case .lofi: "Lo-fi"; case .hiphop: "Hip-hop"; default: rawValue.capitalized }
    }
    /// ccMixter tags (their genre vocabulary).
    var ccTags: String {
        switch self {
        case .chill: "chill+downtempo"; case .lofi: "lofi"; case .piano: "piano"; case .acoustic: "acoustic"
        case .ambient: "ambient"; case .worship: "spiritual"; case .jazz: "jazz"; case .classical: "classical"
        case .cinematic: "cinematic"; case .electronic: "electronic"; case .indie: "indie"; case .folk: "folk"
        case .pop: "pop"; case .rock: "rock"; case .hiphop: "hip_hop"; case .instrumental: "instrumental"
        }
    }
    /// Openverse/Jamendo tag.
    var tag: String {
        switch self { case .chill: "chillout"; case .lofi: "lofi"; case .hiphop: "hiphop"; case .worship: "christian"; default: rawValue }
    }
    /// Internet Archive subject query.
    var subject: String {
        switch self {
        case .chill: "(chillout OR downtempo OR chill)"; case .lofi: "(lofi OR \"lo-fi\")"; case .hiphop: "(\"hip hop\" OR hiphop)"
        case .worship: "(worship OR christian OR gospel)"; default: rawValue
        }
    }
}

enum FreeMusic {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 40 << 20)
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()

    private static func json(_ url: URL?) async -> Any? {
        guard let url, let (d, r) = try? await session.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }

    /// Songs for a genre (or a search), best first.
    static func songs(genre: FreeGenre?, query: String = "") async -> [FreeTrack] {
        async let cc = ccMixter(genre: genre, query: query)
        async let ov = openverse(genre: genre, query: query)
        let a = await cc, b = await ov
        // Interleave so both sources show, ccMixter (ranked) first.
        var out: [FreeTrack] = [], seen = Set<String>()
        for i in 0..<max(a.count, b.count) {
            for t in [a[safe: i], b[safe: i]].compactMap({ $0 }) where seen.insert(t.title.lowercased() + t.artist.lowercased()).inserted { out.append(t) }
        }
        return out
    }

    private static func ccMixter(genre: FreeGenre?, query: String) async -> [FreeTrack] {
        var c = URLComponents(string: "https://ccmixter.org/api/query")!
        c.queryItems = [.init(name: "f", value: "json"), .init(name: "sort", value: "rank"), .init(name: "limit", value: "30"), .init(name: "lic", value: "open")]
        if !query.isEmpty { c.queryItems?.append(.init(name: "search", value: query)) }
        else if let genre { c.queryItems?.append(.init(name: "tags", value: genre.ccTags)) }
        guard let arr = await json(c.url) as? [[String: Any]] else { return [] }
        return arr.compactMap { x in
            guard let files = x["files"] as? [[String: Any]],
                  let mp3 = files.first(where: { ($0["download_url"] as? String)?.lowercased().hasSuffix(".mp3") == true }),
                  let u = (mp3["download_url"] as? String).flatMap(URL.init(string:)) else { return nil }
            let ps = ((mp3["file_format_info"] as? [String: Any])?["ps"] as? String) ?? ""
            let secs = ps.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            guard secs == 0 || secs >= 90 else { return nil }
            return FreeTrack(id: "cc\(x["upload_id"] ?? u.lastPathComponent)", title: (x["upload_name"] as? String) ?? "Untitled",
                             artist: (x["user_real_name"] as? String) ?? (x["user_name"] as? String) ?? "",
                             album: "ccMixter", duration: secs, url: u, cover: nil,
                             license: (x["license_name"] as? String) ?? "CC", genre: genre?.label ?? "")
        }
    }

    private static func openverse(genre: FreeGenre?, query: String) async -> [FreeTrack] {
        var c = URLComponents(string: "https://api.openverse.org/v1/audio/")!
        c.queryItems = [.init(name: "category", value: "music"), .init(name: "page_size", value: "30"),
                        .init(name: "mature", value: "false"), .init(name: "source", value: "jamendo")]
        if !query.isEmpty { c.queryItems?.append(.init(name: "q", value: query)) }
        else if let genre { c.queryItems?.append(.init(name: "tags", value: genre.tag)) }
        guard let j = await json(c.url) as? [String: Any], let res = j["results"] as? [[String: Any]] else { return [] }
        return res.compactMap { x in
            guard let s = x["url"] as? String, s.hasPrefix("https"), let u = URL(string: s) else { return nil }
            let ms = (x["duration"] as? Double) ?? 0
            guard ms == 0 || ms >= 90_000 else { return nil }
            let set = x["audio_set"] as? [String: Any]
            let cover = ((set?["thumbnail"] as? String) ?? (x["thumbnail"] as? String)).flatMap(URL.init(string:))
            let lic = [x["license"] as? String, x["license_version"] as? String].compactMap { $0 }.joined(separator: " ").uppercased()
            return FreeTrack(id: "ov\(x["id"] as? String ?? s)", title: ((x["title"] as? String) ?? "Untitled").replacingOccurrences(of: #"\.(mp3|ogg|wav)$"#, with: "", options: .regularExpression),
                             artist: (x["creator"] as? String) ?? "", album: (set?["title"] as? String) ?? "Jamendo",
                             duration: ms / 1000, url: u, cover: cover, license: lic.isEmpty ? "CC" : "CC " + lic, genre: genre?.label ?? "")
        }
    }

    static func albums(genre: FreeGenre?, query: String = "") async -> [FreeAlbum] {
        var q = "collection:(netlabels) AND mediatype:(audio)"
        if !query.isEmpty { q += " AND (title:(\(query)) OR creator:(\(query)))" } else if let genre { q += " AND subject:\(genre.subject)" }
        var c = URLComponents(string: "https://archive.org/advancedsearch.php")!
        c.queryItems = [.init(name: "q", value: q), .init(name: "fl[]", value: "identifier"), .init(name: "fl[]", value: "title"),
                        .init(name: "fl[]", value: "creator"), .init(name: "sort[]", value: "downloads desc"),
                        .init(name: "rows", value: "24"), .init(name: "output", value: "json")]
        guard let j = await json(c.url) as? [String: Any], let docs = (j["response"] as? [String: Any])?["docs"] as? [[String: Any]] else { return [] }
        return docs.compactMap { d in
            guard let id = d["identifier"] as? String else { return nil }
            let creator = (d["creator"] as? String) ?? ((d["creator"] as? [String])?.first) ?? "Various artists"
            return FreeAlbum(id: id, title: (d["title"] as? String) ?? id, artist: creator, cover: URL(string: "https://archive.org/services/img/\(id)"))
        }
    }

    static func tracks(of album: FreeAlbum) async -> [FreeTrack] {
        guard let id = album.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let j = await json(URL(string: "https://archive.org/metadata/\(id)")) as? [String: Any],
              let files = j["files"] as? [[String: Any]] else { return [] }
        let mp3 = files.filter { ($0["format"] as? String)?.lowercased().contains("mp3") == true && !(($0["name"] as? String) ?? "").contains("_64kb") }
        let vbr = mp3.filter { ($0["format"] as? String)?.contains("VBR") == true }
        let best = vbr.isEmpty ? mp3 : vbr
        let lic = ((j["metadata"] as? [String: Any])?["licenseurl"] as? String) != nil ? "CC" : ""
        return best.sorted { (Int(($0["track"] as? String)?.split(separator: "/").first ?? "") ?? 0) < (Int(($1["track"] as? String)?.split(separator: "/").first ?? "") ?? 0) }
            .compactMap { f in
                guard let name = f["name"] as? String,
                      let path = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                      let u = URL(string: "https://archive.org/download/\(id)/\(path)") else { return nil }
                let len = (f["length"] as? String) ?? ""
                let secs = len.contains(":") ? len.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) } : (Double(len) ?? 0)
                let title = (f["title"] as? String) ?? name.replacingOccurrences(of: #"^\d+[\s._-]*|\.mp3$"#, with: "", options: [.regularExpression, .caseInsensitive])
                return FreeTrack(id: "ia\(album.id)/\(name)", title: title, artist: (f["artist"] as? String) ?? album.artist, album: album.title,
                                 duration: secs, url: u, cover: album.cover, license: lic, genre: "")
            }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Turning them into playable songs

@MainActor
enum FreePlayback {
    static func songID(_ key: String) -> SongID { "x" + StableHash.fnv1a64(key) }

    static func song(for t: FreeTrack, artworkKey: String?) -> Song {
        let id = songID(t.id)
        var s = Song(id: id, rootID: LibraryStore.extraRootID, relativePath: "free/\(id).\(t.url.pathExtension.isEmpty ? "mp3" : t.url.pathExtension.lowercased())",
                     fileName: t.title, directories: [], title: t.title, artist: t.artist, album: t.album, genre: t.genre,
                     duration: t.duration, artworkKey: artworkKey)
        s.remoteURL = t.url
        return s
    }

    /// Plays a list of free songs from `index`. The tapped song's cover is fetched first; the rest
    /// fill in as they load.
    static func play(_ list: [FreeTrack], at index: Int, label: String) async {
        let services = AppServices.shared, library = services.library
        var keys: [String: String] = [:]
        if let t = list[safe: index], let c = t.cover, let k = await coverKey(c, library: library) { keys[t.id] = k }
        library.addExtras(list.map { song(for: $0, artworkKey: keys[$0.id] ?? existingKey(for: $0, library: library)) })
        services.player.play(list.map { songID($0.id) }, startingAt: index, from: PlaybackSource(kind: .free, label: label), shuffle: false)
        Task {
            for t in list where keys[t.id] == nil {
                guard let c = t.cover, let k = await coverKey(c, library: library) else { continue }
                library.addExtras([song(for: t, artworkKey: k)])
            }
        }
    }

    private static func existingKey(for t: FreeTrack, library: LibraryStore) -> String? { library.song(songID(t.id))?.artworkKey }

    private static var coverKeys: [URL: String] = [:]
    static func coverKey(_ url: URL, library: LibraryStore) async -> String? {
        if let k = coverKeys[url] { return k }
        guard let (d, _) = try? await URLSession.shared.data(from: url), UIImage(data: d) != nil,
              let k = library.storeArtwork(d) else { return nil }
        coverKeys[url] = k
        return k
    }

    /// Renders (first time only) and loops a background sound.
    static func play(_ sound: AmbientSound) async throws {
        let services = AppServices.shared, library = services.library
        let url = LibraryStore.extraDir.appendingPathComponent(sound.relativePath)
        try await SoundSynth.render(sound, to: url)
        let id: SongID = "snd-" + sound.id
        let art = library.storeArtwork(SoundArt.png(sound))
        library.addExtras([Song(id: id, rootID: LibraryStore.extraRootID, relativePath: sound.relativePath, fileName: sound.name,
                                directories: [], title: sound.name, artist: "Da Barre Sounds", album: "Background sounds",
                                duration: Double(SoundSynth.seconds), artworkKey: art)])
        services.player.play([id], from: PlaybackSource(kind: .sounds, label: "Background sounds"), shuffle: false)
    }
}

/// Square gradient cover with the sound's symbol and name.
enum SoundArt {
    static func image(_ s: AmbientSound, size: CGFloat = 600) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
            let cg = ctx.cgContext
            let colors = [UIColor(hex: s.colors.0).cgColor, UIColor(hex: s.colors.1).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(g, start: .zero, end: CGPoint(x: size, y: size), options: [])
            }
            let cfg = UIImage.SymbolConfiguration(pointSize: size * 0.28, weight: .semibold)
            if let sym = UIImage(systemName: s.symbol, withConfiguration: cfg)?.withTintColor(.white.withAlphaComponent(0.85), renderingMode: .alwaysOriginal) {
                sym.draw(at: CGPoint(x: (size - sym.size.width) / 2, y: size * 0.36 - sym.size.height / 2))
            }
            let para = NSMutableParagraphStyle(); para.alignment = .left
            (s.name as NSString).draw(in: CGRect(x: size * 0.08, y: size * 0.74, width: size * 0.84, height: size * 0.2),
                                      withAttributes: [.font: UIFont.systemFont(ofSize: size * 0.085, weight: .heavy), .foregroundColor: UIColor.white, .paragraphStyle: para])
        }
    }
    static func png(_ s: AmbientSound) -> Data { image(s).pngData() ?? Data() }
}

private extension UIColor {
    convenience init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
        self.init(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}
