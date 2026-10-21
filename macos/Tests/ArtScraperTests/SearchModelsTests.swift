import XCTest
@testable import ArtScraper

final class SearchModelsTests: XCTestCase {
    func testFlexibleIDDecodesStringAndInteger() throws {
        XCTAssertEqual(try JSONDecoder().decode(FlexibleID.self, from: Data("\"abc\"".utf8)).value, "abc")
        XCTAssertEqual(try JSONDecoder().decode(FlexibleID.self, from: Data("42".utf8)).value, "42")
    }

    func testMediaItemDecodesBackendProvenanceAndObjectResolution() throws {
        let json = #"{"id":"p1","src":"https://example.test/image.jpg","title":"Study","origin":"https://museum.example/work","domain":"museum.example","resolution":{"x":1600,"y":900}}"#
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.dimensions, "1600 × 900")
        XCTAssertEqual(item.sourceURL?.host, "museum.example")
        XCTAssertEqual(item.domain, "museum.example")
    }
    func testAnalysisThumbnailUsesPinterestVariantAndPreservesOtherSources() throws {
        let json = #"{"id":"p1","src":"https://i.pinimg.com/originals/a/b/test.jpg"}"#
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.thumbnailURL.absoluteString, "https://i.pinimg.com/236x/a/b/test.jpg")
        XCTAssertEqual(item.src.absoluteString, "https://i.pinimg.com/originals/a/b/test.jpg")
    }

    func testSearchProgressEventDecodes() throws {
        let data = Data(#"{"type":"progress","pct":42,"found":120}"#.utf8)
        let event = try JSONDecoder().decode(StreamEvent.self, from: data)
        XCTAssertEqual(event.pct, 42)
        XCTAssertEqual(event.found, 120)
    }
}
