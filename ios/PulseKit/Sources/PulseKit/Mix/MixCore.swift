import Foundation

// Mix: play a playlist as one continuous DJ-style set. Native port of js/mixcore.js (keep the two in step):
// Camelot key maths, song ordering, transition presets and the automation curves they drive.

/// What the analyzer learned about one song (same fields as the web app's lib.db.analysis).
public struct MixAnalysis: Codable, Hashable, Sendable {
    public var v: Int
    public var bpm: Double
    /// First beat (s)
    public var b0: Double
    /// Camelot key, e.g. "8A"
    public var key: String
    /// Musical key name, e.g. "Am"
    public var kn: String
    /// How steady the beat is, 0...1
    public var st: Double
    /// Loudness overall, of the opening and of the ending (dBFS)
    public var e: Double, ei: Double, eo: Double
    /// Where sound starts and ends, and the length (s)
    public var s: Double, x: Double, d: Double

    public init(bpm: Double, b0: Double, key: String, kn: String, st: Double, e: Double, ei: Double, eo: Double, s: Double, x: Double, d: Double) {
        self.v = 1; self.bpm = bpm; self.b0 = b0; self.key = key; self.kn = kn; self.st = st
        self.e = e; self.ei = ei; self.eo = eo; self.s = s; self.x = x; self.d = d
    }
}

public enum MixVolume: String, Codable, CaseIterable, Sendable {
    case smooth, overlap, fadecut, center, dip
    public var label: String {
        switch self {
        case .smooth: "Smooth crossfade"
        case .overlap: "Overlap"
        case .fadecut: "Fade in, cut out"
        case .center: "Center cut"
        case .dip: "Fade in, fade out"
        }
    }
}
public enum MixEQ: String, Codable, CaseIterable, Sendable {
    case center, end, bands, none
    public var label: String {
        switch self {
        case .center: "Bass swap in the middle"
        case .end: "Bass swap at the end"
        case .bands: "3-band handoff"
        case .none: "None"
        }
    }
}
public enum MixFilter: String, Codable, CaseIterable, Sendable {
    case hphalf, lplp, hphp, lphp, none
    public var label: String {
        switch self {
        case .hphalf: "High-pass the outgoing song"
        case .lplp: "Low-pass in and out"
        case .hphp: "High-pass in and out"
        case .lphp: "Low-pass in, high-pass out"
        case .none: "None"
        }
    }
}

public enum MixPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, fade, rise, blend, wave, melt, slam, dissolve, surge, afterglow, none
    public var id: String { rawValue }
    public var name: String { self == .none ? "No transition" : rawValue.capitalized }
    public var desc: String {
        switch self {
        case .auto: "Picks a transition for each pair of songs"
        case .fade: "A clean, even crossfade"
        case .rise: "The next song opens up as this one lifts away"
        case .blend: "Long beat-matched blend, band by band"
        case .wave: "Muffled in, muffled out, swap in the middle"
        case .melt: "Thins out, then the next song thickens in"
        case .slam: "Hard cut right on the beat"
        case .dissolve: "This song washes out while the next fades up"
        case .surge: "A quick, punchy wash into the drop"
        case .afterglow: "Long and slow, for winding down"
        case .none: "Songs play back to back"
        }
    }
    /// volume, bass, filter, length in beats
    public var recipe: (MixVolume, MixEQ, MixFilter, Int) {
        switch self {
        case .auto, .fade: (.smooth, .center, .none, 16)
        case .rise: (.overlap, .end, .lphp, 32)
        case .blend: (.overlap, .bands, .none, 32)
        case .wave: (.overlap, .center, .lplp, 16)
        case .melt: (.dip, .center, .hphp, 16)
        case .slam: (.center, .none, .none, 2)
        case .dissolve: (.fadecut, .end, .hphalf, 16)
        case .surge: (.fadecut, .end, .hphalf, 8)
        case .afterglow: (.smooth, .center, .none, 48)
        case .none: (.center, .none, .none, 0)
        }
    }
}

