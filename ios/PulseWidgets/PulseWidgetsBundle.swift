import SwiftUI
import WidgetKit

@main
struct PulseWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        PlaylistsWidget()
        LyricsWidget()
        UpNextWidget()
        NowPlayingAccessoryWidget()
        NowPlayingLiveActivity()
    }
}
