import Foundation
import UIKit
import PulseKit

/// Keeps your iPhone and iPad in step through iCloud (key-value storage, part of your iCloud account):
/// playlists and folders (names, order, songs), likes, play counts, last played, and app settings
/// (look, sound/EQ, CarPlay, watch, Freesound key). Song files aren't copied; songs are matched by
/// title and artist, so each device plays its own copy.
///
/// Every item carries the time it last changed; on each sync the newer side wins per item, deletions
/// included. Play counts are kept per device and added up, so nothing is counted twice.
@MainActor @Observable
final class CloudSync {
    static let shared = CloudSync()

    var enabled: Bool = UserDefaults.standard.object(forKey: "icloud.sync") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "icloud.sync"); if enabled { sync() } }
    }
    /// What this device takes part in (each device chooses for itself; never synced).
    struct Choices: Codable, Equatable {
        var playlists = true
        var likes = true
        var stats = true
        var settings = true
        /// Only the playlists picked below (and their songs from iCloud Drive) on this device.
        var onlyChosen = false
        var chosen: Set<String> = []
        /// With onlyChosen: also keep Liked Songs' songs on this device.
        var includeLiked = true
    }
    var choices: Choices = (UserDefaults.standard.data(forKey: "icloud.choices")).flatMap { try? JSONDecoder().decode(Choices.self, from: $0) } ?? Choices() {
        didSet {
            guard choices != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(choices), forKey: "icloud.choices")
            sync()
            Task { await self.services?.applyICloudChoices() }
        }
    }
    /// Playlists known to iCloud (from any device), for the picker.
    private(set) var cloudPlaylists: [(id: String, name: String, songs: Int)] = []

    /// Sync through your Da Barre account too (Windows, other Apple IDs). Each device chooses.
    var accountSync: Bool = UserDefaults.standard.object(forKey: "account.sync") as? Bool ?? true {
        didSet { UserDefaults.standard.set(accountSync, forKey: "account.sync"); if accountSync { sync() } }
    }
    var deviceID: String { me }

    private(set) var lastSync: Date? = UserDefaults.standard.object(forKey: "icloud.lastSync") as? Date
    private(set) var problem: String?

    var statusText: String {
        if !enabled && !(Account.shared.signedIn && accountSync) { return "Off" }
        if let problem { return problem }
        if let lastSync { return "Up to date · " + lastSync.formatted(.relative(presentation: .named)) }
        return "Waiting for iCloud"
    }

    @ObservationIgnored private weak var services: AppServices?
    @ObservationIgnored private let kvs = NSUbiquitousKeyValueStore.default
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let remoteKey = "state.v1"
    @ObservationIgnored private lazy var me: String = {
        if let d = UserDefaults.standard.string(forKey: "icloud.device") { return d }
        let d = String(UUID().uuidString.prefix(8)); UserDefaults.standard.set(d, forKey: "icloud.device"); return d
    }()

    // MARK: State

    struct State: Codable, Equatable {
        struct Stamp: Codable, Equatable { var on: Bool; var at: Double }
        struct Item: Codable, Equatable {
            var folder: Bool
            var name: String
            var parent: String?
            var index: Int
            var songs: [String]?
            var summary: String?
            var deleted = false
            var at: Double
            func sameContent(_ o: Item) -> Bool {
                folder == o.folder && name == o.name && parent == o.parent && index == o.index && songs == o.songs && summary == o.summary && deleted == o.deleted
            }
        }
        struct Setting: Codable, Equatable { var value: Data; var at: Double }
        var likes: [String: Stamp] = [:]
        var plays: [String: [String: Int]] = [:]
        var lastPlayed: [String: Double] = [:]
        var items: [String: Item] = [:]
        var settings: [String: Setting] = [:]
        /// Hidden songs (on/off, last change wins) and songs deleted for good (kept forever). Optional so older states decode.
        struct HiddenStamp: Codable, Equatable { var on: Bool?; var at: Double; var title: String?; var artist: String? }
        var hidden: [String: HiddenStamp]?
        var removed: [String: HiddenStamp]?
    }

    /// Settings that travel: (defaults, key).
    private var settingKeys: [(UserDefaults, String)] {
        [(AppGroup.defaults, "pulse.appearance"), (AppGroup.defaults, "pulse.playback"),
         (.standard, "carplay.layout"), (.standard, "carplay.folders"), (.standard, CarPlayLyrics.styleKey), (.standard, "carplay.lyricsDelay"), (.standard, "lyrics.widgetDelay"), (.standard, "carplay.lyricsDelayControls"), (.standard, "carplay.autoplay"),
         (.standard, "watch.prefs"), (.standard, "noise.volume"), (.standard, Freesound.keyDefaultsKey), (.standard, Freesound.showDefaultsKey),
         (.standard, "videos.layout"), (.standard, "videos.size"), (.standard, "videos.sort")]
    }

    private static var shadowURL: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("icloud-shadow.json") }
    private static var appliedURL: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("icloud-applied.json") }

    // MARK: Start

    func start(services: AppServices) {
        self.services = services
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: kvs, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sync() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.kvs.synchronize(); self?.sync() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sync(); self?.kvs.synchronize() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in Task { @MainActor in
            // Merging the whole library is real work: only while you're using the app. (Going to the background and
            // coming back sync on their own, and iCloud says when another device changed something.)
            guard UIApplication.shared.applicationState == .active, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            self?.sync()
        } }
        kvs.synchronize()
        sync()
    }

    // MARK: Sync

    func sync() { Task { await syncNow() } }

    func accountSignedOut() { remoteAccountKnown = false }
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var remoteAccountKnown = false

    /// One round: read iCloud and/or your account, merge with this device, write back what changed.
    func syncNow() async {
        guard !syncing, let services, !services.library.db.songs.isEmpty || !services.library.db.playlists.isEmpty else { return }
        let useICloud = enabled && FileManager.default.ubiquityIdentityToken != nil
        let useAccount = Account.shared.signedIn && accountSync
        guard useICloud || useAccount else {
            if enabled && FileManager.default.ubiquityIdentityToken == nil { problem = "Sign in to iCloud in the Settings app" }
            return
        }
        syncing = true
        defer { syncing = false }
        problem = nil

        // Your account (Windows and other devices)
        var accountState: State?
        if useAccount {
            do {
                let rows = try await Account.shared.rows()
                if let v = rows["state"]?.value, let d = try? JSONSerialization.data(withJSONObject: v) {
                    accountState = try? JSONDecoder().decode(State.self, from: d)
                }
                accountState = accountState ?? State()
                if let r = rows["nowplaying"], r.device != me, let d = try? JSONSerialization.data(withJSONObject: r.value),
                   let np = try? JSONDecoder().decode(Account.NowPlayingRow.self, from: d) {
                    Account.shared.remoteNow = Date().timeIntervalSince1970 - np.at < 6 * 3600 ? np : nil
                } else { Account.shared.remoteNow = nil }
            } catch { problem = "Account: " + ((error as? AccountError)?.text ?? error.localizedDescription) }
        }

        let library = services.library
        if let accountState { linkByName(accountState) }
        let shadow = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: Self.shadowURL))) ?? State()
        var applied = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: Self.appliedURL))) ?? [:]
        let kvsState = useICloud ? kvs.data(forKey: remoteKey).flatMap { try? ($0 as NSData).decompressed(using: .zlib) as Data }
            .flatMap { try? JSONDecoder().decode(State.self, from: $0) } : nil

        // Index songs by fingerprint.
        var byFP: [String: [SongID]] = [:]
        var fpOf: [SongID: String] = [:]
        for s in library.db.songs.values {
            let fp = cachedFingerprint(s)
            byFP[fp, default: []].append(s.id); fpOf[s.id] = fp
        }

        let local = snapshot(library.db, shadow: shadow, byFP: byFP, fpOf: fpOf, applied: applied)
        var merged = Self.merge(local: local, remote: kvsState ?? State(), me: me)
        if let accountState { merged = Self.merge(local: merged, remote: accountState, me: me) }
        if merged != local || merged.settings != local.settings { apply(merged, byFP: byFP, applied: &applied) }
        applyHidden(merged)

        cloudPlaylists = merged.items.filter { !$0.value.deleted && !$0.value.folder }
            .map { (id: $0.key, name: $0.value.name, songs: $0.value.songs?.count ?? 0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        try? JSONEncoder().encode(merged).write(to: Self.shadowURL)
        try? JSONEncoder().encode(applied).write(to: Self.appliedURL)
        if useICloud, merged != kvsState, let json = try? JSONEncoder().encode(merged),
           let packed = try? (json as NSData).compressed(using: .zlib) as Data {
            if packed.count > 1_000_000 { problem = "Your library is too big for iCloud sync" }
            else { kvs.set(packed, forKey: remoteKey) }
        }
        if useAccount, accountState != nil, merged != accountState, let json = try? JSONEncoder().encode(merged),
           let obj = try? JSONSerialization.jsonObject(with: json) {
            do { try await Account.shared.put("state", json: obj) }
            catch { problem = "Account: " + ((error as? AccountError)?.text ?? error.localizedDescription) }
        }
        lastSync = Date()
        UserDefaults.standard.set(lastSync, forKey: "icloud.lastSync")
    }

    /// Hidden songs from your other devices; songs they deleted for good are deleted here too.
    private func applyHidden(_ m: State) {
        guard let library = services?.library else { return }
        let hid: [String: HiddenSongs.Entry] = (m.hidden ?? [:]).reduce(into: [:]) { out, kv in
            if kv.value.on == true { out[kv.key] = .init(at: Date(timeIntervalSince1970: kv.value.at), title: kv.value.title ?? "", artist: kv.value.artist ?? "") }
        }
        var rem = library.hidden.removed
        for (fp, r) in m.removed ?? [:] where rem[fp] == nil {
            rem[fp] = .init(at: Date(timeIntervalSince1970: r.at), title: r.title ?? "", artist: r.artist ?? "")
        }
        let n = library.applySyncedHidden(hidden: hid, removed: rem)
        if n > 0 { services?.ui.toast = n == 1 ? "1 song you deleted on another device was deleted here too" : "\(n) songs you deleted on another device were deleted here too" }
    }

    /// The same playlist or folder made on two devices before they were linked (say on Windows and here):
    /// give this one the account's id so they're one item, instead of showing up twice.
    private func linkByName(_ remote: State) {
        guard let services else { return }
        let fold: (String) -> String = { TextNormalizer.norm($0) }
        func depth(_ id: String) -> Int { var d = 0; var p = remote.items[id]?.parent; while let x = p, d < 20 { d += 1; p = remote.items[x]?.parent }; return d }
        let items = remote.items.filter { !$0.value.deleted }.sorted { depth($0.key) < depth($1.key) }
        let db = services.library.db
        var renames: [(old: String, new: String, folder: Bool)] = []
        var taken = Set<String>()
        for (rid, it) in items {
            if db.playlists[rid] != nil || db.folders[rid] != nil { continue }
            let parent = it.parent.map { p in renames.first(where: { $0.new == p })?.new ?? p }
            let parentLocal = parent.flatMap { p in renames.first(where: { $0.new == p })?.old ?? p }
            let siblings: [LibraryItemID] = parentLocal.flatMap { db.folders[$0]?.children } ?? (parent == nil ? db.rootItems : [])
            let match = siblings.first { sib in
                let name = sib.isFolder ? db.folders[sib.rawID]?.name : db.playlists[sib.rawID]?.name
                return sib.isFolder == it.folder && name.map(fold) == fold(it.name) && remote.items[sib.rawID] == nil && !taken.contains(sib.rawID)
            }
            if let m = match { renames.append((m.rawID, rid, it.folder)); taken.insert(m.rawID) }
        }
        guard !renames.isEmpty else { return }
        services.library.mutate(reindex: true) { db in
            for r in renames {
                let swap: (LibraryItemID) -> LibraryItemID = { $0.rawID == r.old ? (r.folder ? .folder(r.new) : .playlist(r.new)) : $0 }
                if r.folder, var f = db.folders.removeValue(forKey: r.old) { f.id = r.new; db.folders[r.new] = f }
                if !r.folder, var p = db.playlists.removeValue(forKey: r.old) { p.id = r.new; db.playlists[r.new] = p }
                db.rootItems = db.rootItems.map(swap)
                for k in Array(db.folders.keys) {
                    let kids = (db.folders[k]?.children ?? []).map(swap)
                    db.folders[k]?.children = kids
                    if db.folders[k]?.parentID == r.old { db.folders[k]?.parentID = r.new }
                }
                for k in Array(db.playlists.keys) where db.playlists[k]?.parentID == r.old { db.playlists[k]?.parentID = r.new }
            }
            db.repairTree()
        }
    }

    /// Fingerprints are worked out once per song, not for the whole library on every sync.
    @ObservationIgnored private var fpCache: [SongID: (title: String, artist: String, fp: String)] = [:]
    private func cachedFingerprint(_ s: Song) -> String {
        let a = s.displayArtist
        if let c = fpCache[s.id], c.title == s.title, c.artist == a { return c.fp }
        let fp = Self.fingerprint(s)
        fpCache[s.id] = (s.title, a, fp)
        return fp
    }

    static func fingerprint(_ s: Song) -> String {
        TextNormalizer.norm(s.title) + "|" + TextNormalizer.norm(TextNormalizer.primaryArtist(s.displayArtist))
    }

    /// This device's state, stamped where it differs from what was last synced.
    private func snapshot(_ db: LibraryDatabase, shadow: State, byFP: [String: [SongID]], fpOf: [SongID: String], applied: [String: Int]) -> State {
        let now = Date().timeIntervalSince1970
        var s = State()

        // Hidden / deleted for good
        if let h = services?.library.hidden {
            var hid = shadow.hidden ?? [:]
            for (fp, e) in h.hidden where hid[fp]?.on != true {
                hid[fp] = .init(on: true, at: max(now, e.at.timeIntervalSince1970), title: e.title, artist: e.artist)
            }
            for (fp, e) in shadow.hidden ?? [:] where e.on == true && h.hidden[fp] == nil && h.removed[fp] == nil {
                hid[fp] = .init(on: false, at: now, title: e.title, artist: e.artist)
            }
            var rem = shadow.removed ?? [:]
            for (fp, e) in h.removed where rem[fp] == nil { rem[fp] = .init(on: nil, at: e.at.timeIntervalSince1970, title: e.title, artist: e.artist) }
            s.hidden = hid; s.removed = rem
        }

        let c = choices
        // Likes
        s.likes = shadow.likes
        if c.likes {
        let likedFPs = Set(db.liked.keys.compactMap { fpOf[$0] })
        for fp in likedFPs where shadow.likes[fp]?.on != true { s.likes[fp] = .init(on: true, at: now) }
        for (fp, st) in shadow.likes where st.on && byFP[fp] != nil && !likedFPs.contains(fp) { s.likes[fp] = .init(on: false, at: now) }
        }

        // Plays: this device's own count = local count minus what other devices added.
        s.plays = shadow.plays
        s.lastPlayed = shadow.lastPlayed
        if c.stats {
        var own: [String: Int] = [:]
        for (id, n) in db.playCounts { if let fp = fpOf[id] { own[fp, default: 0] += n } }
        for (fp, n) in own {
            let mine = max(0, n - (applied[fp] ?? 0))
            if mine > 0 { s.plays[fp, default: [:]][me] = mine }
        }
        for (id, d) in db.lastPlayed { if let fp = fpOf[id] { s.lastPlayed[fp] = max(s.lastPlayed[fp] ?? 0, d.timeIntervalSince1970) } }
        }

        // Playlists and folders
        s.items = shadow.items
        var seen = Set<String>()
        func place(_ children: [LibraryItemID], parent: String?) {
            for (i, child) in children.enumerated() {
                switch child {
                case .folder(let id):
                    guard let f = db.folders[id] else { continue }
                    seen.insert(id)
                    stamp(id, State.Item(folder: true, name: f.name, parent: parent, index: i, at: now))
                    place(f.children, parent: id)
                case .playlist(let id):
                    guard let p = db.playlists[id] else { continue }
                    seen.insert(id)
                    let localFPs = p.songIDs.compactMap { fpOf[$0] }
                    var songs = localFPs
                    if let old = shadow.items[id]?.songs {
                        // Keep songs this device doesn't have, next to where they were.
                        let projected = old.filter { byFP[$0] != nil }
                        if projected == localFPs { songs = old } else { songs = Self.reinsert(missingFrom: old, into: localFPs, available: byFP) }
                    }
                    stamp(id, State.Item(folder: false, name: p.name, parent: parent, index: i, songs: songs,
                                         summary: p.summary.isEmpty ? nil : p.summary, at: now))
                }
            }
        }
        func stamp(_ id: String, _ item: State.Item) {
            var item = item
            // A device that only keeps some playlists sees gaps in the order; keep the real order and place.
            if c.onlyChosen, let old = shadow.items[id] { item.index = old.index; item.parent = old.parent }
            if let old = shadow.items[id], old.sameContent(item) { s.items[id] = old } else { s.items[id] = item }
        }
        if c.playlists { place(db.rootItems, parent: nil) }
        // A library that suddenly has no playlists at all was reset, not emptied on purpose: don't spread that.
        let wasReset = seen.isEmpty && shadow.items.values.filter { !$0.deleted }.count > 2
        // Playlists this device doesn't keep (only-chosen mode) were never here: missing isn't deleted.
        // (Folders are never deleted from a device that only keeps some playlists.)
        let mine: (String) -> Bool = { id in !c.onlyChosen || (c.chosen.contains(id) && shadow.items[id]?.folder != true) }
        for (id, item) in shadow.items where c.playlists && !wasReset && !item.deleted && !seen.contains(id) && mine(id) {
            var d = item; d.deleted = true; d.at = now; s.items[id] = d
        }

        // Settings
        s.settings = shadow.settings
        // The Freesound key, in a form Windows reads too.
        if c.settings, let k = UserDefaults.standard.string(forKey: Freesound.keyDefaultsKey), !k.isEmpty,
           let data = try? JSONEncoder().encode(k), shadow.settings["shared.freesoundKey"]?.value != data {
            s.settings["shared.freesoundKey"] = .init(value: data, at: now)
        }
        for (defaults, key) in settingKeys where c.settings {
            guard let obj = defaults.object(forKey: key),
                  let data = (obj as? Data) ?? (try? PropertyListSerialization.data(fromPropertyList: obj, format: .binary, options: 0)) else { continue }
            if shadow.settings[key]?.value != data { s.settings[key] = .init(value: data, at: now) }
        }
        return s
    }

    static func reinsert(missingFrom old: [String], into local: [String], available: [String: [SongID]]) -> [String] {
        var attached: [String: [String]] = [:]   // anchor ("" = start) -> songs this device lacks
        var anchor = ""
        for fp in old {
            if available[fp] != nil { anchor = fp } else { attached[anchor, default: []].append(fp) }
        }
        var out = attached[""] ?? []
        var used: Set<String> = [""]
        for fp in local {
            out.append(fp)
            if let a = attached[fp], !used.contains(fp) { out += a; used.insert(fp) }
        }
        for (k, v) in attached where !used.contains(k) { out += v }
        return out
    }

    static func merge(local: State, remote: State, me: String) -> State {
        var m = local
        for (fp, r) in remote.likes where (m.likes[fp]?.at ?? -1) < r.at { m.likes[fp] = r }
        for (fp, devices) in remote.plays {
            for (dev, n) in devices where dev != me { m.plays[fp, default: [:]][dev] = max(n, m.plays[fp]?[dev] ?? 0) }
        }
        for (fp, d) in remote.lastPlayed { m.lastPlayed[fp] = max(d, m.lastPlayed[fp] ?? 0) }
        for (id, r) in remote.items where (m.items[id]?.at ?? -1) < r.at { m.items[id] = r }
        for (k, r) in remote.settings where (m.settings[k]?.at ?? -1) < r.at { m.settings[k] = r }
        var hid = m.hidden ?? [:]
        for (fp, r) in remote.hidden ?? [:] where (hid[fp]?.at ?? -1) < r.at { hid[fp] = r }
        var rem = m.removed ?? [:]
        for (fp, r) in remote.removed ?? [:] where rem[fp] == nil { rem[fp] = r }
        m.hidden = hid.isEmpty && m.hidden == nil && remote.hidden == nil ? nil : hid
        m.removed = rem.isEmpty && m.removed == nil && remote.removed == nil ? nil : rem
        return m
    }

    /// Writes the merged state into this device's library and settings.
    private func apply(_ m: State, byFP: [String: [SongID]], applied: inout [String: Int]) {
        guard let services else { return }
        var newApplied = applied
        for (fp, devices) in m.plays {
            let others = devices.filter { $0.key != me }.values.reduce(0, +)
            if byFP[fp] != nil { newApplied[fp] = others }
        }
        let oldApplied = applied
        let c = choices
        if !c.stats { newApplied = applied }
        // Folders needed to hold the chosen playlists (only-chosen mode).
        var neededFolders = Set<String>()
        if c.onlyChosen {
            for id in c.chosen { var p = m.items[id]?.parent; while let f = p, !neededFolders.contains(f) { neededFolders.insert(f); p = m.items[f]?.parent } }
        }
        let keepItem: (String, State.Item) -> Bool = { id, it in
            !c.onlyChosen || (it.folder ? neededFolders.contains(id) : c.chosen.contains(id))
        }
        services.library.mutate(reindex: true) { db in
            // Likes
            for (fp, st) in m.likes where c.likes {
                guard let ids = byFP[fp] else { continue }
                for id in ids {
                    if st.on { if db.liked[id] == nil { db.liked[id] = Date(timeIntervalSince1970: st.at) } }
                    else { db.liked[id] = nil }
                }
            }
            // Plays from other devices
            for (fp, total) in newApplied where c.stats {
                guard let id = byFP[fp]?.first else { continue }
                let delta = total - (oldApplied[fp] ?? 0)
                if delta != 0 { db.playCounts[id] = max(0, (db.playCounts[id] ?? 0) + delta) }
            }
            for (fp, t) in m.lastPlayed where c.stats {
                guard let id = byFP[fp]?.first else { continue }
                let d = Date(timeIntervalSince1970: t)
                if (db.lastPlayed[id] ?? .distantPast) < d { db.lastPlayed[id] = d }
            }
            // Folders, then playlists, then the tree order.
            for (id, it) in m.items where c.playlists && it.folder && (it.deleted || keepItem(id, it)) {
                if it.deleted { if db.folders[id] != nil { db.delete(.folder(id)) }; continue }
                if db.folders[id] == nil { db.folders[id] = LibraryFolder(id: id, name: it.name, parentID: nil) }
                db.folders[id]?.name = it.name
                db.folders[id]?.parentID = it.parent
            }
            for (id, it) in m.items where c.playlists && !it.folder && (it.deleted || keepItem(id, it)) {
                if it.deleted { if db.playlists[id] != nil { db.delete(.playlist(id)) }; continue }
                let songs = (it.songs ?? []).compactMap { byFP[$0]?.first }
                if db.playlists[id] == nil { db.playlists[id] = Playlist(id: id, name: it.name, parentID: it.parent, songIDs: songs) }
                if db.playlists[id]?.songIDs != songs || db.playlists[id]?.name != it.name {
                    db.playlists[id]?.songIDs = songs
                    db.playlists[id]?.name = it.name
                    db.playlists[id]?.updated = Date(timeIntervalSince1970: it.at)
                }
                db.playlists[id]?.parentID = it.parent
                db.playlists[id]?.summary = it.summary ?? ""
            }
            if c.playlists {
                let live = m.items.filter { !$0.value.deleted && keepItem($0.key, $0.value) }
                func children(of parent: String?) -> [LibraryItemID] {
                    live.filter { $0.value.parent == parent }
                        .sorted { $0.value.index != $1.value.index ? $0.value.index < $1.value.index : $0.key < $1.key }
                        .compactMap { id, it in it.folder ? (db.folders[id] != nil ? .folder(id) : nil) : (db.playlists[id] != nil ? .playlist(id) : nil) }
                }
                // Items that exist here but not in the merged state (shouldn't happen) stay at the end.
                let known = Set(live.keys)
                let rootOrder = children(of: nil) + db.rootItems.filter { !known.contains($0.rawID) }
                db.rootItems = rootOrder
                for fid in Array(db.folders.keys) {
                    let extra = db.folders[fid]?.children.filter { !known.contains($0.rawID) } ?? []
                    let order = children(of: fid) + extra
                    db.folders[fid]?.children = order
                }
                db.repairTree()
            }
        }
        applied = newApplied

        // Settings
        var reload = false
        if c.settings, let st = m.settings["shared.freesoundKey"], let k = try? JSONDecoder().decode(String.self, from: st.value),
           k != UserDefaults.standard.string(forKey: Freesound.keyDefaultsKey) {
            UserDefaults.standard.set(k, forKey: Freesound.keyDefaultsKey); reload = true
        }
        for (defaults, key) in settingKeys where c.settings {
            guard let st = m.settings[key] else { continue }
            let current = defaults.object(forKey: key)
            let currentData = (current as? Data) ?? current.flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) }
            guard currentData != st.value else { continue }
            if key.hasPrefix("pulse.") || key == "watch.prefs" { defaults.set(st.value, forKey: key) }
            else if let v = try? PropertyListSerialization.propertyList(from: st.value, format: nil) { defaults.set(v, forKey: key) }
            reload = true
        }
        if reload { services.reloadSyncedSettings() }
    }
}
