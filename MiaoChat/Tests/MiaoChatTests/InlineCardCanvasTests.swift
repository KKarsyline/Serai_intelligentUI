import A2UICore
import ImageIO
import XCTest
@testable import MiaoChat

@MainActor
final class InlineCardCanvasTests: XCTestCase {
    private let svg = "data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='120' height='80'><rect width='120' height='80' fill='white'/><rect id='box' width='60' height='40' fill='red'/></svg>"
    private func card(_ component: [String: JSONValue], state: [String: JSONValue]) -> InlineUICard {
        .init(id: "sketch", segmentIndex: 0, offset: 0, revision: 1, summary: "画布",
              components: [["id": .string("root"), "component": .string("Column"), "children": .array([.string("artwork")])],
                           component.merging(["id": .string("artwork")]) { _, new in new }], state: state, stateRevision: 0)
    }

    private func pixel(_ png: Data, _ x: Double, _ y: Double) throws -> [UInt8] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let width = image.width, height = image.height
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.draw(image, in: .init(x: 0, y: 0, width: width, height: height))
        let buffer = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
        let offset = (Int(y * Double(height)) * width + Int(x * Double(width))) * 4
        return Array(UnsafeBufferPointer(start: buffer + offset, count: 4))
    }

    func testPaintTapUndoAndHistoryExportWithBaseAndDot() async throws {
        let card = card(["component": .string("Text"), "text": .string("serai:canvas:/art")],
                        state: ["art": .object(["aspectRatio": .number(1.5), "background": .string("#FFFFFF"),
                                                "image": .string(svg), "strokes": .array([])])])
        let runtime = CardRuntime()
        runtime.apply(card)
        runtime.canSend = true
        let model = try XCTUnwrap(runtime.surface?.dataModel)
        let stroke = InlineInkStroke(points: [CGPoint(x: 0.75, y: 0.75)], color: "#0000FF", width: 0.07)
        try InlineCanvasArt.write(strokes: [stroke.stored], path: "/art", model: model)
        var action: InlineUIAction?
        var saved: [String: JSONValue]?
        runtime.onAction = { action = $0 }
        runtime.onStateChange = { state, _ in saved = state }
        runtime.activate(component: "send", name: "reply", label: "发送", context: [:])
        let tap = try XCTUnwrap(action?.stateAtTap)
        XCTAssertEqual(saved, tap)
        try InlineCanvasArt.write(strokes: [], path: "/art", model: model)
        let png = try await InlineCardSnapshot.png(card: card, target: "artwork", state: tap)
        XCTAssertEqual(try pixel(png, 0.75, 0.75), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(png, 0.25, 0.25), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(png, 0.75, 0.25), [255, 255, 255, 255])
        var reopened = card
        reopened.state = tap
        let fromDisk = try JSONDecoder().decode(InlineUICard.self, from: JSONEncoder().encode(reopened))
        let afterReload = try await InlineCardSnapshot.png(card: fromDisk, target: "artwork", state: fromDisk.state)
        XCTAssertEqual(png, afterReload)
        runtime.flush()
        let afterUndo = try await InlineCardSnapshot.png(card: card, target: "artwork", state: try XCTUnwrap(saved))
        XCTAssertEqual(try pixel(afterUndo, 0.75, 0.75), [255, 255, 255, 255])
    }

    func testNamedImageRendersBoundAttributeAtTap() async throws {
        let card = card(["component": .string("Image"), "description": .string("rect"),
                         "url": .object(["@path": .string("/source")])],
                        state: ["source": .string(svg), "shift": .number(0),
                                "seraiStyle": .object(["nodes": .object(["artwork": .object(["bindings": .array([
                                    .object(["id": .string("box"), "attribute": .string("x"), "path": .string("/shift"),
                                             "min": .number(0), "max": .number(1), "from": .number(0), "to": .number(60)])
                                ])])])])])
        let original = try await InlineCardSnapshot.png(card: card, target: "artwork", state: card.state)
        let moved = try await InlineCardSnapshot.png(card: card, target: "artwork",
                                                    state: card.state.merging(["shift": .number(1)]) { _, next in next })
        XCTAssertEqual(try pixel(original, 0.25, 0.25), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(moved, 0.25, 0.25), [255, 255, 255, 255])
        XCTAssertEqual(try pixel(moved, 0.75, 0.25), [255, 0, 0, 255])
    }

    func testImageAndCanvasSendTheDecodedBitmapVisibleAtTap() async throws {
        let url = "https://127.0.0.1:1/changing-photo"
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8,
                                             bytesPerRow: 96, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func fill(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) throws -> InlineDisplayedMedia {
            bitmap.setFillColor(red: r, green: g, blue: b, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
            return .init(url: url, media: .bitmap(try XCTUnwrap(bitmap.makeImage())))
        }
        for kind in ["Image", "Text"] {
            let fields: [String: JSONValue] = kind == "Image"
                ? ["component": .string(kind), "url": .string(url)]
                : ["component": .string(kind), "text": .string("serai:canvas:/art")]
            let source = card(fields, state: ["art": .object(["image": .string(url), "strokes": .array([])])])
            let runtime = CardRuntime()
            runtime.apply(source)
            runtime.canSend = true
            var tap: InlineUIAction?
            runtime.onAction = { tap = $0 }
            func submit() {
                runtime.activate(component: "send", name: "serai_submit_image", label: nil,
                                 context: ["target": .string("artwork")])
            }
            submit()
            do {
                _ = try await InlineCardSnapshot.png(card: source, target: "artwork", state: source.state,
                                                     displayedMedia: tap?.displayedMedia)
                XCTFail("An image that never finished displaying was exported")
            } catch { XCTAssertEqual(error.localizedDescription, "请等图片显示后再发送。") }

            runtime.displayedMedia["artwork"] = try fill(1, 0, 0)
            submit()
            let action = try XCTUnwrap(tap)
            // The URL is unchanged, but the view now has different pixels. The original action also works offline.
            runtime.displayedMedia["artwork"] = try fill(0, 0, 1)
            let frozen = try await InlineCardSnapshot.png(card: source, target: "artwork", state: action.stateAtTap,
                                                         displayedMedia: action.displayedMedia)
            XCTAssertEqual(try pixel(frozen, 0.5, 0.5), [255, 0, 0, 255])
            submit()
            let newTap = try XCTUnwrap(tap)
            let refreshed = try await InlineCardSnapshot.png(card: source, target: "artwork", state: newTap.stateAtTap,
                                                            displayedMedia: newTap.displayedMedia)
            XCTAssertEqual(try pixel(refreshed, 0.5, 0.5), [0, 0, 255, 255])
        }
    }

    func testInvalidTargetsAndMissingBaseThrow() async {
        let card = card(["component": .string("Text"), "text": .string("serai:canvas:/art")],
                        state: ["art": .object(["image": .string("data:image/png;base64,invalid")])])
        for target in ["artwork", "root", "absent"] {
            do {
                _ = try await InlineCardSnapshot.png(card: card, target: target, state: card.state)
                XCTFail("Invalid image or target produced an attachment")
            } catch {}
        }
    }

    func testCompactStrokeRoundTripAndAtomicWholeCardSizeLimit() throws {
        let model = DataModel(initial: .object(["art": .object(["strokes": .array([])]),
                                                "unrelated": .string(String(repeating: "x", count: 32_580))]))
        let points = [CGPoint(x: 0.314, y: 0.159), CGPoint(x: 1, y: 0)]
        let stroke = InlineInkStroke(points: points, color: "#008800", width: 0.01)
        let restored = try XCTUnwrap(InlineInkStroke(stroke.stored))
        XCTAssertEqual(restored.points[0].x, points[0].x, accuracy: 1.0 / 4095)
        XCTAssertEqual(restored.points[0].y, points[0].y, accuracy: 1.0 / 4095)
        XCTAssertEqual(restored.points[1], points[1])
        try InlineCanvasArt.write(strokes: [stroke.stored], path: "/art", model: model)
        let before = model.data
        XCTAssertThrowsError(try InlineCanvasArt.write(strokes: Array(repeating: stroke.stored, count: 8),
                                                       path: "/art", model: model))
        XCTAssertEqual(model.data, before)
    }
}
