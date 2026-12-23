import Foundation
import AVFoundation
import UIKit
import WatchConnectivity
import PulseKit

/// iPhone side of WatchConnectivity: publishes now-playing to the watch, runs the watch's remote
/// commands, and copies playlists to the watch for offline listening.
@MainActor @Observable
final class PhoneWatchSession: NSObject {
    private(set) var isPaired = false
    private(set) var isWatchAppInstalled = false
    private(set) var isReachable = false
    /// Songs still on their way to the watch (being prepared + queued with WatchConnectivity).
    /// Recounted from the real queue on every change, so it can't drift.
    private(set) var pendingTransfers = 0
    /// Songs per playlist still being prepared (transcoded) before they're handed to WatchConnectivity.
    @ObservationIgnored private var preparing: [String: Int] = [:]
    /// Playlists the watch removed while their songs were still being prepared.
    @ObservationIgnored private var cancelled: Set<String> = []

    private func recount(excluding finished: WCSessionFileTransfer? = nil) {
        let queued = session?.outstandingFileTransfers.filter { $0 !== finished && !$0.progress.isCancelled }.count ?? 0
        pendingTransfers = preparing.values.reduce(0, +) + queued
    }

    /// The watch removed a download: cancel whatever of it is still being prepared or sent.
    /// Erase Da Barre: the watch forgets its downloads and library too (delivered whenever it's next in reach).
    func eraseWatch() {
        guard let s = session, s.isPaired, s.isWatchAppInstalled else { return }
        s.transferUserInfo([WatchKeys.eraseAll: Date().timeIntervalSince1970])
        if s.isReachable { s.sendMessage([WatchKeys.eraseAll: Date().timeIntervalSince1970], replyHandler: nil, errorHandler: nil) }
    }

    func cancelSync(_ playlistID: String) {
        guard let s = session else { return }
        let all = playlistID == "*"
        if all { cancelled.formUnion(preparing.keys); preparing = [:] }
        else { cancelled.insert(playlistID); preparing[playlistID] = nil }
        for t in s.outstandingFileTransfers where all || (t.file.metadata?[WatchKeys.filePlaylistID] as? String) == playlistID {
            t.cancel()
        }
        recount()
    }

    @ObservationIgnored private weak var services: AppServices?
    @ObservationIgnored private var lastSent: NowPlayingSnapshot?

