import CoreGraphics
import Foundation
import XCTest
@testable import ArtScraper

private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name).json"))
}

private func item(_ id: String = "1", title: String? = nil, alt: String? = nil, details: String? = nil,
                  domain: String? = nil, link: String? = nil, width: Int = 1000) -> MediaItem {
    MediaItem(id: FlexibleID(value: id), src: URL(string: "https://i.pinimg.com/originals/ab/\(id).jpg")!,
              alt: alt, title: title, resolution: [width, 1000], domain: domain, link: link, details: details)
}

final class ParsingTests: XCTestCase {
    func testSearchPagesAndBookmark() throws {
        let first = try PinterestParsing.searchPage(fixture("search_page1"))
        XCTAssertEqual(first.items.count, 8)
        XCTAssertNotNil(first.bookmark)
        XCTAssertNotNil(first.items[0].resolution)
        XCTAssertEqual(first.items[0].source, "pinterest")
        XCTAssertNil(try PinterestParsing.searchPage(fixture("search_page2")).bookmark, "-end- ukončí stránkování")
    }

    func testBoard() throws {
        XCTAssertGreaterThan(try PinterestParsing.board(fixture("board_info")).pinCount, 0)
        XCTAssertFalse(try PinterestParsing.feedPage(fixture("board_pins")).items.isEmpty)
    }

    func testVisualKeepsMetadata() throws {
        let page = try PinterestParsing.visualPage(fixture("visual"))
        XCTAssertEqual(page.items.count, 8)
        XCTAssertNotNil(page.bookmark)
        XCTAssertTrue(page.items.contains { $0.domain != nil })
        XCTAssertTrue(page.items.contains { $0.alt != nil })
    }

    func testOneBadPinDoesNotFailPage() throws {
        let data = Data(#"{"status":"success","data":[{"id":"1"},{"id":"2","image_medium_url":"https://i.pinimg.com/a.jpg"}]}"#.utf8)
        XCTAssertEqual(try PinterestParsing.visualPage(data).items.map(\.id.value), ["2"])
    }

    func testChangedFormatIsAnErrorNotEmptyResult() {
        for body in [#"{"foo":1}"#, #"{"resource_response":{"data":{"pins":[]}}}"#,
                     #"{"resource_response":{"data":{"results":[{"type":"pin","id":"1","media":{}}]}}}"#] {
            XCTAssertThrowsError(try PinterestParsing.searchPage(Data(body.utf8))) { error in
                guard case PinterestError.schemaChanged = error else { return XCTFail("\(error)") }
            }
        }
    }

    func testInput() throws {
        XCTAssertEqual(try SearchInput.parse("Luc Tuymans"), .query("Luc Tuymans"))
        XCTAssertEqual(try SearchInput.parse("https://cz.pinterest.com/anna/art/"), .board(user: "anna", slug: "art", section: nil))
        XCTAssertEqual(try SearchInput.parse("pinterest.com/anna/art/oil"), .board(user: "anna", slug: "art", section: "oil"))
        XCTAssertEqual(try SearchInput.parse("https://www.pinterest.com/search/pins/?q=otto%20dix"), .query("otto dix"))
        XCTAssertThrowsError(try SearchInput.parse("https://pin.it/abc"))
        XCTAssertThrowsError(try SearchInput.parse("https://www.pinterest.com/pin/123/"))
    }
}

final class NameMatcherTests: XCTestCase {
    private let tuymans = NameMatcher(name: "Luc Tuymans")

    private func grade(_ value: MediaItem, hits: Int = 1) -> Evidence { tuymans.evidence(for: value, queryHits: hits).grade }

    func testGrades() {
        XCTAssertEqual(grade(item(title: "Luc Tuymans, Gaskamer", domain: "tate.org.uk")), .confirmed)
        XCTAssertEqual(grade(item(title: "Tuymans, Luc", domain: "example.com")), .probable)
        XCTAssertEqual(grade(item(title: "Untitled", link: "https://x.com/luc-tuymans-kitchen")), .probable)
        XCTAssertEqual(grade(item(alt: "Luc Tuyman painting")), .uncertain)
        XCTAssertEqual(grade(item(alt: "Luc Tuymens painting")), .probable)
        XCTAssertEqual(grade(item(title: "a kitchen")), .uncertain)
        XCTAssertEqual(grade(item(title: "a kitchen"), hits: 3), .probable)
    }

