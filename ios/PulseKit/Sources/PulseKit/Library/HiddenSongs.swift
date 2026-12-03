import Foundation

/// Songs you never want to hear: hidden ones (can be unhidden) and ones you deleted for good.
/// Keyed by fingerprint (title + first artist), so the same song is recognised on every device and a new
/// copy that arrives later is hidden straight away. Kept in its own file beside library.json.
public struct HiddenSongs: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var at: Date
        public var title: String
        public var artist: String
        public var file: String?
        public init(at: Date = Date(), title: String, artist: String, file: String? = nil) {
            self.at = at; self.title = title; self.artist = artist; self.file = file
        }
    }
    /// Hidden (fingerprint -> when/what).
    public var hidden: [String: Entry] = [:]
    /// Deleted for good (fingerprint -> when/what/which file). Never forgotten unless you allow it again.
    public var removed: [String: Entry] = [:]
    /// Hidden songs' library entries, kept so a rescan knows the file and Unhide brings it straight back.
    public var parked: [SongID: Song] = [:]

    public init() {}

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        hidden = (try? c.decode([String: Entry].self, forKey: .hidden)) ?? [:]
        removed = (try? c.decode([String: Entry].self, forKey: .removed)) ?? [:]
        parked = (try? c.decode([SongID: Song].self, forKey: .parked)) ?? [:]
    }

    public func isHidden(_ fp: String) -> Bool { hidden[fp] != nil || removed[fp] != nil }

    public static func fingerprint(_ s: Song) -> String {
        TextNormalizer.norm(s.title) + "|" + TextNormalizer.norm(TextNormalizer.primaryArtist(s.displayArtist))
    }

    public static var url: URL { AppGroup.file("hidden.json") }
    /// The readable list of everything deleted for good (also in Files › Da Barre).
    public static var logURL: URL { AppGroup.file("removed-songs.json") }
}
