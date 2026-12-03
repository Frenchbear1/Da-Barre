import SwiftUI
import PulseKit

/// Settings › Hidden songs: unhide, or delete the files for good. Deleted songs are remembered
/// (removed-songs.json in Files › Da Barre), so a new copy is hidden as soon as it turns up, and your
/// other devices delete their copies too.
struct HiddenSongsView: View {
    private struct Gone: Identifiable { let id: String; let entry: HiddenSongs.Entry }
    @Environment(LibraryStore.self) private var library
    @Environment(UIState.self) private var ui
    @Environment(AppServices.self) private var services
    @State private var confirmDelete = false

    var body: some View {
        let hidden = library.hiddenSongs
        let removed = library.hidden.removed.map { Gone(id: $0.key, entry: $0.value) }.sorted { $0.entry.at > $1.entry.at }
        List {
            Section {
                if hidden.isEmpty {
                    Text("Nothing hidden. Hide a song from its ⋯ menu, CarPlay's Now Playing, or by holding the title on your watch.")
                        .foregroundStyle(.secondary)
                }
                ForEach(hidden) { s in
                    HStack(spacing: 12) {
                        ArtworkView(key: s.artworkKey, radius: 8).frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).lineLimit(1)
                            Text(s.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Unhide") { library.setHidden([s.id], false); CloudSync.shared.sync() }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            } header: { Text(hidden.isEmpty ? "Hidden" : "Hidden · \(hidden.count)") } footer: {
                Text("Hidden songs never play or show up: not in playlists, shuffle, CarPlay, widgets or on your watch, and not on your other devices either.")
            }
            if !hidden.isEmpty {
                Section {
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete \(hidden.count) song file\(hidden.count == 1 ? "" : "s")", systemImage: "trash")
                    }
                } footer: { Text("Deletes the files from Da Barre's folder and remembers them, so a copy you import later stays hidden. Your PC moves its copies to the Recycle Bin when it next syncs.") }
            }
            if !removed.isEmpty {
                Section {
                    ForEach(Array(removed.prefix(400))) { g in
                        let fp = g.id, e = g.entry
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.title).lineLimit(1)
                                Text("\(e.artist) · \(e.at.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("Allow again") { library.allowAgain(fp); CloudSync.shared.sync() }
                                .buttonStyle(.borderless).font(.caption)
                        }
                    }
                    ShareLink(item: HiddenSongs.logURL) { Label("Share the list (JSON)", systemImage: "square.and.arrow.up") }
                } header: { Text("Deleted for good · \(removed.count)") }
            }
        }
        .navigationTitle("Hidden songs")
        .confirmationDialog("Delete \(hidden.count) hidden song file\(hidden.count == 1 ? "" : "s")?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                let n = library.deleteHidden()
                ui.toast = "Deleted \(n) song\(n == 1 ? "" : "s")"
                CloudSync.shared.sync()
            }
        } message: { Text("This can't be undone.") }
    }
}