/// What you picked for one handoff (nil = take it from the preset / Auto).
public struct MixSaved: Codable, Hashable, Sendable {
    public var p: MixPreset?
    public var vol: MixVolume?
    public var eq: MixEQ?
    public var flt: MixFilter?
    public var beats: Int?
    public var bm: Bool?
    public init(p: MixPreset? = nil) { self.p = p }
    public var isEmpty: Bool { p == nil && vol == nil && eq == nil && flt == nil && beats == nil && bm == nil }
    public var isTweaked: Bool { vol != nil || eq != nil || flt != nil || beats != nil }
}

public struct TempoFit: Hashable, Sendable {
    /// 1, 2 (incoming is half time) or 0.5 (double time)
    public var ratio: Double
    /// how far apart the tempos are, in percent
    public var pct: Double
    /// speed the incoming song plays at to lock to the outgoing one
    public var rate: Double
}

/// A fully resolved transition.
public struct MixTransition: Hashable, Sendable {
    public var preset: MixPreset
    public var auto: Bool
    public var vol: MixVolume
    public var eq: MixEQ
    public var flt: MixFilter
    public var beats: Int
    public var beatmatch: Bool
    public var canMatch: Bool
    public var rate: Double
    /// steady-tempo mixes: keep the incoming song at `rate` instead of easing back
    public var hold = false
    public var tempo: TempoFit
    public init(preset: MixPreset, vol: MixVolume, eq: MixEQ, flt: MixFilter, beats: Int) {
        self.preset = preset; self.auto = false; self.vol = vol; self.eq = eq; self.flt = flt; self.beats = beats
        self.beatmatch = false; self.canMatch = false; self.rate = 1; self.tempo = TempoFit(ratio: 1, pct: 0, rate: 1)
    }
}

/// When the handoff happens: start it at `outAt` in the outgoing song, start the next song at `inAt`, lasting `duration` s.
public struct MixPlan: Sendable {
    public var outAt: TimeInterval
    public var inAt: TimeInterval
    public var duration: TimeInterval
    public var transition: MixTransition
    public init(outAt: TimeInterval, inAt: TimeInterval, duration: TimeInterval, transition: MixTransition) {
        self.outAt = outAt; self.inAt = inAt; self.duration = duration; self.transition = transition
    }
}

/// How a mix builds its set (same as js/mixcore.js MODES).
public enum MixMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case flow, keep, tempo, workout
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .flow: "Best flow"
        case .keep: "Your order"
        case .tempo: "Steady tempo"
        case .workout: "Workout"
        }
    }
    public var desc: String {
        switch self {
        case .flow: "Ordered so keys and tempos flow from song to song"
        case .keep: "Your order, with transitions between songs"
        case .tempo: "Only songs near one tempo, back to back"
        case .workout: "Warm up, build to a peak, cool down"
        }
    }
    public var symbol: String {
        switch self {
        case .flow: "point.3.connected.trianglepath.dotted"
        case .keep: "list.number"
        case .tempo: "metronome"
        case .workout: "figure.run"
        }
    }
}

/// The songs a mix plays (in order) and the ones a mode left out.
public struct MixSet: Sendable, Equatable {
    public var ids: [SongID]
    public var leftOut: [SongID]
    public var pending: [SongID]
}

/// Settings for every control of one song during a handoff.
public struct DeckValues: Sendable, Equatable {
    public var g: Float = 1, low: Float = 0, mid: Float = 0, high: Float = 0, hp: Float = 10, lp: Float = 22_000
    public static let neutral = DeckValues()
}

public enum MixCore {
    // MARK: Camelot
    public static func camParse(_ k: String?) -> (n: Int, l: Character)? {
        guard let k, let l = k.last, l == "A" || l == "B", let n = Int(k.dropLast()), (1...12).contains(n) else { return nil }
        return (n, l)
    }
    private static func wheel(_ a: Int, _ b: Int) -> Int { let d = abs(a - b) % 12; return min(d, 12 - d) }
    /// 0 = same key, 1 = perfect neighbour, 2 = energy-boost step, 3+ = clash
    public static func keyDist(_ a: String?, _ b: String?) -> Double {
        guard let x = camParse(a), let y = camParse(b) else { return 1.5 }
        let w = wheel(x.n, y.n)
        if x.l == y.l { return w == 0 ? 0 : w == 1 ? 1 : w == 2 ? 2.2 : w == 7 ? 2.4 : 3 + Double(w) * 0.3 }
        return w == 0 ? 1 : w == 1 ? 2 : 3.2 + Double(w) * 0.3
    }
    public enum KeyMatch: Sendable { case good, ok, clash }
    public static func keyMatch(_ a: String?, _ b: String?) -> KeyMatch { let d = keyDist(a, b); return d <= 1 ? .good : d <= 2.4 ? .ok : .clash }
    /// 0...360, so every key on the wheel gets its own colour
    public static func camHue(_ k: String?) -> Double { guard let x = camParse(k) else { return 0 }; return Double(((x.n - 1) * 30 + 15) % 360) }

