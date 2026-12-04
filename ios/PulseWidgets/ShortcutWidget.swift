import SwiftUI
import WidgetKit
import AppIntents
import PulseKit

/// Lock Screen / Home Screen / StandBy button that plays something you picked (long-press › Edit Widget).
struct ShortcutEntry: TimelineEntry {
    var date: Date
    var target: PlayTargetEntity?
    var style: PlayStyle
}

struct ShortcutProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ShortcutEntry {
        ShortcutEntry(date: Date(), target: PlayTargetEntity(.init(id: "liked:liked", name: "Liked Songs", kind: .liked, detail: "")), style: .shuffle)
    }
    func snapshot(for configuration: PlayAnythingWidgetConfig, in context: Context) async -> ShortcutEntry {
        ShortcutEntry(date: Date(), target: configuration.target ?? placeholder(in: context).target, style: configuration.style)
    }
    func timeline(for configuration: PlayAnythingWidgetConfig, in context: Context) async -> Timeline<ShortcutEntry> {
        Timeline(entries: [ShortcutEntry(date: Date(), target: configuration.target, style: configuration.style)], policy: .never)
    }
}

struct ShortcutWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "DaBarre.Shortcut", intent: PlayAnythingWidgetConfig.self, provider: ShortcutProvider()) { entry in
            ShortcutWidgetView(entry: entry)
                .containerBackground(for: .widget) { AccessoryWidgetBackground() }
        }
        .configurationDisplayName("Play in Da Barre")
        .description("One tap plays, shuffles or mixes a folder, playlist, album, artist or sound you pick.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .systemSmall])
    }
}

struct ShortcutWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ShortcutEntry

    var body: some View {
        if let t = entry.target {
            Button(intent: PlayAnythingIntent(target: t, style: entry.style)) { label(t) }
                .buttonStyle(.plain)
        } else {
            label(nil).widgetURL(URL(string: "pulse://open"))
        }
    }

    @ViewBuilder private func label(_ t: PlayTargetEntity?) -> some View {
        let name = t?.name ?? "Choose music"
        let icon = entry.style == .play ? (t?.symbol ?? "music.note") : entry.style.symbol
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                    Text(name).font(.system(size: 9, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 4)
                }
            }
            .widgetAccentable()
        case .accessoryInline:
            Label(name, systemImage: icon)
        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: icon).font(.title3.weight(.semibold)).widgetAccentable()
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.style == .mix ? "Mix" : entry.style == .shuffle ? "Shuffle" : "Play").font(.caption2).foregroundStyle(.secondary)
                    Text(name).font(.headline).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon).font(.title2.weight(.bold)).foregroundStyle(.tint)
                Spacer(minLength: 0)
                Text(entry.style == .mix ? "MIX" : entry.style == .shuffle ? "SHUFFLE" : "PLAY").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                Text(name).font(.headline).lineLimit(2)
                if let d = t?.detail, !d.isEmpty { Text(d).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}
