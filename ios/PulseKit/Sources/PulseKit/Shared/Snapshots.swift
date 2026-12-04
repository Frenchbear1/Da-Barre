import Foundation

/// What widgets, the Live Activity, the watch and the complication need to draw "now playing".
/// Written by the app to the App Group (and sent to the watch); small on purpose.
public struct NowPlayingSnapshot: Codable, Sendable, Equatable {
    public var songID: SongID?
    public var title: String
    public var artist: String
    public var album: String
    public var isPlaying: Bool
    public var isLiked: Bool
    /// Position when the snapshot was taken, and when that was; readers extrapolate
    /// (`elapsed(at:)`) so progress bars move without the app writing every second.
    public var elapsed: TimeInterval
    public var duration: TimeInterval
    public var capturedAt: Date
    public var rate: Double
    /// Accent derived from the album art, already tuned for dark backgrounds.
    public var accentHex: String
    /// "Playing from <label>"
    public var sourceLabel: String?
    public var upNextTitles: [String]
    /// Artist for each entry of `upNextTitles` (optional so older snapshot files still decode).
    public var upNextArtists: [String]?
    /// File name (in AppGroup.widgetArtDirectory) of a small JPEG of the cover, if any.
    public var artworkFile: String?

    public init(songID: SongID? = nil, title: String = "Not Playing", artist: String = "", album: String = "",
                isPlaying: Bool = false, isLiked: Bool = false, elapsed: TimeInterval = 0, duration: TimeInterval = 0,
                capturedAt: Date = Date(), rate: Double = 1, accentHex: String = AccentPalette.defaultHex,
                sourceLabel: String? = nil, upNextTitles: [String] = [], artworkFile: String? = nil,
                upNextArtists: [String]? = nil) {
        self.songID = songID; self.title = title; self.artist = artist; self.album = album
        self.isPlaying = isPlaying; self.isLiked = isLiked; self.elapsed = elapsed; self.duration = duration
        self.capturedAt = capturedAt; self.rate = rate; self.accentHex = accentHex; self.sourceLabel = sourceLabel
        self.upNextTitles = upNextTitles; self.artworkFile = artworkFile; self.upNextArtists = upNextArtists
    }

    public static let empty = NowPlayingSnapshot()

    public var hasSong: Bool { songID != nil }

    public func elapsed(at date: Date) -> TimeInterval {
        guard isPlaying else { return elapsed }
        return min(duration, elapsed + date.timeIntervalSince(capturedAt) * rate)
    }

    /// Start/end dates for `ProgressView(timerInterval:)` / `Text(timerInterval:)`, which animate
    /// on their own inside widgets and Live Activities.
    public var timerInterval: ClosedRange<Date>? {
        guard duration > 0 else { return nil }
        let rate = max(0.1, self.rate)
        let start = capturedAt.addingTimeInterval(-elapsed / rate)
        return start...start.addingTimeInterval(duration / rate)
    }

    public static func load() -> NowPlayingSnapshot {
        JSONFile.read(NowPlayingSnapshot.self, from: AppGroup.nowPlayingURL) ?? .empty
    }
    public func save() { try? JSONFile.write(self, to: AppGroup.nowPlayingURL) }
}

/// The parts of the library that widgets, Shortcuts/Siri (App Intents) and the watch can see
/// without loading the full library.json.
public struct LibrarySnapshot: Codable, Sendable {
    public struct PlaylistSummary: Codable, Sendable, Hashable, Identifiable {
        public var id: String
        public var name: String
        /// Breadcrumb of containing folders, e.g. "Workout / Running".
        public var folderPath: String
        public var songCount: Int
        public var accentHex: String
        public var artworkFile: String?
        public var isFolder: Bool
        /// The folder it's in (nil = top level), so the watch can show your library as a tree.
        public var parentID: String?
        public init(id: String, name: String, folderPath: String, songCount: Int, accentHex: String,
                    artworkFile: String?, isFolder: Bool, parentID: String? = nil) {
            self.id = id; self.name = name; self.folderPath = folderPath; self.songCount = songCount
            self.accentHex = accentHex; self.artworkFile = artworkFile; self.isFolder = isFolder; self.parentID = parentID
        }
    }

