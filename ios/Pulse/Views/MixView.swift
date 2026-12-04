import SwiftUI
import PulseKit

/// Mix lives right in a playlist's / folder's own list: the Mix button turns the list into the set that plays
/// (BPM + key per song, a transition between every pair), with modes for flow, your order, steady tempo and workouts.
struct MixListContent: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerEngine.self) private var player
    @Environment(AppServices.self) private var services
    let scope: LibraryItemID
    @Binding var editing: MixPair?
    @State private var tempo: Double = 0
    private var mix: MixStore { .shared }

    var body: some View {
        let all = library.db.songIDs(in: scope)
        let set = mix.set(scope, library: library)
        let m = mix.settings(scope)
        let left = mix.remaining(all)
        let here = player.isMixing && player.queue.source?.reference == MixStore.key(scope)

        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MixMode.allCases) { mode in
                        let on = m.mode == mode
                        Button { mix.setMode(mode, scope) } label: {
                            Label(mode.name, systemImage: mode.symbol).font(.subheadline.weight(.semibold)).lineLimit(1)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .foregroundStyle(on ? services.theme.accentInk : .primary)
                                .background(Capsule().fill(on ? AnyShapeStyle(services.theme.gradient) : AnyShapeStyle(Color.white.opacity(0.08))))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if m.mode == .tempo {
                HStack(spacing: 10) {
                    Image(systemName: "metronome").foregroundStyle(.secondary)
                    Slider(value: Binding(get: { tempo > 0 ? tempo : m.bpm }, set: { tempo = $0.rounded() }), in: 60...190, step: 1, onEditingChanged: { isEditing in
                        if !isEditing { mix.setTempo(tempo > 0 ? tempo : m.bpm, lock: m.lock, scope) }
                    })
                    Text("\(Int(tempo > 0 ? tempo : m.bpm)) BPM").font(.subheadline.weight(.bold)).monospacedDigit().frame(width: 72, alignment: .trailing)
                    Button { mix.setTempo(m.bpm, lock: !m.lock, scope) } label: {
                        Image(systemName: m.lock ? "lock.fill" : "lock.open").font(.subheadline)
                            .foregroundStyle(m.lock ? services.theme.accent : .secondary)
                    }
                    .buttonStyle(.plain).accessibilityLabel(m.lock ? "Locked to this tempo" : "Not locked")
                }
            }
            Text(caption(m, set)).font(.caption).foregroundStyle(.secondary)
            if left > 0 {
                VStack(alignment: .leading, spacing: 3) {
                    ProgressView(value: Double(all.count - left), total: Double(max(all.count, 1))).tint(services.theme.accent)
                    Text("Listening to songs… \(all.count - left) of \(all.count)").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.clear).listRowSeparator(.hidden)

        ForEach(Array(set.ids.enumerated()), id: \.offset) { i, id in
            if let song = library.song(id) {
                MixSongRow(index: i + 1, song: song, info: mix.info(id), failed: mix.failed.contains(id),
                           isCurrent: here && player.currentSongID == id, rate: mix.rate(scope, id))
                    .contentShape(Rectangle())
                    .onTapGesture { mix.play(scope, library: library, player: player, startAt: i) }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if i + 1 < set.ids.count {
                let b = set.ids[i + 1]
                Button { editing = MixPair(a: id, b: b) } label: {
                    MixTransitionRow(transition: mix.transition(scope, id, b), A: mix.info(id), B: mix.info(b))
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16))
            }
        }
        if set.ids.isEmpty {
            Text(m.mode == .tempo ? "No songs here are near \(Int(m.bpm)) BPM yet. Slide the tempo, or wait for songs to finish analyzing." : "Nothing to mix yet.")
                .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 20)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        if !set.leftOut.isEmpty {
            Text("LEFT OUT OF THIS \(m.mode == .tempo ? "TEMPO" : "WORKOUT")").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 14)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            ForEach(set.leftOut.prefix(200), id: \.self) { id in
                if let song = library.song(id) {
                    MixSongRow(index: 0, song: song, info: mix.info(id), failed: false, isCurrent: false, rate: 1)
                        .opacity(0.45)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
        }
    }

    private func caption(_ m: MixSettings, _ set: MixSet) -> String {
        var s = m.mode.desc
        if m.mode == .tempo && m.lock { s += " · every song plays at exactly \(Int(m.bpm)) BPM" }
        if !set.leftOut.isEmpty { s += " · \(set.leftOut.count) left out" }
        return s
    }
}

extension View {
    /// The editor sheet and analysis for a list showing a mix (attach to the List, not its rows).
    func mixSupport(scope: LibraryItemID, active: Bool, editing: Binding<MixPair?>) -> some View {
        modifier(MixSupport(scope: scope, active: active, editing: editing))
    }
}
private struct MixSupport: ViewModifier {
    @Environment(LibraryStore.self) private var library
    let scope: LibraryItemID
    let active: Bool
    @Binding var editing: MixPair?
    func body(content: Content) -> some View {
        content
            .sheet(item: $editing) { pair in TransitionEditor(scope: scope, a: pair.a, b: pair.b) }
            .task(id: active ? library.db.songIDs(in: scope) : []) {
                if active { MixStore.shared.analyze(library.db.songIDs(in: scope), library: library) }
            }
    }
}

/// The round "Mix" switch next to Play / Shuffle.
struct MixToggleButton: View {
    @Environment(AppServices.self) private var services
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "dial.medium.fill")
                if on { Text("Mix") }
            }
            .font(.headline)
            .padding(.vertical, 12).padding(.horizontal, on ? 16 : 14)
            .foregroundStyle(on ? services.theme.accentInk : services.theme.accent)
            .background { if on { Capsule().fill(services.theme.gradient) } else { Capsule().fill(.ultraThinMaterial) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Mix on" : "Mix")
    }
}

struct MixPair: Identifiable, Hashable {
    let a: SongID, b: SongID
    var id: String { a + ">" + b }
}

/// Camelot key in its own colour around the wheel.
struct KeyChip: View {
    let key: String?
    var compact = false
    var body: some View {
        if let key {
            let hue = MixCore.camHue(key) / 360
            Text(key).font((compact ? Font.caption2 : .caption).weight(.heavy)).monospacedDigit()
                .padding(.horizontal, compact ? 6 : 8).padding(.vertical, 3)
                .foregroundStyle(Color(hue: hue, saturation: 0.6, brightness: 1))
                .background(Capsule().fill(Color(hue: hue, saturation: 0.7, brightness: 0.55).opacity(0.35)))
                .overlay(Capsule().strokeBorder(Color(hue: hue, saturation: 0.7, brightness: 0.8).opacity(0.4)))
        } else {
            Text("–").font(.caption).foregroundStyle(.tertiary).frame(minWidth: 34)
        }
    }
}

struct MixSongRow: View {
    @Environment(AppServices.self) private var services
    let index: Int
    let song: Song
    let info: MixAnalysis?
    let failed: Bool
    let isCurrent: Bool
    var rate: Double = 1
    var body: some View {
        HStack(spacing: 12) {
            Text(index > 0 ? "\(index)" : "").font(.subheadline).monospacedDigit().foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
            ArtworkView(key: song.artworkKey, radius: 8).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.body.weight(.semibold)).lineLimit(1).foregroundStyle(isCurrent ? services.theme.accent : .primary)
                Text(song.displayArtist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            if let info {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("\(Int(info.bpm.rounded()))").font(.subheadline.weight(.bold)).monospacedDigit()
                    if abs(rate - 1) > 0.002 {
                        Text(String(format: "%+.1f%%", (rate - 1) * 100)).font(.system(size: 9, weight: .bold)).foregroundStyle(services.theme.accent)
                    } else {
                        Text("BPM").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                KeyChip(key: info.key).frame(minWidth: 40)
            } else if failed {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.tertiary).help("Couldn't read this song (is it downloaded?)")
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Little drawing of a transition's volume curves (outgoing + incoming).
struct TransitionGlyph: View {
    @Environment(AppServices.self) private var services
    let transition: MixTransition
    var body: some View {
        Canvas { ctx, size in
            for side in [0, 1] {
                var path = Path()
                for i in 0...24 {
                    let t = Double(i) / 24, c = MixCore.curves(transition, at: t), v = side == 0 ? c.out : c.in
                    let bass = 1 - Double(min(1, -v.low / 26)) * 0.35
                    let pt = CGPoint(x: t * size.width, y: size.height - 1 - (size.height - 2) * Double(v.g) * bass)
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                ctx.stroke(path, with: .color(side == 0 ? services.theme.accent : services.theme.partner), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            }
        }
    }
}

struct MixTransitionRow: View {
    @Environment(AppServices.self) private var services
    let transition: MixTransition
    let A: MixAnalysis?
    let B: MixAnalysis?
    var body: some View {
        HStack(spacing: 10) {
            Capsule().fill(LinearGradient(colors: [services.theme.accent, services.theme.partner], startPoint: .top, endPoint: .bottom))
                .frame(width: 2.5).padding(.leading, 20).padding(.vertical, -4)
            HStack(spacing: 6) {
                TransitionGlyph(transition: transition).frame(width: 30, height: 14)
                if transition.auto {
                    Text("AUTO").font(.system(size: 9, weight: .heavy)).padding(.horizontal, 4).padding(.vertical, 1)
                        .foregroundStyle(services.theme.accentInk).background(RoundedRectangle(cornerRadius: 4).fill(services.theme.gradient))
                }
                Text(transition.preset.name).font(.caption.weight(.bold))
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(.white.opacity(0.08)))
            Text(Self.describe(transition, A, B)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "slider.horizontal.3").font(.caption).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 30)
        .contentShape(Rectangle())
    }

    static func describe(_ tr: MixTransition, _ A: MixAnalysis?, _ B: MixAnalysis?) -> String {
        var bits: [String] = []
        if tr.preset != .none { bits.append("\(tr.beats) beats") }
        if tr.beatmatch { bits.append("beat-matched") }
        if let a = A?.key, let b = B?.key {
            switch MixCore.keyMatch(a, b) {
            case .good: bits.append("keys flow")
            case .clash: bits.append("key change")
            case .ok: break
            }
        }
        if let A, let B { let f = MixCore.tempoFit(A.bpm, B.bpm); if f.ratio != 1 { bits.append(f.ratio == 2 ? "double time" : "half time") } }
        return bits.joined(separator: " · ")
    }
}

// MARK: - Transition editor

struct TransitionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerEngine.self) private var player
    @Environment(AppServices.self) private var services
    let scope: LibraryItemID
    let a: SongID
    let b: SongID
    @State private var saved = MixSaved()
    @State private var waves: (out: [Float], in: [Float])?
    @State private var waveKey = ""
    private var mix: MixStore { .shared }

    var body: some View {
        let A = mix.info(a), B = mix.info(b)
        let tr = MixCore.resolve(A, B, saved: saved, lock: mix.settings(scope).lockBPM)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 8) {
                        side(library.song(a), A)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        side(library.song(b), B)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
                        ForEach(MixPreset.allCases) { p in
                            let on = (saved.p ?? .auto) == p
                            Button { choose(p) } label: {
                                VStack(spacing: 6) {
                                    TransitionGlyph(transition: glyphTransition(p)).frame(width: 44, height: 20)
                                    Text(p == .auto ? "Auto" : p.name).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                                }
                                .frame(maxWidth: .infinity).padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? services.theme.accent.opacity(0.18) : Color.white.opacity(0.06)))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? services.theme.accent : .clear, lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text(summary(tr)).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

                    TransitionChart(transition: tr, accent: services.theme.accent, partner: services.theme.partner, waves: waves)
                        .frame(height: 200)
                    HStack(spacing: 14) {
                        legend("This song", services.theme.accent); legend("Next song", services.theme.partner)
                        Spacer()
                        if tr.preset != .none { Text(String(format: "%.1f s", seconds(tr, A))).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                    }

                    VStack(spacing: 12) {
                        lane("Volume", tr.vol.label, MixVolume.allCases.map { v -> LaneOption in (v.label, v == tr.vol, { tweak(tr) { $0.vol = v } }) })
                        lane("Bass", tr.eq.label, MixEQ.allCases.map { v -> LaneOption in (v.label, v == tr.eq, { tweak(tr) { $0.eq = v } }) })
                        lane("Filter", tr.flt.label, MixFilter.allCases.map { v -> LaneOption in (v.label, v == tr.flt, { tweak(tr) { $0.flt = v } }) })
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Length").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Spacer()
                                Text(tr.preset == .none ? "Back to back" : "\(tr.beats) beats").font(.caption.weight(.semibold)).monospacedDigit()
                            }
                            Slider(value: Binding(get: { Double(max(1, tr.beats)) }, set: { v in tweak(tr) { $0.beats = Int(v) } }), in: 1...64, step: 1)
                                .disabled(tr.preset == .none)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Toggle(isOn: Binding(get: { tr.beatmatch }, set: { v in saved.bm = v; persist() })) {
                                Text("Beat-match").font(.subheadline.weight(.semibold))
                            }
                            .disabled(!tr.canMatch || tr.hold)
                            Text(beatmatchNote(tr, A, B)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))

                    HStack(spacing: 12) {
                        Button { preview() } label: { Label("Preview", systemImage: "play.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(PillButtonStyle(prominent: true))
                        Button {
                            mix.setAll(saved, scope, order: mix.set(scope, library: library).ids); dismiss()
                        } label: { Text("Use Everywhere").lineLimit(1).frame(maxWidth: .infinity) }
                            .buttonStyle(PillButtonStyle(prominent: false))
                    }
                }
                .padding()
            }
            .navigationTitle("Transition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { saved = mix.saved(scope, a, b) ?? MixSaved() }
        .task(id: "\(tr.beats)-\(tr.preset.rawValue)-\(tr.beatmatch)") { await loadWaves(tr, A, B) }
    }

    /// Read the real audio of both songs across the handoff (just that stretch of each file).
    private func loadWaves(_ tr: MixTransition, _ A: MixAnalysis?, _ B: MixAnalysis?) async {
        guard tr.preset != .none, let sa = library.song(a), let sb = library.song(b),
              let ua = library.fileURL(for: sa), let ub = library.fileURL(for: sb) else { waves = nil; return }
        let t = MixCore.timing(A, B, tr, durationA: sa.duration)
        let lenIn = t.duration * (tr.beatmatch ? tr.rate : 1)
        let w = await Task.detached(priority: .userInitiated) {
            (MixAnalyzer.peaks(url: ua, from: t.outAt, length: t.duration, columns: 160),
             MixAnalyzer.peaks(url: ub, from: t.inAt, length: lenIn, columns: 160))
        }.value
        if !w.0.isEmpty && !w.1.isEmpty { waves = (w.0, w.1) }
    }

    // MARK: helpers
    private func side(_ song: Song?, _ X: MixAnalysis?) -> some View {
        HStack(spacing: 8) {
            ArtworkView(key: song?.artworkKey, radius: 8).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(song?.title ?? "").font(.caption.weight(.semibold)).lineLimit(1)
                HStack(spacing: 4) {
                    Text(X.map { "\(Int($0.bpm.rounded())) BPM" } ?? "Not analyzed").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    if let k = X?.key { KeyChip(key: k, compact: true) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
    }
    private func legend(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 3).fill(c).frame(width: 10, height: 10); Text(t).font(.caption) }
    }
    /// A full-width menu: the title on top, the current choice on its own line (never wraps into the label).
    typealias LaneOption = (String, Bool, () -> Void)
    private func lane(_ title: String, _ value: String, _ options: [LaneOption]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Menu {
                ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                    Button { o.2() } label: { if o.1 { Label(o.0, systemImage: "checkmark") } else { Text(o.0) } }
                }
            } label: {
                HStack {
                    Text(value).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.07)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
    private func tweak(_ tr: MixTransition, _ f: (inout MixSaved) -> Void) {
        if saved.p == nil || saved.p == .auto { saved.p = tr.preset }
        f(&saved); persist()
    }
    private func choose(_ p: MixPreset) {
        let bm = saved.bm
        saved = p == .auto ? MixSaved() : MixSaved(p: p)
        saved.bm = bm
        persist()
    }
    private func persist() { mix.setSaved(saved, scope, a, b) }
    private func glyphTransition(_ p: MixPreset) -> MixTransition {
        if p == .auto { return MixTransition(preset: .auto, vol: .overlap, eq: .center, flt: .none, beats: 16) }
        let r = p.recipe; return MixTransition(preset: p, vol: r.0, eq: r.1, flt: r.2, beats: r.3)
    }
    private func seconds(_ tr: MixTransition, _ A: MixAnalysis?) -> Double { Double(tr.beats) * 60 / ((A?.bpm ?? 0) > 0 ? A!.bpm : 120) }
    private func summary(_ tr: MixTransition) -> String {
        let base = tr.auto ? "Auto picked \(tr.preset.name): \(tr.preset.desc.lowercased())." : tr.preset.desc + "."
        return base + (saved.isTweaked ? " (tweaked)" : "")
    }
    private func beatmatchNote(_ tr: MixTransition, _ A: MixAnalysis?, _ B: MixAnalysis?) -> String {
        guard let A, let B else { return "Needs both songs analyzed" }
        if tr.hold { return "Steady tempo: both songs already play at the same BPM" }
        if !tr.canMatch { return "Tempos are too far apart (\(Int(A.bpm.rounded())) → \(Int(B.bpm.rounded())))" }
        return tr.beatmatch ? String(format: "The next song plays at %.1f%% speed through the handoff, then eases back", tr.rate * 100) : "Off"
    }
    private func preview() {
        let order = mix.set(scope, library: library).ids
        guard let i = order.firstIndex(of: a), let song = library.song(a) else { return }
        let plan = mix.plan(scope, a, b, durationA: song.duration)
        dismiss()
        mix.play(scope, library: library, player: player, startAt: i, offset: max(0, plan.outAt - 6))
    }
}


/// Volume, bass and filter lanes for both songs across the handoff.
struct TransitionChart: View {
    let transition: MixTransition
    let accent: Color
    let partner: Color
    var waves: (out: [Float], in: [Float])? = nil

    var body: some View {
        Canvas { ctx, size in
            let L: CGFloat = 52, R = size.width - 4, H = size.height
            let vol = (H * 0.01, H * 0.56), bass = (H * 0.61, H * 0.76), flt = (H * 0.81, H * 0.99)
            func X(_ t: Double) -> CGFloat { L + (R - L) * t }
            for (name, lane) in [("Sound", vol), ("Bass", bass), ("Filter", flt)] {
                ctx.fill(Path(roundedRect: CGRect(x: L, y: lane.0, width: R - L, height: lane.1 - lane.0), cornerRadius: 8), with: .color(.white.opacity(0.05)))
                ctx.draw(Text(name).font(.caption2.weight(.semibold)).foregroundColor(.secondary), at: CGPoint(x: 2, y: (lane.0 + lane.1) / 2), anchor: .leading)
            }
            if transition.preset == .none {
                ctx.draw(Text("The next song starts right as this one ends").font(.caption).foregroundColor(.secondary), at: CGPoint(x: (L + R) / 2, y: H / 2))
                return
            }
            let beats = max(1, transition.beats)
            if beats <= 64 {
                for bt in 0...beats {
                    var p = Path(); p.move(to: CGPoint(x: X(Double(bt) / Double(beats)), y: vol.0)); p.addLine(to: CGPoint(x: X(Double(bt) / Double(beats)), y: flt.1))
                    ctx.stroke(p, with: .color(.white.opacity(bt % 4 == 0 ? 0.14 : 0.05)), lineWidth: 1)
                }
            }
            let N = 120
            let samp = (0...N).map { MixCore.curves(transition, at: Double($0) / Double(N)) }
            func values(_ side: Int) -> [DeckValues] { samp.map { side == 0 ? $0.out : $0.in } }
            // volume: the real waveforms when we have them (faint = the song, solid = what you hear), else the curves
            if let waves, !waves.out.isEmpty, !waves.in.isEmpty {
                let mx = max(0.01, (waves.out + waves.in).max() ?? 0.01)
                let midY = (vol.0 + vol.1) / 2
                for (side, w) in [(0, waves.out), (1, waves.in)] {
                    let color = side == 0 ? accent : partner
                    let y0 = side == 0 ? vol.0 + 3 : midY + 2, y1 = side == 0 ? midY - 2 : vol.1 - 3
                    let cy = (y0 + y1) / 2, hh = (y1 - y0) / 2, cw = (R - L) / CGFloat(w.count)
                    for (i, v) in w.enumerated() {
                        let t = Double(i) / Double(max(1, w.count - 1))
                        let c = MixCore.curves(transition, at: t), d = side == 0 ? c.out : c.in
                        let amp = CGFloat(v / mx) * hh
                        let bassK = 1 - Double(min(1, -d.low / 26)) * 0.3
                        let hpK = d.hp > 40 ? 0.55 + 0.45 * (1 - min(1, log10(Double(d.hp) / 10) / 2.2)) : 1
                        let lpK = d.lp < 18_000 ? 0.5 + 0.5 * min(1, log10(Double(d.lp) / 300) / 1.9) : 1
                        let heard = amp * CGFloat(Double(d.g) * bassK * hpK * lpK)
                        let x = L + CGFloat(i) * cw
                        ctx.fill(Path(CGRect(x: x, y: cy - amp, width: max(1, cw - 0.8), height: amp * 2)), with: .color(color.opacity(0.18)))
                        ctx.fill(Path(CGRect(x: x, y: cy - heard, width: max(1, cw - 0.8), height: heard * 2)), with: .color(color.opacity(0.9)))
                    }
                }
            } else {
                for side in [0, 1] {
                    let v = values(side), color = side == 0 ? accent : partner
                    let y0 = vol.0 + 4, y1 = vol.1 - 2
                    var line = Path(), area = Path()
                    area.move(to: CGPoint(x: X(0), y: y1))
                    for (i, d) in v.enumerated() {
                        let pt = CGPoint(x: X(Double(i) / Double(N)), y: y1 - (y1 - y0) * CGFloat(d.g))
                        area.addLine(to: pt); if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                    }
                    area.addLine(to: CGPoint(x: X(1), y: y1)); area.closeSubpath()
                    ctx.fill(area, with: .color(color.opacity(0.25)))
                    ctx.stroke(line, with: .color(color), lineWidth: 2)
                }
            }
            // bass: who holds the low end
            let mid = (bass.0 + bass.1) / 2
            for side in [0, 1] {
                let v = values(side), color = side == 0 ? accent : partner
                let y0 = side == 0 ? bass.0 + 3 : mid + 1, h = (bass.1 - bass.0) / 2 - 4
                let w = (R - L) / CGFloat(N) + 0.5
                for (i, d) in v.prefix(N).enumerated() {
                    let on = 1 - min(1, Double(-d.low) / 26), a = 0.08 + 0.8 * on * min(1, Double(d.g) * 1.4)
                    ctx.fill(Path(CGRect(x: X(Double(i) / Double(N)), y: y0, width: w, height: h)), with: .color(color.opacity(a)))
                }
            }
            // filter: the band let through (log scale)
            let fmid = (flt.0 + flt.1) / 2
            func fy(_ f: Float, _ y0: CGFloat, _ y1: CGFloat) -> CGFloat {
                let l = (log10(Double(max(20, min(20_000, f)))) - log10(20)) / 3
                return y1 - (y1 - y0) * CGFloat(l)
            }
            for side in [0, 1] {
                let v = values(side), color = side == 0 ? accent : partner
                let y0 = side == 0 ? flt.0 + 2 : fmid + 1, y1 = side == 0 ? fmid - 1 : flt.1 - 2
                var p = Path()
                for (i, d) in v.enumerated() { let pt = CGPoint(x: X(Double(i) / Double(N)), y: fy(d.lp, y0, y1)); if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) } }
                for (i, d) in v.enumerated().reversed() { p.addLine(to: CGPoint(x: X(Double(i) / Double(N)), y: fy(d.hp, y0, y1))) }
                p.closeSubpath()
                ctx.fill(p, with: .color(color.opacity(0.35)))
            }
        }
    }
}
