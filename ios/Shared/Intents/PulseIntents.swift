import AppIntents
import PulseKit

// App Intents shared by the app (Siri, Shortcuts, Spotlight, Action button, CarPlay Siri) and the
// widget extension (interactive widget buttons, Live Activity buttons).
//
// Playback intents adopt `AudioPlaybackIntent`; Like adopts `LiveActivityIntent`. Both make the
// system run `perform()` in the *app's* process - launching it in the background if necessary -
// even when the button lives in a widget. The app registers PlaybackCommandRouter.handler at launch.

@MainActor
private func commandHandler() async throws -> PlaybackCommandHandling {
    guard let handler = PlaybackCommandRouter.handler else { throw PulseIntentError.appNotRunning }
    await handler.prepare()
    return handler
}

// MARK: - Playlist entity (what Siri/Shortcuts can pick from)

struct PlaylistEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static var defaultQuery = PlaylistQuery()

    var id: String
    var name: String
    var detail: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: detail.isEmpty ? nil : "\(detail)")
    }

    init(id: String, name: String, detail: String) {
        self.id = id; self.name = name; self.detail = detail
    }

    init(_ summary: LibrarySnapshot.PlaylistSummary) {
        let count = "\(summary.songCount) song\(summary.songCount == 1 ? "" : "s")"
        self.init(id: summary.id, name: summary.name,
                  detail: summary.folderPath.isEmpty ? count : "\(summary.folderPath) · \(count)")
    }

    static func liked(count: Int) -> PlaylistEntity {
        PlaylistEntity(id: LibrarySnapshot.likedSongsID, name: "Liked Songs", detail: "\(count) songs")
    }
}

/// Reads the small library snapshot from the App Group, so this works from the widget extension
/// and from Siri without loading the full library.
struct PlaylistQuery: EntityStringQuery {
    private func all() -> [PlaylistEntity] {
        let snap = LibrarySnapshot.load()
        let lists = snap.playlists.filter { !$0.isFolder }.map(PlaylistEntity.init)
        return [PlaylistEntity.liked(count: snap.likedCount)] + lists
    }

    func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
        let wanted = Set(identifiers)
        return all().filter { wanted.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [PlaylistEntity] {
        let q = TextNormalizer.norm(string)
        guard !q.isEmpty else { return all() }
        return all().filter { TextNormalizer.norm($0.name).contains(q) }
    }

    func suggestedEntities() async throws -> [PlaylistEntity] {
        // Recently opened first, then the rest - that's what people ask Siri for.
        let snap = LibrarySnapshot.load()
        let recentIDs = snap.recent.map(\.id)
        let everything = all()
        let recent = recentIDs.compactMap { id in everything.first { $0.id == id } }
        return recent + everything.filter { !recentIDs.contains($0.id) }
    }
}

// MARK: - Intents

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play Playlist"
    static var description = IntentDescription("Plays one of your Da Barre playlists, or your Liked Songs.")

    @Parameter(title: "Playlist") var playlist: PlaylistEntity
    @Parameter(title: "Shuffle", default: false) var shuffle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$playlist)") { \.$shuffle }
    }

    init() {}
    init(playlist: PlaylistEntity, shuffle: Bool = false) {
        self.playlist = playlist
        self.shuffle = shuffle
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let handler = try await commandHandler()
        guard handler.playLibraryItem(id: playlist.id, shuffle: shuffle) else { throw PulseIntentError.notFound }
        return .result(dialog: "Playing \(playlist.name)")
    }
}

struct PlayPauseIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause"
    static var description = IntentDescription("Toggles playback in Pulse.")
    static var isDiscoverable = true

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await commandHandler().togglePlayPause()
        return .result()
    }
}

struct NextTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next Song"
    static var description = IntentDescription("Skips to the next song in Pulse.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await commandHandler().nextTrack()
        return .result()
    }
}

struct PreviousTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous Song"
    static var description = IntentDescription("Goes back to the previous song (or the start of this one).")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await commandHandler().previousTrack()
        return .result()
    }
}

struct LikeSongIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Like Current Song"
    static var description = IntentDescription("Adds the song playing in Da Barre to Liked Songs, or removes it.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let liked = try await commandHandler().toggleLikeCurrent() else { throw PulseIntentError.nothingPlaying }
        return .result(dialog: liked ? "Added to Liked Songs" : "Removed from Liked Songs")
    }
}

// MARK: - Control Center buttons