    /// How the watch app looks; changing it updates the watch right away.
    var prefs: WatchPrefs = (UserDefaults.standard.data(forKey: "watch.prefs")).flatMap { try? JSONDecoder().decode(WatchPrefs.self, from: $0) } ?? WatchPrefs() {
        didSet {
            guard prefs != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(prefs), forKey: "watch.prefs")
            if let s = session, s.isPaired, s.isWatchAppInstalled { try? s.updateApplicationContext(nowPlayingPayload()) }
        }
    }

    var statusText: String {
        guard WCSession.isSupported() else { return "Not supported" }
        if !isPaired { return "No Apple Watch paired" }
        if !isWatchAppInstalled { return "Install Da Barre on your watch" }
        if pendingTransfers > 0 { return "Sending \(pendingTransfers) song\(pendingTransfers == 1 ? "" : "s")…" }
        return isReachable ? "Connected" : "Ready"
    }

    func reloadPrefs() {
        if let d = UserDefaults.standard.data(forKey: "watch.prefs"), let p = try? JSONDecoder().decode(WatchPrefs.self, from: d) { prefs = p }
    }

    @ObservationIgnored private var volumeObservation: NSKeyValueObservation?

    func activate(services: AppServices) {
        self.services = services
        guard WCSession.isSupported() else { return }
        // Tell the watch when the iPhone's volume moves (crown or buttons) so its ring can appear.
        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { _, change in
            guard let v = change.newValue else { return }
            Task { @MainActor in
                guard WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
                WCSession.default.sendMessage([WatchKeys.volume: Double(v)], replyHandler: nil, errorHandler: nil)
            }
        }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private var session: WCSession? {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return nil }
        return WCSession.default
    }

    // MARK: Phone -> watch

    func sendNowPlaying(_ snap: NowPlayingSnapshot) {
        guard let s = session, s.isPaired, s.isWatchAppInstalled else { return }
        // Position-only changes are extrapolated on the watch; don't spam the context.
        if let last = lastSent, last.songID == snap.songID, last.isPlaying == snap.isPlaying, last.isLiked == snap.isLiked,
           abs(last.elapsed(at: Date()) - snap.elapsed) < 2 { return }
        lastSent = snap
        try? s.updateApplicationContext(nowPlayingPayload())
    }

    func sendPlaylistList() {
        guard let s = session, s.isReachable else { return }
        if let data = WatchCoding.encode(playlistsForWatch()) {
            s.sendMessage([WatchKeys.playlists: data], replyHandler: nil, errorHandler: nil)
        }
    }

    /// Liked Songs, then the library tree: the one list the watch always gets.
    private func playlistsForWatch() -> [LibrarySnapshot.PlaylistSummary] {
        guard let lib = services?.library else { return [] }
        let liked = LibrarySnapshot.PlaylistSummary(id: LibrarySnapshot.likedSongsID, name: "Liked Songs", folderPath: "",
                                                    songCount: lib.likedSongIDs.count, accentHex: "#ff4f8b", artworkFile: nil, isFolder: false)
        return [liked] + libraryTree()
    }

    /// Your library as the watch shows it: every folder and playlist in order, each knowing its folder.
    func libraryTree() -> [LibrarySnapshot.PlaylistSummary] {
        guard let lib = services?.library else { return [] }
        var out: [LibrarySnapshot.PlaylistSummary] = []
        func walk(_ items: [LibraryItemID], parent: String?) {
            for item in items {
                let name = lib.db.name(of: item)
                guard !name.isEmpty else { continue }
                let art = lib.artworkKey(for: item)
                out.append(.init(id: item.rawID, name: name, folderPath: "", songCount: lib.db.songIDs(in: item).count,
                                 accentHex: lib.accentHex(forArtwork: art), artworkFile: nil, isFolder: item.isFolder, parentID: parent))
                if case .folder(let fid) = item { walk(lib.db.children(of: fid), parent: fid) }
            }
        }
        walk(lib.db.rootItems, parent: nil)
        return out
    }

    /// Copy a playlist to the watch. Large lossless files are converted to AAC first: watch storage
    /// is small and transfers go over Bluetooth/Wi-Fi in the background, so smaller is faster.
    /// `have`: songs the watch says it already has.
    func syncPlaylist(_ playlistID: String, have: Set<SongID> = []) {
        let isLiked = playlistID == LibrarySnapshot.likedSongsID
        guard let s = session, s.isPaired, s.isWatchAppInstalled, let services,
              isLiked || services.library.db.playlists[playlistID] != nil else {
            services?.ui.toast = "Pair an Apple Watch with Da Barre installed to sync"
            return
        }
        let library = services.library
        let name = isLiked ? "Liked Songs" : (library.db.playlists[playlistID]?.name ?? "Playlist")
        let ids = isLiked ? library.likedSongIDs : library.db.songIDs(in: .playlist(playlistID))
        let songs = ids.compactMap { library.song($0) }
        let items = songs.map { WatchSyncManifest.Item(id: $0.id, title: $0.title, artist: $0.displayArtist,
                                                       duration: $0.duration, fileName: $0.id,
                                                       album: $0.album.isEmpty ? nil : $0.album, genre: $0.genre.isEmpty ? nil : $0.genre) }   // watch adds the extension it receives
        let accent = isLiked ? "#ff4f8b" : AccentPalette.tuned(library.accentHex(forArtwork: library.artworkKey(for: .playlist(playlistID)))).hex
        let manifest = WatchSyncManifest(id: playlistID, name: name, accentHex: accent, items: items)
        if let data = WatchCoding.encode(manifest) { s.transferUserInfo([WatchKeys.manifest: data]) }

        let missing = songs.filter { !have.contains($0.id) }
        services.ui.toast = missing.isEmpty ? "“\(name)” is already on your Apple Watch" : "Sending “\(name)” to Apple Watch"
        let files = missing.compactMap { song in library.fileURL(for: song).map { (song.id, $0) } }
        cancelled.remove(playlistID)
        preparing[playlistID, default: 0] += files.count
        recount()
        // Keep preparing for a while if you leave the app; once a file is handed over, iOS and watchOS
        // finish the transfer on their own (the apps don't need to be open).
        let bg = UIApplication.shared.beginBackgroundTask(withName: "watch-sync")
        // Two at a time on the charger, one on battery (it's real work for the phone).
        UIDevice.current.isBatteryMonitoringEnabled = true
        let parallel = [UIDevice.BatteryState.charging, .full].contains(UIDevice.current.batteryState) && !ProcessInfo.processInfo.isLowPowerModeEnabled ? 2 : 1
        Task.detached(priority: .utility) {
            // Two songs at a time; each is handed to WatchConnectivity the moment it's ready.
            await withTaskGroup(of: (SongID, URL?).self) { group in
                var next = 0
                while next < min(parallel, files.count) {
                    let (id, url) = files[next]; next += 1
                    group.addTask { (id, await WatchTranscoder.prepare(url, songID: id)) }
                }
                while let (id, out) = await group.next() {
                    let stop = await MainActor.run { () -> Bool in
                        guard !self.cancelled.contains(playlistID) else { return true }
                        self.preparing[playlistID] = max(0, (self.preparing[playlistID] ?? 1) - 1)
                        if self.preparing[playlistID] == 0 { self.preparing[playlistID] = nil }
                        if let out { s.transferFile(out, metadata: [WatchKeys.fileSongID: id, WatchKeys.filePlaylistID: playlistID]) }
                        self.recount()
                        return false
                    }
                    if stop { group.cancelAll(); break }
                    if next < files.count {
                        let (nid, nurl) = files[next]; next += 1
                        group.addTask { (nid, await WatchTranscoder.prepare(nurl, songID: nid)) }
                    }
                }
            }
            await MainActor.run { UIApplication.shared.endBackgroundTask(bg) }
        }
    }

    // MARK: Library tabs on the watch

    private static func groupKey(_ kind: String, _ s: Song) -> String? {
        switch kind {
        case "albums": return s.album.isEmpty || s.albumIsGuess ? nil : s.album + "\u{1F}" + TextNormalizer.primaryArtist(s.displayArtist)
        case "artists": let a = TextNormalizer.primaryArtist(s.displayArtist); return a.isEmpty ? nil : a
        case "genres": return s.genre.isEmpty ? nil : s.genre
        default: return nil
        }
    }

    private func browseRows(_ kind: String) -> [WatchBrowseRow] {
        guard let lib = services?.library else { return [] }
        let songs = lib.db.songs.values.filter { $0.rootID != LibraryStore.extraRootID }
        switch kind {
        case "songs":
            return songs.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.prefix(600)
                .map { WatchBrowseRow(id: $0.id, title: $0.title, subtitle: $0.displayArtist) }
        case "liked":
            return lib.likedSongIDs.prefix(600).compactMap { lib.song($0) }
                .map { WatchBrowseRow(id: $0.id, title: $0.title, subtitle: $0.displayArtist) }
        default:
            var groups: [String: (title: String, sub: String, n: Int)] = [:]
            for s in songs {
                guard let k = Self.groupKey(kind, s) else { continue }
                let parts = k.components(separatedBy: "\u{1F}")
                groups[k, default: (parts[0], parts.count > 1 ? parts[1] : "", 0)].n += 1
            }
            var art: [String: SongID] = [:]
            for s in songs where s.artworkKey != nil { if let k = Self.groupKey(kind, s), art[k] == nil { art[k] = s.id } }
            return groups.map { WatchBrowseRow(id: $0.key, title: $0.value.title, subtitle: $0.value.sub, count: $0.value.n, art: art[$0.key]) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    private func groupSongs(_ value: String) -> [Song] {
        guard let lib = services?.library, let bar = value.firstIndex(of: "|") else { return [] }
        let kind = String(value[..<bar]), key = String(value[value.index(after: bar)...])
        return lib.db.songs.values.filter { Self.groupKey(kind, $0) == key }
            .sorted { ($0.discNumber, $0.trackNumber, $0.title) < ($1.discNumber, $1.trackNumber, $1.title) }
    }

    // MARK: Watch -> phone

    /// The newest watch command handled (watch clock), echoed in every state we send.
    @ObservationIgnored private var lastWatchSeq: Double = 0

    private func handle(_ message: [String: Any]) -> [String: Any] {
        guard let raw = message[WatchKeys.command] as? String, let cmd = WatchCommand(rawValue: raw), let services else { return [:] }
        if let seq = message[WatchKeys.seq] as? Double {
            // A command that arrives after a newer one (a queued userInfo, a retry) is stale: don't replay it.
            if seq < lastWatchSeq, [.togglePlayPause, .play, .pause, .next, .previous].contains(cmd) { return nowPlayingPayload() }
            lastWatchSeq = max(lastWatchSeq, seq)
        }
        let player = services.player
        switch cmd {
        case .togglePlayPause: player.togglePlayPause()
        case .play: player.play()
        case .pause: player.pause()
        case .next: player.next()
        case .previous: player.previous()
        case .toggleLike: _ = player.toggleLikeCurrent()
        case .setVolume: break   // Da Barre's own volume only changes when you move it on the iPhone
        case .playPlaylist: if let id = message[WatchKeys.value] as? String { _ = player.playLibraryItem(id: id, shuffle: false) }
        case .listPlaylists:
            // Liked Songs always leads (the watch used to lose it, then get it back, on every refresh)
            return WatchCoding.encode(playlistsForWatch()).map { [WatchKeys.playlists: $0] } ?? [:]
        case .requestSync: if let id = message[WatchKeys.value] as? String { syncPlaylist(id, have: Set(message[WatchKeys.have] as? [String] ?? [])) }
        case .playItem:
            if let id = message[WatchKeys.value] as? String {
                if let start = message[WatchKeys.fileSongID] as? String {
                    let lib = services.library
                    let ids = id == LibrarySnapshot.likedSongsID ? lib.likedSongIDs : lib.db.songIDs(in: .playlist(id))
                    let name = id == LibrarySnapshot.likedSongsID ? "Liked Songs" : (lib.db.playlists[id]?.name ?? "Playlist")
                    player.play(ids, startingAt: ids.firstIndex(of: start) ?? 0,
                                from: PlaybackSource(kind: id == LibrarySnapshot.likedSongsID ? .liked : .playlist, label: name, reference: id), shuffle: false)
                } else {
                    _ = player.playLibraryItem(id: id, shuffle: message[WatchKeys.shuffle] as? Bool ?? false)
                }
            }
        case .lyrics:
            guard let id = message[WatchKeys.value] as? String, let song = services.library.song(id) else { return [:] }
            Task { [weak self] in
                let l = await services.library.lyrics(for: song)
                let snap = LyricsSnapshot(songID: id, lines: (l?.synced ?? []).map { LyricsSnapshot.Line(time: $0.time, text: $0.text) },
                                          plain: l?.synced == nil ? (l?.plain ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : [])
                guard let self, let s = self.session, s.isReachable, let data = WatchCoding.encode(Self.trim(snap)) else { return }
                s.sendMessage([WatchKeys.lyrics: data], replyHandler: nil, errorHandler: nil)
            }
        case .playlistTracks:
            guard let id = message[WatchKeys.value] as? String else { return [:] }
            let lib = services.library
            let ids = id == LibrarySnapshot.likedSongsID ? lib.likedSongIDs : lib.db.songIDs(in: .playlist(id))
            let items = ids.prefix(300).compactMap { lib.song($0) }.map {
                WatchSyncManifest.Item(id: $0.id, title: $0.title, artist: $0.displayArtist, duration: $0.duration, fileName: $0.id,
                                       album: $0.album.isEmpty ? nil : $0.album, genre: $0.genre.isEmpty ? nil : $0.genre)
            }
            var reply: [String: Any] = WatchCoding.encode(items).map { [WatchKeys.tracks: $0] } ?? [:]
            reply[WatchKeys.value] = id
            return reply
        case .covers:
            guard let ids = message[WatchKeys.value] as? [String] else { return [:] }
            var out: [String: Data] = [:]
            for id in ids.prefix(6) {
                // "t:<song id>": a small tile of that song's cover (rows and grids)
                if id.hasPrefix("t:"), let song = services.library.song(String(id.dropFirst(2))) {
                    if let key = song.artworkKey, let data = thumbnail(key, px: 160, limit: 9_000) { out[id] = data }
                    continue
                }
                // A song id asks for that song's cover, big (what the watch plays itself); otherwise a playlist/folder tile.
                if let song = services.library.song(id) {
                    if let key = song.artworkKey, let data = thumbnail(key, px: 448, limit: 48_000) { out[id] = data }
                    continue
                }
                let lib = services.library
                let key = id == LibrarySnapshot.likedSongsID ? nil : (lib.db.folders[id] != nil ? lib.artworkKey(for: .folder(id)) : lib.artworkKey(for: .playlist(id)))
                if let key, let data = thumbnail(key, px: 220, limit: 14_000) { out[id] = data }
            }
            return [WatchKeys.covers: out]
        case .toggleLikeSong: if let id = message[WatchKeys.value] as? String { services.library.toggleLike(id) }
        case .cancelSync: if let id = message[WatchKeys.value] as? String { cancelSync(id) }
        case .browse:
            guard let kind = message[WatchKeys.value] as? String else { return [:] }
            var reply: [String: Any] = WatchCoding.encode(browseRows(kind)).map { [WatchKeys.rows: $0] } ?? [:]
            reply[WatchKeys.value] = kind
            return reply
        case .browseGroup:
            guard let v = message[WatchKeys.value] as? String else { return [:] }
            let items = groupSongs(v).prefix(400).map { s in
                WatchSyncManifest.Item(id: s.id, title: s.title, artist: s.displayArtist, duration: s.duration, fileName: s.id,
                                       album: s.album.isEmpty ? nil : s.album, genre: s.genre.isEmpty ? nil : s.genre)
            }
            var reply: [String: Any] = WatchCoding.encode(Array(items)).map { [WatchKeys.tracks: $0] } ?? [:]
            reply[WatchKeys.value] = v
            return reply
        case .playSongs:
            guard let ids = message[WatchKeys.value] as? [String], !ids.isEmpty else { return [:] }
            let start = (message[WatchKeys.fileSongID] as? String).flatMap { ids.firstIndex(of: $0) } ?? 0
            player.play(ids, startingAt: start, from: PlaybackSource(kind: .watch, label: "From your watch"), shuffle: false)
        case .toggleShuffle: player.toggleShuffle()
        case .cycleRepeat: player.cycleRepeat()
        case .hideSong: if let id = message[WatchKeys.value] as? String { services.hide(id) }
        case .playMix: if let id = message[WatchKeys.value] as? String { MixStore.shared.play(itemID: id, library: services.library, player: player) }
        case .state: break
        }
        return nowPlayingPayload()
    }

    /// Now-playing state plus a small cover, shuffle and repeat, for the watch.
    /// Lyrics of the song playing here, for the watch's Lyrics page.
    @ObservationIgnored private var lastLyrics: LyricsSnapshot?
    func sendLyrics(_ l: LyricsSnapshot) {
        lastLyrics = l
        guard let s = session, s.isPaired, s.isWatchAppInstalled else { return }
        try? s.updateApplicationContext(nowPlayingPayload())
    }

    private func nowPlayingPayload() -> [String: Any] {
        guard let services else { return (try? JSONEncoder().encode(prefs)).map { [WatchKeys.prefs: $0] } ?? [:] }
        let player = services.player
        let key = player.currentSong?.artworkKey
        let art = key.flatMap { services.library.artwork.exportWidgetThumbnail($0) }
        var d: [String: Any] = WatchCoding.encode(player.snapshot(artworkFile: art)).map { [WatchKeys.nowPlaying: $0] } ?? [:]
        if let key, let data = thumbnail(key, px: 448, limit: 48_000) { d[WatchKeys.nowPlayingArt] = data }
        if let p = try? JSONEncoder().encode(prefs) { d[WatchKeys.prefs] = p }
        d[WatchKeys.shuffle] = player.settings.shuffle
        d[WatchKeys.repeatMode] = player.settings.repeatMode.rawValue
        d[WatchKeys.ack] = lastWatchSeq
        d[WatchKeys.stamp] = Date().timeIntervalSince1970
        if let l = lastLyrics, l.songID == player.currentSongID, let data = WatchCoding.encode(Self.trim(l)) { d[WatchKeys.lyrics] = data }
        return d
    }

    /// Keeps lyrics small enough for a WatchConnectivity message.
    nonisolated static func trim(_ l: LyricsSnapshot) -> LyricsSnapshot {
        var l = l
        if l.lines.count > 220 { l.lines = Array(l.lines.prefix(220)) }
        if l.plain.count > 120 { l.plain = Array(l.plain.prefix(120)) }
        l.delay = 0
        return l
    }

    /// A cover sized for the watch, squeezed under `limit` bytes so it still fits in a message.
    private func thumbnail(_ key: String, px: Int, limit: Int = 48_000) -> Data? {
        guard let name = services?.library.artwork.exportWidgetThumbnail(key, maxPixel: px),
              let data = try? Data(contentsOf: AppGroup.widgetArtDirectory.appendingPathComponent(name)) else { return nil }
        if data.count <= limit { return data }
        guard let img = UIImage(data: data) else { return nil }
        for q in [0.6, 0.45, 0.3] as [CGFloat] {
            if let d = img.jpegData(compressionQuality: q), d.count <= limit { return d }
        }
        return nil
    }

    private func refreshState() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        isPaired = s.isPaired
        isWatchAppInstalled = s.isWatchAppInstalled
        isReachable = s.isReachable
    }
}

extension PhoneWatchSession: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.refreshState() }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() } // switching watches
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in self.refreshState() } }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) { Task { @MainActor in self.refreshState() } }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        // Messages arrive on a background queue; hop to the main actor and reply from there.
        let box = UncheckedSendable(message)
        let reply = UncheckedSendable(replyHandler)
        Task { @MainActor in
            await AppServices.shared.start()
            reply.value(self.handle(box.value))
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let box = UncheckedSendable(message)
        // may have been launched in the background for this: the library has to be loaded first
        Task { @MainActor in await AppServices.shared.start(); _ = self.handle(box.value) }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        // Temporary transcodes are ours to clean up.
        let url = fileTransfer.file.fileURL
        if url.path.hasPrefix(FileManager.default.temporaryDirectory.path) { try? FileManager.default.removeItem(at: url) }
        let box = UncheckedSendable(fileTransfer)
        Task { @MainActor in self.recount(excluding: box.value) }
    }

    /// Commands the watch queued while the phone was out of reach (e.g. removing a download).
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        let box = UncheckedSendable(userInfo)
        Task { @MainActor in await AppServices.shared.start(); _ = self.handle(box.value) }
    }
}

