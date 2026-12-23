#if os(iOS)
import MediaPlayer
import UIKit

/// Lock Screen / Control Center / CarPlay / AirPods / Apple Watch "Now Playing" integration.
///
/// With AVAudioEngine (unlike AVPlayer) iOS doesn't know the playback position, so we publish
/// elapsed time + rate on every play/pause/seek/track change; the system extrapolates in between.
@MainActor
final class NowPlayingController {
    struct Handlers {
        var play: () -> Void
        var pause: () -> Void
        var toggle: () -> Void
        var next: () -> Void
        var previous: () -> Void
        var seek: (TimeInterval) -> Void
        var setShuffle: (Bool) -> Void
        var setRepeat: (RepeatMode) -> Void
        var setRate: (Float) -> Void
        var like: (Bool) -> Void
    }

    private var targets: [(MPRemoteCommand, Any)] = []
    private let center = MPRemoteCommandCenter.shared()

    func register(_ h: Handlers) {
        unregister()
        func add(_ cmd: MPRemoteCommand, _ block: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            cmd.isEnabled = true
            targets.append((cmd, cmd.addTarget(handler: block)))
        }
        add(center.playCommand) { _ in h.play(); return .success }
        add(center.pauseCommand) { _ in h.pause(); return .success }
        add(center.togglePlayPauseCommand) { _ in h.toggle(); return .success }
        add(center.nextTrackCommand) { _ in h.next(); return .success }
        add(center.previousTrackCommand) { _ in h.previous(); return .success }
        add(center.changePlaybackPositionCommand) { e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            h.seek(e.positionTime); return .success
        }
        add(center.changeShuffleModeCommand) { e in
            guard let e = e as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            h.setShuffle(e.shuffleType != .off); return .success
        }
        add(center.changeRepeatModeCommand) { e in
            guard let e = e as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            h.setRepeat(e.repeatType == .one ? .one : e.repeatType == .all ? .all : .off); return .success
        }
        center.changePlaybackRateCommand.supportedPlaybackRates = [0.5, 0.75, 1, 1.25, 1.5, 2]
        add(center.changePlaybackRateCommand) { e in
            guard let e = e as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            h.setRate(e.playbackRate); return .success
        }
        center.likeCommand.localizedTitle = "Like"
        center.likeCommand.localizedShortTitle = "Like"
        add(center.likeCommand) { e in
            guard let e = e as? MPFeedbackCommandEvent else { return .commandFailed }
            h.like(!e.isNegative); return .success
        }
        // Skip-interval buttons would replace Next/Previous on the Lock Screen; a music player wants tracks.
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
    }

    func unregister() {
        for (cmd, token) in targets { cmd.removeTarget(token) }
        targets.removeAll()
    }

    func syncModes(shuffle: Bool, repeatMode: RepeatMode, liked: Bool) {
        center.changeShuffleModeCommand.currentShuffleType = shuffle ? .items : .off
        center.changeRepeatModeCommand.currentRepeatType = repeatMode == .one ? .one : repeatMode == .all ? .all : .off
        center.likeCommand.isActive = liked
    }

    private struct Clock {
        var song: String, elapsed: TimeInterval, rate: Double, at = Date()
        var now: TimeInterval { elapsed + Date().timeIntervalSince(at) * rate }
    }
    /// What iOS was last told about the clock, and (while correcting it, below) what it should be.
    private var sent: Clock?
    private var wanted: Clock?

    /// iOS keeps counting from the last position it was given and ignores a new one that's the same. A song
    /// started over (0:00 twice in a row: Back, or picked again) left the car and Lock Screen on the old
    /// clock, stuck at the end. So say where that clock is now, then the real position a moment later;
    /// updates in between only change what comes at the end of that moment.
    private func send(_ card: [String: Any], elapsed: TimeInterval, rate: Double) {
        let real = Clock(song: card[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String ?? "", elapsed: elapsed, rate: rate)
        if let s = sent, s.song == real.song {
            if wanted != nil { wanted = real; write(card, Clock(song: s.song, elapsed: s.now, rate: s.rate)); return }
            if s.rate > 0, abs(s.elapsed - elapsed) < 1, s.now - elapsed > 1 {
                wanted = real
                write(card, Clock(song: s.song, elapsed: s.now, rate: s.rate))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, let w = self.wanted, w.song == self.sent?.song,
                              let current = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
                        self.wanted = nil
                        self.write(current, Clock(song: w.song, elapsed: w.now, rate: w.rate))
                    }
                }
                return
            }
        }
        wanted = nil
        write(card, real)
    }

    private func write(_ card: [String: Any], _ c: Clock) {
        var d = card
        d[MPNowPlayingInfoPropertyElapsedPlaybackTime] = c.elapsed
        d[MPNowPlayingInfoPropertyPlaybackRate] = c.rate
        sent = c
        MPNowPlayingInfoCenter.default().nowPlayingInfo = d
    }

    func update(song: Song?, artwork: UIImage?, elapsed: TimeInterval, duration: TimeInterval, rate: Float,
                isPlaying: Bool, queueIndex: Int, queueCount: Int) {
        let info = MPNowPlayingInfoCenter.default()
        guard let song else { wanted = nil; sent = nil; info.nowPlayingInfo = nil; info.playbackState = .stopped; return }
        var d: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: subtitle ?? song.displayArtist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyExternalContentIdentifier: song.id,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: queueIndex,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queueCount
        ]
        if !song.albumArtist.isEmpty { d[MPMediaItemPropertyAlbumArtist] = song.albumArtist }
        if !song.genre.isEmpty { d[MPMediaItemPropertyGenre] = song.genre }
        if song.trackNumber > 0 { d[MPMediaItemPropertyAlbumTrackNumber] = song.trackNumber }
        if let artwork {
            // The handler may be called on any thread with any size; UIImage is thread-safe to draw.
            d[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        send(d, elapsed: elapsed, rate: isPlaying ? Double(rate) : 0)
        info.playbackState = isPlaying ? .playing : .paused
    }

    /// Replaces the artist line on the Lock Screen / Control Center / CarPlay Dashboard card (current lyric line).
    var subtitle: String?
    func setSubtitle(_ text: String?, fallback: String, elapsed: TimeInterval, rate: Float, isPlaying: Bool) {
        subtitle = text
        let info = MPNowPlayingInfoCenter.default()
        guard var d = info.nowPlayingInfo else { return }
        d[MPMediaItemPropertyArtist] = text ?? fallback
        // Re-sending the card resets its clock to whatever elapsed time it carries: give it the real one,
        // or the timeline jumps back every time the lyric line changes.
        send(d, elapsed: elapsed, rate: isPlaying ? Double(rate) : 0)
    }

    /// Cheap position-only update (after a seek or rate change).
    func updatePosition(elapsed: TimeInterval, rate: Float, isPlaying: Bool) {
        let info = MPNowPlayingInfoCenter.default()
        guard let d = info.nowPlayingInfo else { return }
        send(d, elapsed: elapsed, rate: isPlaying ? Double(rate) : 0)
        info.playbackState = isPlaying ? .playing : .paused
    }
}
#endif
