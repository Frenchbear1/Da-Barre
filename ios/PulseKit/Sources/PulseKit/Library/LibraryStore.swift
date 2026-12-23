#if os(iOS)
import Foundation
import Observation
import UIKit

public struct ScanProgress: Equatable, Sendable {
    public var label: String
    public var done: Int
    public var total: Int
    /// iCloud files that were asked to download and will be picked up on the next scan.
    public var waitingForDownload: Int
    public var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
}

/// Owns the library: folders added from the Files app, scanning, metadata, artwork, playlists,
/// likes and play counts. Persists to `library.json` in the App Group (JSON rather than SwiftData:
/// it mirrors the web app's db one-to-one, makes backups trivial, and the widget/intents can read
/// a small snapshot without a database stack).
@MainActor @Observable
public final class LibraryStore {
    public static let shared = LibraryStore()

    public private(set) var db = LibraryDatabase()
    /// Hidden songs and songs deleted for good (see HiddenSongs).
    public private(set) var hidden = HiddenSongs()
    @ObservationIgnored var lyricsSearches: [SongID: Task<OnlineLyrics.Found?, Never>] = [:]
    public private(set) var index = LibraryIndex()
    public private(set) var scan: ScanProgress?
    /// Called after a scan / import finishes (Mix analyzes the new songs).
    @ObservationIgnored public var onScanFinished: (() -> Void)?
    public private(set) var isLoaded = false
    public private(set) var lastError: String?

    /// Called after any change (debounced) - the app uses it to refresh widgets and the watch.
    @ObservationIgnored public var onDidChange: (() -> Void)?

    /// Set when an existing library file failed to load: nothing is written over it this session.
    public private(set) var readOnly = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    /// Resolved root URLs whose security-scoped access is currently open (rootID -> URL).
    @ObservationIgnored private var openRoots: [String: URL] = [:]
    /// Roots asked to rescan while another scan was running; picked up when it finishes.
    @ObservationIgnored private var rescanQueue: [String] = []
    @ObservationIgnored public let artwork = ArtworkCache.shared

    /// Free songs and sounds (see `addExtras`). Not part of `db`, so they never appear in the library.
    public internal(set) var extraSongs: [SongID: Song] = [:]

    public init() {}

    // MARK: - Loading & saving

    public func load() async {
        guard !isLoaded else { return }
        let url = AppGroup.libraryURL
        let exists = FileManager.default.fileExists(atPath: url.path)
        let loaded = await Task.detached(priority: .userInitiated) { JSONFile.read(LibraryDatabase.self, from: url) }.value
        if loaded == nil && exists {
            // A file we can't read is not a first launch: never let an empty library overwrite it.
            // Keep a copy beside it and stay read-only until the next launch reads it cleanly.
            readOnly = true
            lastError = "Your library file couldn't be read, so changes won't be saved this session. A copy was kept as library.unreadable.json."
            let copy = url.deletingLastPathComponent().appendingPathComponent("library.unreadable.json")
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.copyItem(at: url, to: copy)
        }
        db = loaded ?? LibraryDatabase()
        hidden = await Task.detached(priority: .userInitiated) { JSONFile.read(HiddenSongs.self, from: HiddenSongs.url) }.value ?? HiddenSongs()
        _ = applyHidden(save: false)
        db.repairTree()
        ensureDocumentsRoot()
        reindex()
        isLoaded = true
    }

    /// Apply a change to the database, then save (debounced) and notify.
    public func mutate(reindex needsIndex: Bool = false, _ change: (inout LibraryDatabase) -> Void) {
        change(&db)
        if needsIndex { reindex() }
        scheduleSave()
    }

    public func saveNow() async {
        saveTask?.cancel()
        guard !readOnly else { return }
        let snapshot = db, url = AppGroup.libraryURL, h = hidden
        await Task.detached(priority: .utility) {
            try? JSONFile.write(snapshot, to: url)
            try? JSONFile.write(h, to: HiddenSongs.url)
        }.value
    }

    // MARK: - Hidden songs

    /// Moves songs whose fingerprint is hidden out of the library (into `hidden.parked`) and back when unhidden.
    @discardableResult
    func applyHidden(save: Bool = true) -> Bool {
        var moved = false
        for (id, s) in db.songs where hidden.isHidden(HiddenSongs.fingerprint(s)) {
            hidden.parked[id] = s; db.songs[id] = nil; moved = true
        }
        for (id, s) in hidden.parked where !hidden.isHidden(HiddenSongs.fingerprint(s)) {
            db.songs[id] = s; hidden.parked[id] = nil; moved = true
        }
        if moved {
            let ids = Set(db.songs.keys).union(extraSongs.keys)
            db.session?.queue.prune { ids.contains($0) }
            if save { reindex(); scheduleSave() }
        }
        return moved
    }

    public var hiddenSongs: [Song] {
        hidden.parked.values.sorted { (hidden.hidden[HiddenSongs.fingerprint($0)]?.at ?? .distantPast) > (hidden.hidden[HiddenSongs.fingerprint($1)]?.at ?? .distantPast) }
    }

    /// Hide (or unhide) songs everywhere: library, playlists, shuffle, CarPlay, watch, widgets - and your other devices.
    public func setHidden(_ ids: [SongID], _ on: Bool) {
        for id in ids {
            guard let s = db.songs[id] ?? hidden.parked[id] else { continue }
            let fp = HiddenSongs.fingerprint(s)
            if on { hidden.hidden[fp] = .init(title: s.title, artist: s.displayArtist) }
            else { hidden.hidden[fp] = nil; hidden.removed[fp] = nil }
        }
        applyHidden()
        reindex(); scheduleSave()
    }

