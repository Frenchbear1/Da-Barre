import SwiftUI
import PulseKit

/// Settings › Sync › Choose what syncs. Each device picks for itself, so an iPad short on space can
/// keep just a few playlists while the iPhone keeps everything.
struct SyncChoicesView: View {
    @State private var sync = CloudSync.shared
    @State private var query = ""

    var body: some View {
        @Bindable var sync = sync
        Form {
            Section {
                Toggle(isOn: $sync.choices.playlists) { Label("Playlists & folders", systemImage: "music.note.list") }
                Toggle(isOn: $sync.choices.likes) { Label("Liked songs", systemImage: "heart") }
                Toggle(isOn: $sync.choices.stats) { Label("Play counts & history", systemImage: "chart.bar") }
                Toggle(isOn: $sync.choices.settings) { Label("Settings & look", systemImage: "paintbrush") }
            } header: { Text("Sync with your other devices") } footer: {
                Text("Lyrics travel with the songs themselves and are found again automatically.")
            }

            Section {
                Picker("Songs on this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")", selection: $sync.choices.onlyChosen) {
                    Text("Everything").tag(false)
                    Text("Only playlists I pick").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: { Text("Songs on this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")") } footer: {
                Text(sync.choices.onlyChosen
                     ? "Only the songs in these playlists are downloaded from iCloud Drive here. Others are removed from this device to save space; they stay in iCloud and on your other devices."
                     : "Every song in iCloud Drive › Da Barre is downloaded here.")
            }

            if sync.choices.onlyChosen {
                Section {
                    Toggle(isOn: $sync.choices.includeLiked) { Label("Liked Songs", systemImage: "heart.fill") }
                    if sync.cloudPlaylists.isEmpty {
                        Text("Your playlists appear here once iCloud has synced them from your other device.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(sync.cloudPlaylists.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }, id: \.id) { p in
                        Button {
                            if sync.choices.chosen.contains(p.id) { sync.choices.chosen.remove(p.id) } else { sync.choices.chosen.insert(p.id) }
                        } label: {
                            HStack {
                                Image(systemName: sync.choices.chosen.contains(p.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(sync.choices.chosen.contains(p.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                VStack(alignment: .leading) {
                                    Text(p.name).foregroundStyle(.primary)
                                    Text("\(p.songs) songs").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    HStack { Text("Keep on this device"); Spacer(); Text("\(sync.choices.chosen.count) chosen") }
                }
            }
        }
        .searchable(text: $query, prompt: "Find a playlist")
        .navigationTitle("Choose what syncs")
    }
}
