import SwiftUI
import WidgetKit

@main
struct PulseWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        PlaylistsWidget()
        UpNextWidget()
        NowPlayingAccessoryWidget()
        ShortcutWidget()
        if #available(iOS 18.0, *) {
            PlayPauseControl()
            NextSongControl()
            PreviousSongControl()
            ShuffleLikedControl()
            OpenDaBarreControl()
            PlayAnythingControl()
        }
    }
}
