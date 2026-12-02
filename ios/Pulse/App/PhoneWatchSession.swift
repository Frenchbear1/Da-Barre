import Foundation
import AVFoundation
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

    func activate(services: AppServices) {
        self.services = services
        guard WCSession.isSupported() else { return }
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
        guard let s = session, s.isReachable, let services else { return }
        let lib = services.library
        let liked = LibrarySnapshot.PlaylistSummary(id: LibrarySnapshot.likedSongsID, name: "Liked Songs", folderPath: "",
                                                    songCount: lib.likedSongIDs.count, accentHex: "#ff4f8b", artworkFile: nil, isFolder: false)
        if let data = WatchCoding.encode([liked] + lib.makeSnapshot().playlists.filter { !$0.isFolder && $0.id != LibrarySnapshot.likedSongsID }) {
            s.sendMessage([WatchKeys.playlists: data], replyHandler: nil, errorHandler: nil)
        }
    }

    /// Copy a playlist to the watch. Large lossless files are converted to AAC first: watch storage
    /// is small and transfers go over Bluetooth/Wi-Fi in the background, so smaller is faster.
    func syncPlaylist(_ playlistID: String) {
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
                                                       duration: $0.duration, fileName: $0.id) }   // watch adds the extension it receives
        let accent = isLiked ? "#ff4f8b" : AccentPalette.tuned(library.accentHex(forArtwork: library.artworkKey(for: .playlist(playlistID)))).hex
        let manifest = WatchSyncManifest(id: playlistID, name: name, accentHex: accent, items: items)
        if let data = WatchCoding.encode(manifest) { s.transferUserInfo([WatchKeys.manifest: data]) }

        services.ui.toast = "Sending “\(name)” to Apple Watch"
        let files = songs.compactMap { song in library.fileURL(for: song).map { (song.id, $0) } }
        cancelled.remove(playlistID)
        preparing[playlistID, default: 0] += files.count
        recount()
        Task.detached(priority: .utility) {
            for (id, url) in files {
                if await MainActor.run(body: { self.cancelled.contains(playlistID) }) { break }
                let out = await WatchTranscoder.prepare(url, songID: id)
                await MainActor.run {
                    guard !self.cancelled.contains(playlistID) else { return }
                    self.preparing[playlistID] = max(0, (self.preparing[playlistID] ?? 1) - 1)
                    if self.preparing[playlistID] == 0 { self.preparing[playlistID] = nil }
                    if let out { s.transferFile(out, metadata: [WatchKeys.fileSongID: id, WatchKeys.filePlaylistID: playlistID]) }
                    self.recount()
                }
            }
        }
    }

    // MARK: Watch -> phone

    private func handle(_ message: [String: Any]) -> [String: Any] {
        guard let raw = message[WatchKeys.command] as? String, let cmd = WatchCommand(rawValue: raw), let services else { return [:] }
        let player = services.player
        switch cmd {
        case .togglePlayPause: player.togglePlayPause()
        case .play: player.play()
        case .pause: player.pause()
        case .next: player.next()
        case .previous: player.previous()
        case .toggleLike: _ = player.toggleLikeCurrent()
        case .setVolume: if let v = message[WatchKeys.value] as? Double { player.setVolume(Float(v)) }
        case .playPlaylist: if let id = message[WatchKeys.value] as? String { _ = player.playLibraryItem(id: id, shuffle: false) }
        case .listPlaylists:
            let list = services.library.makeSnapshot().playlists.filter { !$0.isFolder }
            return WatchCoding.encode(list).map { [WatchKeys.playlists: $0] } ?? [:]
        case .requestSync: if let id = message[WatchKeys.value] as? String { syncPlaylist(id) }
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
        case .playlistTracks:
            guard let id = message[WatchKeys.value] as? String else { return [:] }
            let lib = services.library
            let ids = id == LibrarySnapshot.likedSongsID ? lib.likedSongIDs : lib.db.songIDs(in: .playlist(id))
            let items = ids.prefix(300).compactMap { lib.song($0) }.map {
                WatchSyncManifest.Item(id: $0.id, title: $0.title, artist: $0.displayArtist, duration: $0.duration, fileName: $0.id)
            }
            var reply: [String: Any] = WatchCoding.encode(items).map { [WatchKeys.tracks: $0] } ?? [:]
            reply[WatchKeys.value] = id
            return reply
        case .covers:
            guard let ids = message[WatchKeys.value] as? [String] else { return [:] }
            var out: [String: Data] = [:]
            for id in ids.prefix(10) {
                let key = id == LibrarySnapshot.likedSongsID ? nil : services.library.artworkKey(for: .playlist(id))
                if let key, let data = thumbnail(key, px: 120) { out[id] = data }
            }
            return [WatchKeys.covers: out]
        case .toggleLikeSong: if let id = message[WatchKeys.value] as? String { services.library.toggleLike(id) }
        case .cancelSync: if let id = message[WatchKeys.value] as? String { cancelSync(id) }
        case .toggleShuffle: player.toggleShuffle()
        case .cycleRepeat: player.cycleRepeat()
        }
        return nowPlayingPayload()
    }

    /// Now-playing state plus a small cover, shuffle and repeat, for the watch.
    private func nowPlayingPayload() -> [String: Any] {
        guard let services else { return (try? JSONEncoder().encode(prefs)).map { [WatchKeys.prefs: $0] } ?? [:] }
        let player = services.player
        let key = player.currentSong?.artworkKey
        let art = key.flatMap { services.library.artwork.exportWidgetThumbnail($0) }
        var d: [String: Any] = WatchCoding.encode(player.snapshot(artworkFile: art)).map { [WatchKeys.nowPlaying: $0] } ?? [:]
        if let key, let data = thumbnail(key, px: 240) { d[WatchKeys.nowPlayingArt] = data }
        if let p = try? JSONEncoder().encode(prefs) { d[WatchKeys.prefs] = p }
        d[WatchKeys.shuffle] = player.settings.shuffle
        d[WatchKeys.repeatMode] = player.settings.repeatMode.rawValue
        return d
    }

    private func thumbnail(_ key: String, px: Int) -> Data? {
        guard let name = services?.library.artwork.exportWidgetThumbnail(key, maxPixel: px) else { return nil }
        return try? Data(contentsOf: AppGroup.widgetArtDirectory.appendingPathComponent(name))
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
        Task { @MainActor in _ = self.handle(box.value) }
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
        Task { @MainActor in _ = self.handle(box.value) }
    }
}

/// WatchConnectivity hands us non-Sendable dictionaries/closures on its own queue.
struct UncheckedSendable<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

/// Makes a watch-friendly copy of a song: AAC files are sent as-is, anything else (FLAC, WAV,
/// ALAC, big MP3s) is converted to AAC .m4a with AVAssetExportSession.
enum WatchTranscoder {
    static func prepare(_ url: URL, songID: SongID) async -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let tmp = FileManager.default.temporaryDirectory
        let ext = url.pathExtension.lowercased()
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if (ext == "m4a" || ext == "aac" || ext == "mp3") && size < 12_000_000 {
            // Keep the original extension: the watch's player picks the decoder from it.
            let dest = tmp.appendingPathComponent("watch-\(songID).\(ext)")
            try? FileManager.default.removeItem(at: dest)
            // Copy so the transfer has a stable file even if the original moves.
            return (try? FileManager.default.copyItem(at: url, to: dest)).map { dest }
        }
        let dest = tmp.appendingPathComponent("watch-\(songID).m4a")
        try? FileManager.default.removeItem(at: dest)
        let asset = AVURLAsset(url: url)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return nil }
        export.outputURL = dest
        export.outputFileType = .m4a
        await export.export()
        return export.status == .completed ? dest : nil
    }
}
