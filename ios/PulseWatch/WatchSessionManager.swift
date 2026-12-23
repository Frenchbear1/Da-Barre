import Foundation
import UIKit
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
    /// Show and play only what's downloaded on the watch, even when the iPhone is connected.
    var downloadsOnly = UserDefaults.standard.bool(forKey: "watch.downloadsOnly") {
        didSet { UserDefaults.standard.set(downloadsOnly, forKey: "watch.downloadsOnly") }
    }
    /// Your liked songs, remembered from the phone, so the Liked tab can show downloaded ones offline.
    var likedIDs: Set<SongID> = Set(UserDefaults.standard.stringArray(forKey: "watch.likedIDs") ?? []) {
        didSet { if likedIDs != oldValue { UserDefaults.standard.set(Array(likedIDs), forKey: "watch.likedIDs") } }
    }
    /// Browse / play from the iPhone's library (connected, and not in downloads-only mode).
    var online: Bool { isReachable && !downloadsOnly }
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
    /// Decoded covers, made once per cover: rows redraw without re-decoding (which made covers flash).
    @ObservationIgnored private var images: [String: (bytes: Int, image: UIImage)] = [:]
    @ObservationIgnored private var phoneArtCache: (bytes: Int, image: UIImage)?
    func phoneArtImage() -> UIImage? {
        guard let d = phoneArt else { return nil }
        if let c = phoneArtCache, c.bytes == d.count { return c.image }
        guard let img = UIImage(data: d) else { return nil }
        phoneArtCache = (d.count, img); return img
    }
    func image(_ key: String) -> UIImage? {
        guard let d = covers[key] else { return nil }
        if let c = images[key], c.bytes == d.count { return c.image }
        guard let img = UIImage(data: d) else { return nil }
        images[key] = (d.count, img)
        return img
    }

    // MARK: Keeping up with the phone without flicker
    /// When we last sent a command (watch clock); states built before the phone handled it are stale.
    @ObservationIgnored private var lastCommandSeq: Double = 0
    /// Newest phone state applied (phone clock).
    @ObservationIgnored private var lastStamp: Double = 0
    @ObservationIgnored private var lastPlaylistRefresh = Date.distantPast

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
        var msg = msg
        let seq = max(Date().timeIntervalSince1970, lastCommandSeq + 0.001)
        lastCommandSeq = seq
        msg[WatchKeys.seq] = seq
        deliver(msg, attempts: 3)
    }

    /// What the configurable watch-face complication can start (it reads this from the App Group).
    static func writeComplicationTargets(_ lists: [LibrarySnapshot.PlaylistSummary]) {
        typealias T = LibrarySnapshot.PlayTarget
        let t = lists.map { p -> T in
            p.id == LibrarySnapshot.likedSongsID ? T(id: "liked:liked", name: "Liked Songs", kind: .liked, detail: "\(p.songCount) songs")
                : T(id: (p.isFolder ? "folder:" : "playlist:") + p.id, name: p.name, kind: p.isFolder ? .folder : .playlist, detail: p.isFolder ? "Folder" : "\(p.songCount) songs")
        }
        try? JSONFile.write(t, to: AppGroup.file("watch-targets.json"))
    }

    /// A tapped watch-face shortcut: dabarre-watch://play?target=playlist:<id>&style=shuffle
    func open(_ url: URL) {
        guard url.host == "play", let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let target = c.queryItems?.first(where: { $0.name == "target" })?.value else { return }
        let style = c.queryItems?.first(where: { $0.name == "style" })?.value ?? "shuffle"
        let id = target.split(separator: ":", maxSplits: 1).last.map(String.init) ?? target
        let playlistID = target.hasPrefix("liked:") ? LibrarySnapshot.likedSongsID : id
        // Downloaded and away from the phone: play it right here on the watch
        if !online, let m = WatchStorage.shared.manifests.first(where: { $0.id == playlistID }) {
            WatchPlayer.shared.play(m, startAt: nil, shuffle: style != "play")
        } else if style == "mix" && !target.hasPrefix("liked:") {
            playMixOnPhone(id)
        } else {
            playOnPhone(playlistID, shuffle: style != "play")
        }
        WatchRouter.shared.page = .nowPlaying
    }

    /// Play a playlist or folder on the phone as a Mix.
    func playMixOnPhone(_ id: String) {
        WatchPlayer.shared.stop()
        device = .phone
        raw([WatchKeys.command: WatchCommand.playMix.rawValue, WatchKeys.value: id])
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: Commands to the phone

    func send(_ command: WatchCommand, value: Any? = nil) {
        var msg: [String: Any] = [WatchKeys.command: command.rawValue]
        if let value { msg[WatchKeys.value] = value }
        let isControl = [.togglePlayPause, .play, .pause, .next, .previous, .toggleShuffle, .cycleRepeat, .toggleLike].contains(command)
        if isControl {
            let seq = max(Date().timeIntervalSince1970, lastCommandSeq + 0.001)
            lastCommandSeq = seq
            msg[WatchKeys.seq] = seq
            // Optimistic UI for the obvious ones; the phone's reply confirms or corrects it.
            switch command {
            case .togglePlayPause: phoneNowPlaying.isPlaying.toggle()
            case .play: phoneNowPlaying.isPlaying = true
            case .pause: phoneNowPlaying.isPlaying = false
            case .toggleLike: phoneNowPlaying.isLiked.toggle()
            case .toggleShuffle: phoneShuffle.toggle()
            case .cycleRepeat: phoneRepeat = phoneRepeat.next
            default: break
            }
        }
        deliver(msg, attempts: isControl || command == .playMix || command == .state ? 3 : 1)
    }

    /// Send now if the phone is in reach; right after launch (or with the phone asleep) reachability can
    /// take a moment, so wait briefly and retry instead of dropping the tap.
    private func deliver(_ msg: [String: Any], attempts: Int) {
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else {
            if attempts > 1 {
                Task { try? await Task.sleep(nanoseconds: 700_000_000); self.deliver(msg, attempts: attempts - 1) }
            } else { lastError = "Open Da Barre on your iPhone" }
            return
        }
        let box = UncheckedSendableBox(msg)
        s.sendMessage(msg, replyHandler: { reply in
            let r = UncheckedSendableBox(reply)
            Task { @MainActor in self.apply(r.value) }
        }, errorHandler: { error in
            let text = error.localizedDescription
            Task { @MainActor in
                // The phone app was waking up: one more try usually lands.
                if attempts > 1 { try? await Task.sleep(nanoseconds: 500_000_000); self.deliver(box.value, attempts: attempts - 1) }
                else { self.lastError = text }
            }
        })
    }

    /// Play or pause on the phone, from what the watch shows (never a blind toggle, so quick taps can't cross).
    func setPhonePlaying(_ on: Bool) { send(on ? .play : .pause) }

    func refreshPlaylists(force: Bool = false) {
        // Opening the library again shouldn't refetch (and redraw) everything: once every 30 s is plenty.
        guard force || phonePlaylists.isEmpty || Date().timeIntervalSince(lastPlaylistRefresh) > 30 else { return }
        lastPlaylistRefresh = Date()
        send(.listPlaylists)
        if isReachable && browseRows["liked"] == nil { browse("liked") }   // keeps the offline Liked tab current
    }
    /// Ask for the phone's current state (the watch app just opened / came back).
    func syncState() { send(.state) }

    func requestSync(_ playlistID: String) {
        requestedSyncs.insert(playlistID)
        guard WCSession.default.activationState == .activated else { return }
        // Tell the phone which songs are already here so only the missing ones are sent, and queue the request
        // if the phone is out of reach (it used to be dropped, leaving the download spinning).
        let msg: [String: Any] = [WatchKeys.command: WatchCommand.requestSync.rawValue, WatchKeys.value: playlistID,
                                  WatchKeys.have: Array(WatchStorage.shared.files.keys.prefix(2000))]
        if WCSession.default.isReachable { WCSession.default.sendMessage(msg, replyHandler: nil) { _ in WCSession.default.transferUserInfo(msg) } }
        else { WCSession.default.transferUserInfo(msg) }
    }

    // MARK: Incoming

    private func apply(_ dict: [String: Any]) {
        if dict[WatchKeys.eraseAll] != nil {
            WatchStorage.shared.removeAll()
            phonePlaylists = []; browseRows = [:]; covers = [:]; lyrics = nil; likedIDs = []
            return
        }
        lastError = nil
        // States arrive by several routes (replies, application context); only the newest counts, and one
        // built before the phone handled our last tap would undo it.
        let stamp = dict[WatchKeys.stamp] as? Double ?? 0
        let ack = dict[WatchKeys.ack] as? Double
        let fresh = stamp == 0 || stamp >= lastStamp
        // (a tap that never reached the phone stops blocking updates after a few seconds)
        let caughtUp = (ack.map { $0 >= lastCommandSeq - 0.0005 } ?? false) || Date().timeIntervalSince1970 - lastCommandSeq > 4
        let takeState = fresh && caughtUp
        if fresh && stamp > 0 && caughtUp { lastStamp = stamp }
        if takeState, let snap = WatchCoding.decode(NowPlayingSnapshot.self, from: dict[WatchKeys.nowPlaying]) {
            if snap != phoneNowPlaying { phoneNowPlaying = snap }
            if !WatchPlayer.shared.isActive { WatchComplicationBridge.publish(snap) }
        }
        if let l = WatchCoding.decode(LyricsSnapshot.self, from: dict[WatchKeys.lyrics]) { lyrics = l; askedLyrics = nil }
        if let lists = WatchCoding.decode([LibrarySnapshot.PlaylistSummary].self, from: dict[WatchKeys.playlists]) {
            if lists != phonePlaylists {
                phonePlaylists = lists
                try? JSONEncoder().encode(lists).write(to: Self.playlistsURL)
                Self.writeComplicationTargets(lists)
            }
            loadCovers(lists.map(\.id))
        }
        if let manifest = WatchCoding.decode(WatchSyncManifest.self, from: dict[WatchKeys.manifest]) {
            requestedSyncs.remove(manifest.id)
            WatchStorage.shared.upsert(manifest)
        }
        if takeState, let art = dict[WatchKeys.nowPlayingArt] as? Data, art != phoneArt { phoneArt = art }
        if let v = dict[WatchKeys.volume] as? Double { phoneVolumeChanged = Date(); phoneVolume = v }
        if let p = dict[WatchKeys.prefs] as? Data, let decoded = try? JSONDecoder().decode(WatchPrefs.self, from: p), decoded != prefs {
            prefs = decoded
            UserDefaults.standard.set(p, forKey: "watch.prefs")
        }
        if takeState, let sh = dict[WatchKeys.shuffle] as? Bool, sh != phoneShuffle { phoneShuffle = sh }
        if takeState, let r = (dict[WatchKeys.repeatMode] as? String).flatMap(RepeatMode.init(rawValue:)), r != phoneRepeat { phoneRepeat = r }
        if var got = dict[WatchKeys.covers] as? [String: Data], !got.isEmpty {
            for (id, data) in got where songArtRequests.contains(id) {
                got[id] = nil; songArtRequests.remove(id)
                songArt[id] = data; songArtOrder.removeAll { $0 == id }; songArtOrder.append(id)
                if songArtOrder.count > 12 { songArt[songArtOrder.removeFirst()] = nil }
            }
            got = got.filter { covers[$0.key] != $0.value }   // unchanged covers: nothing to redraw
            if !got.isEmpty {
                covers.merge(got) { _, new in new }
                let all = covers
                Task.detached(priority: .utility) { try? JSONEncoder().encode(all).write(to: WatchSessionManager.coversURL) }
            }
        }
        if let kind = dict[WatchKeys.value] as? String, let rows = WatchCoding.decode([WatchBrowseRow].self, from: dict[WatchKeys.rows]) {
            if browseRows[kind] != rows { browseRows[kind] = rows }
            if kind == "liked" { likedIDs = Set(rows.map(\.id)) }
        }
        if let id = dict[WatchKeys.value] as? String, let items = WatchCoding.decode([WatchSyncManifest.Item].self, from: dict[WatchKeys.tracks]) {
            if tracks[id] != items { tracks[id] = items }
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
            if self.isReachable { self.syncState() }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refreshReachability()
            if self.isReachable {
                // anything asked for while the phone was away never got an answer: ask again
                self.coverRequests = []; self.songArtRequests = []; self.askedLyrics = nil
                self.syncState()
                if self.phonePlaylists.isEmpty { self.refreshPlaylists(force: true) }
            }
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
