import Foundation
import WatchConnectivity
import PulseKit

/// Watch side of WatchConnectivity: shows/controls what the phone is playing, and receives
/// playlists the phone sends for offline playback. See WatchMessages.swift for the channels.
@MainActor @Observable
final class WatchSessionManager: NSObject {
    static let shared = WatchSessionManager()

    private(set) var phoneNowPlaying: NowPlayingSnapshot = .empty
    /// Lyrics of the song playing (sent by the phone; asked for when the watch plays its own songs).
    private(set) var lyrics: LyricsSnapshot?
    @ObservationIgnored private var askedLyrics: SongID?
    func needLyrics(for id: SongID) {
        guard lyrics?.songID != id, askedLyrics != id, WCSession.default.isReachable else { return }
        askedLyrics = id
        send(.lyrics, value: id)
    }
    /// Your playlists on the phone; kept on the watch so the library shows even away from the phone.
    private(set) var phonePlaylists: [LibrarySnapshot.PlaylistSummary] =
        (try? JSONDecoder().decode([LibrarySnapshot.PlaylistSummary].self, from: Data(contentsOf: WatchSessionManager.playlistsURL))) ?? []
    nonisolated static let playlistsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("playlists.json")
    private(set) var isReachable = false
    private(set) var lastError: String?
    /// Playlist ids the user asked for that haven't produced a manifest yet.
    private(set) var requestedSyncs: Set<String> = []
    /// Cover of the song playing on the phone.
    private(set) var phoneArt: Data?
    private(set) var phoneShuffle = false
    /// iPhone volume and when it last moved (shows the crown ring).
    private(set) var phoneVolume: Double?
    private(set) var phoneVolumeChanged: Date?
    private(set) var phoneRepeat: RepeatMode = .off
    /// Small playlist covers from the phone, kept on the watch.
    private(set) var covers: [String: Data] = (try? JSONDecoder().decode([String: Data].self, from: Data(contentsOf: WatchSessionManager.coversURL))) ?? [:]
    /// Songs of a playlist, fetched when you open it.
    private(set) var tracks: [String: [WatchSyncManifest.Item]] = [:]
    /// Look of the watch app, chosen on the iPhone.
    private(set) var prefs: WatchPrefs = UserDefaults.standard.data(forKey: "watch.prefs").flatMap { try? JSONDecoder().decode(WatchPrefs.self, from: $0) } ?? WatchPrefs()
    /// Where music plays when you tap Play on the watch.
    var device: PlaybackDevice = .phone

    enum PlaybackDevice: String { case phone, watch }

    nonisolated static let coversURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("covers.json")
    @ObservationIgnored private var coverRequests = Set<String>()

    /// Big covers of songs the watch plays itself (kept for this run only, last 12).
    private(set) var songArt: [SongID: Data] = [:]
    @ObservationIgnored private var songArtOrder: [SongID] = []
    @ObservationIgnored private var songArtRequests = Set<SongID>()

    func loadSongArt(_ id: SongID) {
        guard isReachable, songArt[id] == nil, !songArtRequests.contains(id) else { return }
        songArtRequests.insert(id)
        send(.covers, value: [id])
    }

    /// Ask the phone for covers we don't have yet (a few at a time, so each message stays small).
    func loadCovers(_ ids: [String]) {
        let need = ids.filter { covers[$0] == nil && !coverRequests.contains($0) && $0 != LibrarySnapshot.likedSongsID }
        guard isReachable, !need.isEmpty else { return }
        for chunk in stride(from: 0, to: need.count, by: 4).map({ Array(need[$0..<min(need.count, $0 + 4)]) }) {
            coverRequests.formUnion(chunk)
            send(.covers, value: chunk)
        }
    }

    /// Tell the phone to stop sending a playlist we removed ("*" = everything). Queued for later
    /// delivery when the phone is out of reach.
    func cancelSync(_ playlistID: String) {
        requestedSyncs.remove(playlistID)
        if playlistID == "*" { requestedSyncs = [] }
        guard WCSession.default.activationState == .activated else { return }
        let msg: [String: Any] = [WatchKeys.command: WatchCommand.cancelSync.rawValue, WatchKeys.value: playlistID]
        if WCSession.default.isReachable { WCSession.default.sendMessage(msg, replyHandler: nil) { _ in WCSession.default.transferUserInfo(msg) } }
        else { WCSession.default.transferUserInfo(msg) }
    }