struct ShuffleLikedIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Shuffle Liked Songs"
    static var description = IntentDescription("Shuffles your Liked Songs in Da Barre.")
    init() {}
    @MainActor
    func perform() async throws -> some IntentResult {
        guard try await commandHandler().playLibraryItem(id: LibrarySnapshot.likedSongsID, shuffle: true) else { throw PulseIntentError.notFound }
        return .result()
    }
}

struct OpenDaBarreIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Da Barre"
    static var openAppWhenRun = true
    init() {}
    func perform() async throws -> some IntentResult { .result() }
}

// MARK: - Play anything (Control Center, Lock Screen, Home Screen, Action button, Shortcuts)

/// Liked, all songs, a folder, playlist, album, artist or a sound.
struct PlayTargetEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Music"
    static var defaultQuery = PlayTargetQuery()
    var id: String
    var name: String
    var detail: String
    var symbol: String
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: detail.isEmpty ? nil : "\(detail)", image: .init(systemName: symbol))
    }
    init(_ t: LibrarySnapshot.PlayTarget) { id = t.id; name = t.name; detail = t.detail; symbol = t.symbol }
}

struct PlayTargetQuery: EntityStringQuery {
    private func all() -> [PlayTargetEntity] { LibrarySnapshot.load().allTargets.map(PlayTargetEntity.init) }
    func entities(for identifiers: [String]) async throws -> [PlayTargetEntity] {
        let wanted = Set(identifiers); return all().filter { wanted.contains($0.id) }
    }
    func entities(matching string: String) async throws -> [PlayTargetEntity] {
        let q = TextNormalizer.norm(string)
        guard !q.isEmpty else { return all() }
        return all().filter { TextNormalizer.norm($0.name).contains(q) || TextNormalizer.norm($0.detail).contains(q) }
    }
    func suggestedEntities() async throws -> [PlayTargetEntity] { all() }
}

enum PlayStyle: String, AppEnum {
    case play, shuffle, mix
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "How"
    static var caseDisplayRepresentations: [PlayStyle: DisplayRepresentation] = [
        .play: DisplayRepresentation(title: "Play", image: .init(systemName: "play.fill")),
        .shuffle: DisplayRepresentation(title: "Shuffle", image: .init(systemName: "shuffle")),
        .mix: DisplayRepresentation(title: "Mix (playlists & folders)", image: .init(systemName: "dial.medium.fill")),
    ]
    var symbol: String { switch self { case .play: "play.fill"; case .shuffle: "shuffle"; case .mix: "dial.medium.fill" } }
}

struct PlayAnythingIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play in Da Barre"
    static var description = IntentDescription("Plays, shuffles or mixes any folder, playlist, album, artist or sound in Da Barre.")
    @Parameter(title: "Music") var target: PlayTargetEntity
    @Parameter(title: "How", default: .play) var style: PlayStyle
    static var parameterSummary: some ParameterSummary { Summary("\(\.$style) \(\.$target)") }
    init() {}
    init(target: PlayTargetEntity, style: PlayStyle) { self.target = target; self.style = style }
    @MainActor
    func perform() async throws -> some IntentResult {
        guard try await commandHandler().playTarget(id: target.id, mode: style.rawValue) else { throw PulseIntentError.notFound }
        return .result()
    }
}

/// The button of a configurable control (its music can still be unset).
struct PlayPickedIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play picked music"
    static var isDiscoverable = false
    @Parameter(title: "Music") var target: PlayTargetEntity?
    @Parameter(title: "How", default: .shuffle) var style: PlayStyle
    init() {}
    init(target: PlayTargetEntity?, style: PlayStyle) { self.target = target; self.style = style }
    @MainActor
    func perform() async throws -> some IntentResult {
        guard let target else { throw PulseIntentError.notFound }
        guard try await commandHandler().playTarget(id: target.id, mode: style.rawValue) else { throw PulseIntentError.notFound }
        return .result()
    }
}

/// What a configurable Control Center / Lock Screen control plays.
@available(iOS 18.0, *)
struct PlayAnythingControlConfig: ControlConfigurationIntent {
    static var title: LocalizedStringResource = "Da Barre shortcut"
    @Parameter(title: "Music") var target: PlayTargetEntity?
    @Parameter(title: "How", default: .shuffle) var style: PlayStyle
    init() {}
}

/// What a Lock Screen / Home Screen "play" widget plays.
struct PlayAnythingWidgetConfig: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Da Barre shortcut"
    static var description = IntentDescription("Pick what this button plays.")
    @Parameter(title: "Music") var target: PlayTargetEntity?
    @Parameter(title: "How", default: .shuffle) var style: PlayStyle
    init() {}
}
