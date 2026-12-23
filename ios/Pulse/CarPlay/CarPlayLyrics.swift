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
    /// How the lines are laid out (Settings › CarPlay › CarPlay lyrics).
    static let styleKey = "carplay.lyricsStyle"
    enum Style: String, CaseIterable {
        case focused, bright, top
        var label: String {
            switch self {
            case .focused: "Current line in the middle, others dimmed"
            case .bright: "Current line in the middle, all bright"
            case .top: "Current line at the top"
            }
        }
    }
    static var style: Style { Style(rawValue: UserDefaults.standard.string(forKey: styleKey) ?? "") ?? .focused }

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
        guard let l = lyrics, let lines = l.synced, !lines.isEmpty else {
            let key = "plain"
            guard key != shownKey else { return }
            shownKey = key
            let cap = max(4, Int(CPListTemplate.maximumItemCount))
            let plain = (lyrics?.plain ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            template.updateSections(plain.isEmpty ? [] : [CPListSection(items: plain.prefix(cap).map { CPListItem(text: $0, detailText: nil) })])
            return
        }
        let style = Self.style
        let i = l.activeLineIndex(at: services.player.currentTime - Self.delay) ?? -1
        let key = "\(i)|\(Self.delay)|\(style.rawValue)"
        guard key != shownKey else { return }
        shownKey = key
        // Just the lyrics (the car's own Now Playing controls stay at the top). In the middle styles the
        // line being sung sits third, with the two before it above and what's coming below.
        let before = style == .top ? 0 : 2
        let from = max(0, i - before)
        let to = min(lines.count, from + 5)
        let items = (from..<to).map { k -> CPListItem in
            let line = lines[k]
            let text = line.text.isEmpty ? "♪" : line.text
            let item: CPListItem
            if k == i || style != .focused {
                item = CPListItem(text: text, detailText: nil)
            } else {
                // Dimmed: CarPlay draws the second line of a row smaller and grey.
                item = CPListItem(text: nil, detailText: text)
            }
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
