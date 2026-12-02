import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import PulseKit

/// Edit a playlist or folder: cover (Photos, paste, Files, AI prompt, auto mosaic), name, description.
/// Matches the web/Windows "Edit details" + "AI cover prompt" dialogs.
struct EditItemSheet: View {
    let item: LibraryItemID
    var startWithAI = false
    @Environment(LibraryStore.self) private var library
    @Environment(UIState.self) private var ui
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var summary = ""
    @State private var photo: PhotosPickerItem?
    @State private var pickFile = false
    @State private var showAI = false
    @State private var style: CoverPrompt.Style = .auto
    @State private var copied = false

    private var hasCustomCover: Bool {
        switch item {
        case .playlist(let id): library.db.playlists[id]?.artworkKey != nil
        case .folder(let id): library.db.folders[id]?.artworkKey != nil
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 14) {
                        PhotosPicker(selection: $photo, matching: .images) {
                            LibraryItemArtwork(item: item, radius: 18)
                                .frame(width: 180, height: 180)
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: "photo.badge.plus").font(.title3).padding(10)
                                        .background(.ultraThinMaterial, in: Circle()).padding(8)
                                }
                        }
                        .buttonStyle(.plain)
                        HStack(spacing: 10) {
                            PhotosPicker(selection: $photo, matching: .images) { coverButton("Photos", "photo.on.rectangle") }
                            Button { pasteImage() } label: { coverButton("Paste", "doc.on.clipboard") }
                            Button { pickFile = true } label: { coverButton("Files", "folder") }
                            if hasCustomCover {
                                Button { library.setCover(nil, for: item); ui.toast = "Back to the automatic cover" } label: { coverButton("Auto", "square.grid.2x2") }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }

                Section("Details") {
                    TextField("Name", text: $name)
                    if !item.isFolder {
                        TextField("Description (also used for the AI cover prompt)", text: $summary, axis: .vertical).lineLimit(2...5)
                    }
                }

                if !item.isFolder {
                    Section {
                        DisclosureGroup(isExpanded: $showAI) {
                            Text("Paste this into ChatGPT, Gemini or any image generator, save the picture, then tap Photos or Paste above.")
                                .font(.footnote).foregroundStyle(.secondary)
                            Picker("Style", selection: $style) {
                                ForEach(CoverPrompt.Style.allCases) { Text($0.label).tag($0) }
                            }
                            Text(prompt).font(.callout).textSelection(.enabled)
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                            Button {
                                UIPasteboard.general.string = prompt
                                copied = true
                                Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                            } label: { Label(copied ? "Copied" : "Copy prompt", systemImage: copied ? "checkmark" : "doc.on.doc") }
                            HStack {
                                Link(destination: URL(string: "https://chatgpt.com/")!) { Label("ChatGPT", systemImage: "arrow.up.right.square") }
                                Spacer()
                                Link(destination: URL(string: "https://gemini.google.com/app")!) { Label("Gemini", systemImage: "arrow.up.right.square") }
                            }
                            .font(.subheadline)
                        } label: {
                            Label("Make a cover with AI", systemImage: "sparkles")
                        }
                    }
                }
            }
            .navigationTitle(item.isFolder ? "Edit Folder" : "Edit Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let n = name.trimmingCharacters(in: .whitespaces)
                        library.mutate { db in
                            if !n.isEmpty { db.rename(item, to: n) }
                            if case .playlist(let id) = item { db.playlists[id]?.summary = summary }
                        }
                        dismiss()
                    }
                }
            }
            .onChange(of: photo) { _, p in
                guard let p else { return }
                Task {
                    if let d = try? await p.loadTransferable(type: Data.self) { setCover(d) }
                    photo = nil
                }
            }
            .fileImporter(isPresented: $pickFile, allowedContentTypes: [.image]) { r in
                guard case .success(let u) = r else { return }
                let ok = u.startAccessingSecurityScopedResource()
                defer { if ok { u.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: u) { setCover(d) }
            }
            .onAppear {
                name = library.db.name(of: item)
                if case .playlist(let id) = item { summary = library.db.playlists[id]?.summary ?? "" }
                showAI = startWithAI
            }
        }
    }

    private var prompt: String {
        var p = CoverPrompt.make(item: item, library: library, style: style)
        if !summary.isEmpty, case .playlist(let id) = item, library.db.playlists[id]?.summary != summary {
            p = p.replacingOccurrences(of: "\". ", with: "\". The playlist is about: \(summary). ", options: [], range: p.range(of: "\". "))
        }
        return p
    }

    private func coverButton(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.title3)
            Text(title).font(.caption.weight(.medium))
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func pasteImage() {
        if let img = UIPasteboard.general.image, let d = img.pngData() { setCover(d) }
        else { ui.toast = "Copy a picture first, then tap Paste" }
    }

    private func setCover(_ data: Data) {
        guard UIImage(data: data) != nil else { ui.toast = "That isn't a picture"; return }
        library.setCover(data, for: item)
        ui.toast = "Cover updated"
    }
}

