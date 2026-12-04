import SwiftUI
import WidgetKit
import AppIntents
import PulseKit

/// Watch-face complication (watchOS 10 complications are WidgetKit accessory widgets).
/// Reads the snapshot the watch app writes into the watch's own App Group container: either what's
/// playing on the watch, or the last state it heard from the iPhone. Tapping opens Pulse.
struct ComplicationEntry: TimelineEntry {
    var date: Date
    var snapshot: NowPlayingSnapshot
}

struct ComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> ComplicationEntry {
        ComplicationEntry(date: Date(), snapshot: NowPlayingSnapshot(songID: "p", title: "Glass Hours", artist: "Night Arcade",
                                                                     isPlaying: true, elapsed: 60, duration: 200))
    }
    func getSnapshot(in context: Context, completion: @escaping (ComplicationEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : ComplicationEntry(date: Date(), snapshot: .load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ComplicationEntry>) -> Void) {
        let snap = NowPlayingSnapshot.load()
        // The watch app reloads on every change; also refresh after the current song should end.
        let policy: TimelineReloadPolicy = snap.isPlaying ? .after(snap.timerInterval?.upperBound ?? Date().addingTimeInterval(900)) : .never
        completion(Timeline(entries: [ComplicationEntry(date: Date(), snapshot: snap)], policy: policy))
    }
}

@main
struct PulseComplicationBundle: WidgetBundle {
    var body: some Widget {
        PulseComplication()
        WatchShortcutComplication()
    }
}

struct PulseComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PulseWatchComplication", provider: ComplicationProvider()) { entry in
            ComplicationView(snap: entry.snapshot)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Da Barre")
        .description("What's playing.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let snap: NowPlayingSnapshot

    private var fraction: Double { snap.duration > 0 ? min(1, snap.elapsed / snap.duration) : 0 }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                if snap.isPlaying, let range = snap.timerInterval {
                    ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                        .progressViewStyle(.circular)
                } else {
                    ProgressView(value: fraction).progressViewStyle(.circular)
                }
                Image(systemName: snap.isPlaying ? "waveform" : "music.note").font(.system(size: 15, weight: .semibold))
            }
            .widgetAccentable()
        case .accessoryCorner:
            Image(systemName: snap.isPlaying ? "waveform" : "music.note")
                .font(.title3)
                .widgetLabel { Text(snap.hasSong ? snap.title : "Da Barre") }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(snap.hasSong ? (snap.isPlaying ? "Playing" : "Paused") : "Da Barre", systemImage: "waveform")
                    .font(.caption2).widgetAccentable()
                Text(snap.title).font(.headline).lineLimit(1)
                if !snap.artist.isEmpty { Text(snap.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            Text(snap.hasSong ? "\(snap.title) · \(snap.artist)" : "Da Barre")
        }
    }
}


// MARK: - Shortcut complication: a watch-face button that plays a playlist / folder / Liked you pick

struct WatchTargetEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Music"
    static var defaultQuery = WatchTargetQuery()
    var id: String
    var name: String
    var detail: String
    var symbol: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: detail.isEmpty ? nil : "\(detail)") }
    init(_ t: LibrarySnapshot.PlayTarget) { id = t.id; name = t.name; detail = t.detail; symbol = t.symbol }
}

struct WatchTargetQuery: EntityStringQuery {
    private func all() -> [WatchTargetEntity] {
        let list = JSONFile.read([LibrarySnapshot.PlayTarget].self, from: AppGroup.file("watch-targets.json")) ?? []
        return (list.isEmpty ? [LibrarySnapshot.PlayTarget(id: "liked:liked", name: "Liked Songs", kind: .liked, detail: "")] : list).map(WatchTargetEntity.init)
    }
    func entities(for identifiers: [String]) async throws -> [WatchTargetEntity] { let w = Set(identifiers); return all().filter { w.contains($0.id) } }
    func entities(matching string: String) async throws -> [WatchTargetEntity] {
        let q = string.lowercased(); return q.isEmpty ? all() : all().filter { $0.name.lowercased().contains(q) }
    }
    func suggestedEntities() async throws -> [WatchTargetEntity] { all() }
}

enum WatchPlayStyle: String, AppEnum {
    case play, shuffle, mix
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "How"
    static var caseDisplayRepresentations: [WatchPlayStyle: DisplayRepresentation] = [.play: "Play", .shuffle: "Shuffle", .mix: "Mix"]
}

struct WatchShortcutConfig: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Da Barre shortcut"
    @Parameter(title: "Music") var target: WatchTargetEntity?
    @Parameter(title: "How", default: .shuffle) var style: WatchPlayStyle
    init() {}
}

struct ShortcutComplicationEntry: TimelineEntry {
    var date: Date
    var target: WatchTargetEntity?
    var style: WatchPlayStyle
}

struct ShortcutComplicationProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ShortcutComplicationEntry {
        ShortcutComplicationEntry(date: Date(), target: WatchTargetEntity(.init(id: "liked:liked", name: "Liked Songs", kind: .liked, detail: "")), style: .shuffle)
    }
    func snapshot(for configuration: WatchShortcutConfig, in context: Context) async -> ShortcutComplicationEntry {
        ShortcutComplicationEntry(date: Date(), target: configuration.target ?? placeholder(in: context).target, style: configuration.style)
    }
    func timeline(for configuration: WatchShortcutConfig, in context: Context) async -> Timeline<ShortcutComplicationEntry> {
        Timeline(entries: [ShortcutComplicationEntry(date: Date(), target: configuration.target, style: configuration.style)], policy: .never)
    }
    func recommendations() -> [AppIntentRecommendation<WatchShortcutConfig>] {
        var c = WatchShortcutConfig()
        c.target = WatchTargetEntity(.init(id: "liked:liked", name: "Liked Songs", kind: .liked, detail: ""))
        c.style = .shuffle
        return [AppIntentRecommendation(intent: c, description: "Shuffle Liked Songs")]
    }
}

struct WatchShortcutComplication: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "DaBarreWatchShortcut", intent: WatchShortcutConfig.self, provider: ShortcutComplicationProvider()) { entry in
            ShortcutComplicationView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(url(entry))
        }
        .configurationDisplayName("Play in Da Barre")
        .description("Plays, shuffles or mixes a playlist or folder you pick.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
    private func url(_ e: ShortcutComplicationEntry) -> URL? {
        guard let t = e.target else { return URL(string: "dabarre-watch://open") }
        var c = URLComponents(); c.scheme = "dabarre-watch"; c.host = "play"
        c.queryItems = [URLQueryItem(name: "target", value: t.id), URLQueryItem(name: "style", value: e.style.rawValue)]
        return c.url
    }
}

struct ShortcutComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ShortcutComplicationEntry
    private var icon: String { entry.style == .mix ? "dial.medium.fill" : entry.style == .shuffle ? "shuffle" : (entry.target?.symbol ?? "play.fill") }
    private var name: String { entry.target?.name ?? "Pick music" }
    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                    Text(name).font(.system(size: 9, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 3)
                }
            }
            .widgetAccentable()
        case .accessoryCorner:
            Image(systemName: icon).font(.title3).widgetLabel { Text(name) }
        case .accessoryRectangular:
            HStack(spacing: 6) {
                Image(systemName: icon).font(.title3.weight(.semibold)).widgetAccentable()
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.style == .mix ? "Mix" : entry.style == .shuffle ? "Shuffle" : "Play").font(.caption2).foregroundStyle(.secondary)
                    Text(name).font(.headline).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
        default:
            Label(name, systemImage: icon)
        }
    }
}
