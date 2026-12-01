import SwiftUI
import WatchKit
import PulseKit

private func accent(_ hex: String) -> Color {
    let c = AccentPalette.tuned(hex)
    return Color(red: c.r, green: c.g, blue: c.b)
}

// MARK: - Page 1: Now Playing (watch first, else the iPhone)

struct NowPlayingPage: View {
    @Environment(WatchPlayer.self) private var player
    var body: some View {
        if player.isActive { LocalPlayerView() } else { RemoteView() }
    }
}

/// Music playing from the watch's own downloads.
struct LocalPlayerView: View {
    @Environment(WatchPlayer.self) private var player
    @State private var volume = 0.8

    var body: some View {
        let item = player.current
        ScrollView {
            VStack(spacing: 8) {
                Label(player.playlistName ?? "On Watch", systemImage: "applewatch")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Text(item?.title ?? "").font(.headline).lineLimit(2).multilineTextAlignment(.center)
                Text(item?.artist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    ProgressView(value: player.progress).tint(accent(player.accentHex))
                }
                Transport(isPlaying: player.isPlaying,
                          previous: player.previous, toggle: player.togglePlayPause, next: player.next)
                HStack {
                    Button { player.shuffleRest() } label: { Image(systemName: "shuffle") }
                    Button(role: .destructive) { player.stop() } label: { Image(systemName: "stop.fill") }
                }
                .buttonStyle(.bordered).controlSize(.small)
                if !player.upNext.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Up Next").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(player.upNext.prefix(8)) { i in
                            Button { player.jump(to: i.id) } label: {
                                VStack(alignment: .leading) {
                                    Text(i.title).font(.footnote).lineLimit(1)
                                    Text(i.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 4)
        }
        .containerBackground(accent(player.accentHex).gradient.opacity(0.35), for: .tabView)
        .navigationTitle("Now Playing")
        .focusable()
        .digitalCrownRotation($volume, from: 0, through: 1, by: 0.02, sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
        .onChange(of: volume) { _, v in player.setVolume(Float(v)) }
    }
}

/// Big, evenly spaced transport row.
struct Transport: View {
    let isPlaying: Bool
    let previous: () -> Void, toggle: () -> Void, next: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            Button(action: previous) { Image(systemName: "backward.fill").frame(maxWidth: .infinity, minHeight: 40) }
            Button(action: toggle) {
                ZStack {
                    Image(systemName: "pause.fill").opacity(isPlaying ? 1 : 0)
                    Image(systemName: "play.fill").opacity(isPlaying ? 0 : 1)
                }
                .font(.title2).frame(maxWidth: .infinity, minHeight: 44)
            }
            Button(action: next) { Image(systemName: "forward.fill").frame(maxWidth: .infinity, minHeight: 40) }
        }
        .buttonStyle(.plain)
        .font(.title3)
    }
}

/// Controls Da Barre on the iPhone. Digital Crown changes the phone's volume.
struct RemoteView: View {
    @Environment(WatchSessionManager.self) private var session
    @State private var volume = 0.8
    @State private var volumeTask: Task<Void, Never>?

    var body: some View {
        let np = session.phoneNowPlaying
        ScrollView {
            VStack(spacing: 8) {
                if np.hasSong {
                    Label("iPhone", systemImage: "iphone").font(.caption2).foregroundStyle(.secondary)
                    Text(np.title).font(.headline).lineLimit(2).multilineTextAlignment(.center)
                    Text(np.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        ProgressView(value: np.duration > 0 ? min(1, np.elapsed(at: ctx.date) / np.duration) : 0)
                            .tint(accent(np.accentHex))
                    }
                    Transport(isPlaying: np.isPlaying,
                              previous: { session.send(.previous) }, toggle: { session.send(.togglePlayPause) }, next: { session.send(.next) })
                    Button { session.send(.toggleLike) } label: {
                        Label(np.isLiked ? "Liked" : "Like", systemImage: np.isLiked ? "heart.fill" : "heart")
                    }
                    .tint(np.isLiked ? accent(np.accentHex) : nil)
                    .buttonStyle(.bordered).controlSize(.small)
                } else {
                    Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary).padding(.top, 10)
                    Text("Nothing playing").font(.headline)
                    Text("Swipe left for music on your watch, or play something on your iPhone.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if let err = session.lastError { Text(err).font(.caption2).foregroundStyle(.orange) }
            }
            .padding(.horizontal, 4)
        }
        .containerBackground(accent(np.accentHex).gradient.opacity(0.35), for: .tabView)
        .navigationTitle("Now Playing")
        .focusable()
        .digitalCrownRotation($volume, from: 0, through: 1, by: 0.02, sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
        .onChange(of: volume) { _, v in
            volumeTask?.cancel()
            volumeTask = Task {
                try? await Task.sleep(for: .milliseconds(150))
                if !Task.isCancelled { session.send(.setVolume, value: v) }
            }
        }
    }
}

// MARK: - Page 2: On Watch (downloads)

struct OnWatchView: View {
    @Environment(WatchStorage.self) private var storage
    @Environment(WatchPlayer.self) private var player
    @State private var confirmRemoveAll = false

    var body: some View {
        List {
            if storage.manifests.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle").font(.title2).foregroundStyle(.secondary)
                    Text("No downloads yet").font(.headline)
                    Text("Swipe left to pick playlists from your iPhone. They play here without your phone.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).listRowBackground(Color.clear)
            } else {
                Section {
                    Button { player.playAllDownloads() } label: {
                        Label("Shuffle all downloads", systemImage: "shuffle")
                    }
                    .disabled(storage.files.isEmpty)
                }
                Section("Playlists") {
                    ForEach(storage.manifests) { m in
                        let p = storage.progress(of: m)
                        NavigationLink { WatchPlaylistView(manifest: m) } label: {
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 3).fill(accent(m.accentHex)).frame(width: 5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.name).lineLimit(1)
                                    if p.done == p.total {
                                        Text("\(p.total) songs").font(.caption2).foregroundStyle(.secondary)
                                    } else {
                                        ProgressView(value: Double(p.done), total: Double(max(1, p.total))).tint(accent(m.accentHex))
                                        Text("\(p.done) of \(p.total) downloaded").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) { storage.remove(playlistID: m.id) } label: { Label("Remove", systemImage: "trash") }
                        }
                    }
                }
                Section {
                    Button("Remove all downloads", role: .destructive) { confirmRemoveAll = true }
                } footer: {
                    Text(ByteCountFormatter.string(fromByteCount: storage.usedBytes, countStyle: .file) + " on this watch")
                }
            }
        }
        .navigationTitle("On Watch")
        .confirmationDialog("Remove all downloaded music from this watch?", isPresented: $confirmRemoveAll) {
            Button("Remove all", role: .destructive) { player.stop(); storage.removeAll() }
        }
    }
}

struct WatchPlaylistView: View {
    @Environment(WatchStorage.self) private var storage
    @Environment(WatchPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss
    let manifest: WatchSyncManifest

    var body: some View {
        let available = Set(storage.availableItems(in: manifest).map(\.id))
        List {
            Section {
                Button { player.play(manifest); dismiss() } label: { Label("Play", systemImage: "play.fill") }
                Button { player.play(manifest, shuffle: true); dismiss() } label: { Label("Shuffle", systemImage: "shuffle") }
            }
            .disabled(available.isEmpty)
            Section {
                ForEach(manifest.items) { item in
                    Button { player.play(manifest, startAt: item.id); dismiss() } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.title).lineLimit(1)
                                Text(item.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            if !available.contains(item.id) { Image(systemName: "arrow.down.circle.dotted").foregroundStyle(.secondary) }
                        }
                    }
                    .disabled(!available.contains(item.id))
                }
            }
        }
        .navigationTitle(manifest.name)
    }
}

// MARK: - Page 3: From iPhone (choose what to download)

struct SyncFromPhoneView: View {
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchStorage.self) private var storage

    var body: some View {
        List {
            if !session.isReachable {
                Label("Open Da Barre on your iPhone (nearby) to download.", systemImage: "iphone")
                    .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            ForEach(session.phonePlaylists) { p in
                let m = storage.manifests.first { $0.id == p.id }
                let pending = session.requestedSyncs.contains(p.id)
                Button {
                    if m == nil { session.requestSync(p.id) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: p.id == LibrarySnapshot.likedSongsID ? "heart.fill" : "music.note.list")
                            .foregroundStyle(accent(p.accentHex))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).lineLimit(1)
                            if let m {
                                let pr = storage.progress(of: m)
                                Text(pr.done == pr.total ? "Downloaded" : "\(pr.done)/\(pr.total) downloading…").font(.caption2).foregroundStyle(.secondary)
                            } else {
                                Text(pending ? "Starting…" : "\(p.songCount) songs").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 2)
                        Image(systemName: m != nil ? "checkmark.circle.fill" : pending ? "arrow.down.circle.dotted" : "arrow.down.circle")
                            .foregroundStyle(m != nil ? .green : .secondary)
                    }
                }
                .disabled(pending || !session.isReachable && m == nil)
                .swipeActions {
                    if m != nil {
                        Button(role: .destructive) { storage.remove(playlistID: p.id) } label: { Label("Remove", systemImage: "trash") }
                    }
                }
            }
        }
        .navigationTitle("From iPhone")
        .onAppear { if session.isReachable { session.refreshPlaylists() } }
    }
}
