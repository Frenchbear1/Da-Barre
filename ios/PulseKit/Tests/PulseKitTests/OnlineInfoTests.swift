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
        XCTAssertEqual(p.background, .cover)
        XCTAssertEqual(p.nowLayout, .cover)
    }
}

#if os(iOS)
final class ShareZipTests: XCTestCase {
    /// Builds a stored ZIP the way the Windows app does and reads it back.
    func testReadsStoredZip() throws {
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xffff) + le16((v >> 16) & 0xffff) }
        let name = Array("manifest.json".utf8), body = Array(#"{"playlists":[],"tracks":{}}"#.utf8)
        var z: [UInt8] = le32(0x04034b50) + le16(20) + le16(0x800) + le16(0) + le16(0) + le16(0) + le32(0) + le32(body.count) + le32(body.count) + le16(name.count) + le16(0) + name + body
        let cd = z.count
        z += le32(0x02014b50) + le16(20) + le16(20) + le16(0x800) + le16(0) + le16(0) + le16(0) + le32(0) + le32(body.count) + le32(body.count) + le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(0) + name
        let cdSize = z.count - cd
        z += le32(0x06054b50) + le16(0) + le16(0) + le16(1) + le16(1) + le32(cdSize) + le32(cd) + le16(0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t.zip")
        try Data(z).write(to: url)
        let zip = try ShareImporter.Zip(url)
        XCTAssertEqual(try zip.data("manifest.json").map { String(decoding: $0, as: UTF8.self) }, String(decoding: body, as: UTF8.self))
    }
}
#endif
