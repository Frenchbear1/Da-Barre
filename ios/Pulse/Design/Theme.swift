import SwiftUI
import PulseKit

/// Appearance preferences (the native slice of the web Theme Studio).
struct AppearanceSettings: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable, Identifiable {
        case auto, dark, midnight, black, light
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }
    enum AccentMode: String, Codable { case dynamic, fixed }
    enum Background: String, Codable, CaseIterable, Identifiable {
        case art, aurora, solid
        var id: String { rawValue }
        var label: String {
            switch self {
            case .art: "Album art"
            case .aurora: "Aurora"
            case .solid: "Solid"
            }
        }
    }

    var mode: Mode = .dark
    var accentMode: AccentMode = .dynamic
    var accentHex = AccentPalette.defaultHex
    /// nil = derive the partner colour automatically.
    var partnerHex: String?
    var background: Background = .aurora
    var preset = "pulse"
    /// Old setting (on by default) - no longer read. Apple's own Now Playing island already shows
    /// artwork and live controls, and a second Live Activity made two islands that disagreed.
    var liveActivity = true
    /// Da Barre's own extra Live Activity. Optional so older saved settings still decode; off unless chosen.
    var extraLiveActivity: Bool?
    var showsExtraLiveActivity: Bool {
        get { extraLiveActivity ?? false }
        set { extraLiveActivity = newValue }
    }
    var haptics = true
    var librarySort: LibrarySort = .recent
    var libraryGrid = false
    /// Compact / List / Grid / Large grid, like the Windows app (nil = older saved settings).
    var libraryLayoutRaw: LibraryLayout?
    var libraryLayout: LibraryLayout {
        get { libraryLayoutRaw ?? (libraryGrid ? .grid : .list) }
        set { libraryLayoutRaw = newValue }
    }
    var songSort: SongSort = .added
    var songSortAscending = false

    var colorScheme: ColorScheme? {
        switch mode {
        case .auto: nil
        case .light: .light
        case .dark, .midnight, .black: .dark
        }
    }

    /// Same eight presets as the web app (core.js PRESETS), reduced to what applies natively.
    struct Preset: Identifiable {
        let id: String, name: String, mode: Mode, accentMode: AccentMode, accent: String, partner: String?, background: Background
    }
    static let presets: [Preset] = [
        .init(id: "pulse", name: "Da Barre", mode: .dark, accentMode: .dynamic, accent: "#7c5cff", partner: nil, background: .aurora),
        .init(id: "midnight", name: "Midnight", mode: .midnight, accentMode: .fixed, accent: "#6d5dfc", partner: "#22d3ee", background: .aurora),
        .init(id: "vinyl", name: "Vinyl", mode: .dark, accentMode: .dynamic, accent: "#ff8a3d", partner: nil, background: .art),
        .init(id: "ember", name: "Ember", mode: .black, accentMode: .fixed, accent: "#ff7a1a", partner: "#ff3d6e", background: .aurora),
        .init(id: "frost", name: "Frost", mode: .light, accentMode: .fixed, accent: "#3b82f6", partner: "#22d3ee", background: .aurora),
        .init(id: "sakura", name: "Sakura", mode: .light, accentMode: .fixed, accent: "#f2558f", partner: "#a78bfa", background: .aurora),
        .init(id: "mono", name: "Mono", mode: .black, accentMode: .fixed, accent: "#e8e8ec", partner: "#8b8b96", background: .solid),
        .init(id: "lagoon", name: "Lagoon", mode: .dark, accentMode: .fixed, accent: "#14d8b0", partner: "#3b82f6", background: .aurora)
    ]

    mutating func apply(_ p: Preset) {
        preset = p.id; mode = p.mode; accentMode = p.accentMode; accentHex = p.accent; partnerHex = p.partner; background = p.background
    }
}

/// Resolved colours for the current moment (accent may follow the playing song's art).
struct PulseTheme: Equatable {
    var accent: Color
    var partner: Color
    var background: Color
    var accentInk: Color          // readable text on top of the accent
    var mode: AppearanceSettings.Mode
    var backgroundStyle: AppearanceSettings.Background
    /// Card / row colour that sits on the background (Settings rows, sheets).
    var surface: Color
    /// How strong the aurora glow is for this mode (black is nearly flat, midnight is rich).
    var glow: Double

