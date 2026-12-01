import Foundation
import AVFoundation
import UIKit
import Observation
import PulseKit

/// One video file in a linked folder or in "On This iPhone".
struct VideoItem: Codable, Hashable, Identifiable, Sendable {
    var id: String            // rootID + "/" + relativePath
    var rootID: String
    var relativePath: String
    var name: String
    var folder: String        // containing folder, relative to the root ("" = top)
    var size: Int64
    var modified: Date
    var duration: Double      // seconds, 0 until read
    var width: Int
    var height: Int
}

/// The phone app's videos: found in the same folders as the music (linked folders and On This
/// iPhone), plus anything added from Photos. Only formats iOS can play are listed (MP4, MOV, M4V,
/// 3GP) - MKV, AVI, WebM and the rest need the Windows app's converter.
@MainActor @Observable
final class VideoLibrary {
    static let shared = VideoLibrary()

    nonisolated static let playableExtensions: Set<String> = ["mp4", "m4v", "mov", "3gp", "3g2"]
    private static let storeURL = AppGroup.file("videos.json")
    static var photosFolder: URL {
        let u = LibraryStore.documentsURL.appendingPathComponent("Videos", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private static let thumbDir: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("VideoThumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    private(set) var items: [VideoItem] = []
    private(set) var isScanning = false
    private var library: LibraryStore { AppServices.shared.library }

    private init() {
        items = JSONFile.read([VideoItem].self, from: Self.storeURL) ?? []
    }

    func url(for v: VideoItem) -> URL? {
        guard let root = library.db.roots.first(where: { $0.id == v.rootID }), let base = library.url(for: root) else { return nil }
        return base.appendingPathComponent(v.relativePath)
    }

    // MARK: Scanning

    /// Walks every library folder for videos. Cheap: file listing off the main thread, then the
    /// duration/size of new files only. Music-only .mp4 / .m4v files (no picture) are skipped.
    func rescan() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        let roots: [(String, URL)] = library.db.roots.compactMap { r in library.url(for: r).map { (r.id, $0) } }
        let known = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let found = await Task.detached(priority: .utility) { () -> [VideoItem] in
            var out: [VideoItem] = []
            for (rootID, base) in roots { out += Self.walk(rootID: rootID, base: base, known: known) }
            return out
        }.value
        var result: [VideoItem] = []
        for var v in found {
            if v.duration == 0, let u = urlFor(rootID: v.rootID, rel: v.relativePath) {
                let asset = AVURLAsset(url: u)
                guard let track = try? await asset.loadTracks(withMediaType: .video).first else { continue }   // audio-only file
                if let d = try? await asset.load(.duration) { v.duration = max(0.01, d.seconds.isFinite ? d.seconds : 0.01) }
                if let s = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform) {
                    let r = CGRect(origin: .zero, size: s).applying(t)
                    v.width = Int(abs(r.width)); v.height = Int(abs(r.height))
                }
            }
            result.append(v)
        }
        items = result
        try? JSONFile.write(items, to: Self.storeURL)
        trimThumbnails()
    }

    private func urlFor(rootID: String, rel: String) -> URL? {
        guard let root = library.db.roots.first(where: { $0.id == rootID }), let base = library.url(for: root) else { return nil }
        return base.appendingPathComponent(rel)
    }

    nonisolated private static func walk(rootID: String, base: URL, known: [String: VideoItem]) -> [VideoItem] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = fm.enumerator(at: base, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let basePath = base.standardizedFileURL.path
        var out: [VideoItem] = []
        for case let url as URL in walker {
            guard playableExtensions.contains(url.pathExtension.lowercased()),
                  let rv = try? url.resourceValues(forKeys: Set(keys)), rv.isRegularFile == true else { continue }
            var rel = url.standardizedFileURL.path
            if rel.hasPrefix(basePath) { rel = String(rel.dropFirst(basePath.count)) }
            if rel.hasPrefix("/") { rel.removeFirst() }
            let id = rootID + "/" + rel
            let size = Int64(rv.fileSize ?? 0), mod = rv.contentModificationDate ?? .distantPast
            if var old = known[id] {
                if old.size != size || old.modified != mod { old.size = size; old.modified = mod; old.duration = 0 }
                out.append(old); continue
            }
            let folder = (rel as NSString).deletingLastPathComponent
            out.append(VideoItem(id: id, rootID: rootID, relativePath: rel, name: url.deletingPathExtension().lastPathComponent,
                                 folder: folder, size: size, modified: mod, duration: 0, width: 0, height: 0))
        }
        return out
    }

    // MARK: Adding and removing

    /// Copies a video picked from Photos into On This iPhone/Videos and lists it.
    func add(fileAt temp: URL, suggestedName: String?) async {
        let ext = temp.pathExtension.isEmpty ? "mov" : temp.pathExtension
        var name = (suggestedName?.isEmpty == false ? suggestedName! : "Video \(Date().formatted(.dateTime.year().month().day().hour().minute()))")
            .replacingOccurrences(of: "/", with: "-")
        var dest = Self.photosFolder.appendingPathComponent(name).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            name = "\(suggestedName ?? "Video") \(n)"; n += 1
            dest = Self.photosFolder.appendingPathComponent(name).appendingPathExtension(ext)
        }
        do { try FileManager.default.moveItem(at: temp, to: dest) } catch { try? FileManager.default.copyItem(at: temp, to: dest) }
        await rescan()
    }

    /// Deletes the file (only videos stored in On This iPhone; linked folders are the user's).
    func delete(_ v: VideoItem) async {
        guard v.rootID == LibraryRoot.documentsID, let u = url(for: v) else { return }
        try? FileManager.default.removeItem(at: u)
        try? FileManager.default.removeItem(at: thumbURL(v))
        items.removeAll { $0.id == v.id }
        try? JSONFile.write(items, to: Self.storeURL)
    }

    // MARK: Thumbnails (cached JPEGs, made on demand)

    private func thumbURL(_ v: VideoItem) -> URL {
        // FNV-1a: stable across launches (Swift's hashValue isn't).
        var h: UInt64 = 0xcbf29ce484222325
        for b in "\(v.id)|\(v.size)|\(v.modified.timeIntervalSince1970)".utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        let key = String(h, radix: 36)
        return Self.thumbDir.appendingPathComponent(key + ".jpg")
    }

    private var making: [String: Task<UIImage?, Never>] = [:]

    func thumbnail(_ v: VideoItem) async -> UIImage? {
        let file = thumbURL(v)
        if let data = try? Data(contentsOf: file), let img = UIImage(data: data) { return img }
        if let t = making[v.id] { return await t.value }
        guard let src = url(for: v) else { return nil }
        let t = Task.detached(priority: .utility) { () -> UIImage? in
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: src))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 480)
            let at = CMTime(seconds: min(10, max(1, v.duration * 0.1)), preferredTimescale: 600)
            guard let cg = try? await gen.image(at: at).image else { return nil }
            let img = UIImage(cgImage: cg)
            if let jpg = img.jpegData(compressionQuality: 0.75) { try? jpg.write(to: file, options: .atomic) }
            return img
        }
        making[v.id] = t
        let img = await t.value
        making[v.id] = nil
        return img
    }

    private func trimThumbnails() {
        let keep = Set(items.map { thumbURL($0).lastPathComponent })
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.thumbDir, includingPropertiesForKeys: nil)) ?? []
        for f in files where !keep.contains(f.lastPathComponent) { try? FileManager.default.removeItem(at: f) }
    }
}
