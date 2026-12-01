import SwiftUI
import PulseKit

@main
struct PulseWatchApp: App {
    @State private var session = WatchSessionManager.shared
    @State private var storage = WatchStorage.shared
    @State private var player = WatchPlayer.shared

    init() { WatchSessionManager.shared.activate() }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(session)
                .environment(storage)
                .environment(player)
        }
    }
}

/// Three groups you swipe between left/right; each scrolls up/down (Digital Crown):
///   Now Playing  -  On Watch (downloads, plays without the phone)  -  From iPhone (pick what to download)
struct WatchRootView: View {
    @Environment(WatchPlayer.self) private var player
    @Environment(WatchStorage.self) private var storage
    @State private var page = WatchPage.nowPlaying

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                NowPlayingPage().tag(WatchPage.nowPlaying)
                OnWatchView().tag(WatchPage.onWatch)
                SyncFromPhoneView().tag(WatchPage.fromPhone)
            }
            .tabViewStyle(.page)
        }
        .onAppear { if storage.manifests.isEmpty && !player.isActive && !WatchSessionManager.shared.phoneNowPlaying.hasSong { page = .fromPhone } }
    }
}

enum WatchPage: Hashable { case nowPlaying, onWatch, fromPhone }
