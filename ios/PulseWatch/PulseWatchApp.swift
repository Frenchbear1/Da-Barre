import SwiftUI
import PulseKit

@main
struct PulseWatchApp: App {
    @State private var session = WatchSessionManager.shared
    @State private var storage = WatchStorage.shared
    @State private var player = WatchPlayer.shared
    @State private var router = WatchRouter.shared

    init() { WatchSessionManager.shared.activate() }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(session)
                .environment(storage)
                .environment(player)
                .environment(router)
                .onOpenURL { WatchSessionManager.shared.open($0) }
        }
    }
}

/// Three pages you swipe between: Your Library (search is its top-left button), Now Playing, and Lyrics.
@MainActor @Observable
final class WatchRouter {
    static let shared = WatchRouter()
    var page = WatchPage.nowPlaying
}

enum WatchPage: Hashable { case library, nowPlaying, lyrics }

struct WatchRootView: View {
    @Environment(WatchPlayer.self) private var player
    @Environment(WatchSessionManager.self) private var session
    @Environment(WatchRouter.self) private var router
    @State private var path = NavigationPath()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.page) {
            NavigationStack(path: $path) { LibraryView() }
                .tag(WatchPage.library)
            NavigationStack { NowPlayingPage() }
                .tag(WatchPage.nowPlaying)
            NavigationStack { WatchLyricsPage() }
                .tag(WatchPage.lyrics)
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .onAppear {
            switch session.prefs.startPage {
            case .library: router.page = .library
            case .nowPlaying: router.page = .nowPlaying
            case .automatic: if !player.isActive && !session.phoneNowPlaying.hasSong { router.page = .library }
            }
        }
        .onChange(of: router.page) { _, p in if p == .nowPlaying { path = NavigationPath() } }
        // Back on the wrist: get the phone's real state first, so the buttons never show the opposite.
        .onChange(of: phase) { _, p in if p == .active, !player.isActive { session.syncState() } }
    }
}