    public static func tempoFit(_ a: Double?, _ b: Double?) -> TempoFit {
        guard let a, let b, a > 0, b > 0 else { return TempoFit(ratio: 1, pct: 0, rate: 1) }
        var best = TempoFit(ratio: 1, pct: .infinity, rate: 1)
        for r in [1.0, 2, 0.5] { let pct = abs(log((b * r) / a)) * 100; if pct < best.pct { best = TempoFit(ratio: r, pct: pct, rate: a / (b * r)) } }
        return best
    }

    public static func pairCost(_ A: MixAnalysis?, _ B: MixAnalysis?) -> Double {
        guard let A, let B else { return 5 }
        let t = tempoFit(A.bpm, B.bpm)
        return keyDist(A.key, B.key) + t.pct * 0.22 + (t.ratio != 1 ? 0.35 : 0) + abs(A.eo - B.ei) * 0.04
    }

    /// Order songs so each flows into the next. Keeps the first song first; songs not analyzed yet go last.
    public static func order(_ ids: [SongID], info: (SongID) -> MixAnalysis?) -> [SongID] {
        let known = ids.filter { info($0) != nil }, rest = ids.filter { info($0) == nil }
        guard known.count >= 3 else { return known + rest }
        let A = known.map { info($0)! }, n = known.count
        func cost(_ i: Int, _ j: Int) -> Double { (pairCost(A[i], A[j]) + pairCost(A[j], A[i])) / 2 }
        var used = [Bool](repeating: false, count: n), path = [0]; used[0] = true
        for _ in 1..<n {
            let cur = path[path.count - 1]; var bj = -1, bc = Double.infinity
            for j in 0..<n where !used[j] { let c = cost(cur, j); if c < bc { bc = c; bj = j } }
            path.append(bj); used[bj] = true
        }
        // 2-opt polish: a fixed number of passes (never a clock), so the list you see is exactly what plays
        let passes = n <= 250 ? 6 : n <= 700 ? 2 : 0
        var pass = 0
        while pass < passes {
            var improved = false
            for i in 1..<(n - 1) {
                for k in (i + 1)..<n {
                    let a = path[i - 1], b = path[i], c = path[k]
                    let d: Int? = k + 1 < n ? path[k + 1] : nil
                    let before = cost(a, b) + (d.map { cost(c, $0) } ?? 0)
                    let after = cost(a, c) + (d.map { cost(b, $0) } ?? 0)
                    if after + 1e-9 < before { path[i...k].reverse(); improved = true }
                }
            }
            if !improved { break }
            pass += 1
        }
        return path.map { known[$0] } + rest
    }

    /// The tempo nearest `target` a song can be felt at (half / double time count).
    public static func feltBPM(_ bpm: Double, near target: Double = 120) -> Double {
        guard bpm > 0 else { return 0 }
        var b = bpm
        while b * 1.414 < target { b *= 2 }
        while b / 1.414 > target { b /= 2 }
        return b
    }
    /// Speed that locks a song to `target` BPM (1 when it's too far to stretch cleanly).
    public static func lockRate(_ A: MixAnalysis?, target: Double) -> Double {
        guard let A, A.bpm > 0, target > 0 else { return 1 }
        let r = target / feltBPM(A.bpm, near: target)
        return r >= 0.92 && r <= 1.08 ? r : 1
    }
    static func intensity(_ A: MixAnalysis) -> Double {
        (min(190, feltBPM(A.bpm, near: 150)) - 100) / 70 + (A.e + 24) / 14 * 0.6 + A.st * 0.3
    }

