import SwiftUI
import PulseKit

/// "Your Library": the playlists/folders tree at the top level, with chips for the browse views
/// (Songs, Albums, Artists, Genres, Folders), list/grid layouts and sorting (web LIB_SORTS).
struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(AppServices.self) private var services
    @State private var newName = ""
    @State private var creating: CreateKind?
    @AppStorage("library.tab") private var tabRaw = LibraryTab.playlists.rawValue
    /// Your order for the tabs (drag a tab onto another to move it).
    @AppStorage("library.tabOrder") private var orderRaw = LibraryTab.allCases.map(\.rawValue).joined(separator: ",")
    @State private var editingOrder = false
    enum CreateKind: Identifiable { case playlist, folder; var id: Self { self } }

    /// Filter tabs across the top of Library (same order as the watch, plus Videos and Folders).
    enum LibraryTab: String, CaseIterable, Identifiable {
        case playlists, liked, songs, albums, artists, genres, videos, stats, folders
        var id: String { rawValue }
        var label: String { self == .playlists ? "Library" : rawValue.capitalized }
        var route: Route? {
            switch self {
            case .songs: .songs; case .liked: .liked; case .playlists: nil; case .albums: .albums
            case .artists: .artists; case .genres: .genres; case .videos: .videos; case .folders: .diskFolders; case .stats: .stats
            }
        }
    }
    private var tab: LibraryTab { let t = LibraryTab(rawValue: tabRaw) ?? .playlists; return t == .stats ? .playlists : t }
    private var order: [LibraryTab] {
        let saved = orderRaw.split(separator: ",").compactMap { LibraryTab(rawValue: String($0)) }
        // Library itself is what shows with no tab picked, and Stats lives in Settings, so neither is a chip.
        return (saved + LibraryTab.allCases.filter { !saved.contains($0) }).filter { $0 != .playlists && $0 != .stats }
    }
    private func move(_ dragged: LibraryTab, before target: LibraryTab) {
        var o = order
        guard dragged != target, let from = o.firstIndex(of: dragged) else { return }
        o.remove(at: from)
        o.insert(dragged, at: o.firstIndex(of: target) ?? o.endIndex)
        withAnimation(.snappy(duration: 0.2)) { orderRaw = o.map(\.rawValue).joined(separator: ",") }
    }

    var body: some View {
        Group {
            if let r = tab.route { RouteView(route: r) }
            else { LibraryItemsList(folderID: nil, title: "Library") }
        }
        .id(tab)
        .safeAreaInset(edge: .top, spacing: 0) { tabsRow }
        .sheet(isPresented: $editingOrder) {
            NavigationStack {
                TabOrderEditor(title: "Library filters", order: Binding(get: { order.map(\.rawValue) }, set: { orderRaw = $0.joined(separator: ",") }),
                               label: { LibraryTab(rawValue: $0)?.label ?? $0 })
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { editingOrder = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .tabTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { creating = .playlist } label: { Label("New Playlist", systemImage: "music.note.list") }
                    Button { creating = .folder } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                } label: { Image(systemName: "plus") }
            }
        }
        .alert(creating == .folder ? "New folder" : "New playlist", isPresented: Binding(get: { creating != nil }, set: { if !$0 { creating = nil } })) {
            TextField("Name", text: $newName)
            Button("Create") {
                let isFolder = creating == .folder
                let name = newName.isEmpty ? (isFolder ? "New folder" : "New playlist") : newName
                library.mutate { db in
                    if isFolder { _ = db.createFolder(named: name) } else { _ = db.createPlaylist(named: name) }
                }
                newName = ""
                tabRaw = LibraryTab.playlists.rawValue
            }
            Button("Cancel", role: .cancel) { newName = "" }
        }
    }

    private var tabsRow: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(order) { t in
                        // tap a tab to filter the library; tap it again to go back to your library
                        Button { withAnimation(.snappy(duration: 0.2)) { tabRaw = t == tab ? LibraryTab.playlists.rawValue : t.rawValue } } label: {
                            Text(t.label).font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(t == tab ? AnyShapeStyle(.tint) : AnyShapeStyle(.white.opacity(0.1)), in: Capsule())
                                .foregroundStyle(t == tab ? AnyShapeStyle(services.theme.accentInk) : AnyShapeStyle(.primary))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        // press, hold and drag a tab onto another to move it there
                        .draggable(t.rawValue) {
                            Text(t.label).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 7)
                                .background(.tint, in: Capsule()).foregroundStyle(services.theme.accentInk)
                        }
                        .dropDestination(for: String.self) { items, _ in
                            guard let raw = items.first, let d = LibraryTab(rawValue: raw) else { return false }
                            move(d, before: t); return true
                        }
                        .contextMenu {
                            Button { editingOrder = true } label: { Label("Reorder tabs…", systemImage: "arrow.up.arrow.down") }
                        }
                        .id(t)
                    }
                }
                .padding(.horizontal).padding(.vertical, 6)
            }
            .onAppear { proxy.scrollTo(tab, anchor: .center) }
        }
    }
}