    func testTrustedDomains() {
        XCTAssertTrue(tuymans.isTrusted(domain: "en.wikipedia.org"))
        XCTAssertTrue(tuymans.isTrusted(domain: "davidzwirner.com"))
        XCTAssertTrue(tuymans.isTrusted(domain: "luctuymans.be"))
        XCTAssertFalse(tuymans.isTrusted(domain: "google.com"))
        XCTAssertFalse(tuymans.isTrusted(domain: "nottate.org.uk"))
    }

    func testShortSurnameDoesNotMatchFirstName() {
        let dix = NameMatcher(name: "Otto Dix")
        XCTAssertEqual(dix.evidence(for: item(title: "Otto Mueller")).grade, .uncertain)
        XCTAssertEqual(dix.evidence(for: item(title: "Otto Dix portrait")).grade, .probable)
    }

    func testMuseumTextIsNotDroppedAsAI() {
        let museum = item(title: "Luc Tuymans", details: "A work inspired by photographs, later shown as digital art", domain: "moma.org")
        XCTAssertEqual(ResultFilters().apply([museum], matcher: tuymans).count, 1)
        let fake = item(title: "Luc Tuymans style, Midjourney", domain: "example.com")
        XCTAssertTrue(ResultFilters().apply([fake], matcher: tuymans).isEmpty)
    }
}

final class FilterAndRankTests: XCTestCase {
    func testKeywordsAndSize() {
        let items = [item("1", title: "Portrét muže", width: 500), item("2", title: "Still life", width: 2000)]
        var filters = ResultFilters()
        filters.include = ResultFilters.terms("portret, landscape")
        XCTAssertEqual(filters.apply(items, matcher: nil).map(\.id.value), ["1"])
        filters.include = []
        filters.minWidth = 1000
        XCTAssertEqual(filters.apply(items, matcher: nil).map(\.id.value), ["2"])
    }

    func testRankKeepsWebResultsNearTop() {
        let pins = (0..<20).map { item("p\($0)", title: "Luc Tuymans") }
        let web = [item("w", title: "Luc Tuymans", domain: "tate.org.uk"), item("x", title: "Luc Tuymans")]
        let ranked = TextSearch.rank(pinterest: pins, web: web, hits: [:], matcher: NameMatcher(name: "Luc Tuymans"))
        XCTAssertEqual(ranked[0].id.value, "w")
        XCTAssertLessThan(ranked.firstIndex { $0.id.value == "x" }!, 4)
    }

    func testQueries() {
        XCTAssertEqual(TextSearch.queries(for: "Otto Dix", styles: [], isArtist: false), ["Otto Dix"])
        XCTAssertEqual(TextSearch.queries(for: "Otto Dix", styles: ["prints"], isArtist: true).prefix(2), ["Otto Dix prints", "Otto Dix"])
    }

    func testIntersectionStaysOnSameScale() {
        XCTAssertEqual(ImageSearch.combine([0.8, 0.8], .intersection)!, 0.8, accuracy: 0.001)
        XCTAssertEqual(ImageSearch.combine([0.4, 1.0], .any), 0.4)
        XCTAssertGreaterThan(ImageSearch.combine([0.4, 1.0], .intersection)!, 0.4)
    }

    func testDownloadCandidates() {
        let pin = item("7")
        XCTAssertEqual(Downloader.candidates(for: pin).map(\.pathExtension), ["jpg", "png"])
        let web = MediaItem(id: FlexibleID(value: "w"), src: URL(string: "https://example.com/a/236x/b.jpg")!, source: "google")
        XCTAssertEqual(Downloader.candidates(for: web), [web.src])
    }