    init(appearance a: AppearanceSettings, artworkHex: String?) {
        let light = a.mode == .light
        let base = AccentPalette.tuned(artworkHex ?? a.accentHex, forLightTheme: light)
        let partnerRGB = a.partnerHex.map { AccentPalette.tuned($0, forLightTheme: light) } ?? AccentPalette.partner(of: base)
        accent = Color(base)
        partner = Color(partnerRGB)
        accentInk = base.luminance > 0.6 ? Color(red: 0.04, green: 0.04, blue: 0.05) : .white
        mode = a.mode
        backgroundStyle = a.background
        switch a.mode {
        case .midnight:
            // Deep navy with a blue cast everywhere.
            background = Color(red: 8 / 255, green: 14 / 255, blue: 42 / 255)
            surface = Color(red: 28 / 255, green: 42 / 255, blue: 96 / 255).opacity(0.55)
            glow = 1.35
        case .black:
            // True black for OLED: flat, only a faint glow, near-black cards.
            background = .black
            surface = Color.white.opacity(0.07)
            glow = 0.35
        case .light:
            background = Color(red: 238 / 255, green: 239 / 255, blue: 245 / 255)
            surface = Color.white.opacity(0.75)
            glow = 0.8
        case .dark, .auto:
            // Charcoal with a lift, so it reads as grey next to Black.
            background = Color(red: 22 / 255, green: 22 / 255, blue: 30 / 255)
            surface = Color.white.opacity(0.09)
            glow = 1.0
        }
    }

    var gradient: LinearGradient { LinearGradient(colors: [accent, partner], startPoint: .topLeading, endPoint: .bottomTrailing) }
}

extension Color {
    init(_ rgb: AccentPalette.RGB) { self.init(red: rgb.r, green: rgb.g, blue: rgb.b) }
    init(hex: String) { self.init(AccentPalette.rgb(fromHex: hex) ?? AccentPalette.rgb(fromHex: AccentPalette.defaultHex)!) }
}

enum LibraryLayout: String, Codable, CaseIterable, Identifiable {
    case compact, list, grid, bigGrid
    var id: String { rawValue }
    var label: String { switch self { case .compact: "Compact"; case .list: "List"; case .grid: "Grid"; case .bigGrid: "Large grid" } }
    var symbol: String { switch self { case .compact: "list.dash"; case .list: "list.bullet"; case .grid: "square.grid.3x3"; case .bigGrid: "square.grid.2x2" } }
}

/// Tab screens put their title in the same row as their buttons (left), instead of a large title below.
struct TabTitle: ViewModifier {
    let title: String
    func body(content: Content) -> some View {
        let base = content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        let label = Text(title).font(.system(size: 26, weight: .bold)).lineLimit(1).fixedSize()
        if #available(iOS 26.0, *) {
            base.toolbar {
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }
                ToolbarItem(placement: .topBarLeading) { label }.sharedBackgroundVisibility(.hidden)
            }
        } else {
            base.toolbar {
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }
                ToolbarItem(placement: .topBarLeading) { label }
            }
        }
    }
}

extension View {
    func tabTitle(_ title: String) -> some View { modifier(TabTitle(title: title)) }
}

/// Navigation destinations used by every tab's NavigationStack.
enum Route: Hashable {
    case playlist(String)
    case folder(String)
    case album(String)
    case artist(String)
    case genre(String)
    case diskFolder(String)
    case songs, albums, artists, genres, diskFolders
    case liked, recent, mostPlayed, videos, stats
    case mix(String)

    /// Where a queue came from, as a page you can open (nil for searches, sounds, the watch…).
    static func source(_ src: PlaybackSource?) -> Route? {
        guard let src else { return nil }
        let ref = src.reference ?? ""
        if ref.isEmpty, ![.liked, .recent, .mostPlayed].contains(src.kind) { return nil }
        switch src.kind {
        case .playlist: return .playlist(ref)
        case .folder: return .folder(ref)
        case .album: return .album(ref)
        case .artist: return .artist(ref)
        case .genre: return .genre(ref)
        case .liked: return .liked
        case .recent: return .recent
        case .mostPlayed: return .mostPlayed
        case .mix:
            if ref.hasPrefix("f:") { return .folder(String(ref.dropFirst(2))) }
            if ref.hasPrefix("p:") { return .playlist(String(ref.dropFirst(2))) }
            return .playlist(ref)
        default: return nil
        }
    }
}
