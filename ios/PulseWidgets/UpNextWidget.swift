import SwiftUI
import WidgetKit
import AppIntents
import PulseKit

/// What's coming up in the queue, with a skip button. Updates whenever the queue or song changes.
struct UpNextWidget: Widget {
    let kind = "PulseUpNext"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NowPlayingProvider()) { entry in
            UpNextWidgetView(snap: entry.snapshot)
                .containerBackground(for: .widget) { WidgetBackdrop(accentHex: entry.snapshot.accentHex) }
                .widgetURL(URL(string: "pulse://nowplaying"))
        }
        .configurationDisplayName("Up Next")
        .description("The next songs in your queue. Works on the CarPlay Dashboard too.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct UpNextWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let snap: NowPlayingSnapshot

    var body: some View {
        let rows = Array(snap.upNextTitles.enumerated().prefix(family == .systemSmall ? 3 : 4))
        VStack(alignment: .leading, spacing: family == .systemSmall ? 5 : 7) {
            HStack {
                Label("Up Next", systemImage: "list.bullet").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                Spacer(minLength: 0)
                if snap.hasSong && !rows.isEmpty {
                    Button(intent: NextTrackIntent()) {
                        Image(systemName: "forward.fill").font(.system(size: 13, weight: .bold))
                            .frame(width: 28, height: 28).background(Circle().fill(.white.opacity(0.18)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Skip")
                }
            }
            if rows.isEmpty {
                Spacer(minLength: 0)
                Text(snap.hasSong ? "Nothing else queued" : "Play something to see what's next")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.7))
            } else {
                ForEach(rows, id: \.offset) { row in
                    let i = row.offset, title = row.element
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).font(i == 0 ? .subheadline.weight(.semibold) : .subheadline).lineLimit(1)
                        if family != .systemSmall, let a = snap.upNextArtists?[safe: i], !a.isEmpty {
                            Text(a).font(.caption).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                        }
                    }
                    .opacity(i == 0 ? 1 : 0.8)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.white)
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
