import Foundation

/// Messages between the iPhone app and the watch app over WatchConnectivity.
///
/// Channels used (and why):
///  - `updateApplicationContext`  phone -> watch now-playing state. Only the latest value is kept,
///                                which is exactly right for "what's playing" and survives the
///                                watch app not running.
///  - `sendMessage`               watch -> phone remote commands while both apps are reachable;
///                                the reply carries the fresh now-playing state.
///  - `transferFile`              phone -> watch song files for offline playlists (queued by the
///                                system, continues in the background, can take a while).
///  - `transferUserInfo`          phone -> watch sync manifests (guaranteed, in order).
public enum WatchKeys {
    public static let command = "cmd"
    public static let value = "value"
    public static let nowPlaying = "nowPlaying"
    public static let manifest = "manifest"
    public static let removePlaylist = "removePlaylist"
    public static let playlists = "playlists"
    public static let fileSongID = "songID"
    public static let filePlaylistID = "playlistID"
    /// JPEG thumbnail of the song playing on the phone.
    public static let nowPlayingArt = "npArt"
    /// [playlist id: JPEG thumbnail]
    public static let covers = "covers"
    /// [WatchSyncManifest.Item] of a playlist (browsing it on the watch).
    public static let tracks = "tracks"
    public static let shuffle = "shuffle"
    public static let repeatMode = "repeat"
    /// WatchPrefs, set on the iPhone (Settings > Apple Watch > Customize).
    public static let prefs = "prefs"
    /// [WatchBrowseRow] for the watch's library tabs.
    public static let rows = "rows"
    /// The iPhone's system volume (0...1), sent when it changes so the watch can show its ring.
    public static let volume = "volume"
    /// LyricsSnapshot of the song playing (on the phone, or the watch's own song when asked).
    public static let lyrics = "lyrics"
    /// The iPhone was erased: the watch drops its downloads and what it knows too.
    public static let eraseAll = "eraseAll"
    /// Watch -> phone: when the watch sent the command (its clock). Phone -> watch: `ack` = the newest
    /// command the phone had handled when it built the state, `stamp` = when it built it (phone clock).
    /// Together they keep a quick play / pause / skip from being undone by an older state arriving late.
    public static let seq = "seq"
    public static let ack = "ack"
    public static let stamp = "stamp"
    /// Watch -> phone with requestSync: ids of the songs already on the watch.
    public static let have = "have"
}

/// One line in the watch's library tabs: a song (id = song id) or a group (album / artist / genre).
public struct WatchBrowseRow: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var count: Int
    /// A song whose cover stands for this row (an album's or artist's first song).
    public var art: String?
    public init(id: String, title: String, subtitle: String, count: Int = 0, art: String? = nil) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.count = count; self.art = art
    }
}

/// How the watch app looks, chosen on the iPhone.
public struct WatchPrefs: Codable, Sendable, Equatable {
    /// Same four views as the Windows app: compact list, list, grid, large grid.
    public enum Layout: String, Codable, CaseIterable, Sendable {
        case compact, list, grid, bigGrid
        public var label: String { switch self { case .compact: "Compact"; case .list: "List"; case .grid: "Grid"; case .bigGrid: "Large grid" } }
    }
    public enum Background: String, Codable, CaseIterable, Sendable {
        case blurredCover, cover, color, black
        public var label: String {
            switch self { case .blurredCover: "Blurred cover"; case .cover: "Full cover"; case .color: "Cover color"; case .black: "Black" }
        }
    }
    public enum StartPage: String, Codable, CaseIterable, Sendable {
        case automatic, nowPlaying, library
        public var label: String { switch self { case .automatic: "Automatic"; case .nowPlaying: "Now Playing"; case .library: "Library" } }
    }
    public enum Sort: String, Codable, CaseIterable, Sendable {
        case phone, name, downloadedFirst
        public var label: String { switch self { case .phone: "Same as iPhone"; case .name: "A to Z"; case .downloadedFirst: "Downloaded first" } }
    }

    public var layout: Layout = .list
    public var gridColumns: Int = 2
    public var background: Background = .cover
    public var startPage: StartPage = .automatic
    public var sort: Sort = .phone
    public var downloadedOnly = false
    public var showShuffleDownloads = true
    public var showSongCounts = true
    public var crownVolume = true
    /// Library tabs, in the order you arranged them (drag them in Settings › Apple Watch on the iPhone).
    public var tabOrder: [String] = WatchPrefs.defaultTabs
    public static let defaultTabs = ["library", "liked", "songs", "albums", "artists", "genres"]

    public init() {}

