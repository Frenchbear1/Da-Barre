import SwiftUI
import UniformTypeIdentifiers
import PulseKit

/// Settings: library folders, appearance (Theme Studio presets), playback, Live Activity,
/// Apple Watch, backup import, about.
struct SettingsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(AppServices.self) private var services
    @Environment(UIState.self) private var ui
    /// One .fileImporter for all three uses: SwiftUI only honours one fileImporter per view.
    @State private var importer: Importer?
    @State private var lastImporter: Importer = .folder
    @State private var showSound = false
    @AppStorage("spotify.streams") private var spotifyStreams = 0
    @State private var spotifyResult: SpotifyDataImporter.Result?
    @State private var showSpotifyResult = false
    /// Car stereos play a little behind the phone; CarPlay lyrics are shown this much later.
    @AppStorage("carplay.lyricsDelay") private var carLyricsDelay: Double = 0
    /// Lyrics widget (Home Screen, StandBy, CarPlay Dashboard): its own timing, separate from the CarPlay Lyrics screen.
    @AppStorage("lyrics.widgetDelay") private var widgetLyricsDelay: Double = 0
    @AppStorage("carplay.layout") private var carLayout: String = "list"
    @AppStorage("carplay.folders") private var carFolders: String = "rows"
    @AppStorage("carplay.autoplay") private var carAutoplay = true
    @AppStorage(Freesound.keyDefaultsKey) private var freesoundKey = ""
    @AppStorage(Freesound.showDefaultsKey) private var showFreesound = true
    @State private var fsTest: String?
    @State private var mbProgress: (Int, Int)?
    @State private var showFreesoundGuide = false
    @AppStorage(CarPlayLyrics.styleKey) private var carLyricsStyle: String = CarPlayLyrics.Style.focused.rawValue

    enum Importer {
        case folder, songs, backup, spotify
        var types: [UTType] {
            switch self {
            case .spotify: [.zip, .folder, .json]
            case .folder: [.folder]
            case .songs: [.audio]
            case .backup: [.json]
            }
        }
    }

    private func present(_ i: Importer) { lastImporter = i; importer = i }

    var body: some View {
        // One short menu; each group opens its own page, so Settings barely needs scrolling.
        Form { Group {
            Section {
                row("Account", "person.crop.circle.fill", .blue, Account.shared.signedIn ? (Account.shared.email.isEmpty ? "Signed in" : Account.shared.email) : "Not signed in") {
                    page("Account") { AccountSection() }
                }
            }
            Section {
                row("Library & folders", "folder.fill", .orange, "\(library.db.songs.count) songs") { page("Library & folders", importing: true) { librarySection } }
                row("Hidden songs", "eye.slash.fill", .gray, library.hidden.parked.isEmpty && library.hidden.removed.isEmpty ? "None" : "\(library.hidden.parked.count) hidden") { HiddenSongsView() }
                row("Sync", "arrow.triangle.2.circlepath", .green, CloudSync.shared.enabled ? "iCloud on" : "Off") { page("Sync") { syncSection } }
                row("Stats", "chart.bar.fill", .pink, nil) { StatsView() }
                row("Mix", "dial.medium.fill", .mint, mixStatus) { page("Mix") { mixSection } }
            }
            Section {
                row("Appearance", "paintpalette.fill", .purple, services.appearance.mode.label) { page("Appearance") { appearanceSection } }
                row("Playback & sound", "slider.vertical.3", .red, nil) { page("Playback & sound") { playbackSection } }
                row("Sounds & song info", "waveform", .teal, Freesound.hasKey ? "Freesound on" : nil) { page("Sounds & song info") { soundsSection } }
                row("Lyrics timing", "quote.bubble.fill", .indigo, nil) { page("Lyrics timing") {
                    carLyricsTimingSection
                } }
            }
            Section {
                row("CarPlay", "car.fill", .blue, nil) { page("CarPlay") { carSection } }
                row("Apple Watch", "applewatch", .black, services.watch.statusText) { page("Apple Watch") { watchSection } }
                row("Data & about", "info.circle.fill", .gray, Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) { page("Data & about", importing: true) { dataSection } }
            }
        }
        .listRowBackground(services.theme.surface) }
        .scrollContentBackground(.hidden)
        .tabTitle("Settings")
        .sheet(isPresented: $showFreesoundGuide) { FreesoundSetupSheet() }
        .sheet(isPresented: $showSound) { SoundSheet().presentationDetents([.large]) }
    }

    /// A menu row: coloured icon, title, a short summary, and the page it opens.
    private func row<D: View>(_ title: String, _ symbol: String, _ color: Color, _ value: String?, @ViewBuilder destination: @escaping () -> D) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 29, height: 29).background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title)
                Spacer(minLength: 8)
                if let value { Text(value).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }

    /// One settings page.
    @ViewBuilder private func page<C: View>(_ title: String, importing: Bool = false, @ViewBuilder _ content: () -> C) -> some View {
        let form = Form { Group { content() }.listRowBackground(services.theme.surface) }
            .scrollContentBackground(.hidden)
            .background(services.theme.background.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        if importing {
            form
                .sheet(isPresented: $showSpotifyResult) { if let r = spotifyResult { SpotifyImportResultView(result: r) } }
                .fileImporter(isPresented: Binding(get: { importer != nil }, set: { if !$0 { importer = nil } }),
                      allowedContentTypes: (importer ?? lastImporter).types,
                      allowsMultipleSelection: (importer ?? lastImporter) == .folder || (importer ?? lastImporter) == .songs) { r in
            guard case .success(let urls) = r else { return }
            switch lastImporter {
            case .folder:
                Task { for u in urls { await library.addFolder(u) } }
            case .songs:
                Task { let n = await library.importFiles(urls); ui.toast = "Imported \(n) song\(n == 1 ? "" : "s")" }
            case .spotify:
                guard let url = urls.first else { return }
                ui.toast = "Reading your Spotify data…"
                Task {
                    do { let r = try await SpotifyDataImporter.importData(from: url, into: library); spotifyStreams = max(spotifyStreams, r.streams); ui.toast = nil; spotifyResult = r; showSpotifyResult = true }
                    catch { ui.toast = error.localizedDescription }
                }
            case .backup:
                guard let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let res = try library.importBackup(Data(contentsOf: url))
                    ui.toast = "Restored \(res.playlists) playlists · \(res.matchedSongs) songs matched"
                } catch { ui.toast = error.localizedDescription }
            }
        }
        } else { form }
    }

    // MARK: Pages

    @ViewBuilder private var librarySection: some View {
            Section {
                ForEach(library.db.roots) { root in
                    HStack {
                        Image(systemName: root.kind == .appDocuments ? "iphone" : root.kind == .iCloudDrive ? "icloud.fill" : "folder.fill").foregroundStyle(.tint)
                        VStack(alignment: .leading) {
                            Text(root.name)
                            let n = library.db.songs.values.filter { $0.rootID == root.id }.count
                            Text("\(n) songs" + (root.lastScan.map { " · scanned \($0.formatted(.relative(presentation: .named)))" } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        if root.kind == .bookmarkedFolder {
                            Button(role: .destructive) { library.removeRoot(root.id) } label: { Label("Remove", systemImage: "trash") }
                        }
                        Button { Task { await library.rescan(rootID: root.id) } } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                    }
                }
                Button { present(.folder) } label: { Label("Add Music Folder…", systemImage: "folder.badge.plus") }
                Button { present(.songs) } label: { Label("Import Songs…", systemImage: "square.and.arrow.down") }
                Button { present(.spotify) } label: {
                    Label { VStack(alignment: .leading) {
                        Text("Import Spotify Data…")
                        Text((spotifyStreams > 0 ? "\(spotifyStreams.formatted()) streams imported — they count toward play counts and Recently played" : nil) ?? "The zip from Spotify’s “Download your data” (or its folder): history, Liked Songs, playlists")
                            .font(.caption).foregroundStyle(.secondary)
                    } } icon: { Image(systemName: "waveform.badge.plus") }
                }
                Button { Task { await library.rescanAll() } } label: { Label("Rescan All", systemImage: "arrow.clockwise") }
                    .disabled(library.scan != nil)
                if let scan = library.scan {
                    VStack(alignment: .leading) {
                        ProgressView(value: scan.fraction) { Text(scan.label).font(.caption) }
                        if scan.waitingForDownload > 0 {
                            Text("\(scan.waitingForDownload) songs are downloading from iCloud; they'll appear on the next scan.")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text("Library") } footer: {
                Text("Da Barre reads your own files. Removing a folder only removes it from Da Barre - your files stay where they are.")
            }

    }

    @ViewBuilder private var syncSection: some View {
            Section {
                Button { ui.receive = ReceiveRequest() } label: { Label("Get playlists from your PC", systemImage: "laptopcomputer.and.arrow.down") }
                Toggle(isOn: Binding(get: { CloudSync.shared.enabled }, set: { CloudSync.shared.enabled = $0 })) {
                    Label("iCloud sync", systemImage: "icloud")
                    Text(CloudSync.shared.statusText)
                }
                iCloudDriveRow
                if CloudSync.shared.enabled {
                    NavigationLink { SyncChoicesView() } label: { Label("Choose what syncs", systemImage: "checklist") }
                    Button { CloudSync.shared.sync() } label: { Label("Sync now", systemImage: "arrow.triangle.2.circlepath") }
                }
            } header: { Text("Sync") } footer: {
                Text("iCloud keeps your iPhone and iPad matched: playlists, folders, likes, play counts and settings. Each device keeps its own song files; get them onto a device from your PC or the Files app, and they fill into the playlists automatically.")
            }

    }

    @ViewBuilder private var appearanceSection: some View {
        @Bindable var services = services
            Section("Appearance") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(AppearanceSettings.presets) { p in
                            Button { services.appearance.apply(p) } label: {
                                VStack(spacing: 6) {
                                    Circle().fill(LinearGradient(colors: [Color(hex: p.accent), Color(hex: p.partner ?? p.accent)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .frame(width: 44, height: 44)
                                        .overlay(Circle().strokeBorder(.white, lineWidth: services.appearance.preset == p.id ? 2 : 0))
                                    Text(p.name).font(.caption)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Picker("Mode", selection: $services.appearance.mode) {
                    ForEach(AppearanceSettings.Mode.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Accent from album art", isOn: Binding(get: { services.appearance.accentMode == .dynamic },
                                                             set: { services.appearance.accentMode = $0 ? .dynamic : .fixed }))
                if services.appearance.accentMode == .fixed {
                    ColorPicker("Accent", selection: Binding(get: { Color(hex: services.appearance.accentHex) },
                                                             set: { services.appearance.accentHex = $0.hexString }), supportsOpacity: false)
                }
                Picker("Background", selection: $services.appearance.background) {
                    ForEach(AppearanceSettings.Background.allCases) { Text($0.label).tag($0) }
                }
            }

    }

    @ViewBuilder private var playbackSection: some View {
            Section("Playback") {
                Button { showSound = true } label: { Label("Sound: EQ, speed, crossfade…", systemImage: "slider.vertical.3") }
                Text("Lyrics are found automatically: from the file, then LRCLIB and lyrics.ovh, and if no one has them, your iPhone listens to the song and writes them down.")
                    .font(.caption).foregroundStyle(.secondary)
            }

    }

    @ViewBuilder private var soundsSection: some View {
            Section {
                Toggle("Show Freesound sounds", isOn: $showFreesound)
                if showFreesound {
                    SecureField("Freesound API key", text: $freesoundKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !Freesound.hasKey {
                        Button { showFreesoundGuide = true } label: { Label("How to get a free key", systemImage: "questionmark.circle") }
                    } else {
                        Button {
                            fsTest = "Checking…"
                            Task {
                                do { let n = try await Freesound.search("rain", minSeconds: 5).count; fsTest = n > 0 ? "Working: Freesound sent \(n) sounds" : "The key works, but Freesound sent no sounds" }
                                catch Freesound.Failure.badKey { fsTest = "Freesound didn’t accept this key" }
                                catch Freesound.Failure.busy { fsTest = "Too many requests on this key for now; try later" }
                                catch Freesound.Failure.server(let c) { fsTest = "Freesound error \(c)" }
                                catch { fsTest = "Couldn’t reach Freesound (internet?)" }
                            }
                        } label: { LabeledContent { Text(fsTest ?? "").font(.caption) } label: { Label("Test the key", systemImage: "checkmark.seal") } }
                    }
                }
                Button {
                    guard mbProgress == nil else { return }
                    mbProgress = (0, 0)
                    Task {
                        UserDefaults.standard.removeObject(forKey: "mb.checked")
                        let n = await library.enrichFromMusicBrainz { done, total in mbProgress = (done, total) }
                        mbProgress = nil
                        ui.toast = n == 0 ? "Everything already has its info" : "Filled in \(n) album\(n == 1 ? "" : "s") from MusicBrainz"
                    }
                } label: {
                    HStack {
                        Label("Find missing covers & info", systemImage: "photo.badge.magnifyingglass")
                        Spacer()
                        if let p = mbProgress { Text(p.1 == 0 ? "Starting…" : "\(p.0) of \(p.1)").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            } header: { Text("Sounds & song info") } footer: {
                Text("Sounds come from Freesound (public domain only). Covers, genres and years come from MusicBrainz and the Cover Art Archive, one request a second, and only fill in what your files are missing.")
            }

    }

    private var mixStatus: String {
        let p = MixStore.shared.libraryProgress()
        return p.total == 0 || p.done >= p.total ? "Ready" : "\(p.done) of \(p.total)"
    }
    @ViewBuilder private var mixSection: some View {
        @Bindable var mix = MixStore.shared
        let p = mix.libraryProgress()
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Tempo & key").font(.body.weight(.semibold))
                    Spacer()
                    Text("\(p.done) of \(p.total)").monospacedDigit().foregroundStyle(.secondary)
                }
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1))).tint(services.theme.accent)
                Text(p.done >= p.total ? "Every song is ready to mix." : !mix.backgroundOn ? "Paused. Songs still get analyzed when you open them as a mix." : mix.waitingReason ?? "Working through your library while your phone charges, one song at a time.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            Toggle(isOn: $mix.backgroundOn) {
                Text("Analyze songs while charging")
                Text("Da Barre works out each song's tempo and key while your phone charges, so it never slows the phone or drains the battery. Songs you open as a mix are done right away.")
            }
        } header: { Text("Mix") } footer: {
            Text("Turn on Mix with the dial button on any playlist or folder. Its list becomes the set that plays, with a transition between every pair of songs. Modes: Best flow, Your order, Steady tempo (pick a BPM, optionally lock every song to it) and Workout (warm up, peak, cool down).")
        }
    }

    @ViewBuilder private var carSection: some View {
            Section {
                Toggle(isOn: $carAutoplay) {
                    Text("Play when CarPlay connects")
                    Text("Picks up the song you were on, or shuffles your library if nothing was playing.")
                }
                Picker("Browse layout", selection: $carLayout) {
                    Text("Compact").tag("compact")
                    Text("List").tag("list")
                    Text("Covers").tag("covers")
                }
                if carLayout == "covers" {
                    Picker(selection: $carFolders) {
                        Text("One row per folder").tag("rows")
                        Text("Folder covers").tag("levels")
                    } label: {
                        Text("Folders")
                        Text(carFolders == "levels" ? "Only the folders show; tap one to see its playlists." : "Each folder is one row; tap the folder's name to see everything in it.")
                    }
                }
                Toggle(isOn: Binding(get: { services.cardShowsLyrics }, set: { services.cardShowsLyrics = $0 })) {
                    Text("Lyrics on the Dashboard")
                    Text("The Now Playing card on the CarPlay Dashboard (next to Waze or Maps), the Lock Screen and Control Center shows the line being sung instead of the artist.")
                }
                Picker("CarPlay lyrics", selection: $carLyricsStyle) {
                    ForEach(CarPlayLyrics.Style.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                }
                NavigationLink("Lyrics timing in the car") { page("Lyrics timing") { carLyricsTimingSection } }
            } header: { Text("CarPlay") }

    }

    @ViewBuilder private var widgetSection: some View {
            Section {
                LyricTimingControl(title: "Lyrics widget timing", value: $widgetLyricsDelay)
                    .onChange(of: widgetLyricsDelay) { _, _ in services.refreshLyricsWidget() }
                Text("For the Lyrics widget on your Home Screen, in StandBy and on the CarPlay Dashboard. + shows each line later, − earlier. Separate from the CarPlay Lyrics screen.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Lyrics widget") }

    }

    @ViewBuilder private var carLyricsTimingSection: some View {
        Section {
            LyricTimingControl(title: "CarPlay Lyrics screen timing", value: $carLyricsDelay)
            Text("Car stereos play a little behind your iPhone, so lyrics can look early in the car. Move them later (+) until each line lands as it’s sung, or earlier (−) if they lag. Applies to the Lyrics screen in CarPlay.")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("CarPlay Lyrics screen") }
    }

    @ViewBuilder private var watchSection: some View {
            Section {
                LabeledContent("Status", value: services.watch.statusText)
                NavigationLink { WatchCustomizeView() } label: { Label("Customize watch app", systemImage: "applewatch") }
                Text("Open a playlist's menu and choose “Sync to Apple Watch” to listen without your phone.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Apple Watch") }

    }

    @ViewBuilder private var dataSection: some View {
            Section("Data") {
                Button { present(.backup) } label: { Label("Import Da Barre Backup…", systemImage: "arrow.down.doc") }
                LabeledContent("Songs", value: "\(library.db.songs.count)")
                LabeledContent("Playlists", value: "\(library.db.playlists.count)")
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")
            }
            Section {
                NavigationLink { SoundCreditsView() } label: { Label("Sound credits", systemImage: "waveform") }
            }
            Section {
                NavigationLink { WipeView() } label: { Label("Erase Da Barre…", systemImage: "trash").foregroundStyle(.red) }
            } footer: { Text("Start completely fresh on this device.") }
    }
}

/// The built-in recordings and their licenses (CC BY asks for credit and a note of changes).
struct SoundCreditsView: View {
    private let credits: [(String, String, String, String)] = [
        ("Rain", "alex36917", "CC BY", "https://freesound.org/people/alex36917/sounds/524605/"),
        ("Thunderstorm", "Digifish Music", "CC BY", "https://freesound.org/people/digifishmusic/sounds/41739/"),
        ("Ocean waves", "Luftrum", "CC BY", "https://freesound.org/people/Luftrum/sounds/48412/"),
        ("Stream", "gluckose", "CC0", "https://freesound.org/people/gluckose/sounds/333987/"),
        ("Wind", "Felix Blume", "CC0", "https://freesound.org/people/felix.blume/sounds/217506/"),
        ("Campfire", "ezwa", "Public domain", "https://soundbible.com/1543-Fireplace.html"),
        ("Crickets", "Lisa Redfern", "Public domain", "https://soundbible.com/2083-Crickets-Chirping-At-Night.html"),
        ("Birds", "kvgarlic", "CC0", "https://freesound.org/people/kvgarlic/sounds/156826/"),
        ("Boat", "Falcet", "CC0", "https://freesound.org/people/Falcet/sounds/439365/"),
        ("City", "gezortenplotz", "CC BY", "https://freesound.org/people/gezortenplotz/sounds/44796/"),
        ("Coffee shop", "stephan", "Public domain", "https://soundbible.com/1664-Restaurant-Ambiance.html"),
    ]
    var body: some View {
        List {
            Section {
                ForEach(credits, id: \.0) { c in
                    Link(destination: URL(string: c.3)!) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.0).foregroundStyle(.primary)
                            Text("\(c.1) · \(c.2)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("Edited by Da Barre: trimmed into seamless loops and leveled to the same loudness. Prepared from the Blanket app's sound set (github.com/rafaelmardojai/blanket). CC BY license: creativecommons.org/licenses/by. White, pink and brown noise are generated on your phone.")
            }
        }
        .navigationTitle("Sound credits")
    }
}

extension Color {
    var hexString: String {
        let c = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return AccentPalette.RGB(r: Double(min(max(r, 0), 1)), g: Double(min(max(g, 0), 1)), b: Double(min(max(b, 0), 1))).hex
    }
}


extension SettingsView {
    /// Whether iCloud Drive › Da Barre is reachable, and how to fix it when it isn't.
    @ViewBuilder var iCloudDriveRow: some View {
        if let url = LibraryStore.iCloudDocumentsURL {
            Button {
                var c = URLComponents(url: url, resolvingAgainstBaseURL: false); c?.scheme = "shareddocuments"
                if let u = c?.url { UIApplication.shared.open(u) }
            } label: {
                Label { VStack(alignment: .leading, spacing: 2) {
                    Text("iCloud Drive folder")
                    Text("Files › iCloud Drive › Da Barre").font(.caption).foregroundStyle(.secondary)
                } } icon: { Image(systemName: "icloud.and.arrow.down") }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Label("iCloud Drive folder isn't available", systemImage: "exclamationmark.icloud")
                Text(FileManager.default.ubiquityIdentityToken == nil
                     ? "Sign in to iCloud and turn on iCloud Drive in the Settings app."
                     : "In the Settings app: tap your name › iCloud › Drive (or iCloud Drive) › Apps Syncing to iCloud Drive, and turn on Da Barre. Then reopen Da Barre.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
                    .font(.caption.weight(.semibold))
            }
        }
    }
}


/// Settings › Account: sign in (Apple, Google, email) to sync with Windows and your other devices.
struct AccountSection: View {
    @Environment(AppServices.self) private var services
    @State private var account = Account.shared
    @State private var sync = CloudSync.shared
    @State private var email = ""
    @State private var password = ""
    @State private var showEmail = false

    var body: some View {
        if account.configured {
            Section {
                if account.signedIn {
                    LabeledContent("Signed in", value: account.email.isEmpty ? "Your account" : account.email)
                    Toggle("Sync with my account", isOn: $sync.accountSync)
                    if let r = account.remoteNow {
                        Button {
                            if !account.continueHere(services) { account.message = "That song isn’t on this device." }
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Continue here")
                                    Text("Playing on \(r.deviceName ?? "your other device"): \(r.title)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            } icon: { Image(systemName: "play.circle.fill") }
                        }
                    }
                    Toggle("Control from other devices", isOn: Binding(get: { RemoteControl.shared.enabled }, set: { RemoteControl.shared.enabled = $0 }))
                    if RemoteControl.shared.enabled {
                        NavigationLink { DevicesSheet() } label: {
                            LabeledContent("Your devices", value: RemoteControl.shared.devices.isEmpty ? (RemoteControl.shared.connected ? "None online" : "Connecting…") : "\(RemoteControl.shared.devices.count) online")
                        }
                    }
                    Button("Sync now") { sync.sync() }
                    Button("Sign out", role: .destructive) { Task { await account.signOut() } }
                } else {
                    Text("Sign in to keep playlists, folders, likes, play counts, settings and what’s playing in step with Da Barre on Windows and your other devices. Songs stay on each device.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button { Task { await account.signInWithApple() } } label: { Label("Sign in with Apple", systemImage: "apple.logo") }
                    Button { Task { await account.signIn(provider: "google") } } label: { Label("Continue with Google", systemImage: "globe") }
                    DisclosureGroup("Email and password", isExpanded: $showEmail) {
                        TextField("Email", text: $email).textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Password (8+ characters)", text: $password).textContentType(.password)
                        HStack {
                            Button("Sign in") { Task { await account.signIn(email: email, password: password) } }
                            Spacer()
                            Button("Create account") { Task { await account.signUp(email: email, password: password) } }
                        }
                        .buttonStyle(.borderless).disabled(email.isEmpty || password.count < 8)
                        Button("Forgot password?") { Task { await account.resetPassword(email: email) } }.font(.footnote).disabled(email.isEmpty)
                    }
                }
                if account.busy { ProgressView() }
                if let m = account.message { Text(m).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("Account") }
        }
    }
}


/// Lyrics timing in seconds: fine and coarse nudges, a slider for big moves, or type any number.
struct LyricTimingControl: View {
    let title: String
    @Binding var value: Double
    @State private var typing = false
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                Spacer()
                Button { text = String(format: "%.2f", value); typing = true } label: {
                    Text(value == 0 ? "On time" : String(format: "%+.2f s", value)).monospacedDigit().foregroundStyle(.tint)
                }
                .buttonStyle(.borderless)
            }
            Slider(value: Binding(get: { min(30, max(-30, value)) }, set: { value = ($0 * 10).rounded() / 10 }), in: -30...30)
            HStack(spacing: 8) {
                nudge("−1", -1); nudge("−0.1", -0.1)
                Spacer()
                Button("Reset") { value = 0 }.buttonStyle(.bordered).controlSize(.small).disabled(value == 0)
                Spacer()
                nudge("+0.1", 0.1); nudge("+1", 1)
            }
        }
        .padding(.vertical, 4)
        .alert(title, isPresented: $typing) {
            TextField("Seconds (e.g. 1.25 or -0.8)", text: $text).keyboardType(.numbersAndPunctuation)
            Button("Set") { if let v = Double(text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")) { value = v } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Any amount, in seconds. Positive shows lyrics later, negative earlier.") }
    }

    private func nudge(_ label: String, _ d: Double) -> some View {
        Button(label) { value = ((value + d) * 100).rounded() / 100 }
            .buttonStyle(.bordered).controlSize(.small).monospacedDigit()
    }
}


/// What a Spotify data import found and changed.
struct SpotifyImportResultView: View {
    let result: SpotifyDataImporter.Result
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Plays read", "\(result.streams.formatted())")
                    row("Played songs found in your library", "\(result.historyFound.formatted()) of \(result.historySongs.formatted())")
                    row("Play counts added", result.plays > 0 ? "\(result.plays.formatted()) to \(result.songsWithPlays.formatted()) songs" : "None new (already added)")
                } header: { Text("Listening history") } footer: {
                    Text("Only plays of 30 seconds or more count. Songs you add later get their plays on the next rescan.")
                }
                if result.likedTotal > 0 {
                    Section {
                        row("Liked songs found", "\(result.likedFound.formatted()) of \(result.likedTotal.formatted())")
                        row("Newly liked", result.liked > 0 ? result.liked.formatted() : "None (already liked)")
                    } header: { Text("Liked Songs") }
                }
                if result.playlistTotal > 0 {
                    Section {
                        row("Playlists", "\(result.playlists) in the Spotify folder")
                        row("Songs found", "\((result.playlistTotal - result.missing).formatted()) of \(result.playlistTotal.formatted())")
                    } header: { Text("Playlists") }
                }
                if !result.notFoundLiked.isEmpty {
                    Section {
                        ForEach(result.notFoundLiked.prefix(100), id: \.self) { Text($0).font(.callout) }
                        if result.notFoundLiked.count > 100 { Text("and \(result.notFoundLiked.count - 100) more").foregroundStyle(.secondary) }
                    } header: { Text("Liked songs not in your library") }
                }
                Section {
                    ForEach(result.used, id: \.self) { Label($0, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    ForEach(result.skipped, id: \.self) { Label($0, systemImage: "minus.circle").foregroundStyle(.secondary) }
                } header: { Text("Files") } footer: {
                    Text("Skipped files hold ads info, chats, podcasts, search history and similar things that don't apply to your music.")
                }
            }
            .navigationTitle("Spotify import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
    private func row(_ l: String, _ v: String) -> some View {
        HStack { Text(l); Spacer(); Text(v).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
    }
}