    func testRows() {
        let rows = JustifiedRows.build((0..<9).map { item("\($0)") }, width: 700, targetHeight: 200, spacing: 10)
        XCTAssertEqual(rows.map(\.items.count), [3, 3, 3])
        XCTAssertEqual(rows[0].height, (700 - 20) / 3, accuracy: 0.001)
    }
}

final class ImageToolsTests: XCTestCase {
    private func png(width: Int, height: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.5, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ImageTools.jpeg(context.makeImage()!, maxSide: max(width, height))!
    }

    func testCropStaysInsideImage() throws {
        let cut = try XCTUnwrap(ImageTools.queryJPEG(png(width: 400, height: 200), crop: CropRect(x: 0.9, y: -1, w: 3, h: 3)))
        let image = try XCTUnwrap(ImageTools.orientedImage(cut, maxSide: 1200))
        XCTAssertEqual([image.width, image.height], [40, 200])
    }

    func testBrokenDataGivesNil() {
        XCTAssertNil(ImageTools.queryJPEG(Data("x".utf8), crop: .full))
    }
}

/// Spouští se jen s `ARTSCRAPER_LIVE=1`.
final class LiveTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ARTSCRAPER_LIVE"] == "1", "živé testy vypnuté")
    }

    func testArtistSearch() async throws {
        let start = Date()
        let outcome = try await TextSearch.run(TextSearchRequest(text: "Luc Tuymans", limit: 300))
        let grades = Dictionary(grouping: outcome.items, by: { $0.evidence! }).mapValues(\.count)
        print("LIVE artist: \(outcome.items.count) za \(Int(Date().timeIntervalSince(start))) s, doložené \(grades[.confirmed] ?? 0), pravděpodobné \(grades[.probable] ?? 0), nejisté \(grades[.uncertain] ?? 0), varování \(outcome.warnings)")
        XCTAssertGreaterThan(outcome.items.count, 150)
    }

    func testVisualSearchAndDownload() async throws {
        let seed = try await PinterestClient.shared.search("Luc Tuymans painting").items
        let data = await Thumbnails.data(for: seed[0].previewURL)
        let query = try XCTUnwrap(ImageTools.queryJPEG(try XCTUnwrap(data), crop: CropRect(x: 0.1, y: 0.1, w: 0.8, h: 0.8)))
        let start = Date()
        let outcome = try await ImageSearch.run(ImageSearchRequest(queries: [query], limit: 250))
        print("LIVE image: \(outcome.items.count) za \(Int(Date().timeIntervalSince(start))) s, nejbližší \(outcome.items.first?.matchScore ?? -1), se zdrojem \(outcome.items.filter { $0.domain != nil }.count), varování \(outcome.warnings)")
        XCTAssertGreaterThan(outcome.items.count, 50)

        let folder = FileManager.default.temporaryDirectory.appending(path: "artscraper-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try await Downloader.fetch(seed[0], into: folder)
        XCTAssertGreaterThan(try Data(contentsOf: file).count, 5000)
    }

    func testBoard() async throws {
        let outcome = try await TextSearch.run(TextSearchRequest(text: "https://www.pinterest.com/shelleyhill1/art/", limit: 80, deduplicate: false))
        print("LIVE board: \(outcome.items.count)")
        XCTAssertGreaterThan(outcome.items.count, 40)
    }
}

final class QualityTests: XCTestCase {
    private func sized(_ id: String, _ width: Int, _ height: Int, bytes: Int? = nil, verified: Bool = true) -> MediaItem {
        var value = item(id)
        value.resolution = [width, height]
        value.fileBytes = bytes
        value.sizeVerified = verified
        return value
    }

