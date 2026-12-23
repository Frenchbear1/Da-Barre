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
    /// Watches the key itself, so one that arrives from your account (or is pasted in Settings) shows sounds right away.
    @AppStorage(Freesound.keyDefaultsKey) private var storedKey = ""
    @AppStorage(Freesound.showDefaultsKey) private var showFreesound = true
    @AppStorage("sounds.tab") private var tabRaw = Tab.sounds.rawValue
    private var hasKey: Bool { _ = storedKey; return Freesound.hasKey }

    /// Tabs across the top: sleep & focus sounds, music, sound effects, your downloads.
    enum Tab: String, CaseIterable, Identifiable {
        case sounds, music, effects, downloads
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }
    private var tab: Tab { Tab(rawValue: tabRaw) ?? .sounds }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                switch tab {
                case .sounds:
                    noiseSection
                    freesound { grid("Sleep & focus", SoundCategory.all) }
                case .music:
                    freesound { grid("Music by style", SoundCategory.music) }
                case .effects:
                    freesound { grid("Sound effects", SoundCategory.effects) }
                case .downloads:
                    if store.downloaded.isEmpty {
                        ContentUnavailableView("No downloads yet", systemImage: "arrow.down.circle",
                                               description: Text("Tap the download button next to any sound to keep it on this device."))
                    } else { downloadedSection }
                }
                Text(showFreesound ? "From Freesound.org: only sounds and music released as Creative Commons 0 (public domain). Noise is made live on your iPhone and needs no internet."
                                   : "Freesound is turned off (Settings › Sounds & song info). Noise is made live on your iPhone and needs no internet.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 30)
            }
            .padding(.top, 8)
            .animation(.snappy(duration: 0.2), value: tabRaw)
        }
        .safeAreaInset(edge: .top, spacing: 0) { tabsRow }
        .tabTitle("Sounds")
        .searchable(text: $query, prompt: "Search all of Freesound")
        .onSubmit(of: .search) { if showFreesound, hasKey, !query.trimmingCharacters(in: .whitespaces).isEmpty { searched = query } }
        .navigationDestination(item: $searched) { q in SoundSearchView(query: q) }
    }

    @ViewBuilder private func freesound<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if showFreesound {
            if hasKey { content() } else { FreesoundKeyCard { storedKey = UserDefaults.standard.string(forKey: Freesound.keyDefaultsKey) ?? "" } }
        }
    }

    private var tabsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Tab.allCases) { t in
                    Button { withAnimation(.snappy(duration: 0.2)) { tabRaw = t.rawValue } } label: {
                        Text(t == .downloads && !store.downloaded.isEmpty ? "Downloads \(store.downloaded.count)" : t.label)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(t == tab ? AnyShapeStyle(.tint) : AnyShapeStyle(.white.opacity(0.1)), in: Capsule())
                            .foregroundStyle(t == tab ? AnyShapeStyle(Color.black) : AnyShapeStyle(.primary))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal).padding(.vertical, 6)
        }
    }

    // MARK: Noise

    private var noiseSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Built in").font(.title3.bold()).padding(.horizontal)
            Text("Real recordings and noise that play instantly, even offline.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 12) {
                ForEach(NoiseGenerator.Kind.allCases) { k in
                    Button { noise.toggle(k) } label: {
                        ZStack(alignment: .bottomLeading) {
                            LinearGradient(colors: [Color(uiColor: UIColor(hex: k.colors.0)), Color(uiColor: UIColor(hex: k.colors.1))],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                            VStack(alignment: .leading, spacing: 2) {
                                Image(systemName: noise.playing == k ? "pause.fill" : k.symbol).font(.title3.weight(.bold))
                                Spacer()
                                Text(k.title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                                Text(k.subtitle).font(.caption.weight(.semibold)).opacity(0.8).lineLimit(1)
                            }
                            .foregroundStyle(.white).padding(12)
                        }
                        .frame(height: 100).frame(maxWidth: .infinity)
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
                        let cat = (SoundCategory.all + SoundCategory.music + SoundCategory.effects).first { $0.id == saved.category } ?? .search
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

    private func grid(_ title: String, _ cats: [SoundCategory]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.bold()).padding(.horizontal)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(cats) { c in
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
    /// Search filters (SoundSearchView); categories use their own.
    var minSeconds: Int? = nil
    var maxSeconds: Int? = nil
    var sort: String? = nil
    var tags: [String]? = nil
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
                    .id(page)   // still on screen after a page loads: load the next one too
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
            let got = try await Freesound.search(query, page: p, minSeconds: minSeconds ?? (category.id == "search" ? 5 : category.minSeconds),
                                                 maxSeconds: maxSeconds,
                                                 sort: sort ?? (category.id == "search" ? "score" : "downloads_desc"), tags: tags ?? category.tags)
            let seen = Set(sounds.map(\.id))
            sounds += got.filter { !seen.contains($0.id) }
            page = p
            more = got.count >= 20
            state = .done
        } catch Freesound.Failure.badKey {
            state = .failed("Freesound didn't accept the API key. Check it in Settings > Sounds."); more = false
        } catch Freesound.Failure.busy {
            state = .failed("Freesound says this key has made too many requests for now. Try again in a little while."); more = false
        } catch Freesound.Failure.server(let code) {
            state = .failed("Freesound answered with an error (\(code)). Try again in a moment."); more = false
        } catch Freesound.Failure.noKey {
            state = .failed("Add your Freesound key in Settings > Sounds."); more = false
        } catch {
            state = .failed("Check your internet connection."); more = false
        }
    }

    static func time(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

/// Search all of Freesound (public domain), with filters for kind, length and order.
struct SoundSearchView: View {
    let query: String
    @State private var kind = "all"
    @State private var length = "any"
    @State private var sort = "score"

    private var tags: [String] { kind == "music" ? ["music"] : kind == "loops" ? ["loop"] : [] }
    private var range: (Int, Int?) {
        switch length {
        case "short": return (0, 30)
        case "medium": return (30, 180)
        case "long": return (180, 900)
        case "verylong": return (900, nil)
        default: return (1, nil)
        }
    }

    var body: some View {
        SoundResultsView(category: .search, query: query, title: "“\(query)”", minSeconds: range.0, maxSeconds: range.1, sort: sort, tags: tags)
            .id("\(kind)|\(length)|\(sort)")
            .safeAreaInset(edge: .top, spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filter("Kind", $kind, [("all", "Everything"), ("music", "Music"), ("loops", "Loops")])
                        filter("Length", $length, [("any", "Any length"), ("short", "Under 30 s"), ("medium", "30 s – 3 min"), ("long", "3 – 15 min"), ("verylong", "Over 15 min")])
                        filter("Order", $sort, [("score", "Best match"), ("downloads_desc", "Most downloaded"), ("rating_desc", "Top rated"), ("created_desc", "Newest"), ("duration_desc", "Longest")])
                    }
                    .padding(.horizontal).padding(.vertical, 6)
                }
                .background(.bar)
            }
    }

    private func filter(_ title: String, _ value: Binding<String>, _ options: [(String, String)]) -> some View {
        Menu {
            Picker(title, selection: value) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }
        } label: {
            HStack(spacing: 4) {
                Text(options.first { $0.0 == value.wrappedValue }?.1 ?? title)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.white.opacity(0.1), in: Capsule())
        }
    }
}

/// Shown until there's a Freesound API key. Best done on a computer (the setup page), but it can
/// all be done right here with the step-by-step guide.
struct FreesoundKeyCard: View {
    var onSave: () -> Void
    @State private var guide = false

    static let setupURL = URL(string: "https://frenchbear1.github.io/Da-Barre/get/#sounds")!

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Set up Sounds", systemImage: "waveform.badge.plus").font(.headline)
            Text("Rain, ocean, campfire and hundreds more free sounds come from Freesound.org. Each listener gets their own free key (about 5 minutes). It's easiest on your computer.")
                .font(.subheadline).foregroundStyle(.secondary)
            Link(destination: Self.setupURL) {
                Label("Open the setup page", systemImage: "desktopcomputer").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button { guide = true } label: {
                Label("Set it up on this iPhone instead", systemImage: "iphone").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .padding()
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal)
        .sheet(isPresented: $guide, onDismiss: onSave) { FreesoundSetupSheet() }
    }
}

/// Step by step, with links and copy buttons for every field of Freesound's form.
struct FreesoundSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(UIState.self) private var ui
    @State private var key = ""
    @State private var copied: String?

    static let fields: [(String, String)] = [
        ("Name", "Da Barre"),
        ("URL", "https://frenchbear1.github.io/Da-Barre/get/"),
        ("Callback URL", "https://freesound.org/home/app_permissions/permission_granted/"),
        ("Description", "Personal use in the Da Barre music player: I search Freesound for Creative Commons 0 (public domain) sleep and focus sounds like rain, ocean waves and campfires, and stream or save them for my own listening. Search only, no uploads."),
    ]

    var body: some View {
        NavigationStack {
            List {
                step(1, "Make a free Freesound account") {
                    Text("Sign up, then tap the link in the email Freesound sends you.").foregroundStyle(.secondary)
                    HStack {
                        Link("Sign up", destination: URL(string: "https://freesound.org/home/register/")!)
                        Text("·").foregroundStyle(.secondary)
                        Link("Sign in", destination: URL(string: "https://freesound.org/home/login/")!)
                    }
                    .font(.subheadline.weight(.semibold))
                }
                step(2, "Open the API key form") {
                    Link("freesound.org/apiv2/apply", destination: URL(string: "https://freesound.org/apiv2/apply/")!)
                        .font(.subheadline.weight(.semibold))
                    Text("Scroll to **Create new API credentials**.").foregroundStyle(.secondary)
                }
                step(3, "Fill in the form") {
                    ForEach(Self.fields, id: \.0) { f in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(f.0.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                            HStack(alignment: .top) {
                                Text(f.1).font(.callout.monospaced()).textSelection(.enabled)
                                Spacer(minLength: 6)
                                Button(copied == f.0 ? "Copied" : "Copy") {
                                    UIPasteboard.general.string = f.1
                                    copied = f.0
                                }
                                .buttonStyle(.borderedProminent).controlSize(.small)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                step(4, "Accept and request") {
                    Text("Tick **Check this box to accept the terms of use of the Freesound API**, then tap **Request new access credentials**.").foregroundStyle(.secondary)
                }
                step(5, "Copy your key") {
                    Text("Your new line appears in the table at the top of the page. Copy the long code under **Client secret/Api key**, not the shorter Client id.").foregroundStyle(.secondary)
                }
                step(6, "Paste it here") {
                    HStack {
                        SecureField("Freesound key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Paste") { key = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
                            .buttonStyle(.bordered)
                    }
                    Button {
                        UserDefaults.standard.set(key.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Freesound.keyDefaultsKey)
                        ui.toast = "Freesound connected"
                        dismiss()
                    } label: { Text("Save key").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .disabled(key.trimmingCharacters(in: .whitespaces).count < 20)
                }
            }
            .navigationTitle("Set up Sounds")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    private func step<C: View>(_ n: Int, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) { content() }.font(.subheadline)
        } header: {
            HStack(spacing: 8) {
                Text("\(n)").font(.caption.bold()).frame(width: 22, height: 22).background(.tint.opacity(0.3), in: Circle())
                Text(title).font(.headline).textCase(nil).foregroundStyle(.primary)
            }
        }
    }
}
