import SwiftUI
import AVKit
import PulseKit

/// Full-screen Now Playing: blurred animated art behind, big cover (swipe to skip, double-tap to
/// like), glass controls, scrubber, and a bottom bar for lyrics / queue / sound / sleep / A-B loop /
/// AirPlay. Mirrors the web np.js overlay.
struct NowPlayingView: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(AppServices.self) private var services
    @Environment(UIState.self) private var ui
    @Environment(\.dismiss) private var dismiss
    @State private var panel: Panel?
    @State private var scrubbing: TimeInterval?
    @State private var artDrag: CGFloat = 0
    @State private var likeBurst = 0
    @State private var showLyrics = false
    @State private var adjustingLyrics = false

    enum Panel: String, Identifiable { case queue, sound, info, devices; var id: String { rawValue } }

    var body: some View {
        let song = player.currentSong
        let theme = services.theme
        ZStack {
            theme.background.ignoresSafeArea()
            BlurredArtwork(key: song?.artworkKey).opacity(0.75)
            LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()

            VStack(spacing: 18) {
                header(song)
                Spacer(minLength: 0)
                if showLyrics, let song {
                    LyricsView(song: song, adjusting: $adjustingLyrics).id(song.id).frame(maxHeight: .infinity).transition(.opacity)
                } else {
                    cover(song).transition(.scale(scale: 0.9).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                titleRow(song)
                scrubber
                transport
                bottomBar
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .tint(theme.accent)
        .gesture(DragGesture(minimumDistance: 30).onEnded { v in
            if v.translation.height > 120 && abs(v.translation.width) < 80 { dismiss() }   // swipe down to close
        })
        .sheet(item: $panel) { p in
            switch p {
            case .queue: QueueView().globalPresentations(layer: 2).presentationDetents([.medium, .large]).presentationBackground(.ultraThinMaterial)
            case .sound: SoundSheet().globalPresentations(layer: 2).presentationDetents([.medium, .large]).presentationBackground(.ultraThinMaterial)
            case .devices: DevicesSheet().globalPresentations(layer: 2).presentationDetents([.medium, .large]).presentationBackground(.ultraThinMaterial)
            case .info: if let song { SongInfoSheet(song: song).globalPresentations(layer: 2).presentationDetents([.medium]).presentationBackground(.ultraThinMaterial) }
            }
        }
        .globalPresentations(layer: 1)
        .onChange(of: panel) { _, p in ui.nowPlayingPanelOpen = p != nil }
        .onDisappear { ui.nowPlayingPanelOpen = false }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: showLyrics)
        .onChange(of: ui.showQueue) { _, v in if v { panel = .queue; ui.showQueue = false } }
    }

    // MARK: Pieces

    private func header(_ song: Song?) -> some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)) }
                .accessibilityLabel("Close")
            Spacer()
            VStack(spacing: 1) {
                Text("PLAYING FROM").font(.caption2.weight(.semibold)).opacity(0.6).tracking(1)
                Text(player.queue.source?.label ?? "Library").font(.footnote.weight(.semibold)).lineLimit(1)
            }
            Spacer()
            Menu {
                if let song {
                    TrackMenu(song: song)
                    Button { panel = .info } label: { Label("Song Info", systemImage: "info.circle") }
                    Button { showLyrics = true; adjustingLyrics = true } label: { Label("Adjust Lyric Timing", systemImage: "timer") }
                }
            } label: { Image(systemName: "ellipsis").font(.title3.weight(.semibold)).frame(width: 32, height: 32) }
        }
        .padding(.top, 8)
    }

    private func cover(_ song: Song?) -> some View {
        ArtworkView(key: song?.artworkKey, size: .large, radius: 22)
            .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
            .scaleEffect(player.isPlaying ? 1 : 0.88)
            .animation(.spring(response: 0.5, dampingFraction: 0.7), value: player.isPlaying)
            .offset(x: artDrag)
            .rotation3DEffect(.degrees(Double(artDrag) / 12), axis: (x: 0, y: 1, z: 0))   // web 3D-tilt cover
            .overlay {
                Image(systemName: "heart.fill").font(.system(size: 90)).foregroundStyle(.white)
                    .opacity(likeBurst > 0 ? 0.9 : 0).scaleEffect(likeBurst > 0 ? 1 : 0.4)
                    .animation(.spring(response: 0.3, dampingFraction: 0.5), value: likeBurst)
            }
            .gesture(DragGesture()
                .onChanged { artDrag = $0.translation.width }
                .onEnded { v in
                    if v.translation.width < -90 { player.next() } else if v.translation.width > 90 { player.previous() }
                    withAnimation(.spring) { artDrag = 0 }
                })
            .onTapGesture(count: 2) {
                guard let id = song?.id else { return }
                library.setLiked(id, true)
                likeBurst += 1
                Task { try? await Task.sleep(for: .milliseconds(650)); likeBurst = 0 }
            }
            .sensoryFeedback(.success, trigger: likeBurst) { _, new in new > 0 }
            .padding(.horizontal, 6)
            .id(song?.id)   // fresh transition per song
    }

    private func titleRow(_ song: Song?) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(song?.title ?? "Not Playing").font(.title2.bold()).lineLimit(1)
                Text(song?.displayArtist ?? "").font(.title3).opacity(0.7).lineLimit(1)
            }
            Spacer()
            if let song {
                Button { library.toggleLike(song.id) } label: {
                    Image(systemName: library.isLiked(song.id) ? "heart.fill" : "heart").font(.title2)
                        .foregroundStyle(library.isLiked(song.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.white))
                        .contentTransition(.symbolEffect(.replace))
                }
                .sensoryFeedback(.impact, trigger: library.isLiked(song.id))
                .accessibilityLabel(library.isLiked(song.id) ? "Unlike" : "Like")
            }
        }
    }

    private var scrubber: some View {
        let d = max(player.duration, 0.01)
        let shown = scrubbing ?? player.currentTime
        return VStack(spacing: 4) {
            // Own drag handling (not a Slider): the sheet's swipe-to-close gesture could swallow the end of a
            // Slider drag, so the song jumped back. This one always seeks where you let go.
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let frac = CGFloat(min(1, max(0, shown / d)))
                let active = scrubbing != nil
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22)).frame(height: active ? 10 : 6)
                    Capsule().fill(.white).frame(width: max(active ? 10 : 6, w * frac), height: active ? 10 : 6)
                    Circle().fill(.white).frame(width: active ? 22 : 14, height: active ? 22 : 14)
                        .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                        .offset(x: min(w - (active ? 22 : 14), max(0, w * frac - (active ? 11 : 7))))
                    abMarkers(duration: d)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .animation(.snappy(duration: 0.18), value: active)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { v in scrubbing = Double(min(1, max(0, v.location.x / w))) * d }
                        .onEnded { v in
                            let t = Double(min(1, max(0, v.location.x / w))) * d
                            player.seek(to: t)
                            scrubbing = nil
                        }
                )
            }
            .frame(height: 30)
            .sensoryFeedback(.selection, trigger: scrubbing == nil)
            .accessibilityElement()
            .accessibilityLabel("Position")
            .accessibilityValue(shown.clockString)
            .accessibilityAdjustableAction { dir in player.seek(by: dir == .increment ? 10 : -10) }
            HStack {
                Text(shown.clockString)
                Spacer()
                if player.settings.speed != 1 { Text(String(format: "%.2g×", player.settings.speed)).foregroundStyle(.tint) }
                Spacer()
                Text("-" + max(0, d - shown).clockString)
            }
            .font(.caption.monospacedDigit()).opacity(0.7)
        }
    }

    @ViewBuilder private func abMarkers(duration d: TimeInterval) -> some View {
        if let l = player.abLoop {
            GeometryReader { geo in
                let x0 = geo.size.width * l.start / d
                let x1 = geo.size.width * (l.end ?? l.start) / d
                Capsule().fill(.tint.opacity(0.35)).frame(width: max(3, x1 - x0), height: 6)
                    .offset(x: x0, y: geo.size.height / 2 - 3)
            }
            .allowsHitTesting(false)
        }
    }

    private var transport: some View {
        HStack {
            Button { player.toggleShuffle() } label: { modeIcon("shuffle", on: player.settings.shuffle) }
            .sensoryFeedback(.selection, trigger: player.settings.shuffle)
            .accessibilityLabel(player.settings.shuffle ? "Shuffle on" : "Shuffle off")
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                .accessibilityLabel("Previous")
            Spacer()
            Button { player.togglePlayPause() } label: {
                // No symbol "replace" transition: it rendered a small copy of the old icon at the
                // top-left for a frame (the flash). A plain cross-fade on a fixed frame instead.
                ZStack {
                    Image(systemName: "pause.circle.fill").opacity(player.isPlaying ? 1 : 0)
                    Image(systemName: "play.circle.fill").opacity(player.isPlaying ? 0 : 1)
                }
                .font(.system(size: 76)).symbolRenderingMode(.hierarchical)
                .frame(width: 84, height: 84)
                .animation(.easeInOut(duration: 0.15), value: player.isPlaying)
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: player.isPlaying)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                .accessibilityLabel("Next")
            Spacer()
            Button { player.cycleRepeat() } label: {
                modeIcon(player.settings.repeatMode == .one ? "repeat.1" : "repeat", on: player.settings.repeatMode != .off)
            }
            .sensoryFeedback(.selection, trigger: player.settings.repeatMode)
            .accessibilityLabel("Repeat \(player.settings.repeatMode.rawValue)")
        }
        .font(.title3)
    }

    private var bottomBar: some View {
        HStack(spacing: 0) {
            barButton(showLyrics ? "quote.bubble.fill" : "quote.bubble", "Lyrics") { showLyrics.toggle(); if !showLyrics { adjustingLyrics = false } }
            barButton("list.bullet", "Queue") { panel = .queue }
            barButton("slider.vertical.3", "Sound") { panel = .sound }
            SleepMenu().frame(maxWidth: .infinity)
            barButton(abIcon, "A-B loop") {
                player.cycleABLoop()
                // Three taps: mark the start, mark the end, turn it off. Say which, since the icon alone doesn't.
                if let l = player.abLoop { ui.toast = l.end == nil ? "Loop start set. Tap again where it should end." : "Looping that part. Tap again to stop." }
                else { ui.toast = "Loop off" }
            }
            .foregroundStyle(player.abLoop != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            if Account.shared.signedIn && RemoteControl.shared.enabled {
                barButton("laptopcomputer.and.iphone", "Your devices") { panel = .devices }
                    .foregroundStyle(RemoteControl.shared.devices.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
            }
            AirPlayButton().frame(width: 44, height: 44).frame(maxWidth: .infinity)
        }
        .padding(.vertical, 6)
        .glass(radius: 18)
    }

    /// Shuffle / repeat: dim when off; accent colour, a soft accent disc and a dot underneath when on.
    private func modeIcon(_ symbol: String, on: Bool) -> some View {
        Image(systemName: symbol)
            .font(.title3.weight(on ? .bold : .regular))
            .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.white.opacity(0.55)))
            .frame(width: 42, height: 42)
            .background(Circle().fill(.tint.opacity(on ? 0.22 : 0)))
            .overlay(alignment: .bottom) {
                Circle().fill(.tint).frame(width: 5, height: 5).offset(y: 7).opacity(on ? 1 : 0)
            }
            .animation(.easeOut(duration: 0.15), value: on)
    }

    private var abIcon: String {
        guard let l = player.abLoop else { return "repeat.circle" }
        return l.end == nil ? "a.circle.fill" : "repeat.circle.fill"
    }

    private func barButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44) }
            .accessibilityLabel(label)
    }
}

