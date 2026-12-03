import Foundation
import UIKit
import PulseKit

/// A browsing category for Freesound.
struct SoundCategory: Identifiable, Hashable {
    let id: String, name: String, query: String, symbol: String, colors: (String, String)
    /// Freesound tags every result must have (e.g. "music"), and the shortest length worth listing.
    var tags: [String] = []
    var minSeconds = 30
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

    /// Music on Freesound (public domain), by style.
    static let music: [SoundCategory] = [
        .init(id: "m-piano", name: "Piano", query: "piano", symbol: "pianokeys", colors: ("#f8fafc", "#475569"), tags: ["music"], minSeconds: 45),
        .init(id: "m-ambient", name: "Ambient", query: "ambient", symbol: "sparkles", colors: ("#818cf8", "#1e1b4b"), tags: ["music"], minSeconds: 60),
        .init(id: "m-acoustic", name: "Acoustic", query: "acoustic guitar", symbol: "guitars.fill", colors: ("#d97706", "#422006"), tags: ["music"], minSeconds: 45),
        .init(id: "m-cinematic", name: "Cinematic", query: "cinematic orchestral", symbol: "film.fill", colors: ("#ef4444", "#450a0a"), tags: ["music"], minSeconds: 45),
        .init(id: "m-electronic", name: "Electronic", query: "electronic", symbol: "bolt.fill", colors: ("#22d3ee", "#083344"), tags: ["music"], minSeconds: 45),
        .init(id: "m-beats", name: "Beats", query: "beat drums", symbol: "metronome.fill", colors: ("#f472b6", "#500724"), tags: ["music"], minSeconds: 30),
        .init(id: "m-jazz", name: "Jazz", query: "jazz", symbol: "music.quarternote.3", colors: ("#fbbf24", "#451a03"), tags: ["music"], minSeconds: 45),
        .init(id: "m-classical", name: "Classical", query: "classical", symbol: "music.note.house.fill", colors: ("#a3a3a3", "#262626"), tags: ["music"], minSeconds: 45),
        .init(id: "m-rock", name: "Rock", query: "rock guitar", symbol: "hifispeaker.fill", colors: ("#dc2626", "#1c1917"), tags: ["music"], minSeconds: 30),
        .init(id: "m-chill", name: "Chill", query: "chill relaxing", symbol: "leaf.fill", colors: ("#34d399", "#022c22"), tags: ["music"], minSeconds: 45),
        .init(id: "m-meditation", name: "Meditation", query: "meditation", symbol: "figure.mind.and.body", colors: ("#c084fc", "#3b0764"), tags: ["music"], minSeconds: 60),
        .init(id: "m-loops", name: "Loops", query: "loop", symbol: "repeat", colors: ("#60a5fa", "#172554"), tags: ["music"], minSeconds: 8),
    ]

    /// Short sound effects, by kind.
    static let effects: [SoundCategory] = [
        .init(id: "fx-nature", name: "Nature", query: "nature", symbol: "leaf.fill", colors: ("#4ade80", "#052e16"), minSeconds: 1),
        .init(id: "fx-animals", name: "Animals", query: "animal", symbol: "pawprint.fill", colors: ("#fb923c", "#431407"), minSeconds: 1),
        .init(id: "fx-city", name: "City & traffic", query: "city traffic", symbol: "building.2.fill", colors: ("#94a3b8", "#0f172a"), minSeconds: 1),
        .init(id: "fx-home", name: "Around the house", query: "household", symbol: "house.fill", colors: ("#f59e0b", "#451a03"), minSeconds: 1),
        .init(id: "fx-water", name: "Water", query: "water splash", symbol: "drop.fill", colors: ("#38bdf8", "#082f49"), minSeconds: 1),
        .init(id: "fx-people", name: "People & crowds", query: "crowd", symbol: "person.3.fill", colors: ("#e879f9", "#4a044e"), minSeconds: 1),
        .init(id: "fx-ui", name: "Clicks & beeps", query: "beep notification", symbol: "bell.fill", colors: ("#a78bfa", "#2e1065"), minSeconds: 0),
        .init(id: "fx-machines", name: "Machines", query: "machine engine", symbol: "gearshape.2.fill", colors: ("#71717a", "#18181b"), minSeconds: 1),
        .init(id: "fx-impacts", name: "Hits & whooshes", query: "whoosh impact", symbol: "burst.fill", colors: ("#f87171", "#450a0a"), minSeconds: 0),
        .init(id: "fx-voice", name: "Voices", query: "voice", symbol: "waveform.and.mic", colors: ("#2dd4bf", "#042f2e"), minSeconds: 1),
    ]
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
