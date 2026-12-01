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
}
#endif
