import SwiftUI
import PulseKit

/// A playlist played as one continuous DJ-style set: songs ordered so tempo and key flow,
/// with a transition at every handoff (Auto, or one you pick and tweak). Same feature as the Windows app's Mix page.
struct MixView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerEngine.self) private var player
    @Environment(AppServices.self) private var services
    let playlistID: String
    @State private var ids: [SongID] = []
    @State private var editing: MixPair?
    private var mix: MixStore { .shared }

    var body: some View {
        if let p = library.db.playlists[playlistID] {
            let all = library.db.songIDs(in: .playlist(playlistID))
            let left = mix.remaining(all)
            let here = player.isMixing && player.queue.source?.reference == playlistID
            let reorder = mix.settings(playlistID).reorder
            List {
                VStack(spacing: 14) {
                    LibraryItemArtwork(item: .playlist(playlistID), radius: 18)
                        .frame(width: 180, height: 180)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "dial.medium.fill").font(.title3).foregroundStyle(.white)
                                .padding(10).background(Circle().fill(services.theme.gradient)).padding(8)
                        }
                        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                    VStack(spacing: 4) {
                        Text("MIX").font(.caption.weight(.semibold)).foregroundStyle(.secondary).tracking(1)
                        Text(p.name).font(.title2.bold()).multilineTextAlignment(.center)
                        Text("One continuous set, ordered so tempo and key flow, with a DJ-style transition at every handoff.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
                    }
                    if left > 0 {
                        VStack(spacing: 4) {
                            ProgressView(value: Double(all.count - left), total: Double(max(all.count, 1))).padding(.horizontal, 40)
                            Text("Listening to songs… \(all.count - left) of \(all.count)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 12) {
                        Button { if here { player.togglePlayPause() } else { mix.play(playlistID, library: library, player: player) } } label: {
                            Label(here && player.isPlaying ? "Pause" : "Play Mix", systemImage: here && player.isPlaying ? "pause.fill" : "play.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PillButtonStyle(prominent: true))
                        Menu {
                            Button { mix.setAll(nil, playlistID, order: ids); player.invalidateMixPlan() } label: { Label("Set Every Transition to Auto", systemImage: "sparkles") }
                        } label: { Image(systemName: "ellipsis").frame(width: 22) }
                        .buttonStyle(PillButtonStyle(prominent: false))
                    }
                    .padding(.horizontal, 24)
                    Picker("Order", selection: Binding(get: { reorder }, set: { mix.setReorder($0, for: playlistID); refreshOrder() })) {
                        Text("Best flow").tag(true)
                        Text("Playlist order").tag(false)
                    }
                    .pickerStyle(.segmented).padding(.horizontal, 24)
                }
                .padding(.vertical, 10).frame(maxWidth: .infinity)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)

                ForEach(Array(ids.enumerated()), id: \.offset) { i, id in
                    if let song = library.song(id) {
                        MixSongRow(index: i + 1, song: song, info: mix.info(id), failed: mix.failed.contains(id),
                                   isCurrent: here && player.currentSongID == id)
                            .contentShape(Rectangle())
                            .onTapGesture { mix.play(playlistID, library: library, player: player, startAt: i) }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    if i + 1 < ids.count {
                        let b = ids[i + 1]
                        Button { editing = MixPair(a: id, b: b) } label: {
                            MixTransitionRow(transition: mix.transition(playlistID, id, b), A: mix.info(id), B: mix.info(b))
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16))
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Mix")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { pair in TransitionEditor(playlistID: playlistID, a: pair.a, b: pair.b) }
            .task(id: all) {
                mix.analyze(all, library: library)
                refreshOrder()
            }
            .onChange(of: left == 0) { _, done in if done { refreshOrder() } }
        } else {
            ContentUnavailableView("Playlist not found", systemImage: "music.note.list")
        }
    }

    private func refreshOrder() { ids = mix.order(playlistID, library: library) }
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
    var body: some View {
        HStack(spacing: 12) {
            Text("\(index)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
            ArtworkView(key: song.artworkKey, radius: 8).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.body.weight(.semibold)).lineLimit(1).foregroundStyle(isCurrent ? services.theme.accent : .primary)
                Text(song.displayArtist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            if let info {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("\(Int(info.bpm.rounded()))").font(.subheadline.weight(.bold)).monospacedDigit()
                    Text("BPM").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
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
    let playlistID: String
    let a: SongID
    let b: SongID
    @State private var saved = MixSaved()
    private var mix: MixStore { .shared }

    var body: some View {
        let A = mix.info(a), B = mix.info(b)
        let tr = MixCore.resolve(A, B, saved: saved)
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
                                    TransitionGlyph(transition: glyphTransition(p, A, B)).frame(width: 44, height: 20)
                                    Text(p == .auto ? "Auto" : p.name).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .frame(maxWidth: .infinity).padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? services.theme.accent.opacity(0.18) : Color.white.opacity(0.06)))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? services.theme.accent : .clear, lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text(summary(tr, A, B)).font(.footnote).foregroundStyle(.secondary)

                    TransitionChart(transition: tr, accent: services.theme.accent, partner: services.theme.partner)
                        .frame(height: 180)
                    HStack(spacing: 14) {
                        legend("This song", services.theme.accent); legend("Next song", services.theme.partner)
                        Spacer()
                        if tr.preset != .none { Text(String(format: "%.1f s", seconds(tr, A))).font(.caption).foregroundStyle(.secondary) }
                    }

                    VStack(spacing: 0) {
                        lane("Volume") { Picker("Volume", selection: bind(tr.vol) { saved.vol = $0 }) { ForEach(MixVolume.allCases, id: \.self) { Text($0.label).tag($0) } } }
                        Divider()
                        lane("Bass") { Picker("Bass", selection: bind(tr.eq) { saved.eq = $0 }) { ForEach(MixEQ.allCases, id: \.self) { Text($0.label).tag($0) } } }
                        Divider()
                        lane("Filter") { Picker("Filter", selection: bind(tr.flt) { saved.flt = $0 }) { ForEach(MixFilter.allCases, id: \.self) { Text($0.label).tag($0) } } }
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text("Length").font(.subheadline.weight(.semibold)); Spacer(); Text(tr.preset == .none ? "Back to back" : "\(tr.beats) beats").font(.subheadline).foregroundStyle(.secondary) }
                            Slider(value: Binding(get: { Double(max(1, tr.beats)) }, set: { v in tweak(tr) { $0.beats = Int(v) } }), in: 1...64, step: 1)
                                .disabled(tr.preset == .none)
                        }
                        .padding(.vertical, 10)
                        Divider()
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle("Beat-match", isOn: Binding(get: { tr.beatmatch }, set: { v in saved.bm = v; persist() }))
                                .font(.subheadline.weight(.semibold)).disabled(!tr.canMatch)
                            Text(beatmatchNote(tr, A, B)).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 10)
                    }
                    .padding(.horizontal, 14)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))

                    HStack(spacing: 12) {
                        Button { preview() } label: { Label("Preview", systemImage: "play.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(PillButtonStyle(prominent: true))
                        Button {
                            mix.setAll(saved, playlistID, order: mix.order(playlistID, library: library)); player.invalidateMixPlan(); dismiss()
                        } label: { Text("Use Everywhere").frame(maxWidth: .infinity) }
                            .buttonStyle(PillButtonStyle(prominent: false))
                    }
                }
                .padding()
            }
            .navigationTitle("Transition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { saved = mix.saved(playlistID, a, b) ?? MixSaved() }
    }

    // MARK: helpers
    private func side(_ song: Song?, _ X: MixAnalysis?) -> some View {
        HStack(spacing: 8) {
            ArtworkView(key: song?.artworkKey, radius: 8).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(song?.title ?? "").font(.caption.weight(.semibold)).lineLimit(1)
                HStack(spacing: 4) {
                    Text(X.map { "\(Int($0.bpm.rounded())) BPM" } ?? "Not analyzed").font(.caption2).foregroundStyle(.secondary)
                    if let k = X?.key { KeyChip(key: k, compact: true) }
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
    }
    private func legend(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 3).fill(c).frame(width: 10, height: 10); Text(t).font(.caption) }
    }
    private func lane<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack { Text(title).font(.subheadline.weight(.semibold)); Spacer(); c().pickerStyle(.menu).labelsHidden() }.padding(.vertical, 6)
    }
    private func bind<T>(_ value: T, _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: { value }, set: { v in if saved.p == nil || saved.p == .auto { saved.p = MixCore.resolve(mix.info(a), mix.info(b), saved: saved).preset }; set(v); persist() })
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
    private func persist() { mix.setSaved(saved, playlistID, a, b); player.invalidateMixPlan() }
    private func glyphTransition(_ p: MixPreset, _ A: MixAnalysis?, _ B: MixAnalysis?) -> MixTransition {
        if p == .auto { return MixTransition(preset: .auto, vol: .overlap, eq: .center, flt: .none, beats: 16) }
        let r = p.recipe; return MixTransition(preset: p, vol: r.0, eq: r.1, flt: r.2, beats: r.3)
    }
    private func seconds(_ tr: MixTransition, _ A: MixAnalysis?) -> Double { Double(tr.beats) * 60 / ((A?.bpm ?? 0) > 0 ? A!.bpm : 120) }
    private func summary(_ tr: MixTransition, _ A: MixAnalysis?, _ B: MixAnalysis?) -> String {
        let base = tr.auto ? "Auto picked \(tr.preset.name): \(tr.preset.desc.lowercased())." : tr.preset.desc + "."
        return base + (saved.isTweaked ? " (tweaked)" : "")
    }
    private func beatmatchNote(_ tr: MixTransition, _ A: MixAnalysis?, _ B: MixAnalysis?) -> String {
        guard let A, let B else { return "Needs both songs analyzed" }
        if !tr.canMatch { return "Tempos are too far apart (\(Int(A.bpm.rounded())) → \(Int(B.bpm.rounded())))" }
        return tr.beatmatch ? String(format: "The next song plays at %.1f%% speed through the handoff, then eases back", tr.rate * 100) : "Off"
    }
    private func preview() {
        let order = mix.order(playlistID, library: library)
        guard let i = order.firstIndex(of: a), let song = library.song(a) else { return }
        let plan = mix.plan(playlistID, a, b, durationA: song.duration)
        dismiss()
        mix.play(playlistID, library: library, player: player, startAt: i, offset: max(0, plan.outAt - 6))
    }
}

/// Volume, bass and filter lanes for both songs across the handoff.
struct TransitionChart: View {
    let transition: MixTransition
    let accent: Color
    let partner: Color

    var body: some View {
        Canvas { ctx, size in
            let L: CGFloat = 52, R = size.width - 4, H = size.height
            let vol = (H * 0.02, H * 0.47), bass = (H * 0.53, H * 0.70), flt = (H * 0.76, H * 0.98)
            func X(_ t: Double) -> CGFloat { L + (R - L) * t }
            for (name, lane) in [("Volume", vol), ("Bass", bass), ("Filter", flt)] {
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
            // volume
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