    /// Anything a Control Center / Lock Screen / watch-face button can start: Liked, all songs,
    /// folders, playlists, albums, artists, sounds. id = "<kind>:<id>" (see PlayTarget.Kind).
    public struct PlayTarget: Codable, Sendable, Hashable, Identifiable {
        public enum Kind: String, Codable, Sendable { case liked, all, folder, playlist, album, artist, sound, noise }
        public var id: String
        public var name: String
        public var kind: Kind
        public var detail: String
        public init(id: String, name: String, kind: Kind, detail: String) { self.id = id; self.name = name; self.kind = kind; self.detail = detail }
        public var symbol: String {
            switch kind {
            case .liked: "heart.fill"; case .all: "music.note"; case .folder: "folder.fill"; case .playlist: "music.note.list"
            case .album: "square.stack"; case .artist: "music.mic"; case .sound: "waveform"; case .noise: "wind"
            }
        }
        /// The raw id after the "<kind>:" prefix.
        public var rawID: String { id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? id }
    }

    public var playlists: [PlaylistSummary]
    /// Every play target (optional: older snapshots don't have it).
    public var targets: [PlayTarget]?
    /// Recently opened playlists/folders first (Home "Jump back in").
    public var recent: [PlaylistSummary]
    public var likedCount: Int
    public var songCount: Int
    public var updated: Date

    public init(playlists: [PlaylistSummary] = [], recent: [PlaylistSummary] = [], likedCount: Int = 0,
                songCount: Int = 0, updated: Date = Date()) {
        self.playlists = playlists; self.recent = recent; self.likedCount = likedCount
        self.songCount = songCount; self.updated = updated
    }

    public static func load() -> LibrarySnapshot {
        JSONFile.read(LibrarySnapshot.self, from: AppGroup.librarySnapshotURL) ?? LibrarySnapshot()
    }
    /// Every target, falling back to Liked + playlists for snapshots written by older versions.
    public var allTargets: [PlayTarget] {
        if let targets, !targets.isEmpty { return targets }
        return [PlayTarget(id: "liked:liked", name: "Liked Songs", kind: .liked, detail: "\(likedCount) songs")]
            + playlists.map { PlayTarget(id: ($0.isFolder ? "folder:" : "playlist:") + $0.id, name: $0.name, kind: $0.isFolder ? .folder : .playlist, detail: "\($0.songCount) songs") }
    }
    public func save() { try? JSONFile.write(self, to: AppGroup.librarySnapshotURL) }

    /// Special id used for "Liked Songs" in intents/widgets.
    public static let likedSongsID = "liked"
}

/// Lyrics of the song that's playing, for the Lyrics widget (Home Screen, StandBy, CarPlay).
/// Written by the app on every track change; the widget schedules one timeline entry per line.
public struct LyricsSnapshot: Codable, Sendable, Equatable {
    public struct Line: Codable, Sendable, Equatable {
        public var time: TimeInterval
        public var text: String
        public init(time: TimeInterval, text: String) { self.time = time; self.text = text }
    }
    public var songID: SongID?
    /// Synced lines (empty when the song only has plain lyrics or none).
    public var lines: [Line]
    /// First few lines of plain (unsynced) lyrics.
    public var plain: [String]
    /// Lyrics widget timing (Settings ▸ Lyrics widget), so lines land as they're sung (e.g. through car speakers).
    public var delay: TimeInterval

    public init(songID: SongID? = nil, lines: [Line] = [], plain: [String] = [], delay: TimeInterval = 0) {
        self.songID = songID; self.lines = lines; self.plain = plain; self.delay = delay
    }

    /// Line being sung at `time` (nil before the first line). Same 0.15 s lead as the app.
    public func activeIndex(at time: TimeInterval) -> Int? {
        var found: Int?
        for (i, l) in lines.enumerated() { if l.time <= time + 0.15 { found = i } else { break } }
        return found
    }

    public static func load() -> LyricsSnapshot { JSONFile.read(LyricsSnapshot.self, from: AppGroup.file("lyrics.json")) ?? LyricsSnapshot() }
    public func save() { try? JSONFile.write(self, to: AppGroup.file("lyrics.json")) }
}
