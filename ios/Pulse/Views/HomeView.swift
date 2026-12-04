import SwiftUI
import PulseKit

/// Home: same shelves as the web app (views.js home()): Jump back in, Your library,
/// Recently added, Your top artists, plus quick tiles for Liked / Recently Played / On Repeat.
struct HomeView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerEngine.self) private var player
    @Environment(UIState.self) private var ui
    @State private var showImporter = false

    var body: some View {
        ScrollView {
            if library.isLoaded && library.db.songs.isEmpty {
                EmptyLibraryView(showImporter: $showImporter).padding(.top, 60)
            } else {
                VStack(alignment: .leading, spacing: 26) {
                    quickTiles
                    if player.currentSongID != nil, let src = player.queue.source, let route = Route.source(src) {
                        PlayingFromCard(source: src, route: route).padding(.horizontal)
                    }
                    if !pickBackUp.isEmpty { pickBackUpShelf }
                    if !library.db.rootItems.isEmpty {
                        Shelf(title: "Your library", seeAll: nil) {
                            ForEach(recentItems, id: \.self) { item in
                                NavigationLink(value: item.isFolder ? Route.folder(item.rawID) : Route.playlist(item.rawID)) {
                                    Card(title: library.db.name(of: item), subtitle: item.isFolder ? "Folder" : "\(library.db.songIDs(in: item).count) songs") {
                                        LibraryItemArtwork(item: item, radius: 14)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    Shelf(title: "Recently added", seeAll: .albums) {
                        ForEach(library.recentlyAddedAlbums) { album in
                            NavigationLink(value: Route.album(album.id)) {
                                Card(title: album.name, subtitle: album.artist) { ArtworkView(key: album.artworkKey, radius: 14) }
                            }.buttonStyle(.plain)
                        }
                    }
                    if !topArtists.isEmpty {
                        Shelf(title: "Your top artists", seeAll: .artists) {
                            ForEach(topArtists) { artist in
                                NavigationLink(value: Route.artist(artist.id)) {
                                    Card(title: artist.name, subtitle: "Artist", width: 130, circle: true) {
                                        ArtworkView(key: artist.artworkKey, radius: 65, placeholderSymbol: "music.mic")
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.vertical)
            }
        }
        .tabTitle(greeting)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { player.play(Array(library.db.songs.keys), from: .allSongs, shuffle: true) } label: {
                    Image(systemName: "shuffle")
                }
                .accessibilityLabel("Shuffle all songs")
                .disabled(library.db.songs.isEmpty)
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { for u in urls { await library.addFolder(u) } } }
        }
    }

    private var quickTiles: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            tile("Liked Songs", "heart.fill", .liked, count: library.likedSongIDs.count)
            tile("Recently Played", "clock.fill", .recent, count: library.recentlyPlayedIDs.count)
            tile("On Repeat", "repeat", .mostPlayed, count: nil)
            tile("All Songs", "music.note", .songs, count: library.db.songs.count)
        }
        .padding(.horizontal)
    }

    private func tile(_ title: String, _ symbol: String, _ route: Route, count: Int?) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.headline).foregroundStyle(.tint).frame(width: 36, height: 36)
                    .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if let count { Text("\(count)").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .padding(8).glass(radius: 14)
        }
        .buttonStyle(.plain)
    }

    /// Songs you played lately (not the one playing now), most recent first.
    private var pickBackUp: [Song] {
        Array(library.recentlyPlayedIDs.lazy.filter { $0 != player.currentSongID }.compactMap { library.song($0) }.prefix(12))
    }

    /// Songs, not collections: compact rows of art + title in a two-row strip, so they never look like playlists.
    private var pickBackUpShelf: some View {
        let songs = pickBackUp
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Pick back up").font(.title3.bold())
                Spacer()
                NavigationLink(value: Route.recent) { Text("History").font(.subheadline.weight(.semibold)) }
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: [GridItem(.fixed(56), spacing: 8), GridItem(.fixed(56), spacing: 8)], spacing: 10) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { i, song in
                        Button { player.play(songs.map(\.id), startingAt: i, from: PlaybackSource(kind: .recent, label: "Recently played"), shuffle: false) } label: {
                            HStack(spacing: 10) {
                                ArtworkView(key: song.artworkKey, radius: 7).frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "play.fill").font(.caption2).foregroundStyle(.tint)
                                    .frame(width: 24, height: 24).background(Circle().fill(.tint.opacity(0.14)))
                            }
                            .padding(.leading, 6).padding(.trailing, 10)
                            .frame(width: 250, height: 56)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.06)))
                            .overlay(alignment: .leading) { Capsule().fill(.tint).frame(width: 3, height: 26).offset(x: -1.5) }
                        }
                        .buttonStyle(.plain)
                        .contextMenu { TrackMenu(song: song) }
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private var recentItems: [LibraryItemID] {
        let recent = library.db.recentItems
        let rest = library.db.flattenedPlaylists().map { LibraryItemID.playlist($0.playlist.id) }.filter { !recent.contains($0) }
        return Array((recent + rest).prefix(14))
    }

    private var topArtists: [LibraryIndex.Artist] {
        var counts: [String: Int] = [:]
        for (id, n) in library.db.playCounts {
            guard let s = library.song(id) else { continue }
            counts[TextNormalizer.norm(s.primaryArtist), default: 0] += n
        }
        return counts.sorted { $0.value > $1.value }.prefix(12).compactMap { library.index.artist($0.key) }
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        return h < 5 ? "Late night" : h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening"
    }
}

