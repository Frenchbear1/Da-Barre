import SwiftUI
import PulseKit

/// Settings > Apple Watch > Customize: how the watch app looks. Changes reach the watch right away.
struct WatchCustomizeView: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        @Bindable var watch = services.watch
        Form {
            Section {
                WatchPreview(prefs: watch.prefs).frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            Section("Library") {
                Picker("Layout", selection: $watch.prefs.layout) {
                    Text("List").tag(WatchPrefs.Layout.list)
                    Text("Grid").tag(WatchPrefs.Layout.grid)
                }
                .pickerStyle(.segmented)
                if watch.prefs.layout == .grid {
                    Stepper("Covers per row: \(watch.prefs.gridColumns)", value: $watch.prefs.gridColumns, in: 2...3)
                }
                Picker("Order", selection: $watch.prefs.sort) {
                    ForEach(WatchPrefs.Sort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("Only downloaded playlists", isOn: $watch.prefs.downloadedOnly)
                Toggle("Shuffle downloads button", isOn: $watch.prefs.showShuffleDownloads)
                Toggle("Song counts", isOn: $watch.prefs.showSongCounts)
            }
            Section("Now Playing") {
                Picker("Layout", selection: $watch.prefs.nowLayout) {
                    ForEach(WatchPrefs.NowLayout.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Background", selection: $watch.prefs.background) {
                    ForEach(WatchPrefs.Background.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if watch.prefs.nowLayout == .cover {
                    Toggle("Small cover next to the title", isOn: $watch.prefs.showCover)
                }
                Toggle("Digital Crown changes volume", isOn: $watch.prefs.crownVolume)
            }
            Section {
                Picker("Open to", selection: $watch.prefs.startPage) {
                    ForEach(WatchPrefs.StartPage.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            } footer: { Text("Automatic opens Now Playing when something is playing, otherwise your library.") }
            Section {
                Button("Reset to default") { watch.prefs = WatchPrefs() }
            }
        }
        .navigationTitle("Watch app")
    }
}

/// Small sketch of the watch library so you can see the layout before looking at your wrist.
private struct WatchPreview: View {
    let prefs: WatchPrefs
    var body: some View {
        RoundedRectangle(cornerRadius: 38, style: .continuous)
            .fill(.black)
            .overlay(RoundedRectangle(cornerRadius: 38, style: .continuous).strokeBorder(.gray.opacity(0.5), lineWidth: 6))
            .frame(width: 168, height: 204)
            .overlay {
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Image(systemName: "magnifyingglass").font(.caption2); Spacer(); Text("9:41").font(.caption2.bold()) }
                    Text("Library").font(.caption.bold())
                    if prefs.layout == .grid {
                        let cols = Array(repeating: GridItem(.flexible(), spacing: 5), count: prefs.gridColumns)
                        LazyVGrid(columns: cols, spacing: 5) {
                            ForEach(0..<(prefs.gridColumns * 2), id: \.self) { i in
                                RoundedRectangle(cornerRadius: 6).fill(Color(hue: Double(i) / 7, saturation: 0.55, brightness: 0.7)).aspectRatio(1, contentMode: .fit)
                            }
                        }
                    } else {
                        ForEach(0..<3, id: \.self) { i in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 4).fill(Color(hue: Double(i) / 5, saturation: 0.55, brightness: 0.7)).frame(width: 22, height: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Capsule().fill(.white.opacity(0.8)).frame(width: 60, height: 5)
                                    if prefs.showSongCounts { Capsule().fill(.white.opacity(0.35)).frame(width: 36, height: 4) }
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18).padding(.vertical, 16)
                .frame(width: 168, height: 204, alignment: .topLeading)
            }
            .padding(.vertical, 6)
    }
}
