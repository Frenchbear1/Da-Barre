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

final class LyricsAlignerTests: XCTestCase {
    /// An extended version: the chorus is sung three times, recognition gets some words wrong,
    /// and there's an extra spontaneous line the online lyrics don't have.
    func testAlignsRepeatsAndKeepsExtraParts() {
        let reference = """
        [00:10.00] Amazing grace how sweet the sound
        [00:15.00] That saved a wretch like me
        [00:20.00] [Chorus]
        [00:20.50] My chains are gone I've been set free
        """
        var heard: [LyricsAligner.Word] = []
        func sing(_ text: String, at t: Double) {
            for (i, w) in text.split(separator: " ").enumerated() { heard.append((String(w), t + Double(i) * 0.4)) }
        }
        sing("amazing grays how sweet the sound", at: 12)
        sing("that save a wretch like me", at: 18)
        sing("my chain is gone ive been set free", at: 30)
        sing("my chains are gone ive been set free", at: 200)
        sing("we lift our hands to you tonight", at: 260)
        sing("my chains are gone i've been set free", at: 400)
        let lrc = LyricsAligner.align(heard: heard, reference: reference)
        let lines = LyricsParser.parse(lrc ?? "", source: "t").synced ?? []
        XCTAssertEqual(lines.filter { $0.text == "My chains are gone I've been set free" }.count, 3)
        XCTAssertEqual(lines.first?.text, "Amazing grace how sweet the sound")
        XCTAssertEqual(lines.first?.time ?? 0, 12, accuracy: 0.01)
        XCTAssertTrue(lines.contains { $0.text.lowercased().hasPrefix("we lift our hands") && abs($0.time - 260) < 0.01 })
        XCTAssertEqual(lines.last?.time ?? 0, 400, accuracy: 0.01)
    }

    func testSameWord() {
        XCTAssertTrue(LyricsAligner.same("grace", "grase"))
        XCTAssertTrue(LyricsAligner.same("praise", "praises"))
        XCTAssertFalse(LyricsAligner.same("love", "lift"))
    }
}
