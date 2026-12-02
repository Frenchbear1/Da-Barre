import SwiftUI
import WatchKit
import AVFoundation
import PulseKit

// Spotify-style watch app:
//   Library  (Liked Songs, downloads and every playlist, with covers and download status)
//   Now Playing  (one screen, no scrolling: blurred cover, title, like, progress, big controls)
// Swipe between them. The device button picks iPhone or this watch; the queue button shows
// shuffle, repeat and Up Next.

/// Da Barre's accent (the colour of what's playing, or your theme colour) for buttons and highlights.
@MainActor var watchAccent: Color {
    accent(WatchPlayer.shared.current != nil ? WatchPlayer.shared.accentHex : WatchSessionManager.shared.phoneNowPlaying.accentHex)
}

func accent(_ hex: String) -> Color {
    let c = AccentPalette.tuned(hex)
    return Color(red: c.r, green: c.g, blue: c.b)
}

private func clock(_ s: Double) -> String {
    let s = max(0, Int(s.rounded()))
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// What the Now Playing screen shows, whichever device is playing.
@MainActor
struct NowState {
    var title = "", artist = "", isPlaying = false, isLiked = false
    var elapsed = 0.0, duration = 0.0
    var art: UIImage?
    var accentHex = AccentPalette.defaultHex
    var hasSong = false
    var onWatch = false
    var shuffle = false
    var repeatMode: RepeatMode = .off
    var source: String?

    static func current(_ session: WatchSessionManager, _ player: WatchPlayer, likes: Set<SongID>, at date: Date) -> NowState {
        var s = NowState()
        if let item = player.current {
            s.onWatch = true; s.hasSong = true
            s.title = item.title; s.artist = item.artist; s.isPlaying = player.isPlaying
            s.isLiked = likes.contains(item.id)
            s.elapsed = player.elapsed; s.duration = item.duration
            s.art = (session.songArt[item.id] ?? player.playlistID.flatMap { session.covers[$0] }).flatMap(UIImage.init(data:))
            s.accentHex = player.accentHex
            s.repeatMode = player.repeatMode
            s.source = player.playlistName
        } else {
            let np = session.phoneNowPlaying
            s.hasSong = np.hasSong
            s.title = np.title; s.artist = np.artist; s.isPlaying = np.isPlaying; s.isLiked = np.isLiked
            s.elapsed = np.elapsed(at: date); s.duration = np.duration
            s.art = session.phoneArt.flatMap(UIImage.init(data:))
            s.accentHex = np.accentHex
            s.shuffle = session.phoneShuffle; s.repeatMode = session.phoneRepeat
            s.source = np.sourceLabel
        }
        return s
    }
}

// MARK: - Now Playing

struct NowPlayingPage: View {
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchPlayer.self) private var player
    @State private var showQueue = false
    @State private var showDevices = false
    @State private var watchLikes: Set<SongID> = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let s = NowState.current(session, player, likes: watchLikes, at: ctx.date)
            ZStack {
                // The cover is its own full-screen layer (edge to edge, behind the clock and page dots).
                backdrop(s).ignoresSafeArea()
                content(s)
            }
            .containerBackground(for: .navigation) { backdrop(s) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showDevices = true } label: {
                    Image(systemName: player.isActive ? "applewatch" : "iphone")
                }
                .accessibilityLabel("Play on")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showQueue = true } label: { Image(systemName: "list.bullet") }
                    .accessibilityLabel("Queue")
            }
        }
        .sheet(isPresented: $showQueue) { QueueSheet() }
        .sheet(isPresented: $showDevices) { DeviceSheet() }
        .overlay {
            // Apple's own volume ring, next to the crown. Hidden until you turn the crown (or the
            // volume changes), then fades out again. Controls this watch, or your iPhone when it plays.
            if session.prefs.crownVolume {
                CrownVolume(local: player.isActive, tint: watchAccent)
            }
        }
        .onAppear { loadArt() }
        .onChange(of: player.current?.id) { _, _ in loadArt() }
    }

    private func loadArt() { if let id = player.current?.id { session.loadSongArt(id) } }

    @ViewBuilder private func content(_ s: NowState) -> some View {
        if !s.hasSong {
            VStack(spacing: 6) {
                Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary)
                Text("Nothing playing").font(.headline)
                Text("Swipe right for your library.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let err = session.lastError { Text(err).font(.caption2).foregroundStyle(.orange) }
            }
        } else {
            // Laid out like Spotify's watch player: title block, a thin bar with time left, then the
            // three big controls just above the page dots. Colours come from Da Barre's accent.
            let tint = accent(s.accentHex)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.title).font(.system(size: 18, weight: .bold)).lineLimit(1)
                        Text(s.artist).font(.system(size: 15)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button(action: toggleLike) {
                        Image(systemName: s.isLiked ? "heart.fill" : "heart")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(s.isLiked ? tint : .white)
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(s.isLiked ? "Remove from Liked Songs" : "Add to Liked Songs")
                }
                HStack(spacing: 6) {
                    ProgressBar(value: s.duration > 0 ? min(1, s.elapsed / s.duration) : 0, tint: tint)
                    Text("-" + clock(max(0, s.duration - s.elapsed)))
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.top, 8)
                HStack(spacing: 0) {
                    Button(action: previous) { Image(systemName: "backward.end.fill").font(.system(size: 24)).frame(maxWidth: .infinity, minHeight: 48) }
                    Button(action: togglePlay) {
                        ZStack {
                            Circle().fill(tint)
                            Image(systemName: "pause.fill").opacity(s.isPlaying ? 1 : 0)
                            Image(systemName: "play.fill").offset(x: 2).opacity(s.isPlaying ? 0 : 1)
                        }
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(inkOn(s.accentHex))
                        .frame(width: 48, height: 48)
                        .frame(maxWidth: .infinity)
                    }
                    Button(action: next) { Image(systemName: "forward.end.fill").font(.system(size: 24)).frame(maxWidth: .infinity, minHeight: 48) }
                }
                .buttonStyle(.plain)
                .padding(.top, 10)
            }
            .shadow(color: .black.opacity(0.45), radius: 3)
            .padding(.horizontal, 6)
            .padding(.bottom, 16)          // controls sit just above the page dots
            .ignoresSafeArea(edges: .bottom)
        }
    }

    /// Black or white, whichever reads on the accent.
    private func inkOn(_ hex: String) -> Color {
        AccentPalette.tuned(hex).luminance > 0.6 ? .black : .white
    }

    private func backdrop(_ s: NowState) -> some View {
        Backdrop(art: s.art, hex: s.accentHex, style: session.prefs.background)
    }

    private func togglePlay() { player.isActive ? player.togglePlayPause() : session.send(.togglePlayPause) }
    private func next() { player.isActive ? player.next() : session.send(.next) }
    private func previous() { player.isActive ? player.previous() : session.send(.previous) }
    private func toggleLike() {
        WKInterfaceDevice.current().play(.click)
        if let id = player.current?.id {
            if watchLikes.contains(id) { watchLikes.remove(id) } else { watchLikes.insert(id) }
            session.send(.toggleLikeSong, value: id)
        } else {
            session.send(.toggleLike)
        }
    }
}

