import XCTest
import AVFoundation
@testable import PulseKit

/// Every background sound renders, isn't silent, isn't clipping, and has no NaNs.
final class SoundSynthTests: XCTestCase {
    func testAllSoundsRender() async throws {
        SoundSynth.seconds = 6
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snd-\(UUID().uuidString)")
        for sound in AmbientSound.all {
            let url = dir.appendingPathComponent(sound.relativePath)
            try await SoundSynth.render(sound, to: url)
            let f = try AVAudioFile(forReading: url)
            let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
            try f.read(into: buf)
            var peak: Float = 0, sum: Float = 0
            let n = Int(buf.frameLength)
            for c in 0..<Int(buf.format.channelCount) {
                let p = buf.floatChannelData![c]
                for i in 0..<n { XCTAssertFalse(p[i].isNaN, sound.id); peak = max(peak, abs(p[i])); sum += p[i] * p[i] }
            }
            let rms = (sum / Float(max(1, n * 2))).squareRoot()
            print("SOUND-DIAG \(sound.id) seconds=\(Double(f.length) / f.fileFormat.sampleRate) peak=\(peak) rms=\(rms)")
            XCTAssertGreaterThan(rms, 0.005, "\(sound.id) is near silent")
            XCTAssertLessThan(peak, 1.0, "\(sound.id) clips")
        }
    }
}