/// First-run state: explain the two ways music gets into Pulse.
struct EmptyLibraryView: View {
    @Binding var showImporter: Bool
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform").font(.system(size: 52, weight: .semibold)).foregroundStyle(.tint)
                .symbolEffect(.variableColor.iterative.reversing)
            Text("Your music, your files").font(.title2.bold())
            Text("Add a folder from the Files app (iCloud Drive, On My iPhone, a USB drive…), or drop songs into **On My iPhone › Pulse** in Files.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 30)
            Button { showImporter = true } label: { Label("Add a music folder", systemImage: "folder.badge.plus") }
                .buttonStyle(PillButtonStyle(prominent: true))
        }
        .frame(maxWidth: .infinity)
    }
}


/// What's playing now and where it's from, with a way back to that playlist / folder / album.
private struct PlayingFromCard: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerEngine.self) private var player
    @Environment(UIState.self) private var ui
    let source: PlaybackSource
    let route: Route

    var body: some View {
        Button { ui.push(route) } label: {
            HStack(spacing: 14) {
                art.frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: source.kind == .mix ? "dial.medium.fill" : "waveform")
                            .symbolEffect(.variableColor.iterative, isActive: player.isPlaying && source.kind != .mix)
                        Text(source.kind == .mix ? "MIXING" : "PLAYING FROM").tracking(0.8)
                    }
                    .font(.caption2.weight(.bold)).foregroundStyle(.tint)
                    Text(title).font(.headline).lineLimit(1)
                    if let s = player.currentSongID.flatMap({ library.song($0) }) {
                        Text("\(s.title) · \(s.displayArtist)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(10)
            .glass(radius: 18)
        }
        .buttonStyle(.plain)
    }

    private var title: String {
        source.kind == .mix && source.label.hasPrefix("Mix · ") ? String(source.label.dropFirst(6)) : source.label
    }

    @ViewBuilder private var art: some View {
        switch route {
        case .playlist(let id): LibraryItemArtwork(item: .playlist(id), radius: 12)
        case .folder(let id): LibraryItemArtwork(item: .folder(id), radius: 12)
        case .album(let id): ArtworkView(key: library.index.album(id)?.artworkKey, radius: 12)
        case .artist(let id): ArtworkView(key: library.index.artist(id)?.artworkKey, radius: 32, placeholderSymbol: "music.mic")
        default: ArtworkView(key: player.currentSongID.flatMap { library.song($0)?.artworkKey }, radius: 12)
        }
    }
}
