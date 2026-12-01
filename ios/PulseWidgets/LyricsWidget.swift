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

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
            Label(entry.snapshot.hasSong ? entry.snapshot.title : "Lyrics", systemImage: "quote.bubble.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            if !entry.snapshot.hasSong {
                Spacer(minLength: 0)
                Text("Lyrics show here while a song plays").font(.subheadline).foregroundStyle(.white.opacity(0.7))
            } else if lines.isEmpty {
                Spacer(minLength: 0)
                if entry.lyrics.plain.isEmpty {
                    Text("No lyrics for this song").font(.subheadline).foregroundStyle(.white.opacity(0.7))
                } else {
                    Text(entry.lyrics.plain.prefix(family == .systemSmall ? 3 : 4).joined(separator: "\n"))
                        .font(.subheadline.weight(.medium)).lineLimit(family == .systemSmall ? 4 : 5)
                }
            } else {
                Spacer(minLength: 0)
                Text(text(entry.index ?? -1) ?? "♪")
                    .font(family == .systemSmall ? .headline : .title3.weight(.semibold))
                    .lineLimit(family == .systemSmall ? 4 : 3)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.opacity)
                ForEach(1..<(family == .systemSmall ? 2 : 3), id: \.self) { k in
                    if let next = text((entry.index ?? -1) + k) {
                        Text(next).font(.subheadline).foregroundStyle(.white.opacity(0.5)).lineLimit(2)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(family == .systemSmall ? 2 : 4)
        .foregroundStyle(.white)
    }

    private func text(_ i: Int) -> String? {
        guard lines.indices.contains(i) else { return nil }
        let t = lines[i].text.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "♪" : t
    }
}