/// Sleep timer menu (web sleep timer): presets, end of song, off; shows the countdown.
struct SleepMenu: View {
    @Environment(PlayerEngine.self) private var player
    var body: some View {
        Menu {
            ForEach(SleepTimer.presets, id: \.self) { m in Button("\(m) minutes") { player.setSleepTimer(minutes: m) } }
            Button("End of song") { player.setSleepAtEndOfSong() }
            if player.sleepTimer.isActive { Button("Turn off", role: .destructive) { player.setSleepTimer(minutes: nil) } }
        } label: {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(spacing: 0) {
                    Image(systemName: player.sleepTimer.isActive ? "moon.zzz.fill" : "moon.zzz")
                    if case .at = player.sleepTimer { Text(player.sleepTimer.label).font(.system(size: 8).monospacedDigit()) }
                }
                .frame(minHeight: 44)
            }
        }
        .accessibilityLabel("Sleep timer, \(player.sleepTimer.label)")
    }
}

/// System AirPlay / Bluetooth route picker (web "Devices").
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// File + tag details (web "Info" tab).
struct SongInfoSheet: View {
    @Environment(LibraryStore.self) private var library
    let song: Song
    var body: some View {
        NavigationStack {
            List {
                LabeledContent("Title", value: song.title)
                LabeledContent("Artist", value: song.displayArtist)
                LabeledContent("Album", value: song.displayAlbum)
                if song.year > 0 { LabeledContent("Year", value: String(song.year)) }
                if !song.genre.isEmpty { LabeledContent("Genre", value: song.genre) }
                if !song.composer.isEmpty { LabeledContent("Composer", value: song.composer) }
                if song.bpm > 0 { LabeledContent("BPM", value: String(song.bpm)) }
                LabeledContent("Length", value: song.duration.clockString)
                LabeledContent("Plays", value: String(library.db.playCounts[song.id] ?? 0))
                if song.bitrate > 0 { LabeledContent("Bitrate", value: "\(song.bitrate) kbps") }
                if song.sampleRate > 0 { LabeledContent("Sample rate", value: String(format: "%.1f kHz", Double(song.sampleRate) / 1000)) }
                LabeledContent("File", value: song.relativePath)
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: song.fileSize, countStyle: .file))
            }
            .navigationTitle("Song Info")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
        }
    }
}
