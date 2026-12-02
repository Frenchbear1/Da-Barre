import SwiftUI
import PulseKit

/// Free tab: background sounds made on your phone, plus free, ad-free music by genre.
struct FreeView: View {
    @Environment(PlayerEngine.self) private var player
    @Environment(UIState.self) private var ui
    @AppStorage("free.genre") private var genreRaw = FreeGenre.chill.rawValue
    @State private var query = ""
    @State private var songs: [FreeTrack] = []
    @State private var albums: [FreeAlbum] = []
    @State private var loading = false
    @State private var preparing: String?
    @State private var startingSong: String?

    private var genre: FreeGenre { FreeGenre(rawValue: genreRaw) ?? .chill }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                soundsShelf
                musicSection
                if !albums.isEmpty { albumsShelf }
                Text("Music from ccMixter, Jamendo and the Internet Archive, shared under Creative Commons. No ads, nothing to sign up for. Sounds are made on your iPhone and work offline.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 30)
            }
            .padding(.top, 8)
        }
        .navigationTitle("Free")
        .searchable(text: $query, prompt: "Search free music")
        .onSubmit(of: .search) { Task { await load() } }
        .onChange(of: query) { _, q in if q.isEmpty { Task { await load() } } }
        .task(id: genreRaw) { await load() }
        .refreshable { await load() }
    }

    // MARK: Sounds

    private var soundsShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Background sounds").font(.title3.bold())
                Spacer()
                Text("\(AmbientSound.all.count)").font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: [GridItem(.fixed(150), spacing: 14), GridItem(.fixed(150), spacing: 14)], spacing: 14) {
                    ForEach(AmbientSound.all) { s in soundTile(s) }
                }
                .padding(.horizontal)
            }
            .frame(height: 314)
        }
    }

    private func soundTile(_ s: AmbientSound) -> some View {
        let playing = player.currentSongID == "snd-" + s.id
        return Button {
            guard preparing == nil else { return }
            if playing { player.togglePlayPause(); return }
            preparing = s.id
            Task {
                do { try await FreePlayback.play(s) } catch { ui.toast = "Couldn't make “\(s.name)”" }
                preparing = nil
            }
        } label: {
            ZStack(alignment: .bottomLeading) {
                Image(uiImage: SoundArtCache.image(s)).resizable().scaledToFill()
                LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
                if preparing == s.id {
                    VStack(spacing: 6) { ProgressView(); Text("Making it…").font(.caption2.weight(.semibold)) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.35))
                } else if playing {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 34)).symbolRenderingMode(.hierarchical)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8)
                }
            }
            .frame(width: 150, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(playing ? Color.white.opacity(0.9) : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(s.name), \(s.blurb)")
        .contextMenu { Text(s.blurb) }
    }

    // MARK: Music

    private var musicSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(query.isEmpty ? "Free music" : "Results for “\(query)”").font(.title3.bold()).padding(.horizontal)
            if query.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(FreeGenre.allCases) { g in
                            Button { genreRaw = g.rawValue } label: {
                                Text(g.label).font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(g == genre ? AnyShapeStyle(.tint) : AnyShapeStyle(.white.opacity(0.1)), in: Capsule())
                                    .foregroundStyle(g == genre ? .black : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            }
            if loading && songs.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(30)
            } else if songs.isEmpty {
                ContentUnavailableView("Nothing found", systemImage: "music.note", description: Text("Try another genre, or check your connection."))
            } else {
                HStack(spacing: 10) {
                    Button { Task { await FreePlayback.play(songs, at: 0, label: label) } } label: {
                        Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                    Button { Task { let s = songs.shuffled(); await FreePlayback.play(s, at: 0, label: label) } } label: {
                        Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                }
                .controlSize(.large).padding(.horizontal)
                LazyVStack(spacing: 0) {
                    ForEach(Array(songs.prefix(40).enumerated()), id: \.element.id) { i, t in songRow(t, i) }
                }
            }
        }
    }

    private var label: String { query.isEmpty ? "Free · \(genre.label)" : "Free · \(query)" }

    private func songRow(_ t: FreeTrack, _ i: Int) -> some View {
        let id = FreePlayback.songID(t.id)
        let current = player.currentSongID == id
        return Button {
            startingSong = t.id
            Task { await FreePlayback.play(songs, at: i, label: label); startingSong = nil }
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: t.cover).frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(.body.weight(.medium)).lineLimit(1).foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    Text([t.artist, t.license].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                if startingSong == t.id || (current && player.isBuffering) { ProgressView() }
                else if t.duration > 0 { Text(Self.time(t.duration)).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
            }
            .padding(.horizontal).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Albums

    private var albumsShelf: some View {
        Shelf(title: query.isEmpty ? "\(genre.label) albums" : "Albums") {
            ForEach(albums) { a in
                NavigationLink { FreeAlbumView(album: a) } label: {
                    Card(title: a.title, subtitle: a.artist) { CoverImage(url: a.cover) }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func load() async {
        loading = true
        let g: FreeGenre? = query.isEmpty ? genre : nil
        async let s = FreeMusic.songs(genre: g, query: query)
        async let a = FreeMusic.albums(genre: g, query: query)
        songs = await s
        albums = await a
        loading = false
    }

    static func time(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

struct FreeAlbumView: View {
    let album: FreeAlbum
    @Environment(PlayerEngine.self) private var player
    @State private var tracks: [FreeTrack] = []
    @State private var loading = true

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    CoverImage(url: album.cover).frame(width: 200, height: 200).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    Text(album.title).font(.title2.bold()).multilineTextAlignment(.center)
                    Text(album.artist).foregroundStyle(.secondary)
                    HStack {
                        Button { Task { await FreePlayback.play(tracks, at: 0, label: album.title) } } label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                        Button { Task { await FreePlayback.play(tracks.shuffled(), at: 0, label: album.title) } } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                    }
                    .controlSize(.large).disabled(tracks.isEmpty)
                }
                .frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            if loading { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                Button { Task { await FreePlayback.play(tracks, at: i, label: album.title) } } label: {
                    HStack {
                        Text("\(i + 1)").font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 22)
                        VStack(alignment: .leading) {
                            Text(t.title).lineLimit(1)
                                .foregroundStyle(player.currentSongID == FreePlayback.songID(t.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                            Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if t.duration > 0 { Text(FreeView.time(t.duration)).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle(album.title).navigationBarTitleDisplayMode(.inline)
        .task { tracks = await FreeMusic.tracks(of: album); loading = false }
    }
}

/// Remote cover with a neutral placeholder.
struct CoverImage: View {
    let url: URL?
    var body: some View {
        AsyncImage(url: url) { phase in
            if let img = phase.image { img.resizable().scaledToFill() }
            else { ZStack { LinearGradient(colors: [Color(white: 0.25), Color(white: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing); Image(systemName: "music.note").foregroundStyle(.secondary) } }
        }
    }
}

@MainActor
enum SoundArtCache {
    private static var images: [String: UIImage] = [:]
    static func image(_ s: AmbientSound) -> UIImage {
        if let i = images[s.id] { return i }
        let i = SoundArt.image(s, size: 300); images[s.id] = i; return i
    }
}