    /// From your account: what your other devices hid, unhid or deleted for good.
    /// Returns the ids of songs here that were deleted elsewhere (their files are deleted too).
    @discardableResult
    public func applySyncedHidden(hidden newHidden: [String: HiddenSongs.Entry], removed newRemoved: [String: HiddenSongs.Entry]) -> Int {
        var changed = false
        var deleteFPs = Set<String>()
        if hidden.hidden != newHidden { hidden.hidden = newHidden; changed = true }
        for (fp, e) in newRemoved where hidden.removed[fp] == nil {
            hidden.removed[fp] = e; hidden.hidden[fp] = nil; deleteFPs.insert(fp); changed = true
        }
        guard changed else { return 0 }
        applyHidden(save: false)
        let doomed = hidden.parked.filter { deleteFPs.contains(HiddenSongs.fingerprint($0.value)) }.map(\.key)
        let n = deleteHidden(doomed, remember: false)
        reindex(); scheduleSave()
        return n
    }

    /// Delete hidden songs' files from Da Barre's folder and remember them, so a new copy is hidden on arrival.
    @discardableResult
    public func deleteHidden(_ ids: [SongID]? = nil, remember: Bool = true) -> Int {
        var n = 0
        for id in ids ?? Array(hidden.parked.keys) {
            guard let s = hidden.parked[id] else { continue }
            let fp = HiddenSongs.fingerprint(s)
            var path: String?
            if let url = fileURL(for: s) {
                path = url.path
                if (try? FileManager.default.removeItem(at: url)) != nil { n += 1 }
                if let side = s.lyricsSidecar { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appendingPathComponent((side as NSString).lastPathComponent)) }
            }
            if remember || hidden.removed[fp] == nil { hidden.removed[fp] = .init(title: s.title, artist: s.displayArtist, file: path) }
            else if hidden.removed[fp]?.file == nil { hidden.removed[fp]?.file = path }
            hidden.hidden[fp] = nil
            hidden.parked[id] = nil
            db.removeSongs([id])
        }
        writeRemovedLog()
        collectArtworkGarbage()
        scheduleSave()
        return n
    }

    /// Lets a deleted song back in (a copy you add later shows up again).
    public func allowAgain(_ fp: String) {
        hidden.removed[fp] = nil
        applyHidden(); writeRemovedLog(); scheduleSave()
    }

    private func writeRemovedLog() {
        struct Row: Encodable { let fingerprint: String; let title: String; let artist: String; let file: String?; let deleted: Date }
        let rows = hidden.removed.map { Row(fingerprint: $0.key, title: $0.value.title, artist: $0.value.artist, file: $0.value.file, deleted: $0.value.at) }.sorted { $0.deleted > $1.deleted }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(rows) {
            try? d.write(to: HiddenSongs.logURL, options: .atomic)
            // a copy you can see in Files › Da Barre
            if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                try? d.write(to: docs.appendingPathComponent("removed-songs.json"), options: .atomic)
            }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self else { return }
            await self.saveNow()
        }
        changeTask?.cancel()
        changeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.onDidChange?()
        }
    }

    private func reindex() { index = LibraryIndex(db) }

    // MARK: - Convenience mutations used across the app

    public func song(_ id: SongID?) -> Song? { id.flatMap { db.songs[$0] ?? extraSongs[$0] } }
    public func isLiked(_ id: SongID?) -> Bool { id.map(db.isLiked) ?? false }
    public func toggleLike(_ id: SongID) { mutate { $0.setLiked(id, !$0.isLiked(id)) } }
    public func setLiked(_ id: SongID, _ v: Bool) { mutate { $0.setLiked(id, v) } }
    public func recordPlay(_ id: SongID) {
        mutate { $0.recordPlay(id) }
        // minutes per day, for Stats (streak, this week, by hour)
        if let d = db.songs[id]?.duration, d > 0 { Self.logListening(minutes: d / 60) }
    }

    /// Listening minutes per day ("yyyy-MM-dd") and per hour of day, kept for Stats.
    public static func logListening(minutes: Double, at date: Date = Date()) {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd"
        let key = f.string(from: date)
        var days = AppGroup.defaults.dictionary(forKey: "stats.days") as? [String: Double] ?? [:]
        days[key, default: 0] += minutes
        if days.count > 800 { for k in days.keys.sorted().prefix(days.count - 800) { days[k] = nil } }
        AppGroup.defaults.set(days, forKey: "stats.days")
        var hours = AppGroup.defaults.array(forKey: "stats.hours") as? [Double] ?? Array(repeating: 0, count: 24)
        if hours.count != 24 { hours = Array(repeating: 0, count: 24) }
        hours[Calendar.current.component(.hour, from: date)] += minutes
        AppGroup.defaults.set(hours, forKey: "stats.hours")
    }
    public static var listeningDays: [String: Double] { AppGroup.defaults.dictionary(forKey: "stats.days") as? [String: Double] ?? [:] }
    public static var listeningHours: [Double] { AppGroup.defaults.array(forKey: "stats.hours") as? [Double] ?? [] }
    public func noteOpened(_ item: LibraryItemID) { mutate { $0.noteOpened(item) } }

    /// Liked songs, newest like first (web "Liked Songs").
    public var likedSongIDs: [SongID] {
        db.liked.filter { db.songs[$0.key] != nil }.sorted { $0.value > $1.value }.map(\.key)
    }
    public var recentlyPlayedIDs: [SongID] { db.history.filter { db.songs[$0] != nil } }
    /// "On Repeat": most played, top 200.
    public var mostPlayedIDs: [SongID] {
        db.playCounts.filter { db.songs[$0.key] != nil }.sorted { $0.value > $1.value }.prefix(200).map(\.key)
    }
    public var recentlyAddedAlbums: [LibraryIndex.Album] {
        Array(index.albums.sorted { $0.added > $1.added }.prefix(14))
    }

    /// Up to four distinct covers for an auto-mosaic playlist cover.
    public func mosaicArtworkKeys(for item: LibraryItemID) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for id in db.songIDs(in: item) {
            guard let k = db.songs[id]?.artworkKey, seen.insert(k).inserted else { continue }
            out.append(k)
            if out.count == 4 { break }
        }
        return out
    }

    /// A playlist/folder's own cover, else its first song's.
    public func artworkKey(for item: LibraryItemID) -> String? {
        switch item {
        case .playlist(let id): if let k = db.playlists[id]?.artworkKey { return k }
        case .folder(let id): if let k = db.folders[id]?.artworkKey { return k }
        }
        return mosaicArtworkKeys(for: item).first
    }

    public func accentHex(forArtwork key: String?) -> String {
        key.flatMap { db.artwork[$0]?.colorHex } ?? AccentPalette.defaultHex
    }

    /// Custom cover for a playlist or folder from image bytes (Photos / Files).
    public func setCover(_ data: Data?, for item: LibraryItemID) {
        var key: String?
        if let data, let stored = artwork.store(data, keyPrefix: "pl") {
            key = stored.key
            db.artwork[stored.key] = stored.info
        }
        mutate { db in
            switch item {
            case .playlist(let id): db.playlists[id]?.artworkKey = key
            case .folder(let id): db.folders[id]?.artworkKey = key
            }
        }
        collectArtworkGarbage()
    }

    // MARK: - Roots (folders from the Files app)

    /// Pulse's Documents folder is always a root, so files dropped in via Files/Finder appear.
    private func ensureDocumentsRoot() {
        // Files hides an app's folder while it's empty; a Music folder makes "On My iPhone > Da Barre" appear.
        try? FileManager.default.createDirectory(at: Self.documentsURL.appendingPathComponent("Music", isDirectory: true), withIntermediateDirectories: true)
        if !db.roots.contains(where: { $0.id == LibraryRoot.documentsID }) {
            db.roots.insert(LibraryRoot(id: LibraryRoot.documentsID, name: "On This iPhone", kind: .appDocuments), at: 0)
        }
    }

    public static var documentsURL: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// iCloud Drive > Da Barre (nil until resolved, or when iCloud Drive is off).
    nonisolated(unsafe) public private(set) static var iCloudDocumentsURL: URL?

    /// Finds the iCloud Drive folder (slow the first time, so off the main thread), makes sure it shows
    /// up in Files, adds it as a library root, and asks iCloud to download songs that are only in the cloud.
    /// `wanted`: relative paths (inside iCloud Drive › Da Barre) this device should keep; nil = all.
    /// Songs not wanted are removed from this device to save space (they stay in iCloud).
    public func connectICloudDrive(wanted: Set<String>? = nil, keep playing: String? = nil) async {
        guard UserDefaults.standard.object(forKey: "icloud.drive") as? Bool ?? true else { return }
        let url: URL? = await Task.detached {
            guard let c = FileManager.default.url(forUbiquityContainerIdentifier: nil) else { return nil }
            let docs = c.appendingPathComponent("Documents", isDirectory: true)
            try? FileManager.default.createDirectory(at: docs.appendingPathComponent("Music", isDirectory: true), withIntermediateDirectories: true)
            return docs
        }.value
        guard let url else { return }
        Self.iCloudDocumentsURL = url
        if !db.roots.contains(where: { $0.id == LibraryRoot.iCloudID }) {
            mutate(reindex: false) { db in
                let at = min(1, db.roots.count)
                db.roots.insert(LibraryRoot(id: LibraryRoot.iCloudID, name: "iCloud Drive", kind: .iCloudDrive), at: at)
            }
        }
        if let wanted {
            await Task.detached { Self.evictUnwanted(in: url, wanted: wanted, keep: playing) }.value
        }
        for attempt in 0..<20 {
            let pending = await Task.detached { Self.downloadCloudOnlyFiles(in: url, wanted: wanted) }.value
            await rescan(rootID: LibraryRoot.iCloudID)
            if pending == 0 { break }
            try? await Task.sleep(for: .seconds(attempt < 3 ? 10 : 30))   // more songs arrive as they download
        }
    }

    /// Starts downloading ".Song.mp3.icloud" placeholders; returns how many are still in the cloud.
    nonisolated static func downloadCloudOnlyFiles(in folder: URL, wanted: Set<String>? = nil) -> Int {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return 0 }
        var pending = 0
        for case let u as URL in e {
            let name = u.lastPathComponent
            guard name.hasPrefix("."), name.hasSuffix(".icloud") else { continue }
            let real = u.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(7)))
            let rel = relativePath(of: real, in: folder)
            // Always fetch Da Barre's own small files (.dabarre/...); songs only if wanted.
            if let wanted, !rel.hasPrefix(".dabarre/"), !wanted.contains(rel) { continue }
            try? FileManager.default.startDownloadingUbiquitousItem(at: real)
            pending += 1
        }
        return pending
    }

    /// Removes the local copy of songs this device doesn't keep (they stay in iCloud Drive).
    nonisolated static func evictUnwanted(in folder: URL, wanted: Set<String>, keep: String?) {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let u as URL in e {
            let name = u.lastPathComponent
            if name.hasPrefix(".") { if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { e.skipDescendants() }; continue }
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let rel = relativePath(of: u, in: folder)
            guard !wanted.contains(rel), rel != keep, FolderScanner.audioExtensions.contains(u.pathExtension.lowercased()) else { continue }
            try? FileManager.default.evictUbiquitousItem(at: u)
        }
    }

    nonisolated static func relativePath(of url: URL, in folder: URL) -> String {
        let a = url.standardizedFileURL.resolvingSymlinksInPath().path, b = folder.standardizedFileURL.resolvingSymlinksInPath().path
        return a.hasPrefix(b + "/") ? String(a.dropFirst(b.count + 1)) : url.lastPathComponent
    }
    public static var importedURL: URL {
        let u = documentsURL.appendingPathComponent("Imported", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Add a folder picked with `.fileImporter(allowedContentTypes: [.folder])`.
    /// The picker hands us a security-scoped URL; we turn it into a bookmark so access survives
    /// relaunches (iOS has no `.withSecurityScope` option - plain bookmark data from a scoped URL
    /// carries the scope on iOS).
    public func addFolder(_ url: URL, waitForScan: Bool = true) async {
        let didStart = url.startAccessingSecurityScopedResource()
        do {
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let id = "r" + StableHash.fnv1a64(url.standardizedFileURL.path)
            if !db.roots.contains(where: { $0.id == id }) {
                db.roots.append(LibraryRoot(id: id, name: url.lastPathComponent, kind: .bookmarkedFolder, bookmark: bookmark))
            } else if let i = db.roots.firstIndex(where: { $0.id == id }) {
                db.roots[i].bookmark = bookmark
            }
            openRoots[id] = url
            scheduleSave()
            if waitForScan { await rescan(rootID: id) } else { Task { await self.rescan(rootID: id) } }
        } catch {
            if didStart { url.stopAccessingSecurityScopedResource() }
            lastError = "Couldn't add \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    public func removeRoot(_ rootID: String) {
        guard rootID != LibraryRoot.documentsID else { return }
        if rootID == LibraryRoot.iCloudID { UserDefaults.standard.set(false, forKey: "icloud.drive") }
        openRoots.removeValue(forKey: rootID)?.stopAccessingSecurityScopedResource()
        mutate(reindex: true) { db in
            db.roots.removeAll { $0.id == rootID }
            db.removeSongs(db.songs.values.filter { $0.rootID == rootID }.map(\.id))
        }
        collectArtworkGarbage()
    }

    /// Resolve (and open access to) a root's folder.
    public func url(for root: LibraryRoot) -> URL? {
        if let open = openRoots[root.id] { return open }
        switch root.kind {
        case .appDocuments:
            return Self.documentsURL
        case .iCloudDrive:
            return Self.iCloudDocumentsURL
        case .bookmarkedFolder:
            guard let data = root.bookmark else { return nil }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
                lastError = "Da Barre lost access to “\(root.name)”. Add the folder again in Settings > Library."
                return nil
            }
            // Access stays open for the app's lifetime; playback reads files at any moment.
            _ = url.startAccessingSecurityScopedResource()
            if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
               let i = db.roots.firstIndex(where: { $0.id == root.id }) {
                db.roots[i].bookmark = fresh
                scheduleSave()
            }
            openRoots[root.id] = url
            return url
        }
    }

    /// File URL for playback / sharing / watch sync.
    public func fileURL(for song: Song) -> URL? {
        if song.rootID == Self.extraRootID { return Self.extraDir.appendingPathComponent(song.relativePath) }
        guard let root = db.roots.first(where: { $0.id == song.rootID }), let base = url(for: root) else { return nil }
        return base.appendingPathComponent(song.relativePath)
    }

    // MARK: - Importing single files ("Open in Da Barre", share sheet, file picker)

    /// Copies files into Documents/Imported and scans them. Returns how many were added.
    @discardableResult
    public func importFiles(_ urls: [URL]) async -> Int {
        let dest = Self.importedURL
        var copied = 0
        for src in urls {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            guard FolderScanner.audioExtensions.contains(src.pathExtension.lowercased()) else { continue }
            var target = dest.appendingPathComponent(src.lastPathComponent)
            var n = 2
            while FileManager.default.fileExists(atPath: target.path) {
                let stem = src.deletingPathExtension().lastPathComponent
                target = dest.appendingPathComponent("\(stem) \(n).\(src.pathExtension)"); n += 1
            }
            // NSFileCoordinator so files from iCloud Drive / file providers are fully materialised.
            var coordError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: src, options: .forUploading, error: &coordError) { readURL in
                do { try FileManager.default.copyItem(at: readURL, to: target) } catch { copyError = error }
            }
            if coordError == nil, copyError == nil { copied += 1 }
        }
        if copied > 0 { await rescan(rootID: LibraryRoot.documentsID) }
        return copied
    }

    // MARK: - Scanning

    public func rescanAll() async {
        for root in db.roots { await rescan(rootID: root.id) }
    }

    /// Diff a root against the library: new and changed files are read, missing ones removed.
    public func rescan(rootID: String) async {
        guard scan == nil else {
            if !rescanQueue.contains(rootID) { rescanQueue.append(rootID) }
            return
        }
        guard let root = db.roots.first(where: { $0.id == rootID }), let base = url(for: root) else { return }
        scan = ScanProgress(label: "Scanning \(root.name)", done: 0, total: 0, waitingForDownload: 0)
        defer {
            scan = nil
            if !rescanQueue.isEmpty {
                let nextID = rescanQueue.removeFirst()
                Task { await self.rescan(rootID: nextID) }
            } else { SpotifyDataImporter.reapply(self); onScanFinished?() }
        }

        // A linked folder that can't be opened right now (USB drive unplugged, iCloud signed out) isn't an empty
        // one: keep its songs, likes and playlist places instead of treating everything as deleted.
        guard await Task.detached(operation: { (try? FileManager.default.contentsOfDirectory(atPath: base.path)) != nil }).value else {
            lastError = "“\(root.name)” isn't available right now. Its songs are kept."
            return
        }
        let (files, pending) = await Task.detached(priority: .userInitiated) { FolderScanner.list(base) }.value
        let byID = Dictionary(files.map { (Song.makeID(rootID: rootID, relativePath: $0.relativePath), $0) },
                              uniquingKeysWith: { a, _ in a })

        // Missing files leave the library (and their playlists / stats). Files iCloud is still
        // downloading are not missing: keep them (and their likes / playlists) until a scan says otherwise.
        let pendingIDs = Set(pending.map { Song.makeID(rootID: rootID, relativePath: $0) })
        var gone = db.songs.values.filter { $0.rootID == rootID && byID[$0.id] == nil && !pendingIDs.contains($0.id) }.map(\.id)
        // Moved, not missing: a file that vanished from one place and showed up in another (same name and
        // size) is the same song. Keep its cover, likes, plays and playlists instead of starting over.
        if !gone.isEmpty {
            var arrivals: [String: [(SongID, ScannedFile)]] = [:]
            for (id, f) in byID where db.songs[id] == nil { arrivals["\(f.fileName.lowercased())|\(f.size)", default: []].append((id, f)) }
            if !arrivals.isEmpty {
                var moved = Set<SongID>()
                for old in gone {
                    guard let s = db.songs[old] else { continue }
                    let k = "\(s.fileName.lowercased())|\(s.fileSize)"
                    guard var list = arrivals[k], !list.isEmpty else { continue }
                    let (newID, f) = list.removeFirst(); arrivals[k] = list
                    db.moveSong(from: old, to: newID, rootID: rootID, relativePath: f.relativePath, fileName: f.fileName, directories: f.directories, modified: f.modified)
                    MixStore.moveAnalysis(from: old, to: newID)
                    moved.insert(old)
                }
                gone.removeAll { moved.contains($0) }
            }
        }
        if !gone.isEmpty { db.removeSongs(gone) }
        for (id, s) in hidden.parked where s.rootID == rootID && byID[id] == nil && !pendingIDs.contains(id) { hidden.parked[id] = nil }

        // New files, or files whose size/date changed since we read them (e.g. tags edited).
        let parkedIDs = Set(hidden.parked.keys)
        let todo = byID.filter { id, f in
            if parkedIDs.contains(id) { return false }
            guard let s = db.songs[id] else { return true }
            if s.lyricsSidecar != f.lyricsSidecar { db.songs[id]?.lyricsSidecar = f.lyricsSidecar; db.songs[id]?.hasLyrics = f.lyricsSidecar != nil || db.lyrics[id] != nil }
            return s.fileSize != f.size || s.modified != f.modified
        }
        scan?.total = todo.count
        scan?.waitingForDownload = pending.count

        let cache = artwork
        var applied = 0
        // Read what the task group needs up front: its closure isn't on the main actor.
        let previousSongs: [SongID: Song] = Dictionary(uniqueKeysWithValues: todo.keys.compactMap { id in db.songs[id].map { (id, $0) } })
        await withTaskGroup(of: SongBuild?.self) { group in
            var it = todo.makeIterator()
            func addNext() -> Bool {
                guard let (id, file) = it.next() else { return false }
                let previous = previousSongs[id]
                group.addTask { await SongBuild.make(id: id, rootID: rootID, file: file, previous: previous, artwork: cache) }
                return true
            }
            for _ in 0..<4 { if !addNext() { break } }   // 4 files at a time keeps the UI smooth
            while let result = await group.next() {
                if let b = result { apply(b); applied += 1 }
                scan?.done += 1
                if applied % 250 == 0 { reindex() }      // let big first scans show up as they go
                _ = addNext()
            }
        }

        if let i = db.roots.firstIndex(where: { $0.id == rootID }) { db.roots[i].lastScan = Date() }
        // Read the song list first: pruning inside db while the closure reads db is an exclusivity
        // violation (crashed every launch once a saved session existed).
        let songIDs = Set(db.songs.keys).union(extraSongs.keys)
        db.session?.queue.prune { songIDs.contains($0) }
        reindex()
        scheduleSave()
        collectArtworkGarbage()
    }

    private func apply(_ b: SongBuild) {
        if hidden.isHidden(HiddenSongs.fingerprint(b.song)) {
            // a song you hid or deleted for good: straight to the hidden list
            hidden.parked[b.song.id] = b.song
            if let art = b.artwork { db.artwork[art.key] = art.info }
            return
        }
        var song = b.song
        // No cover in the file, but we had one for this song before it left the library: use it again.
        if song.artworkKey == nil, let k = db.rememberedCovers?[LibraryDatabase.coverMemoryKey(song)], artwork.exists(k) { song.artworkKey = k }
        db.songs[song.id] = song
        if let art = b.artwork { db.artwork[art.key] = art.info }
        if let lyr = b.lyrics { db.lyrics[b.song.id] = lyr }
    }

    private func collectArtworkGarbage() {
        let used = db.referencedArtworkKeys.union(hidden.parked.values.compactMap(\.artworkKey))
        db.artwork = db.artwork.filter { used.contains($0.key) }
        let cache = artwork
        Task.detached(priority: .background) { cache.collectGarbage(keeping: used) }
    }

    // MARK: - Lyrics

    /// `ahead`: getting an upcoming song ready, not the one on screen.
    public func lyrics(for song: Song, ahead: Bool = false) async -> Lyrics? {
        if let rel = song.lyricsSidecar, let root = db.roots.first(where: { $0.id == song.rootID }),
           let base = url(for: root) {
            let url = base.appendingPathComponent(rel)
            if let text = await Task.detached(operation: { try? String(contentsOf: url, encoding: .utf8) }).value {
                return LyricsParser.parse(text, source: "Synced lyrics (.lrc)")
            }
        }
        if let text = db.lyrics[song.id] {
            let parsed = LyricsParser.parse(text, source: "Embedded lyrics")
            if parsed.synced == nil { listenIfNeeded(song, reference: text, ahead: ahead) }
            return parsed
        }
        // Not in the file: online (cached on this device, so it works offline afterwards). When the
        // online words aren't timed for this exact version, Da Barre listens to the song and times them.
        if let c = OnlineLyrics.cached(for: song) {
            let parsed = c.map { LyricsParser.parse($0.text, source: $0.source) }
            let oldRecognizer = c?.source == "Recognized on your iPhone"
            if parsed?.synced == nil || oldRecognizer { listenIfNeeded(song, reference: OnlineLyrics.reference(for: song) ?? (oldRecognizer ? nil : c?.text), ahead: ahead) }
            return parsed
        }
        let key = song.id
        let found: OnlineLyrics.Found?
        if let running = lyricsSearches[key] { found = await running.value }
        else {
            let task = Task<OnlineLyrics.Found?, Never> {
                let found = await OnlineLyrics.search(for: song)
                if let found { OnlineLyrics.store(found, for: song); OnlineLyrics.storeReference(found.text, for: song) }
                else if await Self.online() { OnlineLyrics.store(nil, for: song) }   // offline? don't remember a miss we couldn't check
                return found
            }
            lyricsSearches[key] = task
            found = await task.value
            lyricsSearches[key] = nil
        }
        let parsed = found.map { LyricsParser.parse($0.text, source: $0.source) }
        if parsed?.synced == nil { listenIfNeeded(song, reference: found?.text, ahead: ahead) }
        return parsed
    }

    /// Songs being listened to right now, 0...1 (the lyrics screen shows it).
    public private(set) var lyricsListening: [SongID: Double] = [:]
    /// Goes up whenever a song's lyrics got better in the background.
    public private(set) var lyricsRevision = 0
    /// Called with the song id when its lyrics were improved (widgets refresh).
    @ObservationIgnored public var onLyricsImproved: ((SongID) -> Void)?
    @ObservationIgnored private var listenChain: Task<Void, Never>?

    /// Queue the song for listening (one at a time, in the order asked: the playing song first, then
    /// what's next in the queue).
    private func listenIfNeeded(_ song: Song, reference: String?, ahead: Bool) {
        #if os(iOS)
        // Listening to a whole song is real work: never in Low Power Mode or when the phone is hot, and
        // songs that are only coming up next wait for the charger.
        let power = ProcessInfo.processInfo
        guard !power.isLowPowerModeEnabled, power.thermalState != .serious, power.thermalState != .critical else { return }
        if ahead {
            UIDevice.current.isBatteryMonitoringEnabled = true
            guard [.charging, .full].contains(UIDevice.current.batteryState) else { return }
        }
        guard song.remoteURL == nil, lyricsListening[song.id] == nil, !OnlineLyrics.listened(song),
              let file = fileURL(for: song) else { return }
        let id = song.id
        lyricsListening[id] = 0
        let previous = listenChain
        listenChain = Task { [weak self] in
            await previous?.value
            let words = await LyricsRecognizer.words(in: file) { p in Task { @MainActor in self?.lyricsListening[id] = p } }
            OnlineLyrics.markListened(song)
            if let words, let text = await Task.detached(priority: .utility, operation: { LyricsAligner.align(heard: words, reference: reference) }).value {
                let source = reference == nil ? "Recognized on your iPhone (heard the whole song)"
                                               : "Timed by listening on your iPhone · words from online lyrics"
                OnlineLyrics.store(OnlineLyrics.Found(text: text, source: source), for: song)
                self?.lyricsRevision += 1
                self?.onLyricsImproved?(id)
            }
            self?.lyricsListening[id] = nil
        }
        #endif
    }

    /// Looks up (and, if needed, times by listening) the lyrics of songs coming up, so they're ready.
    public func prefetchLyrics(_ songs: [Song]) {
        for s in songs { Task { _ = await self.lyrics(for: s, ahead: true) } }
    }

    nonisolated static func online() async -> Bool {
        var req = URLRequest(url: URL(string: "https://lrclib.net/")!, timeoutInterval: 6); req.httpMethod = "HEAD"
        return (try? await URLSession.shared.data(for: req)) != nil
    }

    // MARK: - Deleting

    /// Remove songs from Pulse. With `deleteFiles`, files are also deleted from disk (only offered
    /// in the UI for files inside Pulse's own Documents folder).
    public func remove(_ ids: [SongID], deleteFiles: Bool) {
        if deleteFiles {
            for id in ids { if let s = db.songs[id], let url = fileURL(for: s) { try? FileManager.default.removeItem(at: url) } }
        }
        mutate(reindex: true) { $0.removeSongs(ids) }
        collectArtworkGarbage()
    }

    // MARK: - Widget / Siri snapshot

    public func makeSnapshot() -> LibrarySnapshot {
        func summary(_ item: LibraryItemID) -> LibrarySnapshot.PlaylistSummary? {
            let name = db.name(of: item)
            guard !name.isEmpty else { return nil }
            let path = db.parentID(of: item).map { db.path(to: $0).map(\.name).joined(separator: " / ") } ?? ""
            let art = artworkKey(for: item)
            return .init(id: item.rawID, name: name, folderPath: path, songCount: db.songIDs(in: item).count,
                         accentHex: accentHex(forArtwork: art), artworkFile: art.flatMap { artwork.exportWidgetThumbnail($0) },
                         isFolder: item.isFolder)
        }
        let playlists = db.flattenedPlaylists().compactMap { summary(.playlist($0.playlist.id)) }
        var snap = LibrarySnapshot(playlists: playlists, recent: db.recentItems.prefix(8).compactMap(summary),
                                   likedCount: likedSongIDs.count, songCount: db.songs.count)
        typealias T = LibrarySnapshot.PlayTarget
        var targets: [T] = [T(id: "liked:liked", name: "Liked Songs", kind: .liked, detail: "\(likedSongIDs.count) songs"),
                            T(id: "all:all", name: "All Songs", kind: .all, detail: "\(db.songs.count) songs")]
        func walk(_ items: [LibraryItemID], path: String) {
            for item in items {
                let name = db.name(of: item)
                guard !name.isEmpty else { continue }
                let n = db.songIDs(in: item).count
                let detail = (path.isEmpty ? "" : path + " · ") + "\(n) songs"
                switch item {
                case .folder(let id):
                    targets.append(T(id: "folder:" + id, name: name, kind: .folder, detail: detail))
                    walk(db.children(of: id), path: path.isEmpty ? name : path + " / " + name)
                case .playlist(let id): targets.append(T(id: "playlist:" + id, name: name, kind: .playlist, detail: detail))
                }
            }
        }
        walk(db.rootItems, path: "")
        targets += index.albums.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.prefix(400)
            .map { T(id: "album:" + $0.id, name: $0.name, kind: .album, detail: $0.artist) }
        targets += index.artists.sorted { $0.songIDs.count > $1.songIDs.count }.prefix(300)
            .map { T(id: "artist:" + $0.id, name: $0.name, kind: .artist, detail: "\($0.songIDs.count) songs") }
        snap.targets = targets
        return snap
    }

    // MARK: - Backup (web <-> native)

    /// Restore playlists, folders, likes and play counts from a Pulse backup made by the web or
    /// Windows app (Settings > Data > Backup library).
    public func importBackup(_ data: Data) throws -> BackupImporter.Result {
        var copy = db
        let result = try BackupImporter.apply(data, to: &copy)
        mutate(reindex: false) { $0 = copy }
        return result
    }
}

