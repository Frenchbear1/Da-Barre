import SwiftUI
import PulseKit

/// Sounds tab: white/pink/brown noise made live, and public-domain (CC0) sounds from Freesound
/// that you can stream or download.
struct SoundsView: View {
    @Environment(PlayerEngine.self) private var player
    @State private var noise = NoiseGenerator.shared
    @State private var store = SoundStore.shared
    @State private var query = ""
    @State private var searched: String?
    @State private var hasKey = Freesound.hasKey

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                noiseSection
                if !store.downloaded.isEmpty { downloadedSection }
                if hasKey { categoriesSection } else { FreesoundKeyCard { hasKey = Freesound.hasKey } }
                Text("Sounds from Freesound.org, only ones released as Creative Commons 0 (public domain). Noise is made live on your iPhone and needs no internet.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 30)
            }
            .padding(.top, 8)
        }
        .navigationTitle("Sounds")
        .searchable(text: $query, prompt: "Search Freesound")
        .onSubmit(of: .search) { if !query.trimmingCharacters(in: .whitespaces).isEmpty { searched = query } }
        .navigationDestination(item: $searched) { q in SoundResultsView(category: .search, query: q, title: "“\(q)”") }
        .onAppear { hasKey = Freesound.hasKey }
    }

    // MARK: Noise

    private var noiseSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Noise").font(.title3.bold()).padding(.horizontal)
            HStack(spacing: 12) {
                ForEach(NoiseGenerator.Kind.allCases) { k in
                    Button { noise.toggle(k) } label: {
                        ZStack(alignment: .bottomLeading) {
                            LinearGradient(colors: [Color(uiColor: UIColor(hex: k.colors.0)), Color(uiColor: UIColor(hex: k.colors.1))],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                            VStack(alignment: .leading, spacing: 2) {
                                Image(systemName: noise.playing == k ? "pause.fill" : "waveform").font(.title3.weight(.bold))
                                Spacer()
                                Text(k.rawValue.capitalized).font(.headline)
                                Text("noise").font(.caption.weight(.semibold)).opacity(0.8)
                            }
                            .foregroundStyle(.white).padding(12)
                        }
                        .frame(height: 110).frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(noise.playing == k ? 0.9 : 0), lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(k.name)
                    .accessibilityHint(k.blurb)
                }
            }
            .padding(.horizontal)
            if let k = noise.playing {
                VStack(alignment: .leading, spacing: 8) {
                    Text(k.blurb).font(.footnote).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                        Slider(value: Binding(get: { Double(noise.volume) }, set: { noise.volume = Float($0) }), in: 0...1)
                        Menu {
                            Button("Keep playing") { noise.setTimer(minutes: nil) }
                            ForEach([15, 30, 45, 60, 90, 120, 240, 480], id: \.self) { m in
                                Button(m < 60 ? "\(m) minutes" : "\(m / 60) hour\(m >= 120 ? "s" : "")") { noise.setTimer(minutes: m) }
                            }
                        } label: {
                            Label(noise.stopAt.map { "Stops \($0.formatted(date: .omitted, time: .shortened))" } ?? "Timer", systemImage: "moon.zzz.fill")
                                .font(.footnote.weight(.semibold))
                        }
                    }
                }
                .padding(.horizontal)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: noise.playing)
    }

    // MARK: Downloaded

    private var downloadedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Downloaded").font(.title3.bold())
                Spacer()
                Text("\(store.downloaded.count)").font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(store.downloaded) { saved in
                        let cat = SoundCategory.all.first { $0.id == saved.category } ?? .search
                        Button { store.play(saved.sound, category: cat) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .topTrailing) {
                                    Image(uiImage: SoundArt.image(symbol: cat.symbol, name: cat.name, colors: cat.colors, size: 260))
                                        .resizable().frame(width: 130, height: 130)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    if player.currentSongID == SoundStore.songID(saved.sound) {
                                        Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "pause.fill")
                                            .font(.caption.bold()).padding(6).background(.black.opacity(0.45), in: Circle()).padding(6)
                                    }
                                }
                                Text(saved.sound.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(SoundResultsView.time(saved.sound.duration)).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(width: 130, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { store.remove(saved.sound) } label: { Label("Remove download", systemImage: "trash") }
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    // MARK: Categories

    private var categoriesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sleep & focus sounds").font(.title3.bold()).padding(.horizontal)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(SoundCategory.all) { c in
                    NavigationLink { SoundResultsView(category: c, query: c.query, title: c.name) } label: {
                        Image(uiImage: SoundArt.image(symbol: c.symbol, name: c.name, colors: c.colors, size: 320))
                            .resizable().aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }
}

/// Freesound results for a category or a search.
struct SoundResultsView: View {
    let category: SoundCategory
    let query: String
    let title: String
    @Environment(PlayerEngine.self) private var player
    @State private var store = SoundStore.shared
    @State private var sounds: [FreesoundSound] = []
    @State private var state: LoadState = .loading
    @State private var page = 1
    @State private var more = true

    enum LoadState { case loading, done, failed(String) }

    var body: some View {
        List {
            switch state {
            case .loading where sounds.isEmpty:
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            case .failed(let msg):
                ContentUnavailableView("Couldn't load sounds", systemImage: "wifi.exclamationmark", description: Text(msg))
                    .listRowBackground(Color.clear)
            default:
                if sounds.isEmpty {
                    ContentUnavailableView("Nothing found", systemImage: "waveform", description: Text("Try another search."))
                        .listRowBackground(Color.clear)
                }
            }
            ForEach(sounds) { s in row(s).listRowBackground(Color.clear) }
            if more && !sounds.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                    .task { await load(page + 1) }
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { if sounds.isEmpty { await load(1) } }
    }

    private func row(_ s: FreesoundSound) -> some View {
        let current = player.currentSongID == SoundStore.songID(s)
        return HStack(spacing: 12) {
            Button { store.play(s, category: category) } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Image(uiImage: SoundArt.image(symbol: category.symbol, name: "", colors: category.colors, size: 120))
                            .resizable().frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        if current && player.isBuffering { ProgressView().tint(.white) }
                        else if current { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").foregroundStyle(.white) }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.displayName).font(.body.weight(.medium)).lineLimit(2)
                            .foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        Text([Self.time(s.duration), s.user, "CC0"].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                if store.isDownloaded(s) { store.remove(s) } else { Task { await store.download(s, category: category) } }
            } label: {
                Group {
                    if store.downloading.contains(s.id) { ProgressView() }
                    else { Image(systemName: store.isDownloaded(s) ? "checkmark.circle.fill" : "arrow.down.circle") }
                }
                .font(.title2).frame(width: 36, height: 36)
                .foregroundStyle(store.isDownloaded(s) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(store.isDownloaded(s) ? "Remove download" : "Download")
        }
    }

    private func load(_ p: Int) async {
        if p == 1 { state = .loading }
        do {
            let got = try await Freesound.search(query, page: p, minSeconds: category.id == "search" ? 5 : 30,
                                                 sort: category.id == "search" ? "score" : "downloads_desc")
            let seen = Set(sounds.map(\.id))
            sounds += got.filter { !seen.contains($0.id) }
            page = p
            more = got.count >= 20
            state = .done
        } catch Freesound.Failure.badKey {
            state = .failed("Freesound didn't accept the API key. Check it in Settings > Sounds."); more = false
        } catch {
            state = .failed("Check your internet connection."); more = false
        }
    }

    static func time(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

/// Shown until there's a Freesound API key.
struct FreesoundKeyCard: View {
    var onSave: () -> Void
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Connect Freesound", systemImage: "waveform.badge.plus").font(.headline)
            Text("Rain, ocean, campfire and hundreds more free sounds come from Freesound.org. It needs a free API key: sign in at Freesound, open the link below, and paste the key here.")
                .font(.subheadline).foregroundStyle(.secondary)
            Link("Get a free API key", destination: URL(string: "https://freesound.org/apiv2/apply/")!)
                .font(.subheadline.weight(.semibold))
            HStack {
                SecureField("Paste your key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(10).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                Button("Save") {
                    UserDefaults.standard.set(key.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Freesound.keyDefaultsKey)
                    onSave()
                }
                .buttonStyle(.borderedProminent).disabled(key.trimmingCharacters(in: .whitespaces).count < 10)
            }
        }
        .padding()
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal)
    }
}
