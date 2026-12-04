import ImageIO
import SwiftUI
import XCTest
@testable import MiaoChat

@MainActor
final class InlineCardPageTests: XCTestCase {
    func testLegacySnapshotWithoutCatalogCreatesBasicTextRoot() throws {
        let json = #"{"id":"legacy","segment_index":0,"offset":0,"revision":1,"summary":"","components":[{"id":"root","component":"Text","text":"Legacy card"}],"state":{},"state_revision":0}"#.data(using: .utf8)!
        let card = try APIConfig.makeDecoder().decode(InlineUICard.self, from: json)
        XCTAssertNil(card.catalogId)
        let runtime = CardRuntime()
        runtime.apply(card)
        XCTAssertEqual(runtime.surface?.rootNode?.type, "Text")
        XCTAssertEqual(runtime.renderCatalog.id, CardRuntime.catalog.id)
    }

    func testCatalogSnapshotCreatesSeraiTableRoot() throws {
        let json = #"{"id":"page","segment_index":0,"offset":0,"revision":1,"summary":"","components":[{"id":"root","component":"Table","rows":[["Version","1.2"],["Description","Longer text"]]}],"state":{},"state_revision":0,"catalog_id":"urn:serai:catalog:v1"}"#.data(using: .utf8)!
        let card = try APIConfig.makeDecoder().decode(InlineUICard.self, from: json)
        XCTAssertEqual(card.catalogId, "urn:serai:catalog:v1")
        let runtime = CardRuntime()
        runtime.apply(card)
        XCTAssertEqual(runtime.surface?.rootNode?.type, "Table")
        XCTAssertEqual(runtime.renderCatalog.id, CardRuntime.seraiCatalog.id)
        let node = try XCTUnwrap(runtime.surface?.rootNode)
        XCTAssertEqual(InlineCardTable.rows(in: node).map(\.cells), [["Version", "1.2"], ["Description", "Longer text"]])

        var updated = card
        updated.components[0]["rows"] = .object(["@path": .string("/info")])
        updated.state["info"] = .array([.array([.string("Version"), .string("2.0")])])
        updated.revision += 1
        runtime.apply(updated)
        let bound = try XCTUnwrap(runtime.surface?.rootNode)
        XCTAssertEqual(InlineCardTable.rows(in: bound).map(\.cells), [["Version", "2.0"]])
        updated.stateRevision += 1
        updated.state["info"] = .array([.array([.string("Version"), .string("2.1")])])
        runtime.apply(updated)
        XCTAssertEqual(InlineCardTable.rows(in: try XCTUnwrap(runtime.surface?.rootNode)).map(\.cells), [["Version", "2.1"]])
    }
    func testTableWidthFollowsBoundRowsWithoutHeaders() throws {
        let data = #"{"id":"matrix","catalog_id":"urn:serai:catalog:v2","segment_index":0,"offset":0,"revision":1,"state_revision":0,"summary":"","components":[{"id":"root","component":"Table","rows":{"@path":"/rows"}}],"state":{"rows":[["A","B"]]}}"#.data(using: .utf8)!
        let runtime = CardRuntime()
        runtime.apply(try APIConfig.makeDecoder().decode(InlineUICard.self, from: data))
        let node = try XCTUnwrap(runtime.surface?.rootNode)
        XCTAssertEqual(InlineCardTable.rows(in: node).map(\.cells), [["A", "B"]])
        let wide = (1...12).map(String.init)
        runtime.surface?.dataModel.set("/rows", value: .array([
            .array(wide.map { .string($0) }), .array([.string("solo")]), .array([]),
            .array([.null, .integer(5), .boolean(true)])
        ]))
        let changed = try XCTUnwrap(runtime.surface?.rootNode)
        XCTAssertEqual(InlineCardTable.rows(in: changed).map(\.cells),
                       [wide, ["solo"], [], ["", "5", "true"]])
    }

    func testExportIncludesLastHorizontalItem() throws {
        let runtime = CardRuntime()
        let payload = #"""
        {"id":"sheet","offset":0,"segment_index":0,"summary":"Menu","revision":1,"state_revision":0,
         "catalog_id":"urn:serai:catalog:v1","state":{"last":"Last item"},
         "components":[{"id":"root","component":"Column","children":["list","export"]},
         {"id":"list","component":"List","direction":"horizontal","children":["first","second","third","fourth"]},
         {"id":"first","component":"Text","text":"First"},{"id":"second","component":"Text","text":"Second"},
         {"id":"third","component":"Text","text":"Third"},{"id":"fourth","component":"Text","text":{"@path":"/last"}},
         {"id":"export","component":"Button","child":"label","action":{"event":{"name":"serai_export","context":{"target":"list"}}}},
         {"id":"label","component":"Text","text":"Export"}]}
        """#
        runtime.apply(try APIConfig.makeDecoder().decode(InlineUICard.self, from: Data(payload.utf8)))
        runtime.exportSizes["list"] = CGSize(width: 220, height: 30)
        func png() throws -> CGImage {
            let bytes = try InlineCardExport.png(target: "list", runtime: runtime, environment: .init())
            let src = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
            return try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        }
        let image = try png()
        XCTAssertGreaterThan(image.height, 90)
        runtime.surface?.dataModel.set("/last", value: .string("Changed last item"))
        XCTAssertNotEqual(try png().dataProvider?.data as Data?, image.dataProvider?.data as Data?)
    }

    func testOldClientTableTemplateReadsPairs() throws {
        let json = #"""
        {"id":"old","offset":0,"segment_index":0,"summary":"Prices","revision":1,"state_revision":0,
         "state":{"prices":[["Tea","8"]]},"components":[
         {"id":"root","component":"Column","children":{"path":"/prices","componentId":"row"}},
         {"id":"row","component":"Row","children":["key","value"]},
         {"id":"key","component":"Text","text":{"@path":"0"}},
         {"id":"value","component":"Text","text":{"@path":"1"}}]}
        """#
        let runtime = CardRuntime()
        runtime.apply(try APIConfig.makeDecoder().decode(InlineUICard.self, from: Data(json.utf8)))
        let row = try XCTUnwrap(runtime.surface?.rootNode?.children(for: "children").first)
        XCTAssertEqual(row.children(for: "children").compactMap { $0.string(for: "text") }, ["Tea", "8"])
    }
}