/// Everything learned about one file, built off the main actor.
struct SongBuild: Sendable {
    var song: Song
    var artwork: (key: String, info: ArtworkInfo)?
    var lyrics: String?

    static func make(id: SongID, rootID: String, file: ScannedFile, previous: Song?, artwork cache: ArtworkCache) async -> SongBuild? {
        let meta = (try? await MetadataReader.read(file.url)) ?? SongMetadata()
        let guess = TextNormalizer.guessFromFileName(file.fileName)

        var art: (key: String, info: ArtworkInfo)?
        if let data = meta.artwork, let stored = cache.store(data) { art = stored }
        else if let folderArt = file.folderArt, let data = try? Data(contentsOf: folderArt), let stored = cache.store(data) { art = stored }

        let song = Song(
            id: id, rootID: rootID, relativePath: file.relativePath, fileName: file.fileName, directories: file.directories,
            title: meta.title ?? guess.title,
            artist: meta.artist ?? guess.artist ?? "",
            albumArtist: meta.albumArtist ?? "",
            album: meta.album ?? (previous?.albumIsGuess == false ? previous?.album : nil) ?? file.directories.last ?? "",
            albumIsGuess: meta.album == nil && previous?.albumIsGuess != false,
            year: meta.year != 0 ? meta.year : (previous?.year ?? 0), genre: meta.genre ?? previous?.genre ?? "", trackNumber: meta.trackNumber, discNumber: meta.discNumber,
            duration: meta.duration, bitrate: meta.bitrate, sampleRate: meta.sampleRate, composer: meta.composer ?? "",
            bpm: meta.bpm, isrc: meta.isrc ?? "", artworkKey: art?.key ?? previous?.artworkKey,
            hasLyrics: meta.lyrics != nil || file.lyricsSidecar != nil, lyricsSidecar: file.lyricsSidecar,
            fileSize: file.size, modified: file.modified,
            added: previous?.added ?? Date())   // keep "Recently added" stable across re-reads
        return SongBuild(song: song, artwork: art, lyrics: meta.lyrics)
    }
}