    func testResolutionShapeAndCompression() {
        let items = [sized("small", 800, 600), sized("tall", 2000, 3000, bytes: 1_500_000),
                     sized("wide", 3000, 2000, bytes: 100_000)]
        var filter = QualityFilter(minMegapixels: 2)
        XCTAssertEqual(filter.apply(items, checking: false).map(\.id.value), ["tall", "wide"])
        filter.hideCompressed = true
        XCTAssertEqual(filter.apply(items, checking: false).map(\.id.value), ["tall"])
        filter = QualityFilter(orientation: .landscape, sort: .resolution)
        XCTAssertEqual(filter.apply(items, checking: false).map(\.id.value), ["wide", "small"])
        XCTAssertEqual(QualityFilter(minShortSide: 1200).apply(items, checking: false).count, 2)
    }

    func testUnverifiedSizeWaitsForProbe() {
        let items = [sized("preview", 474, 300, verified: false)]
        XCTAssertEqual(QualityFilter(minMegapixels: 2).apply(items, checking: true).count, 1)
        XCTAssertEqual(QualityFilter(minMegapixels: 2).apply(items, checking: false).count, 0)
    }

    func testHeaderParsing() throws {
        XCTAssertEqual(ImageProbe.totalBytes(contentRange: "bytes 0-131071/845213"), 845213)
        let context = CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let jpeg = try XCTUnwrap(ImageTools.jpeg(context.makeImage()!, maxSide: 320))
        let size = try XCTUnwrap(ImageProbe.dimensions(jpeg))
        XCTAssertEqual([size.width, size.height], [320, 200])
    }
}

final class LiveProbeTests: XCTestCase {
    func testProbeReturnsOriginalSize() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ARTSCRAPER_LIVE"] == "1", "živé testy vypnuté")
        let pins = try await PinterestClient.shared.search("Luc Tuymans painting").items.prefix(12)
        var matching = 0, found = 0
        for pin in pins {
            guard let info = await ImageProbe.probe(pin) else { continue }
            found += 1
            if pin.resolution == [info.width, info.height] && info.bytes != nil { matching += 1 }
        }
        print("LIVE probe: \(found)/\(pins.count), shoda s Pinterestem \(matching)")
        XCTAssertGreaterThan(found, 8)
        XCTAssertGreaterThan(matching, 8)
    }
}

private final class Script: @unchecked Sendable {
    var replies: [(String, Int)]
    var bodies: [[String: Any]] = []
    init(_ replies: [(String, Int)]) { self.replies = replies }
    var transport: OpenRouter.Transport {
        { request in
            self.bodies.append(try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any])
            let next = self.replies.removeFirst()
            return (Data(next.0.utf8), next.1)
        }
    }
}

@MainActor private final class FakeHost: AssistantHost {
    var assistantContext = "test"
    var calls: [OpenRouter.ToolCall] = []
    func cancelAssistantWork() {}
    func perform(_ call: OpenRouter.ToolCall) async -> ToolOutput {
        calls.append(call)
        return ToolOutput(text: "ok", images: [("#1 obraz", Data([1, 2, 3]))])
    }
}

@MainActor final class AssistantTests: XCTestCase {
    private let toolCall = #"{"choices":[{"message":{"role":"assistant","content":null,"reasoning_details":[{"x":1}],"tool_calls":[{"id":"c1","type":"function","function":{"name":"hide_results","arguments":"{\"numbers\":[2],\"reason\":\"foto\"}"}}]}}],"usage":{"cost":0.01}}"#
    private let answer = #"{"choices":[{"message":{"role":"assistant","content":"Hotovo."}}],"usage":{"cost":0.002}}"#

    private func store(_ script: Script, _ host: FakeHost) -> AssistantStore {
        let store = AssistantStore(host: host, defaults: UserDefaults(suiteName: UUID().uuidString)!, transport: script.transport)
        store.key = "test"
        return store
    }

    func testToolLoopReturnsResultAndImages() async {
        let script = Script([(toolCall, 200), (answer, 200)]), host = FakeHost()
        let assistant = store(script, host)
        assistant.send("skryj fotky")
        await assistant.waitUntilIdle()
        XCTAssertEqual(host.calls.first?.name, "hide_results")
        XCTAssertEqual(assistant.messages.last?.text, "Hotovo.")
        XCTAssertEqual(assistant.cost, 0.012, accuracy: 0.0001)
        let sent = script.bodies[1]["messages"] as! [[String: Any]]
        XCTAssertEqual(sent.map { $0["role"] as! String }, ["system", "user", "assistant", "tool", "user"])
        XCTAssertNotNil(sent[2]["reasoning_details"], "zpráva modelu se vrací beze změny")
    }

