import A2UISwiftUI
import ImageIO
#if os(macOS)
import AppKit
#endif
import SwiftUI
import XCTest
@testable import MiaoChat

@MainActor
final class InlinePageExportV2Tests: XCTestCase {
    private func runtime(listVisible: String, last: String = "THIRD") throws -> CardRuntime {
        let payload = #"""
        {"id":"v2rail","offset":0,"segment_index":0,"summary":"Rail","revision":1,"state_revision":0,
         "catalog_id":"\#(InlineUICard.pageCatalogId)","state":{"last":"\#(last)"},"components":[
         {"id":"root","component":"Column","children":["list"]},
         {"id":"list","component":"List","direction":"horizontal","visible":\#(listVisible),"children":["first","second","third"]},
         {"id":"first","component":"Card","child":"firstText"},{"id":"firstText","component":"Text","text":"FIRST"},
         {"id":"second","component":"Card","child":"secondText"},{"id":"secondText","component":"Text","text":"SECOND"},
         {"id":"third","component":"Card","child":"thirdText"},{"id":"thirdText","component":"Text","text":{"@path":"/last"}}]}
        """#
        let runtime = CardRuntime()
        runtime.apply(try APIConfig.makeDecoder().decode(InlineUICard.self, from: Data(payload.utf8)))
        runtime.exportSizes["list"] = CGSize(width: 360, height: 80)
        return runtime
    }

    private func image(_ runtime: CardRuntime, target: String) throws -> CGImage {
        let bytes = try InlineCardExport.png(target: target, runtime: runtime, environment: .init())
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    func testVisibleThreeExportsSingleRowAndLastItemAffectsPixels() throws {
        let runtime = try runtime(listVisible: "3")
        let first = try image(runtime, target: "list")
        XCTAssertLessThan(first.height, first.width / 2)
        runtime.surface?.dataModel.set("/last", value: .string("THIRD CHANGED WITH A LONG LABEL"))
        let changed = try image(runtime, target: "list")
        XCTAssertNotEqual(changed.dataProvider?.data as Data?, first.dataProvider?.data as Data?)
        XCTAssertLessThan(changed.height, changed.width / 2)
    }

    func testVisibleOnePointTwoDoesNotTruncateRemainingItems() throws {
        let runtime = try runtime(listVisible: "1.2")
        let image = try image(runtime, target: "list")
        XCTAssertGreaterThan(image.height, 80)
    }

    func testFrameAspectPreservesLongTextAndExportsPng() throws {
        let payload = #"""
        {"id":"v2frame","offset":0,"segment_index":0,"summary":"Frame","revision":1,"state_revision":0,
         "catalog_id":"\#(InlineUICard.pageCatalogId)","state":{},"components":[
         {"id":"root","component":"Column","children":["frame"]},
         {"id":"frame","component":"Frame","child":"copy","aspect":"4:1"},
         {"id":"copy","component":"Text","text":"A long paragraph that must wrap and remain fully visible inside a shallow four to one frame. It must grow vertically rather than clip the final words."}]}
        """#
        let runtime = CardRuntime()
        runtime.apply(try APIConfig.makeDecoder().decode(InlineUICard.self, from: Data(payload.utf8)))
        let surface = try XCTUnwrap(runtime.surface)
        let view = A2UISwiftUI.Surface(viewModel: surface, catalog: runtime.renderCatalog)
            .environmentObject(runtime)
            .frame(width: 150)
            .fixedSize(horizontal: false, vertical: true)
        #if os(macOS)
        let height = NSHostingView(rootView: view).fittingSize.height
        #else
        let height = UIHostingController(rootView: view).sizeThatFits(in: .init(width: 150, height: 4000)).height
        #endif
        XCTAssertGreaterThan(height, 150 / 4 + 20)
        runtime.exportSizes["frame"] = CGSize(width: 150, height: height)
        let png = try image(runtime, target: "frame")
        XCTAssertEqual(Double(png.height) / Double(png.width), Double(height) / 150, accuracy: 0.02)
        XCTAssertGreaterThan(png.width, 200)
    }
}
