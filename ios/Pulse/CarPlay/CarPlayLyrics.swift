import CarPlay
import PulseKit

/// CarPlay "Lyrics" screen, opened from the quote button on Now Playing: the line being sung (with the
/// playing indicator) and the next few, moving along with the song. Tap a line to jump there.
///
/// Car stereos play a little behind the phone (Bluetooth and USB both buffer audio), so lines are matched
/// against `currentTime - delay`. The delay is set on the phone in Settings ▸ CarPlay ▸ Lyrics delay.
@MainActor
final class CarPlayLyrics {
    static let delayKey = "carplay.lyricsDelay"
    static var delay: TimeInterval { UserDefaults.standard.double(forKey: delayKey) }

    let template = CPListTemplate(title: "Lyrics", sections: [])
    private var lyrics: Lyrics?
    private var songID: SongID?
    private var shown = Int.min
    private var timer: Timer?
    private var services: AppServices { .shared }

    init() {
        template.emptyViewTitleVariants = ["No lyrics for this song"]
        template.emptyViewSubtitleVariants = ["Lyrics show up here when the song has them."]
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func tick() {
        let player = services.player
        guard player.currentSongID == songID else {
            songID = player.currentSongID; lyrics = nil; shown = Int.min
            template.updateSections([])
            guard let song = player.currentSong else { return }
            let id = song.id
            Task { [weak self] in
                let l = await AppServices.shared.library.lyrics(for: song)
                guard let self, self.songID == id else { return }
                self.lyrics = l; self.shown = Int.min; self.render()
            }
            return
        }
        render()
    }

    private func render() {
        guard let l = lyrics else { return }
        let cap = max(4, Int(CPListTemplate.maximumItemCount))
        guard let lines = l.synced, !lines.isEmpty else {
            guard shown != -1 else { return }
            shown = -1
            let plain = l.plain.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            template.updateSections([CPListSection(items: plain.prefix(cap).map { CPListItem(text: $0, detailText: nil) })])
            return
        }
        let i = l.activeLineIndex(at: services.player.currentTime - Self.delay) ?? -1
        guard i != shown else { return }
        shown = i
        // teleprompter: the current line first, then what's coming
        let from = max(0, i)
        let items = (from..<min(lines.count, from + min(cap, 7))).map { k -> CPListItem in
            let line = lines[k]
            let item = CPListItem(text: line.text.isEmpty ? "♪" : line.text, detailText: nil)
            if k == i { item.isPlaying = true; item.playingIndicatorLocation = .leading }
            item.handler = { [weak self] _, done in
                self?.services.player.seek(to: max(0, line.time))
                done()
            }
            return item
        }
        template.updateSections([CPListSection(items: items)])
    }
}