/// Background behind Now Playing (style chosen on the iPhone).
struct Backdrop: View {
    let art: UIImage?
    let hex: String
    var style: WatchPrefs.Background = .blurredCover
    var body: some View {
        ZStack {
            switch style {
            case .black:
                Color.black
            case .color:
                Rectangle().fill(accent(hex).gradient)
                Color.black.opacity(0.35)
            case .cover:
                Color.black
                if let art {
                    Color.clear.overlay { Image(uiImage: art).resizable().scaledToFill() }.clipped()
                    LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0), .init(color: .clear, location: 0.3),
                                           .init(color: .black.opacity(0.35), location: 0.6), .init(color: .black.opacity(0.75), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                } else { Rectangle().fill(accent(hex).gradient).opacity(0.6) }
            case .blurredCover:
                Color.black
                if let art {
                    Color.clear.overlay { Image(uiImage: art).resizable().scaledToFill().blur(radius: 22) }.clipped().opacity(0.75)
                } else { Rectangle().fill(accent(hex).gradient).opacity(0.5) }
                LinearGradient(colors: [.black.opacity(0.3), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }
}

struct ProgressBar: View {
    let value: Double
    var tint: Color = .white
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(tint).frame(width: max(3, g.size.width * value))
            }
        }
        .frame(height: 3)
    }
}

// MARK: - Queue

struct QueueSheet: View {
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchPlayer.self) private var player

