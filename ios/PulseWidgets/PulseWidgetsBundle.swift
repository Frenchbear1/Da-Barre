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
        if #available(iOS 18.0, *) {
            PlayPauseControl()
            NextSongControl()
            PreviousSongControl()
            ShuffleLikedControl()
            OpenDaBarreControl()
        }
    }
}
