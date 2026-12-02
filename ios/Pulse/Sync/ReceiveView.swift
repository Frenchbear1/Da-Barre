import SwiftUI
import VisionKit
import UniformTypeIdentifiers
import PulseKit

/// Opens the "Get playlists from your PC" sheet, optionally already pointed at a link or file.
struct ReceiveRequest: Identifiable {
    let id = UUID()
    var link: URL?
    var file: URL?
    /// Came in by cable (On My iPhone › Da Barre): delete the share file once it's imported.
    var deleteAfter = false
}

/// Get playlists from your PC: on the PC choose Share playlists > Send to phone, then scan its code here.
/// Songs, folders, covers, likes and lyrics come across over your Wi-Fi; songs you already have are matched.
struct ReceiveView: View {
    var request: ReceiveRequest
    @Environment(LibraryStore.self) private var library
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var scanning = false
    @State private var pasted = ""
    @State private var status: String?
    @State private var busy = false
    @State private var done: ShareImporter.Result?
    @State private var error: String?
    @State private var pickFile = false

    var body: some View {
        NavigationStack {
            Form {
                if let done {
                    Section {
                        Label("All done", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                        Text(summary(done))
                        Button("Close") { dismiss() }
                    }
                } else if busy {
                    Section {
                        HStack(spacing: 12) { ProgressView(); Text(status ?? "Working…") }
                        Text("Keep Da Barre open until it finishes.").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        step(1, "On your PC, open Da Barre › Settings › Share playlists (or ⋯ on a playlist › Share).")
                        step(2, "Pick the playlists, then choose **Send to phone (Wi-Fi)**. A code appears.")
                        step(3, "Scan it here. Your iPhone must be on the same Wi-Fi.")
                    } header: { Text("How it works") }
                    Section {
                        if DataScannerViewController.isSupported {
                            Button { scanning = true } label: { Label("Scan the code on your PC", systemImage: "qrcode.viewfinder") }
                        }
                        HStack {
                            TextField("Or type the link under the code", text: $pasted)
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("Get") { if let u = URL(string: pasted.trimmingCharacters(in: .whitespaces)) { Task { await fetch(u) } } }
                                .disabled(URL(string: pasted.trimmingCharacters(in: .whitespaces))?.host == nil)
                        }
                        Button { pickFile = true } label: { Label("Open a share file or folder instead", systemImage: "folder") }
                    }
                    if let error {
                        Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    }
                }
            }
            .navigationTitle("Get playlists from your PC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) } }
            .fullScreenCover(isPresented: $scanning) {
                QRScanner { code in
                    scanning = false
                    if let u = URL(string: code), u.scheme?.hasPrefix("http") == true { Task { await fetch(u) } }
                    else { error = "That code isn't a Da Barre link." }
                }
                .ignoresSafeArea()
                .overlay(alignment: .topTrailing) {
                    Button { scanning = false } label: { Image(systemName: "xmark.circle.fill").font(.largeTitle).symbolRenderingMode(.hierarchical) }
                        .padding()
                }
            }
            .fileImporter(isPresented: $pickFile, allowedContentTypes: [.zip, .folder]) { r in
                if case .success(let u) = r { Task { await importFile(u) } }
            }
            .task {
                if let l = request.link { await fetch(l) } else if let f = request.file { await importFile(f) }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func step(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.caption.bold()).frame(width: 22, height: 22).background(.tint.opacity(0.25), in: Circle())
            Text(text).font(.subheadline)
        }
    }

    private func summary(_ r: ShareImporter.Result) -> String {
        var parts = ["\(r.playlists) playlist\(r.playlists == 1 ? "" : "s")"]
        if r.added > 0 { parts.append("\(r.added) new song\(r.added == 1 ? "" : "s")") }
        if r.matched > 0 { parts.append("\(r.matched) you already had") }
        var s = parts.joined(separator: ", ") + "."
        if r.missing > 0 { s += " \(r.missing) song\(r.missing == 1 ? " wasn't" : "s weren't") included; send them with “Include song files” on." }
        return s
    }

    private func fetch(_ link: URL) async {
        busy = true; error = nil; status = "Connecting to your PC…"
        // Newer PCs share live: a manifest, then each song on its own (only the ones this phone doesn't have).
        let base = link.pathExtension.isEmpty ? (link.absoluteString.hasSuffix("/") ? link : URL(string: link.absoluteString + "/")!) : link.deletingLastPathComponent()
        do {
            var req = URLRequest(url: base.appendingPathComponent("manifest.json"), timeoutInterval: 20)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            let (mdata, mresp) = try await URLSession.shared.data(for: req)
            if (mresp as? HTTPURLResponse)?.statusCode == 200, let need = library.missingShareFiles(mdata) {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder.appendingPathComponent("audio"), withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                try mdata.write(to: folder.appendingPathComponent("manifest.json"))
                var n = 0
                for (_, file) in need.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) {
                    n += 1
                    let label = "Getting new songs… \(n) of \(need.count)"
                    status = label
                    let delegate = ProgressDelegate { p in Task { @MainActor in status = "\(label) (\(Int(p * 100))%)" } }
                    let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
                    let (tmp, resp) = try await session.download(from: base.appendingPathComponent(file))
                    session.finishTasksAndInvalidate()
                    guard (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
                    let dest = folder.appendingPathComponent(file)
                    try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: tmp, to: dest)
                }
                await importFile(folder, move: true)
                return
            }
        } catch {
            if (error as NSError).code == NSURLErrorCannotConnectToHost || (error as NSError).code == NSURLErrorTimedOut {
                self.error = "Couldn't reach your PC. Check that both are on the same Wi-Fi, and allow Da Barre on the local network (Settings › Privacy › Local Network)."
                busy = false; return
            }
        }
        // Older PCs: one zip file.
        let url = link.pathExtension.isEmpty ? base.appendingPathComponent("share.zip") : link
        status = "Downloading from your PC…"
        let delegate = ProgressDelegate { p in Task { @MainActor in status = "Downloading from your PC… \(Int(p * 100))%" } }
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        do {
            let (tmp, resp) = try await session.download(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                throw NSError(domain: "DaBarre", code: 1, userInfo: [NSLocalizedDescriptionKey: "Your PC didn't send the file. The link lasts 20 minutes; make a new one."])
            }
            let zip = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString).zip")
            try FileManager.default.moveItem(at: tmp, to: zip)
            defer { try? FileManager.default.removeItem(at: zip) }
            await importFile(zip)
        } catch {
            self.error = (error as NSError).code == NSURLErrorCannotConnectToHost || (error as NSError).code == NSURLErrorTimedOut
                ? "Couldn't reach your PC. Check that both are on the same Wi-Fi, and allow Da Barre on the local network (Settings › Privacy › Local Network)."
                : error.localizedDescription
            busy = false
        }
    }

    private func importFile(_ url: URL, move: Bool = false) async {
        busy = true; error = nil; status = "Reading the share…"
        do {
            let r = try await library.importShare(url, move: move || request.deleteAfter) { s in status = s }
            if let st = r.settings { apply(st) }
            done = r
            if request.deleteAfter { try? FileManager.default.removeItem(at: url) }
        } catch {
            self.error = error.localizedDescription
            // Don't offer the same broken file again on every launch.
            if request.deleteAfter { try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("failed")) }
        }
        busy = false
    }
}

extension ReceiveView {
    /// Sound settings from the PC (EQ, crossfade, speed, leveler). Volume stays this device's own.
    fileprivate func apply(_ s: ShareImporter.SoundSettings) {
        var p = services.player.settings
        if let v = s.speed { p.speed = Float(v) }
        if let v = s.keepPitch { p.keepPitch = v }
        if let v = s.crossfade { p.crossfade = v }
        if let v = s.fadePause { p.fadeOnPause = v }
        if let v = s.leveler { p.leveler = v }
        if let v = s.eqOn { p.eqEnabled = v }
        if let v = s.eq, v.count == p.eqGains.count { p.eqGains = v.map { Float($0) } }
        if let v = s.preamp { p.preamp = Float(v) }
        if let v = s.eqPreset { p.eqPreset = v }
        services.player.settings = p
    }
}

private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let onProgress: (Double) -> Void
    init(_ f: @escaping (Double) -> Void) { onProgress = f }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

/// Live camera QR scanner (VisionKit).
struct QRScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }
    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        var fired = false
        init(_ f: @escaping (String) -> Void) { onCode = f }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let b) = item, let s = b.payloadStringValue, !fired { fired = true; dataScanner.stopScanning(); onCode(s); return }
            }
        }
    }
}
