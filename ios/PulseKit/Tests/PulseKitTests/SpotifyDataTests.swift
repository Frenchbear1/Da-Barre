#if os(iOS)
import XCTest
import Compression
@testable import PulseKit

final class SpotifyDataTests: XCTestCase {
    func testParsesExportAndSkipsUnknownFiles() throws {
        let history = """
        [{"endTime":"2026-01-02 10:00","artistName":"Bethel Music","trackName":"Goodness of God","msPlayed":240000},
         {"endTime":"2026-01-03 10:00","artistName":"Bethel Music","trackName":"Goodness of God","msPlayed":5000},
         {"endTime":"2026-01-04 10:00","artistName":"Bethel Music","trackName":"Goodness of God","msPlayed":200000}]
        """
        let library = #"{"tracks":[{"artist":"Hozier","album":"Hozier","track":"Take Me to Church","uri":"x"}],"albums":[]}"#
        let playlists = #"{"playlists":[{"name":"Floating","items":[{"track":{"trackName":"Some Nights","artistName":"fun.","albumName":"Some Nights","trackUri":"x"},"addedDate":"2026-07-03"}]}]}"#
        let p = SpotifyDataImporter.parse([
            ("StreamingHistory_music_0.json", Data(history.utf8)),
            ("YourLibrary.json", Data(library.utf8)),
            ("Playlist1.json", Data(playlists.utf8)),
            ("Inferences.json", Data(#"{"inferences":[]}"#.utf8)),
        ])
        XCTAssertEqual(p.data.streams, 3)
        let play = try XCTUnwrap(p.data.plays[SpotifyDataImporter.key("Goodness of God", "Bethel Music")])
        XCTAssertEqual(play.count, 2, "plays under 30 s don't count")
        XCTAssertEqual(p.liked.count, 1)
        XCTAssertEqual(p.playlists.first?.name, "Floating")
        XCTAssertEqual(p.skipped, ["Inferences.json"])
    }

    func testUnzipsDeflatedEntries() throws {
        let text = Data(String(repeating: #"{"a":1}"#, count: 200).utf8)
        var comp = Data(count: text.count + 64)
        let n = comp.withUnsafeMutableBytes { o in text.withUnsafeBytes { s in
            compression_encode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, text.count + 64, s.bindMemory(to: UInt8.self).baseAddress!, text.count, nil, COMPRESSION_ZLIB) } }
        comp = comp.prefix(n)
        let name = Data("Spotify Account Data/Test.json".utf8)
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xffff) + le16(v >> 16) }
        var z: [UInt8] = []
        z += le32(0x04034b50) + le16(20) + le16(0) + le16(8) + le16(0) + le16(0) + le32(0) + le32(comp.count) + le32(text.count) + le16(name.count) + le16(0) + [UInt8](name) + [UInt8](comp)
        let cd = z.count
        z += le32(0x02014b50) + le16(20) + le16(20) + le16(0) + le16(8) + le16(0) + le16(0) + le32(0) + le32(comp.count) + le32(text.count) + le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(0) + [UInt8](name)
        let cdLen = z.count - cd
        z += le32(0x06054b50) + le16(0) + le16(0) + le16(1) + le16(1) + le32(cdLen) + le32(cd) + le16(0)
        let files = try SpotifyDataImporter.unzipJSON(Data(z))
        XCTAssertEqual(files.first?.0, "Test.json")
        XCTAssertEqual(files.first?.1, text)
    }
}
#endif
