import Foundation
import UIKit
import PulseKit

/// A browsing category for Freesound.
struct SoundCategory: Identifiable, Hashable {
    let id: String, name: String, query: String, symbol: String, colors: (String, String)
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    static let all: [SoundCategory] = [
        .init(id: "rain", name: "Rain", query: "rain", symbol: "cloud.rain.fill", colors: ("#3b82f6", "#1e293b")),
        .init(id: "storm", name: "Thunderstorm", query: "thunderstorm rain", symbol: "cloud.bolt.rain.fill", colors: ("#64748b", "#0f172a")),
        .init(id: "ocean", name: "Ocean waves", query: "ocean waves", symbol: "water.waves", colors: ("#06b6d4", "#0e7490")),
        .init(id: "fire", name: "Campfire", query: "campfire crackling", symbol: "flame.fill", colors: ("#f97316", "#7c2d12")),
        .init(id: "stream", name: "River & stream", query: "stream water", symbol: "drop.fill", colors: ("#10b981", "#065f46")),
        .init(id: "forest", name: "Forest", query: "forest ambience", symbol: "tree.fill", colors: ("#22c55e", "#14532d")),
        .init(id: "night", name: "Night & crickets", query: "night crickets", symbol: "moon.stars.fill", colors: ("#6366f1", "#0b1026")),
        .init(id: "birds", name: "Birdsong", query: "birdsong morning", symbol: "bird.fill", colors: ("#eab308", "#713f12")),
        .init(id: "wind", name: "Wind", query: "wind howling", symbol: "wind", colors: ("#94a3b8", "#334155")),
        .init(id: "train", name: "Train ride", query: "train interior", symbol: "tram.fill", colors: ("#a78bfa", "#312e81")),
        .init(id: "cafe", name: "Café", query: "cafe ambience", symbol: "cup.and.saucer.fill", colors: ("#d97706", "#451a03")),
        .init(id: "fan", name: "Fan", query: "fan noise", symbol: "fan.fill", colors: ("#64748b", "#1e293b")),
    ]
    static let search = SoundCategory(id: "search", name: "Sounds", query: "", symbol: "waveform", colors: ("#8b5cf6", "#1e1b4b"))
}

/// Freesound sounds you play and download. Downloads live in Application Support (kept, not backed up);
/// sounds you only played are cleaned up after a day.
@MainActor @Observable
final class SoundStore {
    static let shared = SoundStore()

    struct Saved: Codable, Hashable, Identifiable {
        var sound: FreesoundSound
        var category: String
        var id: Int { sound.id }
    }

    private(set) var downloaded: [Saved] = []
    private(set) var downloading: Set<Int> = []

    private static var folder: URL { LibraryStore.extraDir.appendingPathComponent("sounds", isDirectory: true) }
    private static var index: URL { folder.appendingPathComponent("downloaded.json") }

    init() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        downloaded = (try? JSONDecoder().decode([Saved].self, from: Data(contentsOf: Self.index))) ?? []
        cleanUp()
    }

    static func songID(_ s: FreesoundSound) -> SongID { "fs-\(s.id)" }
    static func relativePath(_ s: FreesoundSound) -> String { "sounds/fs-\(s.id).mp3" }
    private static func fileURL(_ s: FreesoundSound) -> URL { LibraryStore.extraDir.appendingPathComponent(relativePath(s)) }

    func isDownloaded(_ s: FreesoundSound) -> Bool { downloaded.contains { $0.id == s.id } }

    func download(_ s: FreesoundSound, category: SoundCategory) async {
        guard !isDownloaded(s), !downloading.contains(s.id) else { return }
        downloading.insert(s.id)
        let url = Self.fileURL(s)
        let ok = FileManager.default.fileExists(atPath: url.path) ? true : await PlayerEngine.download(s.previewURL, to: url)
        downloading.remove(s.id)
        guard ok else { AppServices.shared.ui.toast = "Couldn't download “\(s.displayName)”"; return }
        downloaded.insert(Saved(sound: s, category: category.id), at: 0)
        save()
        AppServices.shared.ui.toast = "Downloaded “\(s.displayName)”"
    }

    func remove(_ s: FreesoundSound) {
        downloaded.removeAll { $0.id == s.id }
        save()
        if AppServices.shared.player.currentSongID != Self.songID(s) { try? FileManager.default.removeItem(at: Self.fileURL(s)) }
    }

    /// Plays a sound on repeat (streams the first time; the file is kept while you use it).
    func play(_ s: FreesoundSound, category: SoundCategory) {
        let services = AppServices.shared
        if services.player.currentSongID == Self.songID(s) { services.player.togglePlayPause(); return }
        var song = Song(id: Self.songID(s), rootID: LibraryStore.extraRootID, relativePath: Self.relativePath(s), fileName: s.name,
                        directories: [], title: s.displayName, artist: s.user.isEmpty ? "Freesound" : "\(s.user) · Freesound",
                        album: category.name, genre: "Ambient", duration: s.duration, artworkKey: artKey(category))
        song.remoteURL = s.previewURL
        services.library.addExtras([song])
        services.player.play([song.id], from: PlaybackSource(kind: .sounds, label: category.name), shuffle: false)
    }

    private func save() { try? JSONEncoder().encode(downloaded).write(to: Self.index) }

    /// Removes streamed-only sound files older than a day.
    private func cleanUp() {
        let keep = Set(downloaded.map { "fs-\($0.id).mp3" })
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for f in files where f.pathExtension == "mp3" && !keep.contains(f.lastPathComponent) {
            if let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, Date().timeIntervalSince(d) > 86_400 {
                try? fm.removeItem(at: f)
            }
        }
    }

    // MARK: Covers

    @ObservationIgnored private var artKeys: [String: String] = [:]
    func artKey(_ c: SoundCategory) -> String? {
        if let k = artKeys[c.id] { return k }
        let k = AppServices.shared.library.storeArtwork(SoundArt.image(symbol: c.symbol, name: c.name, colors: c.colors, size: 600).pngData() ?? Data())
        artKeys[c.id] = k
        return k
    }
}

/// Square gradient cover with a symbol and a name.
enum SoundArt {
    private static var cache: [String: UIImage] = [:]

    static func image(symbol: String, name: String, colors: (String, String), size: CGFloat) -> UIImage {
        let key = "\(symbol)|\(name)|\(Int(size))"
        if let i = cache[key] { return i }
        let img = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
            let cg = ctx.cgContext
            let cs = [UIColor(hex: colors.0).cgColor, UIColor(hex: colors.1).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cs, locations: [0, 1]) {
                cg.drawLinearGradient(g, start: .zero, end: CGPoint(x: size, y: size), options: [])
            }
            let cfg = UIImage.SymbolConfiguration(pointSize: size * 0.26, weight: .semibold)
            if let sym = UIImage(systemName: symbol, withConfiguration: cfg)?.withTintColor(.white.withAlphaComponent(0.88), renderingMode: .alwaysOriginal) {
                sym.draw(at: CGPoint(x: (size - sym.size.width) / 2, y: size * 0.38 - sym.size.height / 2))
            }
            (name as NSString).draw(in: CGRect(x: size * 0.08, y: size * 0.72, width: size * 0.84, height: size * 0.24),
                                    withAttributes: [.font: UIFont.systemFont(ofSize: size * 0.085, weight: .heavy), .foregroundColor: UIColor.white])
        }
        cache[key] = img
        return img
    }
}

extension UIColor {
    convenience init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
        self.init(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}