// MARK: - Covers and info from MusicBrainz + Cover Art Archive

extension LibraryStore {
    /// Fills what files are missing (cover, genre, year, album) from MusicBrainz, one album (or
    /// single) at a time, at MusicBrainz's 1-request-a-second pace. Never overwrites real tags.
    /// Each album is looked up once; misses are retried after two weeks.
    public func enrichFromMusicBrainz(progress: ((Int, Int) -> Void)? = nil) async -> Int {
        let doneKey = "mb.checked"
        var checked = (UserDefaults.standard.dictionary(forKey: doneKey) as? [String: Double]) ?? [:]
        var groups: [String: [SongID]] = [:]
        for s in db.songs.values where s.artworkKey == nil || s.genre.isEmpty || s.year == 0 {
            let artist = TextNormalizer.primaryArtist(s.displayArtist)
            let k = TextNormalizer.norm((s.albumIsGuess || s.album.isEmpty ? s.title : s.album) + "|" + artist)
            groups[k, default: []].append(s.id)
        }
        let now = Date().timeIntervalSince1970
        let todo = groups.filter { now - (checked[$0.key] ?? 0) > 14 * 86_400 }
            .sorted { a, b in
                // Songs with no cover first (most visible), then the biggest albums.
                let ca = a.value.contains { db.songs[$0]?.artworkKey == nil }, cb = b.value.contains { db.songs[$0]?.artworkKey == nil }
                return ca != cb ? ca : a.value.count > b.value.count
            }
        var filled = 0
        var artistGenres: [String: [String]] = [:]
        // Applied in batches: each change re-indexes and re-saves the whole library and refreshes widgets, CarPlay
        // and the watch, and doing that every second for a big library made the phone hot and laggy.
        var pending: [(ids: [SongID], art: (key: String, info: ArtworkInfo)?, genre: String?, year: Int, album: String?)] = []
        var lastFlush = Date()
        func flush() {
            UserDefaults.standard.set(checked, forKey: doneKey)
            lastFlush = Date()
            guard !pending.isEmpty else { return }
            let batch = pending
            pending = []
            mutate(reindex: true) { db in
                for m in batch {
                    if let art = m.art { db.artwork[art.key] = art.info }
                    for id in m.ids {
                        guard var x = db.songs[id] else { continue }
                        if x.artworkKey == nil, let art = m.art { x.artworkKey = art.key }
                        if x.genre.isEmpty, let genre = m.genre { x.genre = genre }
                        if x.year == 0, m.year > 0 { x.year = m.year }
                        if x.album.isEmpty || x.albumIsGuess, let a = m.album, !a.isEmpty { x.album = a; x.albumIsGuess = false }
                        db.songs[id] = x
                    }
                }
            }
        }
        defer { flush() }
        for (i, (k, ids)) in todo.enumerated() {
            if Task.isCancelled { break }
            progress?(i, todo.count)
            guard let s = ids.lazy.compactMap({ self.db.songs[$0] }).first else { continue }
            let artist = TextNormalizer.primaryArtist(s.displayArtist)
            let album = s.albumIsGuess ? nil : s.album
            let titles = OnlineLyrics.titleVariants(s.title)
            var match = await MusicBrainz.shared.lookup(title: titles.first ?? s.title, artist: artist, album: album, duration: s.duration)
            if match == nil, titles.count > 1 { match = await MusicBrainz.shared.lookup(title: titles[1], artist: artist, album: nil, duration: 0) }
            checked[k] = now
            if pending.count >= 25 || Date().timeIntervalSince(lastFlush) > 45 { flush() }
            guard let m = match else { continue }

            var genre = m.genres.first
            if genre == nil, let aid = m.artistID {
                if artistGenres[aid] == nil { artistGenres[aid] = await MusicBrainz.shared.artistGenres(aid) }
                genre = artistGenres[aid]?.first
            }
            var art: (key: String, info: ArtworkInfo)?
            if ids.contains(where: { db.songs[$0]?.artworkKey == nil }),
               let data = await MusicBrainz.shared.cover(releaseID: m.releaseID, releaseGroupID: m.releaseGroupID) {
                let cache = artwork
                art = await Task.detached { cache.store(data, keyPrefix: "mb") }.value
            }
            pending.append((ids, art, genre, m.year, m.album))
            filled += 1
        }
        progress?(todo.count, todo.count)
        return filled
    }
}