    public init(from decoder: Decoder) throws {   // tolerate older/newer versions
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WatchPrefs()
        layout = (try? c.decode(Layout.self, forKey: .layout)) ?? d.layout
        gridColumns = (try? c.decode(Int.self, forKey: .gridColumns)) ?? d.gridColumns
        background = (try? c.decode(Background.self, forKey: .background)) ?? d.background
        startPage = (try? c.decode(StartPage.self, forKey: .startPage)) ?? d.startPage
        sort = (try? c.decode(Sort.self, forKey: .sort)) ?? d.sort
        downloadedOnly = (try? c.decode(Bool.self, forKey: .downloadedOnly)) ?? d.downloadedOnly
        showShuffleDownloads = (try? c.decode(Bool.self, forKey: .showShuffleDownloads)) ?? d.showShuffleDownloads
        showSongCounts = (try? c.decode(Bool.self, forKey: .showSongCounts)) ?? d.showSongCounts
        crownVolume = (try? c.decode(Bool.self, forKey: .crownVolume)) ?? d.crownVolume
        let order = (try? c.decode([String].self, forKey: .tabOrder)) ?? d.tabOrder
        // keep every tab exactly once, even if a newer/older app knows other ones
        tabOrder = order.filter { Self.defaultTabs.contains($0) } + Self.defaultTabs.filter { !order.contains($0) }
    }
}

public enum WatchCommand: String, Codable, Sendable {
    case togglePlayPause, play, pause, next, previous, toggleLike
    /// value: Float 0...1
    case setVolume
    /// value: playlist id
    case playPlaylist
    /// Ask the phone for its playlist list (for the "Sync to watch" picker on the watch).
    case listPlaylists
    /// value: playlist id - ask the phone to start sending that playlist's files.
    case requestSync
    /// value: playlist id, plus WatchKeys.shuffle: Bool - play it on the phone.
    case playItem
    /// value: playlist id - reply carries its songs (WatchKeys.tracks).
    case playlistTracks
    /// value: [playlist ids] - reply carries small covers (WatchKeys.covers).
    case covers
    /// value: song id - like/unlike any song (e.g. one playing from the watch's downloads).
    case toggleLikeSong
    case toggleShuffle, cycleRepeat
    /// value: playlist id, or "*" for everything - the watch removed it, so stop sending its songs.
    case cancelSync
    /// value: song id - the phone replies with that song's lyrics (WatchKeys.lyrics).
    case lyrics
    /// value: "songs" | "liked" | "albums" | "artists" | "genres" - reply WatchKeys.rows ([WatchBrowseRow]).
    case browse
    /// value: "albums|<key>" etc. - reply WatchKeys.tracks ([WatchSyncManifest.Item]) with the same value.
    case browseGroup
    /// value: [song ids], WatchKeys.fileSongID: the one to start with - play them on the phone.
    case playSongs
    /// value: song id - hide it everywhere (the phone keeps the list and tells your other devices).
    case hideSong
    /// value: playlist or folder id - play it on the phone as a Mix (DJ transitions).
    case playMix
    /// Nothing to do: the reply is the phone's current state (sent when the watch app opens).
    case state
}

/// One playlist copied to the watch for offline playback.
public struct WatchSyncManifest: Codable, Sendable, Identifiable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id: SongID
        public var title: String
        public var artist: String
        public var duration: TimeInterval
        /// Name the watch stores the file under (inside its Synced/ folder).
        public var fileName: String
        /// For grouping downloads by album / genre on the watch (optional: older phones don't send them).
        public var album: String?
        public var genre: String?
        public init(id: SongID, title: String, artist: String, duration: TimeInterval, fileName: String, album: String? = nil, genre: String? = nil) {
            self.id = id; self.title = title; self.artist = artist; self.duration = duration; self.fileName = fileName
            self.album = album; self.genre = genre
        }
    }
    public var id: String          // playlist id on the phone
    public var name: String
    public var accentHex: String
    public var items: [Item]
    public var created: Date
    public init(id: String, name: String, accentHex: String, items: [Item], created: Date = Date()) {
        self.id = id; self.name = name; self.accentHex = accentHex; self.items = items; self.created = created
    }
}

/// WatchConnectivity dictionaries only take property-list types, so Codable values travel as Data.
public enum WatchCoding {
    public static func encode<T: Encodable>(_ value: T) -> Data? { try? JSONFile.encoder.encode(value) }
    public static func decode<T: Decodable>(_ type: T.Type, from any: Any?) -> T? {
        guard let data = any as? Data else { return nil }
        return try? JSONFile.decoder.decode(T.self, from: data)
    }
}
