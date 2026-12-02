import XCTest
@testable import PulseKit

final class OnlineInfoTests: XCTestCase {
    func testTitleVariants() {
        let v = OnlineLyrics.titleVariants("I Surrender (feat. Someone) - Live [Official Audio]")
        XCTAssertEqual(v.first, "I Surrender - Live")
        XCTAssertTrue(v.contains("I Surrender"))
    }

    func testArtistVariants() {
        XCTAssertEqual(OnlineLyrics.artistVariants("Hillsong Worship, Matt Crocker & Brooke Ligertwood"),
                       ["Hillsong Worship", "Matt Crocker", "Brooke Ligertwood"])
    }

    #if os(iOS)
    func testRecognizedWordsBecomeLines() {
        var words: [(String, Double)] = []
        for i in 0..<20 { words.append(("word\(i)", Double(i) * 0.3 + (i >= 10 ? 3 : 0))) }
        let lrc = LyricsRecognizer.lrc(from: words) ?? ""
        let lines = lrc.split(separator: "\n")
        XCTAssertGreaterThanOrEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasPrefix("[00:00.00] Word0"))
        XCTAssertNil(LyricsRecognizer.lrc(from: [("hi", 0)]))
    }
    #endif

    func testWatchPrefsTolerateMissingKeys() throws {
        let p = try JSONDecoder().decode(WatchPrefs.self, from: Data(#"{"layout":"grid"}"#.utf8))
        XCTAssertEqual(p.layout, .grid)
        XCTAssertEqual(p.gridColumns, 2)
        XCTAssertEqual(p.background, .blurredCover)
    }
}