// MARK: - Genres from the internet (songs with no genre tag, e.g. imported from Spotify)

extension LibraryStore {
    /// Looks up each artist once on the iTunes Search API and gives their genre to every song of
    /// theirs that has none. Gentle pacing (Apple allows ~20 lookups a minute); results are cached.
    public func fillMissingGenres() async {
        guard UserDefaults.standard.object(forKey: "genres.online") as? Bool ?? true else { return }
        let cacheKey = "genres.byArtist"
        var cache = (UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String]) ?? [:]
        var byArtist: [String: [SongID]] = [:]
        for s in db.songs.values where s.genre.isEmpty {
            let a = TextNormalizer.primaryArtist(s.displayArtist)
            if !a.isEmpty { byArtist[a, default: []].append(s.id) }
        }
        // Most songs first, so the Genres page fills up quickly.
        var pending: [SongID: String] = [:]
        var lastFlush = Date()
        func flush() {
            lastFlush = Date()
            guard !pending.isEmpty else { return }
            let batch = pending
            pending = [:]
            mutate(reindex: true) { db in for (id, g) in batch where db.songs[id]?.genre.isEmpty == true { db.songs[id]?.genre = g } }
        }
        defer { flush() }
        for (artist, ids) in byArtist.sorted(by: { $0.value.count > $1.value.count }) {
            if Task.isCancelled { return }
            let k = TextNormalizer.norm(artist)
            var genre = cache[k]
            if genre == nil {
                genre = await Self.lookupGenre(artist: artist) ?? ""
                cache[k] = genre
                UserDefaults.standard.set(cache, forKey: cacheKey)
                try? await Task.sleep(for: .seconds(3.2))
            }
            guard let g = genre, !g.isEmpty else { continue }
            for id in ids { pending[id] = g }
            if Date().timeIntervalSince(lastFlush) > 45 { flush() }   // in batches, see enrichFromMusicBrainz
        }
    }

    nonisolated private static func lookupGenre(artist: String) async -> String? {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [.init(name: "term", value: artist), .init(name: "entity", value: "musicArtist"), .init(name: "limit", value: "5")]
        guard let url = c.url, let (data, resp) = try? await URLSession.shared.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = j["results"] as? [[String: Any]] else { return nil }
        let want = TextNormalizer.norm(artist)
        let hit = results.first { TextNormalizer.norm($0["artistName"] as? String ?? "") == want } ?? results.first
        return (hit?["primaryGenreName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}


// MARK: - Songs from outside the library (Free music, Sounds)

extension LibraryStore {
    public static let extraRootID = "extra"
    /// Application Support/Extra: downloaded sounds (kept until you remove them; not backed up).
    public static var extraDir: URL {
        var u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Extra", isDirectory: true)
        if !FileManager.default.fileExists(atPath: u.path) {
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            var v = URLResourceValues(); v.isExcludedFromBackup = true; try? u.setResourceValues(v)
        }
        return u
    }
    private static var extrasIndex: URL { extraDir.appendingPathComponent("songs.json") }

    /// Registers songs that play like library songs but don't show in the library.
    public func addExtras(_ songs: [Song]) {
        if extraSongs.isEmpty, let saved = JSONFile.read([SongID: Song].self, from: Self.extrasIndex) { extraSongs = saved }
        for s in songs { extraSongs[s.id] = s }
        try? JSONFile.write(extraSongs, to: Self.extrasIndex)
    }

    /// Loads songs registered earlier (so a restored queue can still play them).
    public func loadExtras() {
        if let saved = JSONFile.read([SongID: Song].self, from: Self.extrasIndex) { extraSongs.merge(saved) { a, _ in a } }
    }

    /// Stores cover art for an extra song and returns its artwork key.
    public func storeArtwork(_ data: Data) -> String? { artwork.store(data, keyPrefix: "x")?.key }
}
#endif