/// WatchConnectivity hands us non-Sendable dictionaries/closures on its own queue.
struct UncheckedSendable<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

/// Makes a small watch copy of a song: 128 kbps AAC (about a third of a 320 kbps MP3), which is what
/// makes watch downloads fast. Copies are kept (Caches/watch) so re-syncing a playlist sends right away.
enum WatchTranscoder {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("watch", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func prepare(_ url: URL, songID: SongID) async -> URL? {
        let safeID = songID.replacingOccurrences(of: "/", with: "_")
        let dest = dir.appendingPathComponent("\(safeID).m4a")
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let asset = AVURLAsset(url: url)
        let seconds = (try? await asset.load(.duration).seconds) ?? 0
        // Already small AAC (≤ ~160 kbps): send as is.
        if (ext == "m4a" || ext == "aac"), seconds > 0, Double(size) * 8 / seconds <= 170_000 {
            let copy = dir.appendingPathComponent("\(safeID).\(ext)")
            try? FileManager.default.removeItem(at: copy)
            return (try? FileManager.default.copyItem(at: url, to: copy)).map { copy }
        }
        if await encode(asset, to: dest) { return dest }
        // Fallback: Apple's preset
        try? FileManager.default.removeItem(at: dest)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return nil }
        export.outputURL = dest
        export.outputFileType = .m4a
        await export.export()
        return export.status == .completed ? dest : nil
    }

    /// Decode -> 128 kbps stereo AAC, faster than real time many times over.
    private static func encode(_ asset: AVURLAsset, to dest: URL) async -> Bool {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return false }
        let tmp = dest.deletingPathExtension().appendingPathExtension("part.m4a")
        try? FileManager.default.removeItem(at: tmp)
        guard let writer = try? AVAssetWriter(outputURL: tmp, fileType: .m4a) else { return false }
        let pcm = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
        ])
        pcm.alwaysCopiesSampleData = false
        guard reader.canAdd(pcm) else { return false }
        reader.add(pcm)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
        ])
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        var ok = true
        while ok {
            if input.isReadyForMoreMediaData {
                if let buf = pcm.copyNextSampleBuffer() { ok = input.append(buf) } else { break }
            } else {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
        }
        input.markAsFinished()
        if !ok || reader.status == .failed { writer.cancelWriting(); return false }
        await writer.finishWriting()
        guard writer.status == .completed else { return false }
        try? FileManager.default.removeItem(at: dest)
        return (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil
    }
}
