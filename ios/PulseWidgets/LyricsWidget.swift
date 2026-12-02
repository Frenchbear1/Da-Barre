import SwiftUI
import WidgetKit
import PulseKit

// MARK: - Timeline: one entry per lyric line, scheduled from the song's start time

struct LyricsEntry: TimelineEntry {
    var date: Date
    var snapshot: NowPlayingSnapshot
    var lyrics: LyricsSnapshot
    /// Line on screen (nil = before the first line / unsynced).
    var index: Int?
}

struct LyricsProvider: TimelineProvider {
    func placeholder(in context: Context) -> LyricsEntry {
        LyricsEntry(date: Date(),
                    snapshot: NowPlayingSnapshot(songID: "p", title: "Freedom Hymn", artist: "Austin French", isPlaying: true, elapsed: 40, duration: 196),
                    lyrics: LyricsSnapshot(songID: "p", lines: [.init(time: 0, text: "Walking out beneath the open sky"),
                                                                .init(time: 6, text: "Every step is lighter than before")]),
                    index: 0)
    }

    func getSnapshot(in context: Context, completion: @escaping (LyricsEntry) -> Void) {
        let e = entries().first!
        completion(e.snapshot.hasSong || !context.isPreview ? e : placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LyricsEntry>) -> Void) {
        let list = entries()
        let snap = list[0].snapshot
        // Ask again after the last scheduled line (or when the song should end). The app also reloads
        // this kind on track changes, play/pause and seeks.
        var policy: TimelineReloadPolicy = .never
        if snap.isPlaying, let end = snap.timerInterval?.upperBound, end > Date() {
            policy = .after(min(end.addingTimeInterval(2), list.last!.date.addingTimeInterval(1)))
        }
        completion(Timeline(entries: list, policy: policy))
    }

    private func entries() -> [LyricsEntry] {
        let snap = NowPlayingSnapshot.load()
        var lyr = LyricsSnapshot.load()
        if lyr.songID != snap.songID { lyr = LyricsSnapshot(songID: snap.songID) }   // stale file from the last song
        let now = Date()
        let rate = max(0.1, snap.rate)
        let pos = snap.elapsed(at: now) - lyr.delay
        let cur = lyr.activeIndex(at: pos)
        var out = [LyricsEntry(date: now, snapshot: snap, lyrics: lyr, index: cur)]
        guard snap.isPlaying, !lyr.lines.isEmpty, let start = snap.timerInterval?.lowerBound else { return out }
        // Line k shows at start + (time + delay - lead) / rate. Cap the count; the timeline reloads after.
        let first = (cur ?? -1) + 1
        for k in first..<min(lyr.lines.count, first + 70) {
            let d = start.addingTimeInterval((lyr.lines[k].time + lyr.delay - 0.15) / rate)
            if d > now { out.append(LyricsEntry(date: d, snapshot: snap, lyrics: lyr, index: k)) }
        }
        return out
    }
}

struct LyricsWidget: Widget {
    let kind = "PulseLyrics"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LyricsProvider()) { entry in
            LyricsWidgetView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackdrop(accentHex: entry.snapshot.accentHex) }
                .widgetURL(URL(string: "pulse://nowplaying"))
        }
        .configurationDisplayName("Lyrics")
        .description("The line being sung, moving with the song. Works on the CarPlay Dashboard too.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct LyricsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LyricsEntry
    private var lines: [LyricsSnapshot.Line] { entry.lyrics.lines }
    private var small: Bool { family == .systemSmall }

    /// Teleprompter like the CarPlay Dashboard / StandBy lyric widgets: previous line faded on top,
    /// the line being sung big and bold, the next line faded underneath. No card behind it, so in the
    /// car and in StandBy it sits straight on the black screen.
    var body: some View {
        Group {
            if !entry.snapshot.hasSong {
                message("Lyrics show here while a song plays")
            } else if lines.isEmpty {
                if entry.lyrics.plain.isEmpty { message("No lyrics for this song") }
                else {
                    Text(entry.lyrics.plain.prefix(small ? 4 : 5).joined(separator: "\n"))
                        .font(.subheadline.weight(.medium)).multilineTextAlignment(.center).lineLimit(small ? 5 : 6)
                }
            } else {
                let i = entry.index ?? -1
                VStack(spacing: small ? 6 : 8) {
                    if let prev = text(i - 1) {
                        Text(prev).font(small ? .caption : .subheadline).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
                    }
                    Text(text(i) ?? "♪")
                        .font(small ? .system(size: 17, weight: .bold) : .system(size: 22, weight: .bold))
                        .lineLimit(small ? 3 : 2).minimumScaleFactor(0.75)
                        .contentTransition(.opacity)
                    ForEach(1..<(small ? 2 : 3), id: \.self) { k in
                        if let next = text(i + k) {
                            Text(next).font(small ? .subheadline.weight(.medium) : .headline)
                                .foregroundStyle(.white.opacity(0.45)).lineLimit(2)
                        }
                    }
                }
                .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        // Long lines fade into the edges instead of being cut off.
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                                     .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }

    private func message(_ t: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "quote.bubble.fill").font(.title3).foregroundStyle(.white.opacity(0.5))
            Text(t).font(.subheadline).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
        }
    }

    private func text(_ i: Int) -> String? {
        guard lines.indices.contains(i) else { return nil }
        let t = lines[i].text.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "♪" : t
    }
}