/// The same AI cover prompt the web and Windows app copy.
enum CoverPrompt {
    enum Style: String, CaseIterable, Identifiable {
        case auto, minimal, abstract, photo, retro, neon, anime
        var id: String { rawValue }
        var label: String { self == .anime ? "Illustrated" : rawValue.capitalized }
        var text: String {
            switch self {
            case .auto: "a bold, modern, minimal album-cover aesthetic"
            case .photo: "a cinematic, moody photograph with shallow depth of field and film grain"
            case .abstract: "abstract generative art with flowing gradients, liquid shapes and soft glow"
            case .retro: "a retro 80s/90s print look: risograph texture, halftone dots, slightly faded inks"
            case .anime: "a lush anime-style illustration with dramatic lighting"
            case .minimal: "an ultra-minimal design: one striking symbol on a clean background, lots of negative space"
            case .neon: "a neon-lit night scene, synthwave glow, reflections on wet streets"
            }
        }
    }

    @MainActor static func make(item: LibraryItemID, library: LibraryStore, style: Style) -> String {
        let songs = library.db.songIDs(in: item).compactMap { library.song($0) }
        func top(_ values: [String], _ n: Int) -> [String] {
            var c: [String: Int] = [:]
            for v in values { for x in v.split(whereSeparator: { $0 == ";" || $0 == "," }) { let k = x.trimmingCharacters(in: .whitespaces); if !k.isEmpty { c[k, default: 0] += 1 } } }
            return c.sorted { $0.value > $1.value }.prefix(n).map(\.key)
        }
        let genres = top(songs.map(\.genre), 3), artists = top(songs.map(\.displayArtist), 4)
        let years = songs.map(\.year).filter { $0 > 0 }.sorted()
        let era = years.isEmpty ? "" : years.first == years.last ? "\(years[0])" : "\(years.first!)–\(years.last!)"
        var colors: [String] = []
        for s in songs { if let k = s.artworkKey { let c = library.accentHex(forArtwork: k); if !colors.contains(c) { colors.append(c) } }; if colors.count == 4 { break } }
        let name = library.db.name(of: item)
        var p = "Create a square (1:1) playlist cover image, 2048×2048, for a music playlist called \"\(name)\". "
        if case .playlist(let id) = item, let d = library.db.playlists[id]?.summary, !d.isEmpty { p += "The playlist is about: \(d). " }
        if !genres.isEmpty { p += "Musical vibe: \(genres.joined(separator: ", ")). " }
        if !artists.isEmpty { p += "It features artists like \(artists.joined(separator: ", ")) — capture their mood, but do not depict them or use their logos. " }
        if !era.isEmpty { p += "Era: \(era). " }
        p += "Style: \(style.text). "
        if !colors.isEmpty { p += "Suggested color palette: \(colors.joined(separator: ", ")). " }
        p += "Strong central focal point that still reads well as a small thumbnail. No text, no letters, no watermarks, no borders."
        return p
    }
}
