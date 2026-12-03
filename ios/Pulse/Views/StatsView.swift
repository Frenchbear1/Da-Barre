import SwiftUI
import Charts
import PulseKit

/// Your stats (like the Windows app): listening time, streak, this week, when you listen, top artists and songs.
struct StatsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerEngine.self) private var player
    @State private var range: Range = .all

    enum Range: String, CaseIterable, Identifiable {
        case week, month, all
        var id: String { rawValue }
        var label: String { switch self { case .week: "7 days"; case .month: "30 days"; case .all: "All time" } }
        var days: Int? { switch self { case .week: 7; case .month: 30; case .all: nil } }
    }

    private struct Day: Identifiable { let id: String; let date: Date; let minutes: Double }

    private var days: [Day] {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd"
        let log = LibraryStore.listeningDays
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return (0..<14).reversed().compactMap { i in
            guard let d = cal.date(byAdding: .day, value: -i, to: today) else { return nil }
            let k = f.string(from: d)
            return Day(id: k, date: d, minutes: log[k] ?? 0)
        }
    }

    private var streak: Int {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd"
        let log = LibraryStore.listeningDays
        let cal = Calendar.current
        var d = cal.startOfDay(for: Date()), n = 0
        if (log[f.string(from: d)] ?? 0) < 1 { d = cal.date(byAdding: .day, value: -1, to: d) ?? d }   // today not started yet
        while (log[f.string(from: d)] ?? 0) >= 1 { n += 1; d = cal.date(byAdding: .day, value: -1, to: d) ?? d }
        return n
    }

    private var rangeMinutes: Double {
        guard let n = range.days else {
            // all time: every counted play × its length
            return library.db.playCounts.reduce(0) { $0 + Double($1.value) * (library.db.songs[$1.key]?.duration ?? 0) / 60 }
        }
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd"
        let log = LibraryStore.listeningDays
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return (0..<n).reduce(0) { sum, i in sum + (cal.date(byAdding: .day, value: -i, to: today).map { log[f.string(from: $0)] ?? 0 } ?? 0) }
    }

    /// Songs counted in the range: all time from play counts; otherwise songs last played in it.
    private var rangeSongs: [(Song, Int)] {
        let cutoff = range.days.map { Date().addingTimeInterval(-Double($0) * 86_400) }
        return library.db.playCounts.compactMap { id, n -> (Song, Int)? in
            guard let s = library.db.songs[id] else { return nil }
            if let cutoff, (library.db.lastPlayed[id] ?? .distantPast) < cutoff { return nil }
            return (s, n)
        }
        .sorted { $0.1 > $1.1 }
    }

    private var topArtists: [(name: String, plays: Int, art: String?)] {
        var by: [String: (Int, String?)] = [:]
        for (s, n) in rangeSongs {
            let a = s.primaryArtist.isEmpty ? "Unknown Artist" : s.primaryArtist
            let cur = by[a] ?? (0, nil)
            by[a] = (cur.0 + n, cur.1 ?? s.artworkKey)
        }
        let list: [(name: String, plays: Int, art: String?)] = by.map { (name: $0.key, plays: $0.value.0, art: $0.value.1) }
        return Array(list.sorted { $0.plays > $1.plays }.prefix(8))
    }

    var body: some View {
        List {
            Section {
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    tile(formatMinutes(rangeMinutes), "listened", "headphones")
                    tile("\(streak) day\(streak == 1 ? "" : "s")", "streak", "flame.fill")
                    tile("\(rangeSongs.reduce(0) { $0 + $1.1 })", "plays", "play.circle.fill")
                    tile("\(Set(rangeSongs.map { $0.0.primaryArtist }).count)", "artists", "music.mic")
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            Section("Last two weeks") {
                Chart(days) { d in
                    BarMark(x: .value("Day", d.date, unit: .day), y: .value("Minutes", d.minutes))
                        .foregroundStyle(.tint)
                        .cornerRadius(3)
                }
                .chartYAxis { AxisMarks(position: .leading) }
                .frame(height: 140)
            }
            let hours = LibraryStore.listeningHours
            if hours.count == 24, hours.contains(where: { $0 > 0 }) {
                Section("When you listen") {
                    Chart(Array(hours.enumerated()), id: \.offset) { h in
                        BarMark(x: .value("Hour", h.offset), y: .value("Minutes", h.element)).foregroundStyle(.tint.opacity(0.8))
                    }
                    .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 23]) { v in AxisValueLabel { Text(hourLabel(v.as(Int.self) ?? 0)) } } }
                    .frame(height: 110)
                }
            }
            Section("Top artists") {
                if topArtists.isEmpty { Text("Play some music and your top artists show up here.").foregroundStyle(.secondary) }
                ForEach(Array(topArtists.enumerated()), id: \.offset) { i, a in
                    HStack(spacing: 12) {
                        Text("\(i + 1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22)
                        ArtworkView(key: a.art, radius: 22).frame(width: 44, height: 44)
                        Text(a.name).font(.body.weight(.semibold)).lineLimit(1)
                        Spacer()
                        Text("\(a.plays) plays").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Top songs") {
                let top = Array(rangeSongs.prefix(10))
                if top.isEmpty { Text("Nothing played yet.").foregroundStyle(.secondary) }
                ForEach(Array(top.enumerated()), id: \.offset) { i, e in
                    Button {
                        player.play(top.map { $0.0.id }, startingAt: i, from: PlaybackSource(kind: .songs, label: "Your top songs"))
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(i + 1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22)
                            ArtworkView(key: e.0.artworkKey, radius: 8).frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.0.title).font(.body.weight(.semibold)).lineLimit(1)
                                Text(e.0.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text("\(e.1)×").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            Section {
                LabeledContent("Songs in your library", value: "\(library.db.songs.count)")
                LabeledContent("Liked songs", value: "\(library.likedSongIDs.count)")
                LabeledContent("Playlists", value: "\(library.db.playlists.count)")
            } footer: {
                Text("Daily minutes are counted on this device from now on; all-time totals come from your play counts (shared with your other devices when you're signed in).")
            }
        }
        .navigationTitle("Stats")
    }

    private func tile(_ value: String, _ label: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.tint)
            Text(value).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func formatMinutes(_ m: Double) -> String {
        if m >= 120 { return String(format: "%.0f hr", m / 60) }
        return "\(Int(m.rounded())) min"
    }

    private func hourLabel(_ h: Int) -> String {
        h == 0 ? "12a" : h < 12 ? "\(h)a" : h == 12 ? "12p" : "\(h - 12)p"
    }
}
