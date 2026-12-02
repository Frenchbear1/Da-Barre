import SwiftUI
import PulseKit

/// Queue: now playing, Up Next (drag to reorder, swipe to remove, clear), then the rest of the
/// context ("Next from <playlist>") - same split as the web side panel.
struct QueueView: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(LibraryStore.self) private var library
    @State private var editMode: EditMode = .inactive

    var body: some View {
        NavigationStack {
            List {
                if let s = player.currentSong {
                    Section("Now Playing") { TrackRow(song: s).listRowBackground(Color.clear) }
                }
                if !player.queue.upNext.isEmpty {
                    Section {
                        // One row per entry (no `if` inside ForEach: that breaks drag/delete), and no tap
                        // gesture while editing so the drag handles get the touches.
                        ForEach(Array(player.queue.upNext.enumerated()), id: \.offset) { i, id in
                            Group {
                                if let s = library.song(id) { TrackRow(song: s) } else { Text("Missing song").foregroundStyle(.secondary) }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { if editMode == .inactive { player.jumpToUpNext(i) } }
                            .listRowBackground(Color.clear)
                        }
                        .onMove { player.moveUpNext(from: $0, to: $1) }
                        .onDelete { player.removeFromUpNext(at: $0) }
                    } header: {
                        HStack {
                            Text("Up Next")
                            Spacer()
                            Button("Clear") { player.clearUpNext() }.font(.caption.weight(.semibold))
                        }
                    }
                }
                let upcoming = player.queue.upcoming(max: 200).filter { $0.orderPosition > player.queue.position }   // wrapped repeat-all part isn't editable
                if !upcoming.isEmpty {
                    Section("Next from \(player.queue.source?.label ?? "Library")") {
                        ForEach(Array(upcoming.enumerated()), id: \.element.orderPosition) { _, entry in
                            Group {
                                if let s = library.song(entry.id) { TrackRow(song: s) } else { Text("Missing song").foregroundStyle(.secondary) }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { if editMode == .inactive { player.jumpToContext(orderPosition: entry.orderPosition) } }
                            .listRowBackground(Color.clear)
                        }
                        .onMove { player.moveUpcoming(from: $0, to: $1) }
                        .onDelete { player.removeFromUpcoming(at: $0) }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, $editMode)
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack {
                        Button { player.toggleShuffle() } label: { Image(systemName: "shuffle").foregroundStyle(player.settings.shuffle ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)) }
                        Button { player.cycleRepeat() } label: {
                            Image(systemName: player.settings.repeatMode == .one ? "repeat.1" : "repeat")
                                .foregroundStyle(player.settings.repeatMode == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !player.queue.upNext.isEmpty || player.queue.position + 1 < player.queue.order.count {
                        Button(editMode == .active ? "Done" : "Edit") {
                            withAnimation { editMode = editMode == .active ? .inactive : .active }
                        }
                        .fontWeight(editMode == .active ? .semibold : .regular)
                    }
                }
            }
        }
    }
}

/// Per-song lyric timing. Positive = lyrics show later. Saved on this device; the "copied" value
/// can be pasted onto other songs from the same source that are off by the same amount.
enum LyricTiming {
    static func key(_ id: SongID) -> String { "lyrics.offset.\(id)" }
    static let clipboardKey = "lyrics.offset.clipboard"
    static func offset(for id: SongID) -> Double { UserDefaults.standard.double(forKey: key(id)) }
    static var copied: Double? { UserDefaults.standard.object(forKey: clipboardKey) as? Double }
    static func label(_ v: Double) -> String {
        abs(v) < 0.05 ? "In sync" : String(format: "%@%.1fs %@", v > 0 ? "+" : "−", abs(v), v > 0 ? "later" : "earlier")
    }
}

/// Synced lyrics that follow the song (tap a line to jump there), or plain lyrics.
struct LyricsView: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(AppServices.self) private var services
    let song: Song
    @Binding var adjusting: Bool
    @State private var lyrics: Lyrics?
    @State private var loaded = false
    @State private var shift: Double = 0
    @State private var copied: Double?
    @State private var toast: String?

    init(song: Song, adjusting: Binding<Bool> = .constant(false)) {
        self.song = song; self._adjusting = adjusting
        self._shift = State(initialValue: LyricTiming.offset(for: song.id))
        self._copied = State(initialValue: LyricTiming.copied)
    }

    var body: some View {
        VStack(spacing: 12) {
            content
            if adjusting { timingPanel.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: adjusting)
        .onChange(of: shift) { _, v in
            let k = LyricTiming.key(song.id)
            if abs(v) < 0.001 { UserDefaults.standard.removeObject(forKey: k) } else { UserDefaults.standard.set(v, forKey: k) }
        }
    }

    @ViewBuilder private var content: some View {
        Group {
            if let synced = lyrics?.synced {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        let active = lyrics?.activeLineIndex(at: player.currentTime - shift)
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(synced) { line in
                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(.title2.bold())
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    // wrap with room for the highlight's slight grow, so it never gets cut off
                                    .padding(.trailing, 14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .opacity(line.id == active ? 1 : (active.map { line.id < $0 } ?? false) ? 0.35 : 0.55)
                                    .scaleEffect(line.id == active ? 1.02 : 1, anchor: .leading)
                                    .animation(.easeOut(duration: 0.25), value: active)
                                    .contentShape(Rectangle())
                                    .id(line.id)
                                    .onTapGesture { player.seek(to: max(0, line.time + shift + 0.01)); if !player.isPlaying { player.play() } }
                            }
                            Text(lyrics?.sourceDescription ?? "").font(.caption).opacity(0.5).padding(.top, 20)
                        }
                        .padding(.vertical, 120)
                        .onChange(of: active) { _, a in
                            guard let a else { return }
                            withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(a, anchor: UnitPoint(x: 0, y: 0.38)) }
                        }
                    }
                }
            } else if let plain = lyrics?.plain, !plain.isEmpty {
                ScrollView {
                    if let p = library.lyricsListening[song.id] {
                        Label("Timing these to your version by listening… \(Int(p * 100))%", systemImage: "waveform")
                            .font(.caption.weight(.semibold)).foregroundStyle(services.theme.accent).padding(.top, 20)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text(plain).font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 40) }
            } else if let p = library.lyricsListening[song.id] {
                VStack(spacing: 10) {
                    ProgressView(value: p).tint(services.theme.accent).frame(maxWidth: 220)
                    Text("Listening to the song to write and time its lyrics… \(Int(p * 100))%").font(.subheadline).multilineTextAlignment(.center).opacity(0.8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if loaded {
                ContentUnavailableView("No lyrics", systemImage: "quote.bubble",
                                       description: Text("Put a .lrc file with the same name next to the song for synced lyrics."))
            } else {
                ProgressView()
            }
        }
        .task(id: "\(song.id)#\(library.lyricsRevision)") {
            if lyrics == nil { loaded = false }
            lyrics = await library.lyrics(for: song)
            loaded = true
        }
    }

    private var timingPanel: some View {
        let accent = services.theme.accent
        return VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lyric timing").font(.subheadline.weight(.semibold))
                    Text(lyrics?.synced == nil && loaded ? "These lyrics aren't timed." : LyricTiming.label(shift))
                        .font(.caption.monospacedDigit()).opacity(0.7)
                }
                Spacer()
                Button("Done") { adjusting = false }.font(.subheadline.weight(.semibold)).tint(accent)
            }
            HStack(spacing: 8) {
                step("−0.5", -0.5); step("−0.1", -0.1)
                Button { shift = 0 } label: { Image(systemName: "arrow.counterclockwise").frame(maxWidth: .infinity, minHeight: 36) }
                    .buttonStyle(.bordered).accessibilityLabel("Reset timing")
                step("+0.1", 0.1); step("+0.5", 0.5)
            }
            Text("Lyrics too early? Tap +. Too late? Tap −.").font(.caption2).opacity(0.6)
            HStack(spacing: 8) {
                Button {
                    UserDefaults.standard.set(shift, forKey: LyricTiming.clipboardKey); copied = shift
                    flash("Copied \(LyricTiming.label(shift))")
                } label: { Label("Copy timing", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                Button {
                    if let c = copied { shift = c; flash("Pasted \(LyricTiming.label(c))") }
                } label: { Label(copied.map { "Paste \(LyricTiming.label($0))" } ?? "Paste timing", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity) }
                .disabled(copied == nil)
            }
            .buttonStyle(.bordered).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            if let toast { Text(toast).font(.caption.weight(.semibold)).foregroundStyle(accent).transition(.opacity) }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .tint(.white)
    }

    private func step(_ title: String, _ by: Double) -> some View {
        Button { shift = ((shift + by) * 10).rounded() / 10; UISelectionFeedbackGenerator().selectionChanged() } label: {
            Text(title).font(.subheadline.weight(.semibold).monospacedDigit()).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
    }

    private func flash(_ text: String) {
        withAnimation { toast = text }
        Task { try? await Task.sleep(for: .seconds(1.6)); withAnimation { if toast == text { toast = nil } } }
    }
}
