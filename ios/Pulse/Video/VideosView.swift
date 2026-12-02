import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import PulseKit

/// Library > Videos: every playable video in your folders and On This iPhone. Show as a grid or as
/// rows per folder (scroll sideways), pick the tile size, sort, search, and add videos from Photos.
struct VideosView: View {
    private var videos: VideoLibrary { .shared }
    @AppStorage("videos.layout") private var layout = "grid"       // grid | folders
    @AppStorage("videos.size") private var size = 1.0              // 0 small ... 2 large
    @AppStorage("videos.sort") private var sort = "date"           // date | name | length | size
    @State private var query = ""
    @State private var playing: VideoItem?
    @State private var picks: [PhotosPickerItem] = []
    @State private var importing = 0
    @State private var showPhotos = false
    @State private var fileMode: FileMode?

    enum FileMode: Identifiable { case files, folder; var id: Self { self } }

    private var tileWidth: CGFloat { [120, 165, 230][max(0, min(2, Int(size.rounded())))] }

    private var shown: [VideoItem] {
        var list = videos.visible
        if !query.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.folder.localizedCaseInsensitiveContains(query) } }
        switch sort {
        case "name": list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case "length": list.sort { $0.duration > $1.duration }
        case "size": list.sort { $0.size > $1.size }
        default: list.sort { $0.modified > $1.modified }
        }
        return list
    }

    var body: some View {
        let list = shown
        ScrollView {
            if list.isEmpty {
                ContentUnavailableView {
                    Label(videos.isScanning ? "Looking for videos…" : "No videos yet", systemImage: "film.stack")
                } description: {
                    Text("Videos in your linked folders show up here (MP4, MOV, M4V). Add them from Photos, Files, or a whole folder.")
                } actions: { addMenu(label: "Add Videos") }
                .padding(.top, 60)
            } else if layout == "folders" {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(groups(list), id: \.0) { folder, items in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(folder.isEmpty ? "Videos" : (folder as NSString).lastPathComponent)
                                .font(.title3.weight(.bold)).padding(.horizontal)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: 12) {
                                    ForEach(items) { v in tile(v).frame(width: tileWidth) }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 12)], spacing: 16) {
                    ForEach(list) { v in tile(v) }
                }
                .padding()
            }
        }
        .navigationTitle("Videos")
        .searchable(text: $query, prompt: "Search videos")
        .refreshable { await videos.rescan() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { addMenu(label: nil) }
            ToolbarItem(placement: .topBarTrailing) { viewMenu }
        }
        .overlay(alignment: .bottom) {
            if importing > 0 {
                Label("Adding \(importing) video\(importing == 1 ? "" : "s")…", systemImage: "arrow.down.circle")
                    .font(.subheadline.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 9).glass(radius: 999).padding(.bottom, 90)
            }
        }
        .onChange(of: picks) { _, new in importPicks(new) }
        .photosPicker(isPresented: $showPhotos, selection: $picks, maxSelectionCount: 50, matching: .videos, preferredItemEncoding: .current)
        .fileImporter(isPresented: Binding(get: { fileMode != nil }, set: { if !$0 { fileMode = nil } }),
                      allowedContentTypes: fileMode == .folder ? [.folder] : [.movie, .video, .mpeg4Movie, .quickTimeMovie],
                      allowsMultipleSelection: true) { result in
            let mode = fileMode
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            if mode == .folder {
                let lib = VideoLibrary.shared; Task { for u in urls { await lib.addFolder(u) } }
            } else {
                importing += urls.count
                let lib = VideoLibrary.shared
                Task {
                    await withTaskGroup(of: Void.self) { g in
                        for u in urls { g.addTask { await lib.add(fileAt: u, suggestedName: u.deletingPathExtension().lastPathComponent, move: false) } }
                        for await _ in g { importing -= 1 }
                    }
                }
            }
        }
        .task { await videos.rescan() }
        .fullScreenCover(item: $playing) { v in
            if let u = videos.url(for: v) {
                VideoPlayerScreen(url: u, title: v.name).ignoresSafeArea()
            } else {
                ContentUnavailableView("Can't open this video", systemImage: "exclamationmark.triangle",
                                       description: Text("Its folder isn't available. Re-link it in Settings."))
            }
        }
    }

    private func groups(_ list: [VideoItem]) -> [(String, [VideoItem])] {
        var order: [String] = []; var map: [String: [VideoItem]] = [:]
        for v in list { let k = v.folder; if map[k] == nil { order.append(k) }; map[k, default: []].append(v) }
        return order.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { ($0, map[$0]!) }
    }

    private func tile(_ v: VideoItem) -> some View {
        Button { playing = v } label: {
            VStack(alignment: .leading, spacing: 5) {
                VideoThumb(video: v)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        if v.duration > 0 {
                            Text(Self.time(v.duration)).font(.caption2.weight(.semibold)).monospacedDigit()
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.black.opacity(0.6), in: Capsule()).padding(6)
                        }
                    }
                Text(v.name).font(.subheadline.weight(.medium)).lineLimit(2)
                if size > 0.5 {
                    Text(ByteCountFormatter.string(fromByteCount: v.size, countStyle: .file)
                         + (v.height > 0 ? " · \(v.height)p" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { playing = v } label: { Label("Play", systemImage: "play.fill") }
            if let u = videos.url(for: v) { ShareLink(item: u) { Label("Share", systemImage: "square.and.arrow.up") } }
            if v.rootID == LibraryRoot.documentsID {
                Button(role: .destructive) { Task { await videos.delete(v) } } label: { Label("Delete from iPhone", systemImage: "trash") }
            }
        }
    }

    private var viewMenu: some View {
        Menu {
            Picker("Show as", selection: $layout) {
                Label("Grid", systemImage: "square.grid.2x2").tag("grid")
                Label("Rows by folder", systemImage: "rectangle.split.3x1").tag("folders")
            }
            Picker("Size", selection: $size) {
                Text("Small").tag(0.0); Text("Medium").tag(1.0); Text("Large").tag(2.0)
            }
            Picker("Sort", selection: $sort) {
                Text("Newest").tag("date"); Text("Name").tag("name"); Text("Longest").tag("length"); Text("Largest").tag("size")
            }
        } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
    }

    private func addMenu(label: String?) -> some View {
        Menu {
            Button { showPhotos = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
            Button { fileMode = .files } label: { Label("From Files", systemImage: "doc") }
            Button { fileMode = .folder } label: { Label("Link a Folder", systemImage: "folder.badge.plus") }
        } label: {
            if let label { Label(label, systemImage: "plus") } else { Image(systemName: "plus") }
        }
    }

    /// Several at a time; each shows up as soon as it's in.
    private func importPicks(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        picks = []
        importing += items.count
        let lib = VideoLibrary.shared
        Task {
            await withTaskGroup(of: Void.self) { g in
                for item in items {
                    g.addTask {
                        if let movie = try? await item.loadTransferable(type: PickedMovie.self) {
                            await lib.add(fileAt: movie.url, suggestedName: nil)
                        }
                    }
                }
                for await _ in g { importing -= 1 }
            }
        }
    }

    static func time(_ s: Double) -> String {
        let t = Int(s.rounded()); let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}

/// Thumbnail made on demand and cached on disk.
struct VideoThumb: View {
    let video: VideoItem
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Rectangle().fill(.white.opacity(0.08))
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: "film").font(.title2).foregroundStyle(.secondary) }
        }
        .task(id: video.id) { image = await VideoLibrary.shared.thumbnail(video) }
    }
}

/// A video handed over by the Photos picker, copied to a temp file we own.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)
            // Moving is instant; fall back to a copy if the system file can't be moved.
            do { try FileManager.default.moveItem(at: received.file, to: dest) } catch { try FileManager.default.copyItem(at: received.file, to: dest) }
            return PickedMovie(url: dest)
        }
    }
}
