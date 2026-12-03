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
                Picker("View", selection: $watch.prefs.layout) {
                    ForEach(WatchPrefs.Layout.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Order", selection: $watch.prefs.sort) {
                    ForEach(WatchPrefs.Sort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                NavigationLink {
                    TabOrderEditor(title: "Watch tabs", order: $watch.prefs.tabOrder, label: { $0.capitalized })
                } label: {
                    LabeledContent("Tab order", value: watch.prefs.tabOrder.prefix(3).map(\.capitalized).joined(separator: ", ") + "…")
                }
                Toggle("Only downloaded playlists", isOn: $watch.prefs.downloadedOnly)
                Toggle("Song counts", isOn: $watch.prefs.showSongCounts)
            }
            Section("Now Playing") {
                Picker("Background", selection: $watch.prefs.background) {
                    ForEach(WatchPrefs.Background.allCases, id: \.self) { Text($0.label).tag($0) }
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
                    if prefs.layout == .grid || prefs.layout == .bigGrid {
                        let cols = Array(repeating: GridItem(.flexible(), spacing: 5), count: prefs.layout == .bigGrid ? 2 : 3)
                        LazyVGrid(columns: cols, spacing: 5) {
                            ForEach(0..<(cols.count * 2), id: \.self) { i in
                                RoundedRectangle(cornerRadius: 6).fill(Color(hue: Double(i) / 7, saturation: 0.55, brightness: 0.7)).aspectRatio(1, contentMode: .fit)
                            }
                        }
                    } else {
                        ForEach(0..<(prefs.layout == .compact ? 5 : 3), id: \.self) { i in
                            HStack(spacing: 6) {
                                if prefs.layout != .compact {
                                    RoundedRectangle(cornerRadius: 4).fill(Color(hue: Double(i) / 5, saturation: 0.55, brightness: 0.7))
                                        .frame(width: 22, height: 22)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Capsule().fill(.white.opacity(0.8)).frame(width: 60, height: 5)
                                    if prefs.showSongCounts && prefs.layout != .compact { Capsule().fill(.white.opacity(0.35)).frame(width: 36, height: 4) }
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


/// Drag tabs into the order you want (used for the watch and for the iPhone's Library tabs).
struct TabOrderEditor: View {
    let title: String
    @Binding var order: [String]
    let label: (String) -> String
    var body: some View {
        List {
            Section {
                ForEach(order, id: \.self) { t in Text(label(t)) }
                    .onMove { order.move(fromOffsets: $0, toOffset: $1) }
            } footer: { Text("Drag the handles to reorder. The first tab is the one that opens first.") }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle(title)
    }
}