    /// Library tabs from the phone (songs, liked, albums, artists, genres), cached while the app runs.
    private(set) var browseRows: [String: [WatchBrowseRow]] = [:]

    func browse(_ kind: String) { if isReachable { send(.browse, value: kind) } }
    func browseGroup(_ kind: String, _ key: String) { if isReachable { send(.browseGroup, value: kind + "|" + key) } }

    /// Play songs on the phone starting at one of them.
    func playSongsOnPhone(_ ids: [SongID], start: SongID?) {
        WatchPlayer.shared.stop()
        device = .phone
        var msg: [String: Any] = [WatchKeys.command: WatchCommand.playSongs.rawValue, WatchKeys.value: ids]
        if let start { msg[WatchKeys.fileSongID] = start }
        raw(msg)
    }

    /// Forget everything cached from the phone (playlist list, covers, song lists, look); it all comes
    /// back fresh the next time the iPhone is reachable.
    func resetCaches() {
        phonePlaylists = []; covers = [:]; tracks = [:]; browseRows = [:]; requestedSyncs = []; coverRequests = []
        prefs = WatchPrefs(); phoneArt = nil
        for u in [Self.playlistsURL, Self.coversURL] { try? FileManager.default.removeItem(at: u) }
        UserDefaults.standard.removeObject(forKey: "watch.prefs")
        if isReachable { refreshPlaylists() }
    }

    func loadTracks(_ playlistID: String) { if isReachable { send(.playlistTracks, value: playlistID) } }

    /// Play a playlist on the phone (optionally shuffled, optionally from a song).
    func playOnPhone(_ playlistID: String, shuffle: Bool = false, startAt songID: SongID? = nil) {
        WatchPlayer.shared.stop()
        device = .phone
        var msg: [String: Any] = [WatchKeys.command: WatchCommand.playItem.rawValue, WatchKeys.value: playlistID, WatchKeys.shuffle: shuffle]
        if let songID { msg[WatchKeys.fileSongID] = songID }
        raw(msg)
    }

    private func raw(_ msg: [String: Any]) {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            lastError = "Open Da Barre on your iPhone"; return
        }
        WCSession.default.sendMessage(msg, replyHandler: { reply in
            let box = UncheckedSendableBox(reply)
            Task { @MainActor in self.apply(box.value) }
        }, errorHandler: { error in
            let text = error.localizedDescription
            Task { @MainActor in self.lastError = text }
        })
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: Commands to the phone

