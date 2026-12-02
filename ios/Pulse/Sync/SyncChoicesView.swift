import SwiftUI
import PulseKit

/// Settings › Sync › Choose what syncs. Each device picks for itself, so an iPad short on space can
/// keep just a few playlists while the iPhone keeps everything.
struct SyncChoicesView: View {
    @Environment(LibraryStore.self) private var library
    @State private var sync = CloudSync.shared
    @State private var query = ""

    struct Row: Identifiable { let id: String; let name: String; let songs: Int; let here: Bool }

    /// Every playlist you have here plus any only on your other devices, A to Z.
    private var rows: [Row] {
        var out: [String: Row] = [:]
        for p in library.db.playlists.values { out[p.id] = Row(id: p.id, name: p.name, songs: p.songIDs.count, here: true) }
        for p in sync.cloudPlaylists where out[p.id] == nil { out[p.id] = Row(id: p.id, name: p.name, songs: p.songs, here: false) }
        return out.values
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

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
                Picker("Playlists", selection: $sync.choices.onlyChosen) {
                    Text("All playlists").tag(false)
                    Text("Only playlists I pick").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: { Text("Playlists on this \(device)") } footer: {
                Text(sync.choices.onlyChosen
                     ? "Only the playlists you pick below sync to this \(device), with their songs from iCloud Drive › Da Barre. Other songs are removed from this \(device) to save space; they stay in iCloud and on your other devices."
                     : "Every playlist syncs, and every song in iCloud Drive › Da Barre is downloaded here.")
            }

            if sync.choices.onlyChosen {
                let list = rows
                Section {
                    Toggle(isOn: $sync.choices.includeLiked) { Label("Liked Songs", systemImage: "heart.fill") }
                    HStack {
                        Button("Select all") { sync.choices.chosen.formUnion(list.map(\.id)) }
                        Spacer()
                        Button("Select none") { sync.choices.chosen.subtract(list.map(\.id)) }
                    }
                    .buttonStyle(.borderless).font(.subheadline.weight(.semibold))
                    if list.isEmpty {
                        Text(query.isEmpty ? "No playlists yet." : "No playlists match.").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(list) { p in
                        let on = sync.choices.chosen.contains(p.id)
                        Button {
                            if on { sync.choices.chosen.remove(p.id) } else { sync.choices.chosen.insert(p.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Group {
                                    if p.here { LibraryItemArtwork(item: .playlist(p.id), radius: 8) }
                                    else { RoundedRectangle(cornerRadius: 8).fill(.quaternary).overlay(Image(systemName: "icloud").foregroundStyle(.secondary)) }
                                }
                                .frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).foregroundStyle(.primary).lineLimit(1)
                                    Text(p.here ? "\(p.songs) songs" : "\(p.songs) songs · on your other device").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            }
                        }
                    }
                } header: {
                    HStack { Text("Pick playlists"); Spacer(); Text("\(sync.choices.chosen.count) chosen") }
                }
            }
        }
        .searchable(text: $query, prompt: "Find a playlist")
        .navigationTitle("Choose what syncs")
    }

    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
}
