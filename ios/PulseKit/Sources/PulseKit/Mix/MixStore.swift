#if os(iOS)
import Foundation
import Observation
import UIKit

/// One playlist's / folder's mix settings: the mode, the tempo for Steady tempo, and the transitions you picked.
public struct MixSettings: Codable, Hashable, Sendable {
    public var on = false
    public var mode: MixMode = .flow
    public var bpm: Double = 128
    /// Steady tempo: play every song at exactly `bpm`
    public var lock = true
    /// You picked the tempo yourself (otherwise Steady tempo starts at the songs' usual tempo)
    public var bpmSet = false
    /// "songA>songB" -> what you picked for that handoff
    public var trans: [String: MixSaved] = [:]
    public init() {}

    enum CodingKeys: String, CodingKey { case on, mode, bpm, lock, trans, reorder, bpmSet }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? false
        let reorder = try c.decodeIfPresent(Bool.self, forKey: .reorder)
        mode = try c.decodeIfPresent(MixMode.self, forKey: .mode) ?? (reorder == false ? .keep : .flow)
        bpm = try c.decodeIfPresent(Double.self, forKey: .bpm) ?? 128
        lock = try c.decodeIfPresent(Bool.self, forKey: .lock) ?? true
        trans = try c.decodeIfPresent([String: MixSaved].self, forKey: .trans) ?? [:]
        bpmSet = try c.decodeIfPresent(Bool.self, forKey: .bpmSet) ?? false
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(on, forKey: .on); try c.encode(mode, forKey: .mode); try c.encode(bpm, forKey: .bpm)
        try c.encode(lock, forKey: .lock); try c.encode(trans, forKey: .trans); try c.encode(bpmSet, forKey: .bpmSet)
    }
    /// BPM every song is locked to (0 = not locked)
    public var lockBPM: Double { mode == .tempo && lock ? bpm : 0 }
}

/// Song analysis (tempo / key, done quietly in the background) + per-playlist mix settings, and the plans the player follows.
@MainActor @Observable
public final class MixStore {
    public static let shared = MixStore()

    /// Not observed directly: thousands of songs arriving one by one would redraw every Mix screen each time.
    /// Views watch `revision`, bumped at most every couple of seconds.
    @ObservationIgnored public private(set) var analysis: [SongID: MixAnalysis]
    public private(set) var revision = 0
    @ObservationIgnored private var revisionPending = false
    public private(set) var mixes: [String: MixSettings]
    /// songs that couldn't be analyzed this session (not downloaded, unreadable, too long)
    public private(set) var failed: Set<SongID> = []
    /// songs waiting to be analyzed
    public private(set) var pendingCount = 0
    /// Background analysis of the whole library (Settings switch).
    public var backgroundOn: Bool {
        didSet { UserDefaults.standard.set(backgroundOn, forKey: "mix.background"); if backgroundOn { analyzeLibrary() } }
    }

    @ObservationIgnored private var fgQueue: [SongID] = []
    @ObservationIgnored private var bgQueue: [SongID] = []
    @ObservationIgnored private var queued: Set<SongID> = []
    @ObservationIgnored private var running = 0
    @ObservationIgnored private weak var library: LibraryStore?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var setCache: [String: (sig: Int, set: MixSet)] = [:]

    private static let analysisURL = AppGroup.file("mix-analysis.json")
    private static let mixesURL = AppGroup.file("mixes.json")

    init() {
        analysis = JSONFile.read([SongID: MixAnalysis].self, from: Self.analysisURL) ?? [:]
        mixes = JSONFile.read([String: MixSettings].self, from: Self.mixesURL) ?? [:]
        backgroundOn = UserDefaults.standard.object(forKey: "mix.background") as? Bool ?? true
    }

    /// Call once at launch: analyzes new songs after every scan / import.
    public func start(library: LibraryStore) {
        self.library = library
        library.onScanFinished = { [weak self] in self?.analyzeLibrary() }
        Task { try? await Task.sleep(nanoseconds: 15_000_000_000); self.analyzeLibrary() }
    }

