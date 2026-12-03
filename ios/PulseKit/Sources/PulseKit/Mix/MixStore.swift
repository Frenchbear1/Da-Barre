#if os(iOS)
import Foundation
import Observation

/// One playlist's mix settings: keep your order or reorder for flow, plus the transitions you picked.
public struct MixSettings: Codable, Hashable, Sendable {
    public var reorder = true
    /// "songA>songB" -> what you picked for that handoff
    public var trans: [String: MixSaved] = [:]
    public init() {}
}

/// Song analysis + per-playlist mix settings, and the plans the player follows.
@MainActor @Observable
public final class MixStore {
    public static let shared = MixStore()

    public private(set) var analysis: [SongID: MixAnalysis]
    public private(set) var mixes: [String: MixSettings]
    /// songs waiting to be (or being) analyzed
    public private(set) var pending: Set<SongID> = []
    /// songs that couldn't be analyzed this session (not downloaded, unreadable, too long)
    public private(set) var failed: Set<SongID> = []

    @ObservationIgnored private var queue: [SongID] = []
    @ObservationIgnored private var working = false
    @ObservationIgnored private weak var library: LibraryStore?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private static let analysisURL = AppGroup.file("mix-analysis.json")
    private static let mixesURL = AppGroup.file("mixes.json")

    init() {
        analysis = AppGroup.read([SongID: MixAnalysis].self, from: Self.analysisURL) ?? [:]
        mixes = AppGroup.read([String: MixSettings].self, from: Self.mixesURL) ?? [:]
    }

    public func info(_ id: SongID) -> MixAnalysis? { analysis[id].flatMap { $0.bpm > 0 ? $0 : nil } }
    public func settings(_ playlistID: String) -> MixSettings { mixes[playlistID] ?? MixSettings() }
    public static func pairKey(_ a: SongID, _ b: SongID) -> String { a + ">" + b }

    // MARK: Analysis

    /// Queue songs that haven't been analyzed yet (runs in the background, one at a time).
    public func analyze(_ ids: [SongID], library: LibraryStore) {
        self.library = library
        for id in ids where analysis[id] == nil && !pending.contains(id) && !failed.contains(id) {
            pending.insert(id); queue.append(id)
        }
        pump()
    }
    public func remaining(_ ids: [SongID]) -> Int { ids.filter { pending.contains($0) }.count }

    private func pump() {
        guard !working, let library else { return }
        guard !queue.isEmpty else { return }
        let id = queue.removeFirst()
        guard let song = library.song(id), let url = library.fileURL(for: song) else { pending.remove(id); failed.insert(id); pump(); return }
        working = true
        Task.detached(priority: .utility) {
            let result = try? MixAnalyzer.analyze(url: url)
            await MainActor.run {
                self.pending.remove(id)
                if let result { self.analysis[id] = result } else { self.failed.insert(id) }
                self.working = false
                self.scheduleSave()
                self.pump()
            }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled else { return }
            let a = self.analysis
            try? AppGroup.write(a, to: Self.analysisURL)
        }
    }
    private func saveMixes() { try? AppGroup.write(mixes, to: Self.mixesURL) }

    // MARK: The set

    public func order(_ playlistID: String, library: LibraryStore) -> [SongID] {
        let ids = library.db.songIDs(in: .playlist(playlistID))
        return settings(playlistID).reorder ? MixCore.order(ids, info: { self.info($0) }) : ids
    }
    public func setReorder(_ on: Bool, for playlistID: String) { var m = settings(playlistID); m.reorder = on; mixes[playlistID] = m; saveMixes() }

    public func saved(_ playlistID: String, _ a: SongID, _ b: SongID) -> MixSaved? { mixes[playlistID]?.trans[Self.pairKey(a, b)] }
    public func setSaved(_ s: MixSaved?, _ playlistID: String, _ a: SongID, _ b: SongID) {
        var m = settings(playlistID)
        if let s, !s.isEmpty { m.trans[Self.pairKey(a, b)] = s } else { m.trans.removeValue(forKey: Self.pairKey(a, b)) }
        mixes[playlistID] = m; saveMixes()
    }
    public func setAll(_ s: MixSaved?, _ playlistID: String, order: [SongID]) {
        var m = settings(playlistID)
        if s == nil || s!.isEmpty { m.trans = [:] } else { for i in 0..<max(0, order.count - 1) { m.trans[Self.pairKey(order[i], order[i + 1])] = s } }
        mixes[playlistID] = m; saveMixes()
    }

    public func transition(_ playlistID: String, _ a: SongID, _ b: SongID) -> MixTransition {
        MixCore.resolve(info(a), info(b), saved: saved(playlistID, a, b))
    }
    public func plan(_ playlistID: String, _ a: SongID, _ b: SongID, durationA: TimeInterval) -> MixPlan {
        let tr = transition(playlistID, a, b)
        let t = MixCore.timing(info(a), info(b), tr, durationA: durationA)
        return MixPlan(outAt: t.outAt, inAt: t.inAt, duration: t.duration, transition: tr)
    }

    /// Play the playlist as a mix (starting at a song, optionally part-way in).
    public func play(_ playlistID: String, library: LibraryStore, player: PlayerEngine, startAt index: Int = 0, offset: TimeInterval = 0) {
        let ids = order(playlistID, library: library)
        guard !ids.isEmpty else { return }
        let name = library.db.playlists[playlistID]?.name ?? "Playlist"
        player.mixPlanner = { [weak self] a, b, dur in self?.plan(playlistID, a, b, durationA: dur) }
        player.mixSourceID = playlistID
        player.play(ids, startingAt: index, from: PlaybackSource(kind: .mix, label: "Mix · " + name, reference: playlistID), shuffle: false)
        if offset > 0 { player.seek(to: offset) }
        player.invalidateMixPlan()
    }
}
#endif
