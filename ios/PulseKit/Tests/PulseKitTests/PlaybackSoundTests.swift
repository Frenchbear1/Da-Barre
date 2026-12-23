#if os(iOS)
import XCTest
import AVFoundation
@testable import PulseKit

/// Plays a generated tone through the real PlayerEngine (simulator audio) and checks that
/// something actually comes out of the main mixer.
@MainActor
final class PlaybackSoundTests: XCTestCase {
    private func writeTone(to url: URL, seconds: Double = 4, rate: Double = 44_100) throws {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
        let n = AVAudioFrameCount(seconds * rate)
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n)!
        buf.frameLength = n
        for c in 0..<2 { for i in 0..<Int(n) { buf.floatChannelData![c][i] = 0.5 * sin(Float(i) * 2 * .pi * 440 / Float(rate)) } }
        try file.write(from: buf)
    }

    func testPlaybackProducesSound() async throws {
        let docs = LibraryStore.documentsURL
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try writeTone(to: docs.appendingPathComponent("tone-test.wav"))
        let library = LibraryStore.shared
        await library.load()
        await library.rescan(rootID: LibraryRoot.documentsID)
        let ids = Array(library.db.songs.keys)
        XCTAssertFalse(ids.isEmpty, "scan found no songs")

        let player = PlayerEngine.shared
        player.attach(library: library)
        player.play(ids, from: nil)
        player.setOutputMeter(true)
        try await Task.sleep(nanoseconds: 2_500_000_000)
        print("PLAYBACK-DIAG isPlaying=\(player.isPlaying) time=\(player.currentTime) peak=\(player.outputPeak) error=\(player.lastError ?? "none")")
        XCTAssertNil(player.lastError)
        XCTAssertTrue(player.isPlaying)
        XCTAssertGreaterThan(player.currentTime, 0.5, "playhead didn't move")
        XCTAssertGreaterThan(player.outputPeak, 0.01, "engine is running but silent")
    }

    /// Resuming after a pause re-opens the song; that isn't another play.
    func testResumingDoesNotCountAnotherPlay() async throws {
        let docs = LibraryStore.documentsURL
        try writeTone(to: docs.appendingPathComponent("tone-long.wav"), seconds: 12)
        let library = LibraryStore.shared
        await library.load()
        await library.rescan(rootID: LibraryRoot.documentsID)
        let id = try XCTUnwrap(library.db.songs.values.first { $0.fileName == "tone-long.wav" }?.id)
        let player = PlayerEngine.shared
        player.attach(library: library)
        let before = library.db.playCounts[id] ?? 0
        player.play([id], from: nil)
        player.seek(to: 6.5)
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(library.db.playCounts[id] ?? 0, before + 1)
        player.pause()
        try await Task.sleep(nanoseconds: 1_900_000_000)
        let at = player.currentTime
        player.play()
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertTrue(player.isPlaying)
        XCTAssertGreaterThan(player.currentTime, at + 0.3, "didn't carry on after the pause")
        XCTAssertEqual(library.db.playCounts[id] ?? 0, before + 1, "resuming counted as another play")
        player.pause()
    }

    // MARK: Streaming (Sounds tab)

    private func remoteSong(_ id: String) throws -> Song {
        SlowServer.data = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "stream", withExtension: "mp3", subdirectory: "Fixtures")))
        StreamDownload.protocolClasses = [SlowServer.self]
        let rel = "sounds/\(id).mp3"
        try? FileManager.default.removeItem(at: LibraryStore.extraDir.appendingPathComponent(rel))
        var s = Song(id: id, rootID: LibraryStore.extraRootID, relativePath: rel, fileName: id, directories: [], title: id)
        s.duration = 24
        s.remoteURL = URL(string: "https://slow.test/\(id).mp3")
        return s
    }

    func testStreamedSoundStartsQuicklyAndKeepsGoing() async throws {
        let library = LibraryStore.shared, player = PlayerEngine.shared
        await library.load()
        player.attach(library: library)
        let song = try remoteSong("stream-a")
        library.addExtras([song])
        let began = Date()
        player.play([song.id], from: nil)
        XCTAssertTrue(player.isBuffering)
        while player.isBuffering && Date().timeIntervalSince(began) < 8 { try await Task.sleep(nanoseconds: 50_000_000) }
        let wait = Date().timeIntervalSince(began)
        print("PLAYBACK-DIAG stream started after \(wait)s")
        XCTAssertLessThan(wait, 4, "waited for (nearly) the whole file")
        player.setOutputMeter(false); player.setOutputMeter(true)
        try await Task.sleep(nanoseconds: 9_000_000_000)   // the download (about 6 s) ends in the middle of this
        print("PLAYBACK-DIAG stream time=\(player.currentTime) duration=\(player.duration) peak=\(player.outputPeak) buffering=\(player.isBuffering)")
        XCTAssertEqual(player.currentTime, 9, accuracy: 2, "stalled or jumped while streaming")
        XCTAssertGreaterThan(player.outputPeak, 0.01)
        XCTAssertEqual(player.duration, 24, accuracy: 1)
        player.setOutputMeter(false); player.setOutputMeter(true)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertGreaterThan(player.outputPeak, 0.01, "went silent after the download finished")
        player.pause()
    }

    func testPausingWhileLoadingStaysPaused() async throws {
        let library = LibraryStore.shared, player = PlayerEngine.shared
        await library.load()
        player.attach(library: library)
        let song = try remoteSong("stream-b")
        library.addExtras([song])
        player.play([song.id], from: nil)
        try await Task.sleep(nanoseconds: 150_000_000)
        player.pause()
        try await Task.sleep(nanoseconds: 9_000_000_000)
        XCTAssertFalse(player.isPlaying, "started by itself after being paused")
        player.play()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertTrue(player.isPlaying)
        XCTAssertGreaterThan(player.currentTime, 0.3)
        player.pause()
    }
}

/// Serves `data` at about 60 KB/s, like a slow file server.
final class SlowServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var data = Data()
    private var stopped = false
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "slow.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let all = Self.data
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                                              headerFields: ["Content-Length": "\(all.count)", "Content-Type": "audio/mpeg"])!, cacheStoragePolicy: .notAllowed)
        send(all, from: 0)
    }
    private func send(_ all: Data, from i: Int) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { [self] in
            guard !stopped else { return }
            let j = min(all.count, i + 15_000)
            client?.urlProtocol(self, didLoad: all.subdata(in: i..<j))
            if j < all.count { send(all, from: j) } else { client?.urlProtocolDidFinishLoading(self) }
        }
    }
    override func stopLoading() { stopped = true }
}
#endif