    var body: some View {
        let s = NowState.current(session, player, likes: [], at: .now)
        List {
            if s.hasSong {
                HStack(spacing: 8) {
                    Cover(image: s.art, hex: s.accentHex, size: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.title).font(.footnote.weight(.semibold)).lineLimit(1)
                        Text(s.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .listRowBackground(Color.clear)
                HStack(spacing: 6) {
                    Tile(symbol: "shuffle", label: "Shuffle", on: s.shuffle) {
                        if player.isActive { player.shuffleRest() } else { session.send(.toggleShuffle) }
                    }
                    Tile(symbol: s.repeatMode == .one ? "repeat.1" : "repeat", label: "Repeat", on: s.repeatMode != .off) {
                        if player.isActive { player.cycleRepeat() } else { session.send(.cycleRepeat) }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
            }
            Section("Up next") {
                if player.isActive {
                    ForEach(player.upNext.prefix(30)) { i in
                        Button { player.jump(to: i.id) } label: { SongRow(title: i.title, artist: i.artist) }
                    }
                } else {
                    let np = session.phoneNowPlaying
                    ForEach(Array(np.upNextTitles.enumerated()), id: \.offset) { n, t in
                        SongRow(title: t, artist: np.upNextArtists?[safe: n] ?? "")
                    }
                }
                if (player.isActive ? player.upNext.isEmpty : session.phoneNowPlaying.upNextTitles.isEmpty) {
                    Text("Nothing up next").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Queue")
    }
}

struct Tile: View {
    let symbol: String, label: String, on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.body.weight(.semibold))
                Text(label).font(.system(size: 11, weight: .medium))
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(on ? watchAccent : .white)
            .background(.white.opacity(on ? 0.16 : 0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct SongRow: View {
    let title: String, artist: String
    var downloaded = false
    var playing = false
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.footnote.weight(.medium)).lineLimit(1).foregroundStyle(playing ? watchAccent : .white)
            if !compact { HStack(spacing: 3) {
                if downloaded { Image(systemName: "arrow.down.circle.fill").font(.system(size: 9)).foregroundStyle(watchAccent) }
                Text(artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Device picker

struct DeviceSheet: View {
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchPlayer.self) private var player
    @Environment(WatchStorage.self) private var storage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section("Play on") {
                Button {
                    // Same playlist on the watch if it's downloaded, else everything downloaded.
                    let src = session.phoneNowPlaying
                    session.send(.pause)
                    if let m = storage.manifests.first(where: { $0.name == src.sourceLabel }) { player.play(m, startAt: src.songID) }
                    else { player.playAllDownloads() }
                    dismiss()
                } label: { device("This watch", "applewatch", on: player.isActive, note: storage.downloadedSongCount == 0 ? "Download music first" : "\(storage.downloadedSongCount) songs downloaded") }
                .disabled(storage.downloadedSongCount == 0)
                Button {
                    let id = player.playlistID, song = player.current?.id
                    player.stop()
                    if let id, id != "all-downloads" { session.playOnPhone(id, startAt: song) } else { session.send(.play) }
                    dismiss()
                } label: { device("iPhone", "iphone", on: !player.isActive, note: session.isReachable ? "Connected" : "Open Da Barre on your iPhone") }
            }
        }
        .navigationTitle("Devices")
    }

    private func device(_ name: String, _ symbol: String, on: Bool, note: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.title3).foregroundStyle(on ? watchAccent : .white).frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).foregroundStyle(on ? watchAccent : .white)
                Text(note).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if on { Image(systemName: "speaker.wave.2.fill").foregroundStyle(watchAccent).font(.caption) }
        }
    }
}

// MARK: - Library

/// A row in the library: playlists from the phone, plus anything downloaded that the phone list doesn't show.
struct LibraryEntry: Identifiable, Hashable {
    var id: String, name: String, count: Int, accentHex: String
}

/// Library tabs. With the iPhone in range everything comes from the phone; away from it, each tab
/// shows only what's downloaded on the watch.
enum WatchTab: String, CaseIterable, Identifiable {
    case songs, liked, playlists, albums, artists, genres
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .songs: "music.note"; case .liked: "heart.fill"; case .playlists: "music.note.list"
        case .albums: "square.stack"; case .artists: "music.mic"; case .genres: "guitars"
        }
    }
}

struct LibraryView: View {
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchStorage.self) private var storage
    @Environment(WatchPlayer.self) private var player
    @AppStorage("watch.tab") private var tabRaw = WatchTab.playlists.rawValue

    private var prefs: WatchPrefs { session.prefs }
    private var tab: WatchTab { WatchTab(rawValue: tabRaw) ?? .playlists }
    /// Phone in range: show your whole library. Otherwise: downloads only.
    private var online: Bool { session.isReachable }

    private var entries: [LibraryEntry] {
        var out = online ? session.phonePlaylists.map { LibraryEntry(id: $0.id, name: $0.name, count: $0.songCount, accentHex: $0.accentHex) } : []
        for m in storage.manifests where !out.contains(where: { $0.id == m.id }) {
            out.append(LibraryEntry(id: m.id, name: m.name, count: m.items.count, accentHex: m.accentHex))
        }
        let downloaded = Set(storage.manifests.map(\.id))
        if prefs.downloadedOnly { out = out.filter { downloaded.contains($0.id) } }
        switch prefs.sort {
        case .phone: break
        case .name: out.sort { a, b in a.id == LibrarySnapshot.likedSongsID || (b.id != LibrarySnapshot.likedSongsID && a.name.localizedStandardCompare(b.name) == .orderedAscending) }
        case .downloadedFirst: out = out.filter { downloaded.contains($0.id) } + out.filter { !downloaded.contains($0.id) }
        }
        return tab == .playlists ? out.filter { $0.id != LibrarySnapshot.likedSongsID } : out
    }

    /// Downloaded songs, each once.
    private var downloadedItems: [WatchSyncManifest.Item] {
        var seen = Set<SongID>()
        return storage.manifests.flatMap { storage.availableItems(in: $0) }.filter { seen.insert($0.id).inserted }
    }

    var body: some View {
        Group {
            if tab == .playlists && (prefs.layout == .grid || prefs.layout == .bigGrid) { grid } else { list }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { player.playAllDownloads(); WatchRouter.shared.page = .nowPlaying } label: { Image(systemName: "shuffle") }
                    .disabled(storage.downloadedSongCount == 0)
                    .accessibilityLabel("Shuffle downloads")
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { WatchSettingsView() } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
            }
        }
        .navigationDestination(for: LibraryEntry.self) { PlaylistPage(entry: $0) }
        .navigationDestination(for: GroupRef.self) { GroupPage(ref: $0) }
        .onAppear { refresh() }
        .onChange(of: tabRaw) { _, _ in refresh() }
        .onChange(of: session.isReachable) { _, _ in refresh() }
    }

    private func refresh() {
        guard online else { return }
        switch tab {
        case .playlists: session.refreshPlaylists(); session.loadCovers(entries.map(\.id))
        case .songs, .liked, .albums, .artists, .genres: session.browse(tab.rawValue)
        }
    }

    // MARK: Tabs row

    private var tabsRow: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(WatchTab.allCases) { t in
                        Button { tabRaw = t.rawValue } label: {
                            Text(t.label).font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(t == tab ? watchAccent : Color.white.opacity(0.12), in: Capsule())
                                .foregroundStyle(t == tab ? Color.black : .white)
                        }
                        .buttonStyle(.plain)
                        .id(t)
                    }
                }
                .padding(.horizontal, 2)
            }
            .onAppear { proxy.scrollTo(tab, anchor: .center) }
        }
    }

    private var offlineNote: some View {
        Label("iPhone not nearby: showing downloads", systemImage: "iphone.slash")
            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
    }

    // MARK: List (compact / list, and every non-playlist tab)

    private var list: some View {
        List {
            tabsRow.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 2, trailing: 0))
            if !online { offlineNote.listRowBackground(Color.clear) }
            switch tab {
            case .playlists:
                ForEach(entries) { e in
                    NavigationLink(value: e) { LibraryRow(entry: e, showCount: prefs.showSongCounts, compact: prefs.layout == .compact) }
                }
                if entries.isEmpty { empty("No playlists here yet.") }
            case .songs, .liked:
                songRows
            case .albums, .artists, .genres:
                groupRows
            }
        }
    }

    @ViewBuilder private var songRows: some View {
        if online {
            let rows = session.browseRows[tab.rawValue] ?? []
            if rows.isEmpty { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
            ForEach(rows) { r in
                Button { session.playSongsOnPhone(rows.map(\.id), start: r.id); WatchRouter.shared.page = .nowPlaying } label: {
                    SongRow(title: r.title, artist: r.subtitle, downloaded: storage.files[r.id] != nil,
                            playing: session.phoneNowPlaying.songID == r.id && !player.isActive, compact: prefs.layout == .compact)
                }
            }
        } else {
            let items = tab == .liked
                ? (storage.manifests.first { $0.id == LibrarySnapshot.likedSongsID }.map { storage.availableItems(in: $0) } ?? [])
                : downloadedItems.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            if items.isEmpty { empty(tab == .liked ? "Download Liked Songs to have them here." : "Nothing downloaded yet.") }
            ForEach(items) { i in
                Button { playDownloaded(items, start: i.id, name: tab.label) } label: {
                    SongRow(title: i.title, artist: i.artist, downloaded: true, playing: player.current?.id == i.id, compact: prefs.layout == .compact)
                }
            }
        }
    }

    @ViewBuilder private var groupRows: some View {
        let groups: [WatchBrowseRow] = online ? (session.browseRows[tab.rawValue] ?? []) : offlineGroups(tab)
        if online && session.browseRows[tab.rawValue] == nil { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        if groups.isEmpty && (!online || session.browseRows[tab.rawValue] != nil) { empty(online ? "Nothing here yet." : "Nothing downloaded yet.") }
        ForEach(groups) { g in
            NavigationLink(value: GroupRef(kind: tab.rawValue, key: g.id, title: g.title)) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(g.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if prefs.layout != .compact {
                        Text([g.subtitle, prefs.showSongCounts ? "\(g.count) songs" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
    }

    /// Albums / artists / genres from what's downloaded.
    private func offlineGroups(_ t: WatchTab) -> [WatchBrowseRow] {
        var g: [String: (sub: String, n: Int)] = [:]
        for i in downloadedItems {
            guard let k = GroupRef.key(t.rawValue, i) else { continue }
            g[k, default: (t == .albums ? i.artist : "", 0)].n += 1
        }
        return g.map { WatchBrowseRow(id: $0.key, title: $0.key.components(separatedBy: "\u{1F}")[0], subtitle: $0.value.sub, count: $0.value.n) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func playDownloaded(_ items: [WatchSyncManifest.Item], start: SongID, name: String) {
        player.play(WatchSyncManifest(id: "tab-\(tab.rawValue)", name: name, accentHex: AccentPalette.defaultHex, items: items), startAt: start)
        WatchRouter.shared.page = .nowPlaying
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).multilineTextAlignment(.center)
            .listRowBackground(Color.clear)
    }

    // MARK: Grid / large grid (playlists tab)

    private var grid: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: prefs.layout == .bigGrid ? 2 : 3)
        return ScrollView {
            VStack(spacing: 8) {
                tabsRow
                if !online { offlineNote }
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(entries) { e in
                        NavigationLink(value: e) { GridTile(entry: e, columns: cols.count, showCount: prefs.showSongCounts) }
                            .buttonStyle(.plain)
                    }
                }
                if entries.isEmpty { Text("No playlists here yet.").font(.footnote).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 2)
        }
    }
}

/// An album / artist / genre opened from the library tabs.
struct GroupRef: Hashable {
    let kind: String, key: String, title: String

    /// Same grouping as the phone (album + main artist / main artist / genre).
    static func key(_ kind: String, _ i: WatchSyncManifest.Item) -> String? {
        let artist = i.artist.components(separatedBy: CharacterSet(charactersIn: ",&;")).first?.trimmingCharacters(in: .whitespaces) ?? i.artist
        switch kind {
        case "albums": return (i.album ?? "").isEmpty ? nil : (i.album ?? "") + "\u{1F}" + artist
        case "artists": return artist.isEmpty ? nil : artist
        case "genres": return (i.genre ?? "").isEmpty ? nil : i.genre
        default: return nil
        }
    }
}

struct GroupPage: View {
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchStorage.self) private var storage
    @Environment(WatchPlayer.self) private var player
    let ref: GroupRef

    private var online: Bool { session.isReachable }
    private var downloaded: [WatchSyncManifest.Item] {
        var seen = Set<SongID>()
        return storage.manifests.flatMap { storage.availableItems(in: $0) }
            .filter { GroupRef.key(ref.kind, $0) == ref.key && seen.insert($0.id).inserted }
    }
    private var items: [WatchSyncManifest.Item] { online ? (session.tracks[ref.kind + "|" + ref.key] ?? []) : downloaded }

    var body: some View {
        List {
            HStack(spacing: 6) {
                Tile(symbol: "play.fill", label: "Play", on: false) { play(start: nil, shuffle: false) }
                Tile(symbol: "shuffle", label: "Shuffle", on: false) { play(start: nil, shuffle: true) }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
            if online && session.tracks[ref.kind + "|" + ref.key] == nil { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
            ForEach(items) { i in
                Button { play(start: i.id, shuffle: false) } label: {
                    SongRow(title: i.title, artist: i.artist, downloaded: storage.files[i.id] != nil,
                            playing: player.current?.id == i.id || (!player.isActive && session.phoneNowPlaying.songID == i.id))
                }
            }
        }
        .navigationTitle(ref.title)
        .onAppear { if online { session.browseGroup(ref.kind, ref.key) } }
    }

    private func play(start: SongID?, shuffle: Bool) {
        let list = shuffle ? items.shuffled() : items
        guard !list.isEmpty else { return }
        if online && !player.isActive {
            session.playSongsOnPhone(list.map(\.id), start: start ?? list.first?.id)
        } else {
            let here = list.filter { storage.files[$0.id] != nil }
            guard !here.isEmpty else { return }
            player.play(WatchSyncManifest(id: "group-\(ref.key)", name: ref.title, accentHex: AccentPalette.defaultHex, items: here), startAt: start)
        }
        WatchRouter.shared.page = .nowPlaying
    }
}

struct GridTile: View {
    @Environment(WatchStorage.self) private var storage
    let entry: LibraryEntry
    let columns: Int
    let showCount: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { g in
                ZStack(alignment: .bottomTrailing) {
                    PlaylistCover(id: entry.id, hex: entry.accentHex, size: g.size.width)
                    if storage.manifests.contains(where: { $0.id == entry.id }) {
                        Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(watchAccent)
                            .background(Circle().fill(.black)).padding(3)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            Text(entry.name).font(.system(size: columns == 3 ? 10 : 12, weight: .semibold)).lineLimit(1)
            if showCount && columns == 2 {
                Text("\(entry.count) songs").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// Search playlists and downloaded songs (the corner button on Library).
/// Search, the right-most page: playlists, your iPhone's songs when it's nearby, and downloaded songs.
struct SearchSheet: View {
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchStorage.self) private var storage
    @Environment(WatchPlayer.self) private var player
    @State private var query = ""

    struct SongHit: Identifiable { let manifest: WatchSyncManifest; let item: WatchSyncManifest.Item; var id: SongID { item.id } }

    private var playlists: [LibraryEntry] {
        guard !query.isEmpty else { return [] }
        return session.phonePlaylists.filter { $0.name.localizedCaseInsensitiveContains(query) }
            .map { LibraryEntry(id: $0.id, name: $0.name, count: $0.songCount, accentHex: $0.accentHex) }
    }

    private var songs: [SongHit] {
        guard query.count > 1 else { return [] }
        var seen = Set<SongID>(), out: [SongHit] = []
        for m in storage.manifests {
            for i in m.items where storage.files[i.id] != nil && (i.title + " " + i.artist).localizedCaseInsensitiveContains(query) && seen.insert(i.id).inserted {
                out.append(SongHit(manifest: m, item: i))
                if out.count == 25 { return out }
            }
        }
        return out
    }

    /// The iPhone's songs (needs the phone nearby).
    private var phoneSongs: [WatchBrowseRow] {
        guard query.count > 1, session.isReachable else { return [] }
        let local = Set(songs.map(\.id))
        return (session.browseRows["songs"] ?? [])
            .filter { !local.contains($0.id) && ($0.title + " " + $0.subtitle).localizedCaseInsensitiveContains(query) }
            .prefix(25).map { $0 }
    }

    var body: some View {
        List {
            TextField("Search", text: $query)
            ForEach(playlists) { e in
                NavigationLink { PlaylistPage(entry: e) } label: { LibraryRow(entry: e, showCount: true) }
            }
            if !songs.isEmpty {
                Section("On this watch") {
                    ForEach(songs) { h in
                        Button {
                            player.play(h.manifest, startAt: h.item.id)
                            WatchRouter.shared.page = .nowPlaying
                        } label: { SongRow(title: h.item.title, artist: h.item.artist, downloaded: true) }
                    }
                }
            }
            if !phoneSongs.isEmpty {
                Section("On your iPhone") {
                    let rows = phoneSongs
                    ForEach(rows) { r in
                        Button {
                            session.playSongsOnPhone(rows.map(\.id), start: r.id)
                            WatchRouter.shared.page = .nowPlaying
                        } label: { SongRow(title: r.title, artist: r.subtitle, downloaded: storage.files[r.id] != nil) }
                    }
                }
            }
            if query.count > 1 && playlists.isEmpty && songs.isEmpty && phoneSongs.isEmpty {
                Text("No matches").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            if query.isEmpty {
                Text(session.isReachable ? "Find playlists and songs in your whole library." : "iPhone not nearby: searching downloads.")
                    .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Search")
        .onAppear { if session.isReachable && session.browseRows["songs"] == nil { session.browse("songs") } }
    }
}

struct LibraryRow: View {
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchStorage.self) private var storage
    let entry: LibraryEntry
    var showCount = true
    var compact = false
    var body: some View {
        HStack(spacing: 8) {
            PlaylistCover(id: entry.id, hex: entry.accentHex, size: compact ? 22 : 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if !compact && (showCount || status != nil) {
                    HStack(spacing: 3) {
                        if let st = status { Image(systemName: st).font(.system(size: 10)).foregroundStyle(watchAccent) }
                        if showCount { Text("\(entry.count) songs").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
    private var status: String? {
        if let m = storage.manifests.first(where: { $0.id == entry.id }) {
            let p = storage.progress(of: m)
            return p.done == p.total ? "arrow.down.circle.fill" : "arrow.down.circle.dotted"
        }
        return session.requestedSyncs.contains(entry.id) ? "arrow.down.circle.dotted" : nil
    }
}

struct PlaylistCover: View {
    @Environment(WatchSessionManager.self) private var session
    let id: String, hex: String, size: CGFloat
    var body: some View {
        if id == LibrarySnapshot.likedSongsID {
            ZStack {
                LinearGradient(colors: [Color(red: 0.27, green: 0.18, blue: 0.85), Color(red: 0.55, green: 0.8, blue: 0.9)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "heart.fill").font(.system(size: size * 0.38)).foregroundStyle(.white)
            }
            .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous))
        } else {
            Cover(image: session.covers[id].flatMap(UIImage.init(data:)), hex: hex, size: size)
        }
    }
}

struct Cover: View {
    let image: UIImage?, hex: String, size: CGFloat
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else {
                ZStack {
                    Rectangle().fill(accent(hex).gradient)
                    Image(systemName: "music.note").font(.system(size: size * 0.35)).foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous))
    }
}

// MARK: - Playlist page

struct PlaylistPage: View {
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchStorage.self) private var storage
    @Environment(WatchPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemove = false
    let entry: LibraryEntry

    private var manifest: WatchSyncManifest? { storage.manifests.first { $0.id == entry.id } }
    private var items: [WatchSyncManifest.Item] { manifest?.items ?? session.tracks[entry.id] ?? [] }
    /// Play on the watch when music is already playing there or you're away from the phone.
    private var playHere: Bool { manifest != nil && (player.isActive || !session.isReachable) }

    var body: some View {
        let available = Set(manifest.map { storage.availableItems(in: $0).map(\.id) } ?? [])
        List {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    PlaylistCover(id: entry.id, hex: entry.accentHex, size: 92)
                        .frame(maxWidth: .infinity)
                    Button { play(shuffle: false) } label: {
                        Image(systemName: "play.fill").font(.title3).foregroundStyle(.black)
                            .frame(width: 44, height: 44).background(watchAccent, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: -2, y: 14)
                }
                Text(entry.name).font(.system(.title3, design: .rounded).weight(.bold)).lineLimit(2)
                Text("\(entry.count) songs" + (playHere ? " · plays on watch" : "")).font(.caption2).foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)

            HStack(spacing: 6) {
                Tile(symbol: "shuffle", label: "Shuffle", on: false) { play(shuffle: true) }
                downloadTile
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))

            if let m = manifest, storage.progress(of: m).done < m.items.count {
                let p = storage.progress(of: m)
                VStack(alignment: .leading, spacing: 3) {
                    ProgressView(value: Double(p.done), total: Double(max(1, p.total))).tint(watchAccent)
                    Text("Downloading \(p.done) of \(p.total)… keep your iPhone nearby").font(.caption2).foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
            }

            if items.isEmpty {
                Group {
                    if session.isReachable { ProgressView() }
                    else { Text("Open Da Barre on your iPhone to see the songs.").font(.footnote).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            ForEach(items) { i in
                Button { play(startAt: i.id) } label: {
                    SongRow(title: i.title, artist: i.artist, downloaded: available.contains(i.id),
                            playing: player.current?.id == i.id || (!player.isActive && session.phoneNowPlaying.songID == i.id))
                }
            }
        }
        .navigationTitle(entry.name)
        .onAppear {
            if manifest == nil { session.loadTracks(entry.id) }
            session.loadCovers([entry.id])
        }
        .confirmationDialog("Remove the download of “\(entry.name)”?", isPresented: $confirmRemove) {
            Button("Remove download", role: .destructive) {
                if player.playlistID == entry.id { player.stop() }
                storage.remove(playlistID: entry.id)
            }
        }
    }

    @ViewBuilder private var downloadTile: some View {
        if let m = manifest {
            let p = storage.progress(of: m)
            Tile(symbol: p.done == p.total ? "arrow.down.circle.fill" : "arrow.down.circle.dotted",
                 label: p.done == p.total ? "Downloaded" : "\(p.done)/\(p.total)", on: true) { confirmRemove = true }
        } else if session.requestedSyncs.contains(entry.id) {
            Tile(symbol: "arrow.down.circle.dotted", label: "Starting…", on: true) {}
        } else {
            Tile(symbol: "arrow.down.circle", label: "Download", on: false) {
                WKInterfaceDevice.current().play(.start)
                session.requestSync(entry.id)
            }
        }
    }

    private func play(shuffle: Bool = false, startAt: SongID? = nil) {
        if playHere, let m = manifest {
            player.play(m, startAt: startAt, shuffle: shuffle)
        } else {
            session.playOnPhone(entry.id, shuffle: shuffle, startAt: startAt)
        }
        WatchRouter.shared.page = .nowPlaying
    }
}

// MARK: - Storage

struct StorageView: View {
    @Environment(WatchStorage.self) private var storage
    @Environment(WatchPlayer.self) private var player
    @State private var confirmAll = false

    var body: some View {
        List {
            ForEach(storage.manifests) { m in
                let p = storage.progress(of: m)
                HStack(spacing: 8) {
                    PlaylistCover(id: m.id, hex: m.accentHex, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(m.name).font(.footnote).lineLimit(1)
                        Text("\(p.done) of \(p.total) songs").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        if player.playlistID == m.id { player.stop() }
                        storage.remove(playlistID: m.id)
                    } label: { Label("Remove", systemImage: "trash") }
                }
            }
            Section {
                Button("Remove all downloads", role: .destructive) { confirmAll = true }
            } footer: {
                Text(ByteCountFormatter.string(fromByteCount: storage.usedBytes, countStyle: .file) + " on this watch. Swipe a playlist to remove it.")
            }
        }
        .navigationTitle("Downloads")
        .confirmationDialog("Remove all downloaded music from this watch?", isPresented: $confirmAll) {
            Button("Remove all", role: .destructive) { player.stop(); storage.removeAll() }
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}


/// The system volume ring, placed beside the Digital Crown, tinted with the accent, and only visible
/// for a moment after the volume moves.
struct CrownVolume: View {
    @Environment(WatchSessionManager.self) private var session
    let local: Bool
    let tint: Color
    @State private var shownAt: Date?
    @State private var lastLocal: Float = AVAudioSession.sharedInstance().outputVolume

    private var level: Double { local ? Double(lastLocal) : (session.phoneVolume ?? Double(lastLocal)) }

    var body: some View {
        GeometryReader { geo in
            TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                let visible = shownAt.map { ctx.date.timeIntervalSince($0) < 1.6 } ?? false
                ZStack {
                    // Apple's control only listens to the crown; it stays invisible. What you see is our own bar.
                    SystemVolume(local: local, tint: tint)
                        .frame(width: 30, height: 30)
                        .opacity(0.011)
                        .id(local)      // switch between watch and iPhone volume
                        .position(x: geo.size.width - 17, y: geo.size.height * 0.30)
                    bar(height: geo.size.height * 0.42)
                        .position(x: geo.size.width - 12, y: geo.size.height * 0.42)
                        .opacity(visible ? 1 : 0)
                        .animation(.easeOut(duration: visible ? 0.12 : 0.4), value: visible)
                        .allowsHitTesting(false)
                }
            }
        }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { v in
            if abs(v - lastLocal) > 0.001 { lastLocal = v; if local { shownAt = Date() } }
        }
        .onChange(of: session.phoneVolumeChanged) { _, d in if !local, d != nil { shownAt = Date() } }
    }

    /// Slim accent-coloured bar beside the crown, speaker icon underneath; stays inside the screen.
    private func bar(height: CGFloat) -> some View {
        VStack(spacing: 5) {
            ZStack(alignment: .bottom) {
                Capsule().fill(.black.opacity(0.35))
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(tint)
                    .frame(height: max(6, height * CGFloat(min(1, max(0, level)))))
                    .animation(.easeOut(duration: 0.15), value: level)
            }
            .frame(width: 8, height: height)
            Image(systemName: level <= 0.01 ? "speaker.slash.fill" : level < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
        }
        .shadow(color: .black.opacity(0.4), radius: 3)
    }
}

/// WatchKit's volume control (the system ring, driven by the Digital Crown). `.companion` controls the
/// iPhone's volume, `.local` this watch's.
struct SystemVolume: WKInterfaceObjectRepresentable {
    let local: Bool
    let tint: Color
    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        let v = WKInterfaceVolumeControl(origin: local ? .local : .companion)
        v.setTintColor(UIColor(tint))
        return v
    }
    func updateWKInterfaceObject(_ v: WKInterfaceVolumeControl, context: Context) {
        v.setTintColor(UIColor(tint))
    }
}

/// Watch settings: what's stored, remove downloads, or reset the whole watch app.
struct WatchSettingsView: View {
    @Environment(WatchStorage.self) private var storage
    @Environment(WatchPlayer.self) private var player
    @Environment(WatchSessionManager.self) private var session
    @State private var confirmDownloads = false
    @State private var confirmReset = false
    @State private var done: String?

    var body: some View {
        List {
            Section {
                LabeledContent("Downloaded", value: "\(storage.downloadedSongCount) songs")
                LabeledContent("Space used", value: ByteCountFormatter.string(fromByteCount: storage.usedBytes, countStyle: .file))
                LabeledContent("iPhone", value: session.isReachable ? "Connected" : "Not nearby")
            }
            Section {
                if !storage.manifests.isEmpty {
                    NavigationLink("Manage downloads") { StorageView() }
                }
                Button("Remove all downloads", role: .destructive) { confirmDownloads = true }
                    .disabled(storage.usedBytes == 0 && storage.manifests.isEmpty)
            }
            Section {
                Button("Reset watch app", role: .destructive) { confirmReset = true }
            } footer: {
                Text("Removes every download and everything the watch remembers from your iPhone. Your iPhone library isn't touched.")
            }
            if let done { Text(done).font(.footnote).foregroundStyle(watchAccent).listRowBackground(Color.clear) }
            Text("Look and layout are set on your iPhone: Settings › Apple Watch › Customize.")
                .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
        }
        .navigationTitle("Settings")
        .confirmationDialog("Remove all downloaded music from this watch?", isPresented: $confirmDownloads) {
            Button("Remove all", role: .destructive) { player.stop(); storage.removeAll(); done = "Downloads removed" }
        }
        .confirmationDialog("Reset the watch app? Downloads and everything it remembers are removed.", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) {
                player.stop(); storage.removeAll(); session.resetCaches()
                WatchRouter.shared.page = .library
                done = "Watch app reset"
            }
        }
    }
}

// MARK: - Lyrics

/// Lyrics of what's playing (on the phone or on the watch), the sung line big and centred.
/// Lines fade out as they reach the top and bottom edges instead of being cut off.
struct WatchLyricsPage: View {
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchPlayer.self) private var player

    private var currentID: SongID? { player.current?.id ?? session.phoneNowPlaying.songID }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let s = NowState.current(session, player, likes: [], at: ctx.date)
            let lyr = session.lyrics.flatMap { $0.songID == currentID ? $0 : nil }
            ZStack {
                Backdrop(art: s.art, hex: s.accentHex, style: .blurredCover).ignoresSafeArea()
                Color.black.opacity(0.35).ignoresSafeArea()
                if !s.hasSong {
                    placeholder("Nothing playing")
                } else if let lyr, !lyr.lines.isEmpty {
                    synced(lyr, time: s.elapsed)
                } else if let lyr, !lyr.plain.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(lyr.plain.enumerated()), id: \.offset) { _, line in Text(line).font(.system(size: 16, weight: .semibold)) }
                        }
                        .padding(.vertical, 40).padding(.horizontal, 4)
                    }
                    .mask(edgeFade)
                } else {
                    placeholder(lyr == nil ? "Looking for lyrics…" : "No lyrics for this song")
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { if let id = currentID { session.needLyrics(for: id) } }
        .onChange(of: currentID) { _, id in if let id { session.needLyrics(for: id) } }
    }

    private func synced(_ lyr: LyricsSnapshot, time: Double) -> some View {
        let active = lyr.activeIndex(at: time) ?? -1
        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    Color.clear.frame(height: 70)
                    ForEach(Array(lyr.lines.enumerated()), id: \.offset) { i, line in
                        Text(line.text.isEmpty ? "♪" : line.text)
                            .font(.system(size: i == active ? 19 : 16, weight: .bold))
                            .foregroundStyle(.white.opacity(i == active ? 1 : (i < active ? 0.35 : 0.5)))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                    Color.clear.frame(height: 90)
                }
                .padding(.horizontal, 4)
            }
            .mask(edgeFade)
            .onChange(of: active) { _, i in withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(max(0, i), anchor: .center) } }
            .onAppear { proxy.scrollTo(max(0, active), anchor: .center) }
        }
    }

    /// Fully visible in the middle, fading to nothing at the top and bottom edges.
    private var edgeFade: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.22),
                               .init(color: .black, location: 0.78), .init(color: .clear, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }

    private func placeholder(_ text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "quote.bubble").font(.title2).foregroundStyle(.secondary)
            Text(text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}
