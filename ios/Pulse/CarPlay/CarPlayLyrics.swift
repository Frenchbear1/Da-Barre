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
    /// Show the − / + / Hide row on the lyrics screen. "Hide" turns this off; Settings > CarPlay turns it back on.
    static let controlsKey = "carplay.lyricsDelayControls"
    static var showControls: Bool { UserDefaults.standard.object(forKey: controlsKey) as? Bool ?? true }

    let template = CPListTemplate(title: "Lyrics", sections: [])
    private var lyrics: Lyrics?
    private var songID: SongID?
    private var shownKey = ""
    private var loaded = false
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
            songID = player.currentSongID; lyrics = nil; loaded = false; shownKey = ""
            template.updateSections([])
            guard let song = player.currentSong else { return }
            let id = song.id
            Task { [weak self] in
                let l = await AppServices.shared.library.lyrics(for: song)
                guard let self, self.songID == id else { return }
                self.lyrics = l; self.loaded = true; self.shownKey = ""; self.render()
            }
            return
        }
        render()
    }

    private func render() {
        guard loaded else { return }
        let cap = max(4, Int(CPListTemplate.maximumItemCount))
        guard let l = lyrics, let lines = l.synced, !lines.isEmpty else {
            // Plain lyrics or none: still show the controls on top.
            let key = "plain|\(services.player.isPlaying)"
            guard key != shownKey else { return }
            shownKey = key
            let plain = (lyrics?.plain ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let rows = plain.isEmpty ? [CPListItem(text: "No lyrics for this song", detailText: nil)]
                                     : plain.prefix(cap - 1).map { CPListItem(text: $0, detailText: nil) }
            template.updateSections([CPListSection(items: rows), CPListSection(items: [controlsRow()])])
            return
        }
        let i = l.activeLineIndex(at: services.player.currentTime - Self.delay) ?? -1
        let key = "\(i)|\(Self.delay)|\(Self.showControls)|\(services.player.isPlaying)"
        guard key != shownKey else { return }
        shownKey = key
        // teleprompter: the current line first, then what's coming
        let from = max(0, i)
        let items = (from..<min(lines.count, from + min(cap, 5))).map { k -> CPListItem in
            let line = lines[k]
            let item = CPListItem(text: line.text.isEmpty ? "♪" : line.text, detailText: nil)
            if k == i { item.isPlaying = true; item.playingIndicatorLocation = .leading }
            item.handler = { [weak self] _, done in
                self?.services.player.seek(to: max(0, line.time))
                done()
            }
            return item
        }
        // Lyrics first, then the song controls and (until hidden) the delay row underneath.
        var bottom: [CPListTemplateItem] = [controlsRow()]
        if Self.showControls { bottom.append(delayRow()) }
        let sections = [CPListSection(items: items), CPListSection(items: bottom)]
        template.updateSections(sections)
    }

    /// ⏮ ⏯ ⏭ under the lyrics, so you don't have to go back to Now Playing to skip or pause.
    private func controlsRow() -> CPListImageRowItem {
        let player = services.player
        let title = player.currentSong.map { "\($0.title) · \($0.displayArtist)" } ?? "Not playing"
        let row = CPListImageRowItem(text: title,
                                     images: [.carTile("backward.fill"), .carTile(player.isPlaying ? "pause.fill" : "play.fill"), .carTile("forward.fill")],
                                     imageTitles: ["Previous", player.isPlaying ? "Pause" : "Play", "Next"])
        row.listImageRowHandler = { [weak self] _, index, done in
            guard let self else { done(); return }
            let p = self.services.player
            switch index {
            case 0: p.previous()
            case 1: p.togglePlayPause()
            default: p.next()
            }
            self.shownKey = ""; self.render()
            done()
        }
        return row
    }

    /// Lyrics delay −/+ and Hide, side by side above the lyrics. Once the delay is right, Hide removes the row;
    /// Settings > CarPlay > "Delay buttons on CarPlay lyrics" brings it back.
    private func delayRow() -> CPListImageRowItem {
        let d = Self.delay
        let label = d == 0 ? "Lyrics delay: none" : String(format: "Lyrics delay: %+.1f s", d)
        let row = CPListImageRowItem(text: label, images: [.carTile("minus"), .carTile("plus"), .carTile("eye.slash")], imageTitles: ["Earlier", "Later", "Hide"])
        row.listImageRowHandler = { [weak self] _, index, done in
            let ud = UserDefaults.standard
            switch index {
            case 0: ud.set(max(-2, ((Self.delay - 0.1) * 10).rounded() / 10), forKey: Self.delayKey)
            case 1: ud.set(min(3, ((Self.delay + 0.1) * 10).rounded() / 10), forKey: Self.delayKey)
            default: ud.set(false, forKey: Self.controlsKey)
            }
            self?.shownKey = ""; self?.render()
            done()
        }
        return row
    }
}

extension UIImage {
    /// A CarPlay image-row tile: an SF Symbol centred on a rounded dark square, so action buttons
    /// (Play, Shuffle, −, +, Hide) look like buttons next to cover art instead of a tiny bare glyph.
    static func carTile(_ symbol: String) -> UIImage {
        let size = CGSize(width: 120, height: 120)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor(white: 0.17, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 26).fill()
            let cfg = UIImage.SymbolConfiguration(pointSize: 44, weight: .semibold)
            if let g = UIImage(systemName: symbol, withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                g.draw(in: CGRect(x: (size.width - g.size.width) / 2, y: (size.height - g.size.height) / 2, width: g.size.width, height: g.size.height))
            }
        }
    }
}