    func send(_ command: WatchCommand, value: Any? = nil) {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            lastError = "Open Da Barre on your iPhone"
            return
        }
        var msg: [String: Any] = [WatchKeys.command: command.rawValue]
        if let value { msg[WatchKeys.value] = value }
        // Optimistic UI for the obvious ones; the reply corrects it.
        if command == .togglePlayPause { phoneNowPlaying.isPlaying.toggle() }
        if command == .toggleLike { phoneNowPlaying.isLiked.toggle() }
        if command == .toggleShuffle { phoneShuffle.toggle() }
        if command == .cycleRepeat { phoneRepeat = phoneRepeat.next }
        WCSession.default.sendMessage(msg, replyHandler: { reply in
            let box = UncheckedSendableBox(reply)
            Task { @MainActor in self.apply(box.value) }
        }, errorHandler: { error in
            let text = error.localizedDescription
            Task { @MainActor in self.lastError = text }
        })
    }

    func refreshPlaylists() { send(.listPlaylists) }

    func requestSync(_ playlistID: String) {
        requestedSyncs.insert(playlistID)
        send(.requestSync, value: playlistID)
    }

    // MARK: Incoming

    private func apply(_ dict: [String: Any]) {
        if dict[WatchKeys.eraseAll] != nil {
            WatchStorage.shared.removeAll()
            phonePlaylists = []; browseRows = [:]; covers = [:]; lyrics = nil
            return
        }
        lastError = nil
        if let snap = WatchCoding.decode(NowPlayingSnapshot.self, from: dict[WatchKeys.nowPlaying]) {
            phoneNowPlaying = snap
            if !WatchPlayer.shared.isActive { WatchComplicationBridge.publish(snap) }
        }
        if let l = WatchCoding.decode(LyricsSnapshot.self, from: dict[WatchKeys.lyrics]) { lyrics = l; askedLyrics = nil }
        if let lists = WatchCoding.decode([LibrarySnapshot.PlaylistSummary].self, from: dict[WatchKeys.playlists]) {
            phonePlaylists = lists
            try? JSONEncoder().encode(lists).write(to: Self.playlistsURL)
            loadCovers(lists.map(\.id))
        }
        if let manifest = WatchCoding.decode(WatchSyncManifest.self, from: dict[WatchKeys.manifest]) {
            requestedSyncs.remove(manifest.id)
            WatchStorage.shared.upsert(manifest)
        }
        if let art = dict[WatchKeys.nowPlayingArt] as? Data { phoneArt = art }
        if let v = dict[WatchKeys.volume] as? Double { phoneVolumeChanged = Date(); phoneVolume = v }
        if let p = dict[WatchKeys.prefs] as? Data, let decoded = try? JSONDecoder().decode(WatchPrefs.self, from: p), decoded != prefs {
            prefs = decoded
            UserDefaults.standard.set(p, forKey: "watch.prefs")
        }
        if let sh = dict[WatchKeys.shuffle] as? Bool { phoneShuffle = sh }
        if let r = (dict[WatchKeys.repeatMode] as? String).flatMap(RepeatMode.init(rawValue:)) { phoneRepeat = r }
        if var got = dict[WatchKeys.covers] as? [String: Data], !got.isEmpty {
            for (id, data) in got where songArtRequests.contains(id) {
                got[id] = nil; songArtRequests.remove(id)
                songArt[id] = data; songArtOrder.removeAll { $0 == id }; songArtOrder.append(id)
                if songArtOrder.count > 12 { songArt[songArtOrder.removeFirst()] = nil }
            }
            if !got.isEmpty {
                covers.merge(got) { _, new in new }
                try? JSONEncoder().encode(covers).write(to: Self.coversURL)
            }
        }
        if let kind = dict[WatchKeys.value] as? String, let rows = WatchCoding.decode([WatchBrowseRow].self, from: dict[WatchKeys.rows]) {
            browseRows[kind] = rows
        }
        if let id = dict[WatchKeys.value] as? String, let items = WatchCoding.decode([WatchSyncManifest.Item].self, from: dict[WatchKeys.tracks]) {
            tracks[id] = items
        }
        if let removed = dict[WatchKeys.removePlaylist] as? String {
            WatchStorage.shared.remove(playlistID: removed)
        }
    }

    private func refreshReachability() {
        isReachable = WCSession.default.isReachable
        if isReachable { lastError = nil }
    }
}

extension WatchSessionManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let context = UncheckedSendableBox(session.receivedApplicationContext)
        Task { @MainActor in
            self.refreshReachability()
            self.apply(context.value)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refreshReachability()
            if self.isReachable && self.phonePlaylists.isEmpty { self.refreshPlaylists() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let box = UncheckedSendableBox(applicationContext)
        Task { @MainActor in self.apply(box.value) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        let box = UncheckedSendableBox(userInfo)
        Task { @MainActor in self.apply(box.value) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let box = UncheckedSendableBox(message)
        Task { @MainActor in self.apply(box.value) }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The system deletes file.fileURL as soon as this method returns: move it right here.
        guard let songID = file.metadata?[WatchKeys.fileSongID] as? String,
              let dest = WatchStorage.adoptReceivedFile(file.fileURL, songID: songID) else { return }
        Task { @MainActor in WatchStorage.shared.fileArrived(songID: songID, at: dest) }
    }
}

/// WatchConnectivity hands over non-Sendable dictionaries on its own queue.
struct UncheckedSendableBox<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }
