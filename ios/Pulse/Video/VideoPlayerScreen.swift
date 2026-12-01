import SwiftUI
import AVKit
import PulseKit

/// Full-screen system video player: AirPlay (including CarPlay screens that support video while
/// parked), Picture in Picture, scrubbing with previews, subtitles and audio tracks if the file has them.
struct VideoPlayerScreen: UIViewControllerRepresentable {
    let url: URL
    let title: String

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        let item = AVPlayerItem(url: url)
        let meta = AVMutableMetadataItem()
        meta.identifier = .commonIdentifierTitle; meta.value = title as NSString; meta.extendedLanguageTag = "und"
        item.externalMetadata = [meta]
        let player = AVPlayer(playerItem: item)
        player.allowsExternalPlayback = true
        vc.player = player
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.updatesNowPlayingInfoCenter = true
        // Music stops while a video plays.
        AppServices.shared.player.pause()
        player.play()
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: ()) {
        vc.player?.pause()
    }
}
