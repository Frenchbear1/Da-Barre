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
}

/// How the watch app looks, chosen on the iPhone.
public struct WatchPrefs: Codable, Sendable, Equatable {
    public enum Layout: String, Codable, CaseIterable, Sendable { case list, grid }
    public enum Background: String, Codable, CaseIterable, Sendable {
        case blurredCover, cover, color, black
        public var label: String {
            switch self { case .blurredCover: "Blurred cover"; case .cover: "Full cover"; case .color: "Cover color"; case .black: "Black" }
        }
    }
    public enum NowLayout: String, Codable, CaseIterable, Sendable {
        case cover, centered
        public var label: String { self == .cover ? "Full cover (like Spotify)" : "Centered cover" }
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
    public var nowLayout: NowLayout = .cover
    public var background: Background = .cover
    public var showCover = false
    public var startPage: StartPage = .automatic
    public var sort: Sort = .phone
    public var downloadedOnly = false
    public var showShuffleDownloads = true
    public var showSongCounts = true
    public var crownVolume = true

    public init() {}

    public init(from decoder: Decoder) throws {   // tolerate older/newer versions
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WatchPrefs()
        layout = (try? c.decode(Layout.self, forKey: .layout)) ?? d.layout
        gridColumns = (try? c.decode(Int.self, forKey: .gridColumns)) ?? d.gridColumns
        nowLayout = (try? c.decode(NowLayout.self, forKey: .nowLayout)) ?? d.nowLayout
        background = (try? c.decode(Background.self, forKey: .background)) ?? d.background
        showCover = (try? c.decode(Bool.self, forKey: .showCover)) ?? d.showCover
        startPage = (try? c.decode(StartPage.self, forKey: .startPage)) ?? d.startPage
        sort = (try? c.decode(Sort.self, forKey: .sort)) ?? d.sort
        downloadedOnly = (try? c.decode(Bool.self, forKey: .downloadedOnly)) ?? d.downloadedOnly
        showShuffleDownloads = (try? c.decode(Bool.self, forKey: .showShuffleDownloads)) ?? d.showShuffleDownloads
        showSongCounts = (try? c.decode(Bool.self, forKey: .showSongCounts)) ?? d.showSongCounts
        crownVolume = (try? c.decode(Bool.self, forKey: .crownVolume)) ?? d.crownVolume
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
        public init(id: SongID, title: String, artist: String, duration: TimeInterval, fileName: String) {
            self.id = id; self.title = title; self.artist = artist; self.duration = duration; self.fileName = fileName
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