    /// Build the set for a mode (same rules as js/mixcore.js buildSet).
    public static func buildSet(_ ids: [SongID], info: (SongID) -> MixAnalysis?, mode: MixMode, bpm: Double = 128, tolerance: Double = 6) -> MixSet {
        let known = ids.filter { info($0) != nil }, unknown = ids.filter { info($0) == nil }
        switch mode {
        case .keep: return MixSet(ids: ids, leftOut: [], pending: [])
        case .flow: return MixSet(ids: order(ids, info: info), leftOut: [], pending: [])
        case .tempo:
            let fit = known.filter { tempoFit(bpm, info($0)!.bpm).pct <= tolerance }
            let fitSet = Set(fit)
            return MixSet(ids: order(fit, info: info), leftOut: known.filter { !fitSet.contains($0) }, pending: unknown)
        case .workout:
            let ok = known.filter { let A = info($0)!; return A.st >= 0.25 && feltBPM(A.bpm, near: 150) >= 110 }
            let okSet = Set(ok)
            let sorted = ok.sorted { intensity(info($0)!) < intensity(info($1)!) }
            let coolN = sorted.count >= 8 ? max(1, Int((Double(sorted.count) * 0.12).rounded())) : 0
            var cool: [SongID] = []
            var i = 1
            while i < sorted.count && cool.count < coolN { cool.append(sorted[i]); i += 2 }
            let coolSet = Set(cool)
            let main = sorted.filter { !coolSet.contains($0) }
            var smoothed: [SongID] = []
            var j = 0
            while j < main.count {
                let chunk = Array(main[j..<min(main.count, j + 6)])
                if let prev = smoothed.last {
                    var left = chunk, cur = prev
                    while !left.isEmpty {
                        var bi = 0, bc = Double.infinity
                        for (x, id) in left.enumerated() { let c = pairCost(info(cur), info(id)); if c < bc { bc = c; bi = x } }
                        cur = left.remove(at: bi); smoothed.append(cur)
                    }
                } else { smoothed += chunk }
                j += 6
            }
            return MixSet(ids: smoothed + cool.reversed(), leftOut: known.filter { !okSet.contains($0) }, pending: unknown)
        }
    }

    /// What Auto picks for a pair of songs.
    public static func autoPreset(_ A: MixAnalysis?, _ B: MixAnalysis?) -> MixPreset {
        guard let A, let B else { return .fade }
        let t = tempoFit(A.bpm, B.bpm), k = keyDist(A.key, B.key), lift = B.ei - A.eo
        let steady = min(A.st, B.st) > 0.35
        if t.pct <= 4 && k <= 1 && steady { return lift > 4 ? .rise : .blend }
        if t.pct <= 8 && steady { return lift > 5 ? .surge : k > 2 ? .wave : .rise }
        if lift > 6 { return .slam }
        if lift < -6 { return A.bpm < 100 ? .afterglow : .melt }
        return t.pct > 12 ? .dissolve : .fade
    }

    public static func resolve(_ A: MixAnalysis?, _ B: MixAnalysis?, saved: MixSaved?, lock: Double = 0) -> MixTransition {
        let s = saved ?? MixSaved()
        let pk: MixPreset = (s.p == nil || s.p == .auto) ? autoPreset(A, B) : s.p!
        let r = pk.recipe
        var tr = MixTransition(preset: pk, vol: s.vol ?? r.0, eq: s.eq ?? r.1, flt: s.flt ?? r.2, beats: s.beats ?? r.3)
        tr.auto = s.p == nil || s.p == .auto
        let t = tempoFit(A?.bpm, B?.bpm)
        tr.tempo = t
        if lock > 0 {
            // steady tempo: every song already plays locked to the same BPM
            tr.canMatch = true; tr.beatmatch = true; tr.hold = true
            tr.rate = lockRate(B, target: lock)
            return tr
        }
        tr.canMatch = (A?.bpm ?? 0) > 0 && (B?.bpm ?? 0) > 0 && t.pct <= 8
        tr.beatmatch = tr.canMatch && (s.bm ?? true)
        tr.rate = tr.canMatch ? t.rate : 1
        return tr
    }