/// Lists one level of the playlists/folders tree (top level or inside a folder), in list or grid
/// layout, with sort, reorder (custom order), rename, delete and move.
struct LibraryItemsList: View {
    @Environment(LibraryStore.self) private var library
    @Environment(AppServices.self) private var services
    let folderID: String?
    let title: String
    var header: AnyView? = nil
    @State private var renaming: LibraryItemID?
    @State private var renameText = ""
    @State private var moving: LibraryItemID?
    @State private var editing: LibraryItemID?

    var body: some View {
        @Bindable var services = services
        let items = sortedItems
        let layout = services.appearance.libraryLayout
        Group {
            if layout == .grid || layout == .bigGrid {
                ScrollView {
                    header?.padding(.vertical, 8)
                    // Grid: 3 across on iPhone; Large grid: 2 across (more on iPad).
                    let min: CGFloat = layout == .grid ? 104 : 160
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: min), spacing: 12)], spacing: 16) {
                        ForEach(items, id: \.self) { item in
                            NavigationLink(value: route(item)) {
                                VStack(alignment: .leading, spacing: 5) {
                                    LibraryItemArtwork(item: item, radius: layout == .grid ? 10 : 14).aspectRatio(1, contentMode: .fit)
                                    Text(library.db.name(of: item)).font(layout == .grid ? .caption.weight(.semibold) : .subheadline.weight(.semibold)).lineLimit(1)
                                    if layout == .bigGrid { Text(subtitle(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu { itemMenu(item) }
                        }
                    }
                    .padding()
                }
            } else {
                List {
                    if let header { header.listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden) }
                    ForEach(items, id: \.self) { item in
                        NavigationLink(value: route(item)) {
                            if layout == .compact {
                                // Compact: small cover, one line, count on the right.
                                HStack(spacing: 10) {
                                    LibraryItemArtwork(item: item, radius: 5).frame(width: 30, height: 30)
                                    Text(library.db.name(of: item)).font(.subheadline.weight(.medium)).lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text(countText(item)).font(.caption).foregroundStyle(.secondary)
                                }
                            } else {
                                HStack(spacing: 12) {
                                    LibraryItemArtwork(item: item, radius: 8).frame(width: 52, height: 52)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(library.db.name(of: item)).font(.body.weight(.medium)).lineLimit(1)
                                        Text(subtitle(item)).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .listRowInsets(layout == .compact ? EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16) : nil)
                        .contextMenu { itemMenu(item) }
                        .listRowBackground(Color.clear)
                    }
                    .onMove(perform: services.appearance.librarySort == .custom ? move : nil)
                }
                .listStyle(.plain)
            }
        }
        .overlay {
            if items.isEmpty && folderID != nil {
                ContentUnavailableView("Empty folder", systemImage: "folder", description: Text("Drag playlists here, or create one with +."))
            }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $services.appearance.librarySort) {
                        ForEach(LibrarySort.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("View", selection: $services.appearance.libraryLayout) {
                        ForEach(LibraryLayout.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                    }
                    if services.appearance.librarySort == .custom { EditButton() }
                } label: { Image(systemName: "arrow.up.arrow.down") }
            }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") { if let r = renaming { library.mutate { $0.rename(r, to: renameText) } } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $moving) { item in MoveItemSheet(item: item) }
        .sheet(item: $editing) { item in EditItemSheet(item: item) }
    }

    @ViewBuilder private func itemMenu(_ item: LibraryItemID) -> some View {
        Button { _ = services.player.playLibraryItem(id: item.rawID, shuffle: false) } label: { Label("Play", systemImage: "play") }
        Button { _ = services.player.playLibraryItem(id: item.rawID, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle") }
        Button { services.player.addToQueue(library.db.songIDs(in: item)) } label: { Label("Add to Queue", systemImage: "text.badge.plus") }
        Divider()
        Button { editing = item } label: { Label("Edit Details & Cover", systemImage: "pencil") }
        Button { moving = item } label: { Label("Move to Folder…", systemImage: "folder") }
        if case .playlist(let id) = item {
            Button { services.watch.syncPlaylist(id) } label: { Label("Sync to Apple Watch", systemImage: "applewatch") }
        }
        Button(role: .destructive) { library.mutate { $0.delete(item) } } label: { Label("Delete", systemImage: "trash") }
    }

    private func route(_ item: LibraryItemID) -> Route { item.isFolder ? .folder(item.rawID) : .playlist(item.rawID) }

    private func countText(_ item: LibraryItemID) -> String {
        switch item {
        case .folder(let id): "\(library.db.folders[id]?.children.count ?? 0)"
        case .playlist: "\(library.db.songIDs(in: item).count)"
        }
    }

    private func subtitle(_ item: LibraryItemID) -> String {
        switch item {
        case .folder(let id):
            let n = library.db.folders[id]?.children.count ?? 0
            return "Folder · \(n) item\(n == 1 ? "" : "s")"
        case .playlist:
            let n = library.db.songIDs(in: item).count
            return "Playlist · \(n) song\(n == 1 ? "" : "s")"
        }
    }

    private var sortedItems: [LibraryItemID] {
        let items = library.db.children(of: folderID)
        let db = library.db
        switch services.appearance.librarySort {
        case .custom: return items
        case .alphabetical: return items.sorted { TextNormalizer.sortKey(db.name(of: $0)) < TextNormalizer.sortKey(db.name(of: $1)) }
        case .added:
            func created(_ i: LibraryItemID) -> Date { i.isFolder ? db.folders[i.rawID]?.created ?? .distantPast : db.playlists[i.rawID]?.created ?? .distantPast }
            return items.sorted { created($0) > created($1) }
        case .recent:
            let rank = Dictionary(uniqueKeysWithValues: db.recentItems.enumerated().map { ($0.element, $0.offset) })
            return items.sorted { (rank[$0] ?? Int.max) < (rank[$1] ?? Int.max) }
        case .plays:
            func plays(_ i: LibraryItemID) -> Int { db.songIDs(in: i).reduce(0) { $0 + (db.playCounts[$1] ?? 0) } }
            return items.sorted { plays($0) > plays($1) }
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        var items = library.db.children(of: folderID)
        items.move(fromOffsets: source, toOffset: destination)
        library.mutate { db in
            for (i, item) in items.enumerated() { db.move(item, to: folderID, at: i) }
        }
    }
}

/// Pick a destination folder for a playlist/folder (web drag-to-nest, made tap-friendly).
struct MoveItemSheet: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    let item: LibraryItemID

    var body: some View {
        NavigationStack {
            List {
                Button { library.mutate { _ = $0.move(item, to: nil) }; dismiss() } label: { Label("Top level", systemImage: "tray") }
                ForEach(folders, id: \.folder.id) { entry in
                    Button { library.mutate { _ = $0.move(item, to: entry.folder.id) }; dismiss() } label: {
                        Label(entry.folder.name, systemImage: "folder").padding(.leading, CGFloat(entry.depth) * 16)
                    }
                    .disabled(library.db.isAncestor(item.rawID, of: .folder(entry.folder.id)) && item.isFolder)
                }
            }
            .navigationTitle("Move to")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var folders: [(folder: LibraryFolder, depth: Int)] {
        var out: [(LibraryFolder, Int)] = []
        func walk(_ items: [LibraryItemID], _ depth: Int) {
            for case .folder(let id) in items { if let f = library.db.folders[id] { out.append((f, depth)); walk(f.children, depth + 1) } }
        }
        walk(library.db.rootItems, 0)
        return out
    }
}

/// A folder inside "Your Library" (nested playlists/folders) with Play/Shuffle for everything inside.
struct LibraryFolderView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerEngine.self) private var player
    let folderID: String
    @State private var editing = false
    @State private var mixEditing: MixPair?

    var body: some View {
        let name = library.db.folders[folderID]?.name ?? "Folder"
        let count = library.db.songIDs(in: .folder(folderID)).count
        let mixOn = count > 1 && MixStore.shared.isOn(.folder(folderID))
        let hero = HeroHeader(kind: "Folder", title: name, subtitle: "\(count) songs",
                              art: { LibraryItemArtwork(item: .folder(folderID), radius: 18).onTapGesture { editing = true } },
                              onPlay: { if mixOn { MixStore.shared.play(.folder(folderID), library: library, player: player) } else { _ = player.playLibraryItem(id: folderID, shuffle: false) } },
                              onShuffle: { _ = player.playLibraryItem(id: folderID, shuffle: true) },
                              mixOn: count > 1 ? mixOn : nil,
                              onMix: { withAnimation(.snappy) { MixStore.shared.setOn(!mixOn, .folder(folderID)) } })
        Group {
            if mixOn {
                // Mix on: the folder's songs become the set (its playlists and folders come back when Mix is off)
                List {
                    hero.listRowBackground(Color.clear).listRowSeparator(.hidden)
                    MixListContent(scope: .folder(folderID), editing: $mixEditing)
                }
                .listStyle(.plain)
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
                .mixSupport(scope: .folder(folderID), active: true, editing: $mixEditing)
            } else {
                LibraryItemsList(folderID: folderID, title: name, header: AnyView(hero))
            }
        }
        .onAppear { library.noteOpened(.folder(folderID)) }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { editing = true } label: { Image(systemName: "pencil.circle") }.accessibilityLabel("Edit folder") } }
        .sheet(isPresented: $editing) { EditItemSheet(item: .folder(folderID)) }
    }
}