    /// A song file moved (new id): its analysis comes along.
    nonisolated public static func moveAnalysis(from old: SongID, to new: SongID) {
        Task { @MainActor in
            let m = MixStore.shared
            if let a = m.analysis.removeValue(forKey: old) { m.analysis[new] = a; m.bumpRevision(); m.scheduleSave() }
        }
    }

    public func info(_ id: SongID) -> MixAnalysis? { _ = revision; return analysis[id].flatMap { $0.bpm > 0 ? $0 : nil } }
    public func isAnalyzed(_ id: SongID) -> Bool { _ = revision; return analysis[id] != nil || failed.contains(id) }
    private func bumpRevision() {
        guard !revisionPending else { return }
        revisionPending = true
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); self.revisionPending = false; self.revision += 1 }
    }

    /// The whole-library pass is a "while charging" job (like Photos): on battery, in Low Power Mode or
    /// when the phone is warm it waits, so it never makes the phone laggy or drains it. Songs you open
    /// as a mix are still analyzed right away.
    private var backgroundAllowed: Bool {
        let p = ProcessInfo.processInfo
        if p.isLowPowerModeEnabled || p.thermalState == .serious || p.thermalState == .critical { return false }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let b = UIDevice.current.batteryState
        return b == .charging || b == .full
    }
    @ObservationIgnored private var watchingPower = false
    private func watchPower() {
        guard !watchingPower else { return }
        watchingPower = true
        let nc = NotificationCenter.default
        for name in [UIDevice.batteryStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { MixStore.shared.pump() } }
        }
    }
    /// Why the library pass is waiting (Settings shows it).
    public var waitingReason: String? {
        guard backgroundOn, !bgQueue.isEmpty, !backgroundAllowed else { return nil }
        let p = ProcessInfo.processInfo
        if p.isLowPowerModeEnabled { return "Waiting: Low Power Mode is on" }
        if p.thermalState == .serious || p.thermalState == .critical { return "Waiting for the phone to cool down" }
        return "Continues while your phone is charging"
    }
    public static func key(_ scope: LibraryItemID) -> String { (scope.isFolder ? "f:" : "p:") + scope.rawID }
    public func settings(_ scope: LibraryItemID) -> MixSettings { mixes[Self.key(scope)] ?? mixes[scope.rawID] ?? MixSettings() }
    public func isOn(_ scope: LibraryItemID) -> Bool { settings(scope).on }
    public static func pairKey(_ a: SongID, _ b: SongID) -> String { a + ">" + b }

    // MARK: Analysis

    /// What you're looking at goes first (two at a time).
    public func analyze(_ ids: [SongID], library: LibraryStore) {
        self.library = library
        var front: [SongID] = []
        for id in ids where analysis[id] == nil && !failed.contains(id) {
            if queued.contains(id) {
                if let i = bgQueue.firstIndex(of: id) { bgQueue.remove(at: i); front.append(id) }
                continue
            }
            queued.insert(id); front.append(id)
        }
        fgQueue.insert(contentsOf: front, at: 0)
        pendingCount = fgQueue.count + bgQueue.count
        pump()
    }
    /// The whole library, quietly, one song at a time.
    public func analyzeLibrary() {
        guard backgroundOn, let library else { return }
        for id in library.db.songs.keys where analysis[id] == nil && !failed.contains(id) && !queued.contains(id) {
            queued.insert(id); bgQueue.append(id)
        }
        pendingCount = fgQueue.count + bgQueue.count
        pump()
    }
    public func remaining(_ ids: [SongID]) -> Int { _ = revision; return ids.filter { analysis[$0] == nil && !failed.contains($0) }.count }
    /// (analyzed, total) for the whole library
    public func libraryProgress() -> (done: Int, total: Int) {
        guard let library else { return (0, 0) }
        _ = revision
        let ids = library.db.songs.keys
        return (ids.filter { analysis[$0] != nil || failed.contains($0) }.count, ids.count)
    }

    private func pump() {
        guard let library else { return }
        watchPower()
        while true {
            let fg = !fgQueue.isEmpty
            let limit = fg ? 2 : (backgroundOn && backgroundAllowed ? 1 : 0)
            guard running < limit else { return }
            let id: SongID
            if fg { id = fgQueue.removeFirst() } else if !bgQueue.isEmpty { id = bgQueue.removeFirst() } else { return }
            pendingCount = fgQueue.count + bgQueue.count
            guard let song = library.song(id), let url = library.fileURL(for: song), FileManager.default.fileExists(atPath: url.path) else {
                queued.remove(id); failed.insert(id); continue
            }
            running += 1
            let prio: TaskPriority = fg ? .userInitiated : .background
            Task.detached(priority: prio) {
                let result = autoreleasepool { try? MixAnalyzer.analyze(url: url) }
                // the library pass breathes between songs
                if !fg { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                await MainActor.run {
                    self.running -= 1
                    self.queued.remove(id)
                    if let result { self.analysis[id] = result } else { self.failed.insert(id) }
                    self.bumpRevision()
                    self.scheduleSave()
                    self.pump()
                }
            }
        }
    }

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)   // one write every 20 s at most
            guard let self else { return }
            self.saveTask = nil
            let a = self.analysis, url = Self.analysisURL
            await Task.detached(priority: .utility) { try? JSONFile.write(a, to: url) }.value
        }
    }
    private func saveMixes() { try? JSONFile.write(mixes, to: Self.mixesURL) }
    private func update(_ scope: LibraryItemID, _ f: (inout MixSettings) -> Void) {
        var m = settings(scope); f(&m)
        mixes[Self.key(scope)] = m
        mixes.removeValue(forKey: scope.rawID)
        saveMixes()
        let player = PlayerEngine.shared
        player.invalidateMixPlan()
        // Playing this mix right now: the queue follows the new mode / tempo straight away.
        if let library, player.isMixing, player.queue.source?.reference == Self.key(scope), let src = player.queue.source {
            let ids = set(scope, library: library).ids
            if m.on { player.replaceContext(ids, source: src) }
        }
    }

    // MARK: The set (cached, so the list you see is exactly the order that plays)

    public func set(_ scope: LibraryItemID, library: LibraryStore) -> MixSet {
        let ids = library.db.songIDs(in: scope)
        let m = settings(scope)
        var h = Hasher()
        h.combine(ids); h.combine(m.mode); h.combine(m.bpm); h.combine(ids.filter { analysis[$0] != nil }.count)
        let sig = h.finalize(), k = Self.key(scope)
        if let c = setCache[k], c.sig == sig { return c.set }
        let s = MixCore.buildSet(ids, info: { self.info($0) }, mode: m.mode, bpm: m.bpm)
        setCache[k] = (sig, s)
        return s
    }
    public func setOn(_ on: Bool, _ scope: LibraryItemID) { update(scope) { $0.on = on } }
    public func setMode(_ mode: MixMode, _ scope: LibraryItemID) {
        // first time in Steady tempo: start at the tempo most of these songs share
        var start: Double?
        if mode == .tempo, !settings(scope).bpmSet, let lib = library {
            let t = lib.db.songIDs(in: scope).compactMap { info($0) }.map { MixCore.feltBPM($0.bpm, near: 125) }.sorted()
            if !t.isEmpty { start = t[t.count / 2].rounded() }
        }
        update(scope) { $0.mode = mode; if let start { $0.bpm = start } }
    }
    public func setTempo(_ bpm: Double, lock: Bool, _ scope: LibraryItemID) { update(scope) { $0.bpm = bpm; $0.lock = lock; $0.bpmSet = true } }

    public func saved(_ scope: LibraryItemID, _ a: SongID, _ b: SongID) -> MixSaved? { settings(scope).trans[Self.pairKey(a, b)] }
    public func setSaved(_ s: MixSaved?, _ scope: LibraryItemID, _ a: SongID, _ b: SongID) {
        update(scope) { m in
            if let s, !s.isEmpty { m.trans[Self.pairKey(a, b)] = s } else { m.trans.removeValue(forKey: Self.pairKey(a, b)) }
        }
    }
    public func setAll(_ s: MixSaved?, _ scope: LibraryItemID, order: [SongID]) {
        update(scope) { m in
            if s == nil || s!.isEmpty { m.trans = [:] } else { for i in 0..<max(0, order.count - 1) { m.trans[Self.pairKey(order[i], order[i + 1])] = s } }
        }
    }

    public func transition(_ scope: LibraryItemID, _ a: SongID, _ b: SongID) -> MixTransition {
        MixCore.resolve(info(a), info(b), saved: saved(scope, a, b), lock: settings(scope).lockBPM)
    }
    public func plan(_ scope: LibraryItemID, _ a: SongID, _ b: SongID, durationA: TimeInterval) -> MixPlan {
        let tr = transition(scope, a, b)
        let t = MixCore.timing(info(a), info(b), tr, durationA: durationA)
        return MixPlan(outAt: t.outAt, inAt: t.inAt, duration: t.duration, transition: tr)
    }
    public func rate(_ scope: LibraryItemID, _ id: SongID) -> Double {
        let L = settings(scope).lockBPM
        return L > 0 ? MixCore.lockRate(info(id), target: L) : 1
    }

    /// Play the playlist / folder as a mix, from a song in the list you see (optionally part-way in).
    public func play(_ scope: LibraryItemID, library: LibraryStore, player: PlayerEngine, startAt index: Int = 0, offset: TimeInterval = 0) {
        let ids = set(scope, library: library).ids
        guard !ids.isEmpty else { return }
        let name: String = scope.isFolder ? (library.db.folders[scope.rawID]?.name ?? "Folder") : (library.db.playlists[scope.rawID]?.name ?? "Playlist")
        player.mixPlanner = { [weak self] a, b, dur in self?.plan(scope, a, b, durationA: dur) }
        player.mixRate = { [weak self] id in self?.rate(scope, id) ?? 1 }
        player.mixSourceID = Self.key(scope)
        player.play(ids, startingAt: index, from: PlaybackSource(kind: .mix, label: "Mix · " + name, reference: Self.key(scope)), shuffle: false)
        if offset > 0 { player.seek(to: offset) }
        player.invalidateMixPlan()
    }
    /// After a relaunch (the app was closed or iOS let it go while asleep): if the restored queue was a
    /// mix, hook the mix back up so the next transition mixes instead of hard-cutting.
    public func resume(player: PlayerEngine) {
        guard let src = player.queue.source, src.kind == .mix, let ref = src.reference, ref.count > 2 else { return }
        let raw = String(ref.dropFirst(2))
        let scope: LibraryItemID = ref.hasPrefix("f:") ? .folder(raw) : .playlist(raw)
        guard let library, !library.db.songIDs(in: scope).isEmpty else { return }
        player.mixPlanner = { [weak self] a, b, dur in self?.plan(scope, a, b, durationA: dur) }
        player.mixRate = { [weak self] id in self?.rate(scope, id) ?? 1 }
        player.mixSourceID = ref
        player.invalidateMixPlan()
    }

    /// For the watch / CarPlay / shortcuts: play a playlist or folder as a mix by id.
    @discardableResult
    public func play(itemID: String, library: LibraryStore, player: PlayerEngine) -> Bool {
        let scope: LibraryItemID = library.db.folders[itemID] != nil ? .folder(itemID) : .playlist(itemID)
        guard !library.db.songIDs(in: scope).isEmpty else { return false }
        if !isOn(scope) { setOn(true, scope) }
        analyze(library.db.songIDs(in: scope), library: library)
        play(scope, library: library, player: player)
        return true
    }
}
#endif