    public static func timing(_ A: MixAnalysis?, _ B: MixAnalysis?, _ tr: MixTransition, durationA: TimeInterval) -> (outAt: TimeInterval, inAt: TimeInterval, duration: TimeInterval) {
        let bpm = (A?.bpm ?? 0) > 0 ? A!.bpm : 120, P = 60 / bpm
        let end = min(durationA > 0 ? durationA : .infinity, A?.x ?? durationA)
        let D = tr.preset == .none ? 0.04 : max(0.05, min(32, Double(tr.beats) * P))
        var outAt = end - D
        if let A, A.bpm > 0, tr.preset != .none {
            let bar = tr.beats >= 8 ? 4.0 : 1.0
            let k = floor((outAt - A.b0) / P / bar) * bar
            let snapped = A.b0 + k * P
            if snapped > 4 { outAt = snapped }
        }
        outAt = max(0, outAt)
        var inAt = 0.0
        if let B { inAt = tr.beatmatch && B.b0 - B.s < 10 ? B.b0 : B.s }
        return (outAt, max(0, inAt), max(0.04, min(D, (end - outAt) + 0.5)))
    }

    // MARK: Curves
    private static func clamp(_ v: Double) -> Double { v < 0 ? 0 : v > 1 ? 1 : v }
    private static func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double { clamp((t - a) / max(b - a, 1e-6)) }
    private static func S(_ u: Double) -> Double { sin(u * .pi / 2) }
    private static func expF(_ u: Double, _ f0: Double, _ f1: Double) -> Float { Float(f0 * pow(f1 / f0, clamp(u))) }
    static let kill: Float = -26

    /// Every control for both songs at progress t (0...1): `out` = song ending, `in` = song starting.
    public static func curves(_ tr: MixTransition, at t: Double) -> (out: DeckValues, in: DeckValues) {
        var o = DeckValues(), i = DeckValues()
        switch tr.vol {
        case .smooth: o.g = Float(cos(t * .pi / 2)); i.g = Float(S(t))
        case .overlap: i.g = Float(S(ramp(t, 0, 0.3))); o.g = Float(S(1 - ramp(t, 0.7, 1)))
        case .fadecut: i.g = Float(S(ramp(t, 0, 0.92))); o.g = t < 0.97 ? 1 : 0
        case .center: o.g = t < 0.5 ? 1 : 0; i.g = t < 0.5 ? 0 : 1
        case .dip: o.g = Float(S(1 - ramp(t, 0, 0.6))); i.g = Float(S(ramp(t, 0.4, 1)))
        }
        switch tr.eq {
        case .center: let u = Float(ramp(t, 0.47, 0.53)); i.low = kill * (1 - u); o.low = kill * u
        case .end: let u = Float(ramp(t, 0.84, 0.9)); i.low = kill * (1 - u); o.low = kill * u
        case .bands:
            i.high = kill * Float(1 - ramp(t, 0, 0.3)); i.mid = kill * Float(1 - ramp(t, 0.3, 0.6)); i.low = kill * Float(1 - ramp(t, 0.62, 0.68))
            o.low = kill * Float(ramp(t, 0.62, 0.68)); o.mid = kill * Float(ramp(t, 0.66, 0.9)); o.high = kill * Float(ramp(t, 0.8, 1))
        case .none: break
        }
        switch tr.flt {
        case .hphalf: o.hp = expF(ramp(t, 0.5, 1), 10, 1400)
        case .lplp: i.lp = expF(ramp(t, 0, 0.5), 350, 22_000); o.lp = expF(ramp(t, 0.5, 1), 22_000, 350)
        case .hphp: i.hp = expF(ramp(t, 0, 0.5), 1600, 10); o.hp = expF(ramp(t, 0.5, 1), 10, 1600)
        case .lphp: i.lp = expF(ramp(t, 0, 0.5), 350, 22_000); o.hp = expF(ramp(t, 0.5, 1), 10, 1400)
        case .none: break
        }
        if t >= 1 { i = DeckValues.neutral; o.g = 0 }
        return (o, i)
    }
}
