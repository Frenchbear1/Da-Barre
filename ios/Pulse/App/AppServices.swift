import SwiftUI
import WidgetKit
import ActivityKit
import PulseKit

/// Wires the shared pieces together: library <-> player <-> widgets / Live Activity / watch.
@MainActor @Observable
final class AppServices {
    static let shared = AppServices()

    let library = LibraryStore.shared
    let player = PlayerEngine.shared
    let ui = UIState()
    @ObservationIgnored let widgets = WidgetBridge()
    @ObservationIgnored let liveActivity = LiveActivityController()
    @ObservationIgnored let watch = PhoneWatchSession()

    var appearance: AppearanceSettings {
        didSet { appearanceStore.save(appearance) }
    }
    @ObservationIgnored private let appearanceStore = SettingsStore<AppearanceSettings>(key: "pulse.appearance")

    /// Accent + partner colours for the current song (when "accent from album art" is on).
    var theme: PulseTheme {
        PulseTheme(appearance: appearance,
                   artworkHex: appearance.accentMode == .dynamic ? library.accentHex(forArtwork: player.currentSong?.artworkKey) : nil)
    }

    @ObservationIgnored private var started = false
    @ObservationIgnored private var startTask: Task<Void, Never>?

    private init() {
        appearance = SettingsStore<AppearanceSettings>(key: "pulse.appearance").load(or: AppearanceSettings())
        // Swiped away from the app switcher: clear the Dynamic Island / Lock Screen player.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let s = AppServices.shared
                s.player.shutdown()
                s.liveActivity.endAll()
            }
        }
    }

    /// Idempotent; also awaited by intents when the app was launched in the background.
    func start() async {
        if let startTask { await startTask.value; return }
        let t = Task { await self.boot() }
        startTask = t
        await t.value
    }

    private func boot() async {
        await library.load()
        library.loadExtras()
        // One-time: earlier versions let the watch crown / iCloud drag Da Barre's volume down. Back to 100%.
        if !UserDefaults.standard.bool(forKey: "volume.reset.v2") {
            player.settings.volume = 1; player.settings.muted = false
            UserDefaults.standard.set(true, forKey: "volume.reset.v2")
        }
        // The Lyrics widget used to share the CarPlay lyrics delay; it starts from that value once.
        if UserDefaults.standard.object(forKey: "lyrics.widgetDelay") == nil {
            UserDefaults.standard.set(UserDefaults.standard.double(forKey: "carplay.lyricsDelay"), forKey: "lyrics.widgetDelay")
        }
        liveActivity.endAll()
        player.onError = { [weak self] text in self?.ui.toast = text }   // these used to fail silently
        player.attach(library: library)
        MixStore.shared.start(library: library)
        MixStore.shared.resume(player: player)
        player.onStateChange = { [weak self] change in self?.playerChanged(change) }
        library.onDidChange = { [weak self] in self?.libraryChanged() }
        watch.activate(services: self)
        CloudSync.shared.start(services: self)
        RemoteControl.shared.connect()
        checkIncoming()
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppServices.shared.checkIncoming() }
        }
        libraryChanged()
        playerChanged(.track)
        // Pick up files dropped into Pulse's folder in Files, and changes in linked folders.
        Task { await library.rescanAll(); Task { await self.applyICloudChoices() }; await VideoLibrary.shared.rescan(); _ = await library.enrichFromMusicBrainz(); await library.fillMissingGenres() }
    }

    /// Shares that arrived by cable (Windows "Send by cable", or dragged into Apple Devices › Files ›
    /// Da Barre): Documents/Incoming/*.zip and Da Barre share zips at the top of Documents. Imported
    /// one at a time, then removed.
    func checkIncoming() {
        guard ui.receive == nil else { return }
        let fm = FileManager.default, docs = LibraryStore.documentsURL
        let incoming = docs.appendingPathComponent("Incoming", isDirectory: true)
        // Share files (.zip) and share folders (manifest.json inside), dropped in with Apple Devices or sent by cable.
        let isFolderShare: (URL) -> Bool = { u in (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && fm.fileExists(atPath: u.appendingPathComponent("manifest.json").path) }
        var zips = ((try? fm.contentsOfDirectory(at: incoming, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "zip" || isFolderShare($0) }
        zips += ((try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "zip" || isFolderShare($0) }
        // Still being copied in (anything in it changed in the last few seconds)? Look again shortly.
        let newest: (URL) -> Date = { u in
            var d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if isFolderShare(u), let e = fm.enumerator(at: u, includingPropertiesForKeys: [.contentModificationDateKey]) {
                for case let f as URL in e { if let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, m > d { d = m } }
            }
            return d
        }
        let settled = zips.filter { Date().timeIntervalSince(newest($0)) > 4 }
        // A share folder still arriving before its manifest.json: look again shortly.
        let arriving = ((try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .contains { $0.lastPathComponent.hasPrefix("Da Barre - ") && !isFolderShare($0) && (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && Date().timeIntervalSince(newest($0)) < 600 }
        if arriving && settled.count == zips.count { Task { try? await Task.sleep(for: .seconds(4)); self.checkIncoming() } }
        if settled.count < zips.count {
            Task { try? await Task.sleep(for: .seconds(4)); self.checkIncoming() }
        }
        guard let next = settled.filter({ ShareImporter.isShare($0) }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first else { return }
        ui.showNowPlaying = false
        ui.receive = ReceiveRequest(file: next, deleteAfter: true)
    }

    /// Settings changed on another device (iCloud sync): pick them up live.
    func reloadSyncedSettings() {
        appearance = SettingsStore<AppearanceSettings>(key: "pulse.appearance").load(or: appearance)
        var synced = SettingsStore<PlaybackSettings>(key: "pulse.playback").load(or: player.settings)
        synced.volume = player.settings.volume   // volume is per device, never synced
        synced.muted = player.settings.muted
        player.settings = synced
        watch.reloadPrefs()
    }

    // MARK: - Fan-out of state changes

    private func playerChanged(_ change: PlayerEngine.StateChange) {
        switch change {
        case .track, .playState, .queue:
            let art = player.currentSong?.artworkKey.flatMap { library.artwork.exportWidgetThumbnail($0) }
            let snap = player.snapshot(artworkFile: art)
            widgets.publish(snap)
            watch.sendNowPlaying(snap)
            if change == .track { publishLyricsForWidget() }
            if change != .queue { Account.shared.publishNowPlaying(player, force: true) }
            RemoteControl.shared.announce()
        case .position:
            // Seeks: widgets/Live Activity extrapolate from the new timestamp.
            let snap = player.snapshot(artworkFile: player.currentSong?.artworkKey.flatMap { library.artwork.exportWidgetThumbnail($0) })
            widgets.publish(snap, reloadTimelines: false)
            widgets.nudgeLyrics()
            RemoteControl.shared.announce()
        }
        CarPlayCoordinator.shared.playerChanged(change)
    }

    @ObservationIgnored private var lyricsTask: Task<Void, Never>?
    /// Writes the current song's lyrics for the Lyrics widget (CarPlay Dashboard, Home Screen, StandBy).
    func refreshLyricsWidget() { publishLyricsForWidget() }

    // MARK: Lyrics on the system Now Playing card (CarPlay Dashboard, Lock Screen, Control Center)

    /// Settings › CarPlay › "Now Playing card shows": artist (default) or the line being sung.
    var cardShowsLyrics: Bool = UserDefaults.standard.bool(forKey: "card.lyrics") {
        didSet { UserDefaults.standard.set(cardShowsLyrics, forKey: "card.lyrics"); startCardLyrics() }
    }
    @ObservationIgnored private var cardLyrics: LyricsSnapshot?
    @ObservationIgnored private var cardTimer: Timer?
    private func startCardLyrics() {
        cardTimer?.invalidate(); cardTimer = nil
        guard cardShowsLyrics, cardLyrics != nil else { player.setNowPlayingSubtitle(nil); return }
        let t = Timer(timeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { AppServices.shared.tickCardLyrics() } }
        RunLoop.main.add(t, forMode: .common)
        cardTimer = t
        tickCardLyrics()
    }
    private func tickCardLyrics() {
        if CarPlayCoordinator.shared.nowPlayingOnScreen { player.setNowPlayingSubtitle(nil); return }
        guard let l = cardLyrics, l.songID == player.currentSongID, player.isPlaying else {
            if cardLyrics?.songID != player.currentSongID { player.setNowPlayingSubtitle(nil) }
            return
        }
        // Car stereos run behind the phone: use the CarPlay lyrics timing.
        let delay = UserDefaults.standard.double(forKey: "carplay.lyricsDelay")
        let i = l.activeIndex(at: player.currentTime - delay)
        let text = i.map { l.lines[$0].text.isEmpty ? "♪" : l.lines[$0].text }
        player.setNowPlayingSubtitle(text ?? player.currentSong?.displayArtist)
    }

    private func publishLyricsForWidget() {
        lyricsTask?.cancel()
        let delay = UserDefaults.standard.double(forKey: "lyrics.widgetDelay")
        guard let song = player.currentSong else { widgets.publish(LyricsSnapshot(delay: delay)); return }
        let id = song.id
        if library.onLyricsImproved == nil {
            library.onLyricsImproved = { [weak self] improved in if self?.player.currentSongID == improved { self?.publishLyricsForWidget() } }
        }
        lyricsTask = Task { [weak self] in
            let l = await self?.library.lyrics(for: song)
            // Get the next songs' lyrics ready too (looked up, and timed by listening if needed).
            if let self {
                let next = (self.player.queue.upNext + self.player.queue.upcoming(max: 2).map(\.id)).prefix(2).compactMap { self.library.song($0) }
                self.library.prefetchLyrics(Array(next))
            }
            guard let self, !Task.isCancelled, self.player.currentSongID == id else { return }
            let lines = (l?.synced ?? []).map { LyricsSnapshot.Line(time: $0.time, text: $0.text) }
            let allPlain = l?.synced == nil ? (l?.plain ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : []
            self.widgets.publish(LyricsSnapshot(songID: id, lines: lines, plain: Array(allPlain.prefix(8)), delay: delay))
            self.watch.sendLyrics(LyricsSnapshot(songID: id, lines: lines, plain: allPlain))
            self.cardLyrics = lines.isEmpty ? nil : LyricsSnapshot(songID: id, lines: lines, plain: [])
            self.startCardLyrics()
        }
    }

    @ObservationIgnored private var inventoryTask: Task<Void, Never>?

    /// On My iPhone › Da Barre › .dabarre/have.json: every song Da Barre has (title, artist, length).
    /// The Windows app reads it over the cable so it only sends songs that aren't here yet.
    private func writeInventory() {
        inventoryTask?.cancel()
        let songs = library.db.songs.values.filter { $0.remoteURL == nil && $0.rootID != LibraryStore.extraRootID }
            .map { ["t": $0.title, "a": $0.displayArtist, "d": Int($0.duration.rounded())] as [String: Any] }
        let dir = LibraryStore.documentsURL.appendingPathComponent(".dabarre", isDirectory: true)
        inventoryTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let body: [String: Any] = ["version": 1, "updated": Date().timeIntervalSince1970, "songs": songs]
            if let data = try? JSONSerialization.data(withJSONObject: body) {
                try? data.write(to: dir.appendingPathComponent("have.json"), options: .atomic)
            }
        }
    }

    /// iCloud Drive › Da Barre › .dabarre/index.json: which playlists each iCloud song is in (and liked),
    /// so a device that only keeps some playlists knows which songs to download. Written by devices that
    /// keep everything.
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    private func writeICloudIndex() {
        guard !CloudSync.shared.choices.onlyChosen, let root = LibraryStore.iCloudDocumentsURL else { return }
        indexTask?.cancel()
        let db = library.db
        var paths: [String: [String]] = [:]
        for (pid, p) in db.playlists { for sid in p.songIDs { if let s = db.songs[sid], s.rootID == LibraryRoot.iCloudID { paths[s.relativePath, default: []].append(pid) } } }
        let liked = db.liked.keys.compactMap { db.songs[$0] }.filter { $0.rootID == LibraryRoot.iCloudID }.map(\.relativePath)
        indexTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            let dir = root.appendingPathComponent(".dabarre", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let body: [String: Any] = ["version": 1, "paths": paths, "liked": liked]
            if let data = try? JSONSerialization.data(withJSONObject: body) {
                try? data.write(to: dir.appendingPathComponent("index.json"), options: .atomic)
            }
        }
    }

    /// Applies Settings › Sync › Choose what syncs to iCloud Drive: everything, or only the chosen
    /// playlists' songs on this device (the rest is removed locally and stays in iCloud).
    func applyICloudChoices() async {
        let c = CloudSync.shared.choices
        var wanted: Set<String>?
        if c.onlyChosen, let root = LibraryStore.iCloudDocumentsURL {
            let url = root.appendingPathComponent(".dabarre/index.json")
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            guard let d = try? Data(contentsOf: url), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                // The list from your iPhone hasn't arrived yet: change nothing, look again shortly.
                Task { try? await Task.sleep(for: .seconds(20)); await self.applyICloudChoices() }
                return
            }
            var set = Set<String>()
            for (path, pids) in (j["paths"] as? [String: [String]]) ?? [:] where !c.chosen.isDisjoint(with: pids) { set.insert(path) }
            if c.includeLiked { set.formUnion((j["liked"] as? [String]) ?? []) }
            wanted = set
        }
        let playing = player.currentSong.flatMap { $0.rootID == LibraryRoot.iCloudID ? $0.relativePath : nil }
        await library.connectICloudDrive(wanted: wanted, keep: playing)
    }

    private func libraryChanged() {
        writeInventory()
        writeICloudIndex()
        var snap = library.makeSnapshot()
        // Sounds too, so a Control Center / Lock Screen button can start rain or brown noise
        typealias T = LibrarySnapshot.PlayTarget
        snap.targets = (snap.targets ?? []) + NoiseGenerator.Kind.allCases.map { T(id: "noise:" + $0.rawValue, name: $0.name, kind: .noise, detail: "Built-in sound") }
            + SoundStore.shared.downloaded.map { T(id: "sound:\($0.id)", name: $0.sound.displayName, kind: .sound, detail: "Downloaded sound") }
        widgets.publish(snap)
        CarPlayCoordinator.shared.libraryChanged()
        watch.sendPlaylistList()
        ShortcutsVocabulary.refresh()
    }

    // MARK: - App lifecycle

    func didEnterBackground() {
        player.persistPosition()
        Task { await library.saveNow() }
    }

    /// Hide a song everywhere (library, playlists, shuffle, CarPlay, watch, your other devices); skips it if it's playing.
    func hide(_ id: SongID) {
        let title = library.song(id)?.title ?? "Song"
        let playing = player.currentSong?.id == id
        // Move on first: once it's hidden, the queue has lost its place and would skip an extra song.
        if playing { player.next() }
        library.setHidden([id], true)
        if player.currentSongID == id { player.pause() }   // it was the only song
        ui.toast = "Hidden: “\(title)” won’t play anywhere"
        CloudSync.shared.sync()
    }

    func didBecomeActive() {
        widgets.publish(player.snapshot(artworkFile: nil), reloadTimelines: false)
        RemoteControl.shared.connect()
    }

    /// Files opened with Pulse (share sheet / "Open in"): audio is imported, a .json is treated as
    /// a Pulse backup. Also handles pulse://nowplaying, pulse://liked and pulse://playlist/<id> from widgets.
    func open(_ url: URL) {
        if url.scheme == "pulse" {
            if url.host == "nowplaying" { ui.showNowPlaying = true }
            if url.host == "liked" {
                ui.showNowPlaying = false
                ui.selectedTab = .library
                ui.push(.liked)
            }
            if url.host == "receive", let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value.flatMap(URL.init(string:)) {
                ui.showNowPlaying = false
                ui.receive = ReceiveRequest(link: link)
            }
            if url.host == "playlist", let id = url.pathComponents.dropFirst().first {
                ui.showNowPlaying = false
                ui.selectedTab = .library
                ui.push(.playlist(id))
            }
            return
        }
        if url.scheme == "pulse" || url.scheme == "dabarre" { return }
        if url.pathExtension.lowercased() == "zip" { ui.showNowPlaying = false; ui.receive = ReceiveRequest(file: url); return }
        if url.pathExtension.lowercased() == "json" {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                do {
                    let r = try library.importBackup(data)
                    ui.toast = "Restored \(r.playlists) playlists, \(r.likes) likes (\(r.matchedSongs) songs matched)"
                } catch { ui.toast = error.localizedDescription }
            }
            return
        }
        Task {
            let n = await library.importFiles([url])
            ui.toast = n > 0 ? "Added to On This iPhone" : "Da Barre can't play that file"
        }
    }
}

/// App-side implementation of the intent/CarPlay/watch command surface.
@MainActor
final class AppCommandHandler: PlaybackCommandHandling {
    static let shared = AppCommandHandler()
    private var player: PlayerEngine { .shared }

    func prepare() async { await AppServices.shared.start() }
    func togglePlayPause() { player.togglePlayPause() }
    func play() { player.play() }
    func pause() { player.pause() }
    func nextTrack() { player.next() }
    func previousTrack() { player.previous() }
    func toggleLikeCurrent() -> Bool? { player.toggleLikeCurrent() }
    func playLibraryItem(id: String, shuffle: Bool) -> Bool { player.playLibraryItem(id: id, shuffle: shuffle) }

    func playTarget(id: String, mode: String) -> Bool {
        let lib = LibraryStore.shared
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return player.playLibraryItem(id: id, shuffle: mode == "shuffle") }
        let kind = parts[0], ref = parts[1], shuffle = mode == "shuffle"
        switch kind {
        case "liked": return player.playLibraryItem(id: LibrarySnapshot.likedSongsID, shuffle: shuffle)
        case "all":
            let ids = lib.db.songs.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.map(\.id)
            guard !ids.isEmpty else { return false }
            player.play(ids, from: .allSongs, shuffle: shuffle ? true : false); return true
        case "playlist", "folder":
            if mode == "mix" { return MixStore.shared.play(itemID: ref, library: lib, player: player) }
            return player.playLibraryItem(id: ref, shuffle: shuffle)
        case "album":
            guard let a = lib.index.album(ref), !a.songIDs.isEmpty else { return false }
            player.play(a.songIDs, from: PlaybackSource(kind: .album, label: a.name, reference: a.id), shuffle: shuffle ? true : false); return true
        case "artist":
            guard let a = lib.index.artist(ref), !a.songIDs.isEmpty else { return false }
            player.play(a.songIDs, from: PlaybackSource(kind: .artist, label: a.name, reference: a.id), shuffle: shuffle ? true : false); return true
        case "noise":
            guard let k = NoiseGenerator.Kind(rawValue: ref) else { return false }
            NoiseGenerator.shared.start(k); return true
        case "sound":
            guard let saved = SoundStore.shared.downloaded.first(where: { "\($0.id)" == ref }) else { return false }
            let cat = (SoundCategory.all + SoundCategory.music + SoundCategory.effects).first { $0.id == saved.category } ?? .search
            SoundStore.shared.play(saved.sound, category: cat); return true
        default: return false
        }
    }
}

enum AppTab: Hashable { case home, library, free, search, settings }

/// Transient UI state shared across screens.
@MainActor @Observable
final class UIState {
    var showNowPlaying = false
    /// "Get playlists from your PC" sheet.
    var receive: ReceiveRequest?
    var showQueue = false
    var toast: String? {
        didSet {
            guard toast != nil else { return }
            toastTask?.cancel()
            toastTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.6))
                if !Task.isCancelled { self?.toast = nil }
            }
        }
    }
    var selectedTab: AppTab = .home
    /// One navigation path per tab, so "Go to Album" from a menu pushes onto the visible stack.
    var paths: [AppTab: [Route]] = [:]
    func push(_ route: Route) {
        showNowPlaying = false
        showQueue = false
        paths[selectedTab, default: []].append(route)
    }
    /// Songs waiting for the "Add to playlist" sheet.
    var addToPlaylist: [SongID]?
    /// A sheet is up on top of Now Playing (queue, sound, info). Global sheets and toasts are
    /// presented by whatever is topmost, so they never wait for Now Playing to close.
    var nowPlayingPanelOpen = false
    /// 0 = main tabs, 1 = Now Playing, 2 = a panel on top of Now Playing.
    var topLayer: Int { showNowPlaying ? (nowPlayingPanelOpen ? 2 : 1) : 0 }
    @ObservationIgnored private var toastTask: Task<Void, Never>?
}
