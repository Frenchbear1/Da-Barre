import SwiftUI
import WidgetKit
import AppIntents

// Control Center / Lock Screen / Action button controls (iOS 18+). Each button runs its intent in
// the app's process, so playback reacts without opening Da Barre (except "Open Da Barre").

@available(iOS 18.0, *)
struct PlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "DaBarre.PlayPause") {
            ControlWidgetButton(action: PlayPauseIntent()) { Label("Play / Pause", systemImage: "playpause.fill") }
        }
        .displayName("Play / Pause")
        .description("Play or pause Da Barre.")
    }
}

@available(iOS 18.0, *)
struct NextSongControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "DaBarre.Next") {
            ControlWidgetButton(action: NextTrackIntent()) { Label("Next Song", systemImage: "forward.fill") }
        }
        .displayName("Next Song")
    }
}

@available(iOS 18.0, *)
struct PreviousSongControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "DaBarre.Previous") {
            ControlWidgetButton(action: PreviousTrackIntent()) { Label("Previous Song", systemImage: "backward.fill") }
        }
        .displayName("Previous Song")
    }
}

@available(iOS 18.0, *)
struct ShuffleLikedControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "DaBarre.ShuffleLiked") {
            ControlWidgetButton(action: ShuffleLikedIntent()) { Label("Shuffle Liked", systemImage: "heart.circle.fill") }
        }
        .displayName("Shuffle Liked Songs")
    }
}

@available(iOS 18.0, *)
struct OpenDaBarreControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "DaBarre.Open") {
            ControlWidgetButton(action: OpenDaBarreIntent()) { Label("Da Barre", systemImage: "music.note") }
        }
        .displayName("Open Da Barre")
    }
}

/// A Control Center / Lock Screen / Action button control you point at anything: a folder, playlist,
/// album, artist, Liked Songs or a sound, played, shuffled or mixed. Add as many as you like.
@available(iOS 18.0, *)
struct PlayAnythingControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "DaBarre.PlayAnything", intent: PlayAnythingControlConfig.self) { config in
            if let target = config.target {
                ControlWidgetButton(action: PlayAnythingIntent(target: target, style: config.style)) {
                    Label(target.name, systemImage: config.style == .play ? target.symbol : config.style.symbol)
                }
            } else {
                ControlWidgetButton(action: OpenDaBarreIntent()) { Label("Choose music", systemImage: "music.note.list") }
            }
        }
        .displayName("Play in Da Barre")
        .description("Pick a folder, playlist, album, artist or sound; tap to play, shuffle or mix it.")
        .promptsForUserConfiguration()
    }
}