    func testErrorIsShownAndHistoryStaysUsable() async {
        let script = Script([(#"{"error":{"message":"x"}}"#, 401), (answer, 200)]), host = FakeHost()
        let assistant = store(script, host)
        assistant.send("a")
        await assistant.waitUntilIdle()
        XCTAssertEqual(assistant.messages.last?.role, .error)
        assistant.send("b")
        await assistant.waitUntilIdle()
        XCTAssertEqual((script.bodies[1]["messages"] as! [[String: Any]]).count, 2)
    }
}

@MainActor final class AssistantToolTests: XCTestCase {
    private func call(_ name: String, _ json: String = "{}") -> OpenRouter.ToolCall {
        OpenRouter.ToolCall(id: "c", name: name, arguments: Data(json.utf8))
    }

    private func store() -> AppStore {
        let store = AppStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let items = (1...30).map { index in
            var value = item("\(index)")
            value.resolution = index <= 20 ? [3000, 2000] : [600, 400]
            value.sizeVerified = true
            return value
        }
        store.loadForTesting(items)
        return store
    }

    private func numbers(_ output: ToolOutput) -> [Int] {
        output.images.compactMap { Int($0.label.dropFirst().prefix { $0.isNumber }) }
    }

    func testFiltersHideSelectAndRestore() async {
        let store = store()
        _ = await store.perform(call("set_filters", #"{"min_megapixels":2}"#))
        XCTAssertEqual(store.results.count, 20)
        _ = await store.perform(call("set_filters", #"{"min_megapixels":0}"#))
        for position in 1...30 { _ = store.number(for: store.results[position - 1].id) }
        _ = await store.perform(call("hide_results", #"{"numbers":[1,2,99],"reason":"foto"}"#))
        XCTAssertEqual(store.results.count, 28)
        let selected = await store.perform(call("select_results", #"{"numbers":[1,3]}"#))
        XCTAssertEqual(store.selectedIDs.map(\.value), ["3"])
        XCTAssertTrue(selected.text.contains("není"))
        _ = await store.perform(call("show_hidden"))
        XCTAssertEqual(store.results.count, 30)
    }

    /// Po skrytí z první stránky se při dalším prohlížení nic nepřeskočí.
    func testLookingContinuesAfterHiding() async {
        let store = store()
        _ = await store.perform(call("look_at_results", #"{"count":10}"#))
        XCTAssertEqual(store.seenByAssistant.count, 10)
        for position in 1...5 { _ = store.number(for: store.results[position - 1].id) }
        _ = await store.perform(call("hide_results", #"{"numbers":[1,2,3,4,5],"reason":"x"}"#))
        _ = await store.perform(call("look_at_results", #"{"count":24}"#))
        XCTAssertEqual(store.seenByAssistant.count, 30)
    }

    func testSearchWithoutSourcesSaysSo() async {
        let store = store()
        store.usePinterest = false
        store.useGoogle = false
        let output = await store.perform(call("search", #"{"query":"x"}"#))
        XCTAssertFalse(output.text.contains("Hotovo"), output.text)
    }

    func testLiveSearchAndLook() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ARTSCRAPER_LIVE"] == "1", "živé testy vypnuté")
        let store = AppStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        store.resultLimit = 30
        let found = await store.perform(call("search", #"{"query":"Luc Tuymans","is_artist":true,"styles":["paintings"]}"#))
        XCTAssertTrue(found.text.contains("Hotovo"), found.text)
        let looked = await store.perform(call("look_at_results", #"{"count":6}"#))
        print("LIVE assistant: \(found.text) | náhledů \(looked.images.count) | \(numbers(looked))")
        XCTAssertGreaterThan(looked.images.count, 3)
    }
}
