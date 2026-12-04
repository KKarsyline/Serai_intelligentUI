import A2UICore
import A2UISwiftUI
import CoreGraphics
import SwiftDraw
import XCTest
@testable import MiaoChat

@MainActor
final class InlineCardSVGTests: XCTestCase {
    private let art = ##"""
    <svg viewBox="0 0 128 80" xmlns="http://www.w3.org/2000/svg">
      <defs>
        <linearGradient id="green"><stop stop-color="#140"/><stop offset="1" stop-color="#afa"/></linearGradient>
        <pattern id="scan" patternUnits="userSpaceOnUse" width="8" height="8"><rect width="8" height="4" fill="black"/></pattern>
      </defs>
      <rect width="128" height="80" fill="url(#green)"/>
      <text id="title" x="8" y="40" font-size="20" fill="white">CRT &amp; LCD</text>
      <rect id="lines" width="128" height="80" fill="url(#scan)" opacity="0"/>
    </svg>
    """##

    private func binding(id: String, path: String, maximum: Double) -> JSONValue {
        .object(["id": .string(id), "attribute": .string("opacity"), "path": .string(path),
                 "min": .number(0), "max": .number(maximum), "from": .number(0), "to": .number(1)])
    }

    private func pixels(_ media: InlineCardMedia) throws -> [UInt8] {
        guard case .vector(let svg) = media else { throw URLError(.cannotDecodeContentData) }
        let w = Int(svg.size.width), h = Int(svg.size.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                                   bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(svg)
        }
        return bytes
    }

    func testNativeControlsChangePaintedPreviewAndKeepOriginalArtwork() async throws {
        let url = "data:image/svg+xml," + (try XCTUnwrap(art.addingPercentEncoding(withAllowedCharacters: .alphanumerics)))
        let card = InlineUICard(id: "crt", segmentIndex: 0, offset: 0, revision: 1, summary: "CRT",
                                components: [
                                    ["id": .string("root"), "component": .string("Column"),
                                     "children": .array([.string("preview"), .string("amount"), .string("toggle")])],
                                    ["id": .string("preview"), "component": .string("Image"), "description": .string("CRT"),
                                     "url": .object(["@path": .string("/art")])],
                                    ["id": .string("amount"), "component": .string("Slider"), "label": .string("Scanlines"),
                                     "value": .object(["@path": .string("/amount")]), "min": .number(0), "max": .number(100)],
                                    ["id": .string("toggle"), "component": .string("CheckBox"), "label": .string("Text"),
                                     "value": .object(["@path": .string("/text")])]
                                ], state: ["art": .string(url), "amount": .number(0), "text": .bool(true),
                                           "seraiStyle": .object(["nodes": .object(["preview": .object(["bindings": .array([
                                            binding(id: "lines", path: "/amount", maximum: 100),
                                            binding(id: "title", path: "/text", maximum: 1)
                                           ])])])])], stateRevision: 0)
        let runtime = CardRuntime()
        runtime.apply(card)
        let surface = try XCTUnwrap(runtime.surface)
        let nodes = try XCTUnwrap(surface.rootNode).children(for: "children")
        let preview = try XCTUnwrap(nodes.first { $0.id == "preview" })
        let slider = try XCTUnwrap(nodes.first { $0.id == "amount" }).binding(for: "value", default: 0.0)
        let toggle = try XCTUnwrap(nodes.first { $0.id == "toggle" }).binding(for: "value", default: false)
        let resolvedURL = try XCTUnwrap(preview.string(for: "url"))
        let done = expectation(description: "native slider and toggle each redraw the vector")
        var samples = [[UInt8]]()
        let observer = Task {
            await InlineCardSVG.observe(url: resolvedURL, component: preview.id, model: surface.dataModel) { image in
                do {
                    let image = try XCTUnwrap(image)
                    XCTAssertEqual(image.size, CGSize(width: 128, height: 80))
                    samples.append(try self.pixels(image))
                    switch samples.count {
                    case 1:
                        for value in 1...100 { slider.wrappedValue = Double(value) }
                    case 2: toggle.wrappedValue = false
                    case 3: done.fulfill()
                    default: break
                    }
                } catch { XCTFail(String(describing: error)); done.fulfill() }
            }
        }
        await fulfillment(of: [done], timeout: 10)
        observer.cancel()
        await observer.value
        XCTAssertEqual(samples.count, 3)
        guard samples.count == 3 else { return }
        XCTAssertGreaterThan(Set(samples[0]).count, 64, "A green gradient spans the screen")
        XCTAssertGreaterThan(zip(samples[0], samples[1]).filter(!=).count, 5_000, "The repeating scanlines are visible")
        XCTAssertGreaterThan(zip(samples[1], samples[2]).filter(!=).count, 40, "Text disappears when unchecked")
        XCTAssertEqual(surface.dataModel.get("/amount")?.doubleValue, 100)
        XCTAssertEqual(surface.dataModel.get("/art")?.stringValue, url)
    }

    func testUnboundStaticMediaAndClampedReversedMapping() {
        let model = DataModel()
        var results: [InlineCardSVG.Frame] = []
        let sub = InlineCardSVG.frames(component: "p", model: model).sink { results.append($0) }
        defer { sub.cancel() }
        model.set("/seraiStyle/nodes/p/bindings", value: .array([.object([
            "id": .string("corner"), "attribute": .string("rx"), "path": .string("/knob"),
            "min": .number(10), "max": .number(20), "from": .number(8), "to": .number(0)
        ])]))
        model.set("/knob", value: .number(-100))
        model.set("/knob", value: .number(15))
        model.set("/knob", value: .number(300))
        model.set("/unrelated", value: .number(5))
        XCTAssertEqual(results, [.original, .attributes([:]), .attributes(["corner": ["rx": 8]]),
                                 .attributes(["corner": ["rx": 4]]), .attributes(["corner": ["rx": 0]])])
        model.set("/seraiStyle/nodes/p/bindings/0/attribute", value: .string("href"))
        XCTAssertEqual(results.last, .invalid)
        XCTAssertTrue(InlineCardSVG.isInlineSVG("data:image/svg+xml;base64,PHN2Zz4="))
        XCTAssertFalse(InlineCardSVG.isInlineSVG("data:image/svg+xml-other,xyz"))
    }

    func testRemountedArtworkUsesCurrentURLAndBindings() async throws {
        func picture(_ url: String, _ model: DataModel) async throws -> [UInt8] {
            var frame: InlineCardMedia?
            await Task {
                await InlineCardSVG.observe(url: url, component: "preview", model: model) { svg in
                    frame = svg
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }.value
            return try pixels(XCTUnwrap(frame))
        }

        let url = "data:image/svg+xml;base64," + Data(art.utf8).base64EncodedString()
        let model = DataModel()
        let original = try await picture(url, model)
        let cached = try XCTUnwrap(InlineCardSVG.cachedOriginal(url: url, component: "preview", model: model))
        XCTAssertEqual(try pixels(cached), original)
        let remounted = try await picture(url, model)
        XCTAssertEqual(remounted, original)
        model.set("/seraiStyle/nodes/preview/bindings", value: .array([.object([
            "id": .string("lines"), "attribute": .string("opacity"), "path": .string("/amount"),
            "min": .number(0), "max": .number(1), "from": .number(0), "to": .number(1)
        ])]))
        model.set("/amount", value: .number(1))
        XCTAssertNil(InlineCardSVG.cachedOriginal(url: url, component: "preview", model: model))
        let bound = try await picture(url, model)
        XCTAssertNotEqual(bound, original)
        let editedArt = art.replacingOccurrences(of: "#afa", with: "#00f")
        let editedURL = "data:image/svg+xml;base64," + Data(editedArt.utf8).base64EncodedString()
        XCTAssertNil(InlineCardSVG.cachedOriginal(url: editedURL, component: "preview", model: DataModel()))
        let edited = try await picture(editedURL, DataModel())
        XCTAssertNotEqual(edited, original)
    }

    func testFilterGraphSurvivesBindingsAndChangesPixels() async throws {
        let artwork = ##"""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 30"><defs>
        <filter id="grain"><feTurbulence id="noise" type="fractalNoise" baseFrequency=".18" numOctaves="2"/>
        <feColorMatrix type="saturate" values="0"/><feComposite in2="SourceGraphic" operator="in"/></filter>
        </defs><g id="paint" data-part="paper"><rect width="40" height="30" style="filter:url(#grain)"/></g></svg>
        """##
        let source = Data(artwork.utf8)
        func sample(_ frame: InlineCardSVG.Frame) async throws -> [UInt8] {
            let media = try await InlineCardSVG.render(bytes: source, frame: frame)
            guard case .svgBitmap(let image, let size) = media else {
                throw URLError(.cannotDecodeContentData)
            }
            XCTAssertEqual(size, CGSize(width: 40, height: 30))
            var bytes = [UInt8](repeating: 0, count: 40 * 30 * 4)
            try bytes.withUnsafeMutableBytes { buf in
                let ctx = try XCTUnwrap(CGContext(data: buf.baseAddress, width: 40, height: 30,
                    bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: 40, height: 30))
            }
            return bytes
        }
        let original = try await sample(.original)
        let initial = try await sample(.attributes([:]))
        XCTAssertEqual(initial, original)
        XCTAssertGreaterThan(Set(stride(from: 0, to: original.count, by: 4).map { original[$0] }).count, 12)
        let edited = try await sample(.attributes(["noise": ["baseFrequency": 0.04]]))
        XCTAssertGreaterThan(zip(initial, edited).filter(!=).count, 500)
        let hidden = try await sample(.attributes(["paint": ["opacity": 0]]))
        XCTAssertTrue(hidden.allSatisfy { $0 == 0 })
    }

    func testAuthoredMorphologyRequiresNoFilterSpecificRenderer() async throws {
        let xml = ##"""
        <svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"><defs>
        <filter id="stamp" filterUnits="userSpaceOnUse" x="0" y="0" width="32" height="32">
        <feMorphology id="edge" operator="dilate" radius="1"/></filter></defs>
        <rect x="12" y="12" width="8" height="8" fill="black" filter="url(#stamp)"/></svg>
        """##
        func inkArea(_ r: Double) async throws -> Int {
            let media = try await InlineCardSVG.render(bytes: Data(xml.utf8), frame: .attributes(["edge": ["radius": r]]))
            guard case .svgBitmap(let image, _) = media else { throw URLError(.cannotDecodeContentData) }
            var alpha = [UInt8](repeating: 0, count: 32 * 32)
            try alpha.withUnsafeMutableBytes { buf in
                let context = try XCTUnwrap(CGContext(data: buf.baseAddress, width: 32, height: 32,
                    bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue))
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
            }
            return alpha.filter { $0 < 128 }.count
        }
        let thin = try await inkArea(1)
        let thick = try await inkArea(4)
        XCTAssertGreaterThan(thin, 0)
        XCTAssertGreaterThan(thick, thin * 2)
    }

    func testLocalReuseAndStylesheetSurviveRewriting() throws {
        let source = ##"""
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:editor="urn:editor" viewBox="0 0 40 30">
        <metadata><editor:info>workspace notes</editor:info></metadata>
        <style>.paint {fill: url(#ink)}</style><defs><linearGradient id="ink"/><symbol id="petal">
        <path class="paint" d="M0 0L20 20"/></symbol></defs><use id="copy" href="#petal"/></svg>
        """##
        let doc = try InlineSVGDocument(Data(source.utf8), bound: true)
        XCTAssertTrue(doc.needsImageEngine)
        let text = String(decoding: try doc.data(applying: ["copy": ["opacity": 0.4]]), as: UTF8.self)
        XCTAssertTrue(text.contains("opacity=\"0.4\""))
        XCTAssertTrue(text.contains("href=\"#petal\""))
        XCTAssertTrue(text.contains("fill: url(#ink)"))
        XCTAssertFalse(text.contains("workspace notes"))
    }

    func testDeclarativeTracksShareArtworkWithTheStaticPoster() async throws {
        let svg = """
        <svg width="90" height="60"><g id="wheel">
        <animateTransform attributeName="transform" type="rotate" values="0 20 20;360 20 20" dur="2s" repeatCount="indefinite"/>
        <circle id="dot" cx="20" cy="12" r="7" fill="red"/>
        </g><rect id="pedal" width="5" height="8">
        <animate attributeName="y" from="0" to="25" dur="800ms" begin="-0.2s" repeatCount="2" fill="freeze"/>
        </rect></svg>
        """
        let source = Data(svg.utf8)
        let doc = try InlineSVGDocument(source, bound: true)
        XCTAssertTrue(doc.hasAnimation)
        let updates = ["dot": ["r": 9.0]]
        let poster = String(decoding: try doc.data(applying: updates), as: UTF8.self)
        let movie = String(decoding: try doc.data(applying: updates, animated: true), as: UTF8.self)
        XCTAssertFalse(poster.contains("<animate"))
        XCTAssertTrue(poster.contains("r=\"9.0\""))
        XCTAssertTrue(movie.contains("<animateTransform"))
        XCTAssertTrue(movie.contains("<animate "))
        XCTAssertTrue(movie.contains("r=\"9.0\""))
        let media = try await InlineCardSVG.render(bytes: source, frame: .attributes(updates))
        guard case .animatedSVG(let data, let still, let size) = media else { return XCTFail("Expected a timeline and poster") }
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("800ms"))
        XCTAssertEqual(size, CGSize(width: 90, height: 60))
        XCTAssertGreaterThan(still.width, 0)
    }

    func testAnimationTracksOnlyAcceptSupportedNumericTiming() throws {
        func track(_ attributes: String, element: String = "animate") throws -> InlineSVGDocument {
            try InlineSVGDocument(Data("<svg><g><\(element) \(attributes)/></g></svg>".utf8), bound: false)
        }
        XCTAssertNoThrow(try track("attributeName='opacity' values='0;1;0' dur='2s' keyTimes='0;0.25;1' calcMode='spline' keySplines='0 0 1 1;0.1 0 0.9 1'"))
        XCTAssertNoThrow(try track("attributeName='transform' type='scale' from='1' to='1.2' dur='300ms'", element: "animateTransform"))
        XCTAssertNoThrow(try track("attributeName='d' values='M1 8Q4.5 5 9 1;M1 8Q6 2 9 1' dur='1s'"))
        XCTAssertNoThrow(try track("attributeName='points' values='0,0 1,2 3,4;0,0 2,1 3,4' dur='1s'"))
        for invalid in [
            "attributeName='d' values='M1,2L5,6;M1,2Q5,6 7,8' dur='1s'",
            "attributeName='points' values='0,0 1,2 3;0,0 2,1 3' dur='1s'",
            "attributeName='href' values='0;1' dur='1s'",
            "attributeName='x' values='0;1' dur='0s'",
            "attributeName='x' values='0;1' dur='2s' begin='tap.click'",
            "attributeName='x' values='0;1' dur='2s' keyTimes='0;abc;1'",
            "attributeName='x' values='0;NaN' dur='1s'",
            "attributeName='opacity' from='0' to='1' dur='2s' repeatCount='-1'"
        ] { XCTAssertThrowsError(try track(invalid)) }
        XCTAssertThrowsError(try track("attributeName='transform' type='rotate' values='0;90 20 20' dur='1s'", element: "animateTransform"))
    }

    func testViewportIsAvailableBeforeAnInlineImageDecodes() throws {
        let padded = String(repeating: "颜", count: 3000)
        let large = "<svg viewBox='-37 -14 173 130' width='519px' height='390'><desc>\(padded)</desc></svg>"
        let encoded = try XCTUnwrap(large.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        for url in ["data:image/svg+xml," + encoded, "data:image/svg+xml;base64," + Data(large.utf8).base64EncodedString()] {
            XCTAssertEqual(InlineCardSVG.viewportHint(url: url), CGSize(width:519,height:390))
        }
        let viewBoxOnly = "<svg viewBox='0,0,320,200'></svg>"
        XCTAssertEqual(InlineCardSVG.viewportHint(url:"data:image/svg+xml," + viewBoxOnly), CGSize(width:320,height:200))
        XCTAssertNil(InlineCardSVG.viewportHint(url:"data:image/svg+xml,<svg width='100%' height='auto'/>"))
        XCTAssertNil(InlineCardSVG.viewportHint(url:"data:image/svg+xml;base64,invalid!"))
    }

    func testReactiveImagesOnlyAcceptBoundedInertDrawings() async {
        let bad = [
            "<svg width='20' height='20'><script/></svg>",
            "<svg width='20' height='20'><image href='https://example.com/image.png'/></svg>",
            "<svg width='20' height='20'><rect fill='url(https://example.com/image.svg)'/></svg>",
            "<svg width='20' height='20' onload='x()'/>",
            "<!DOCTYPE svg [<!ENTITY title 'x'>]><svg width='20' height='20'/>",
            "<svg>" + String(repeating: "<g>", count: 49) + String(repeating: "</g>", count: 49) + "</svg>",
            "<svg width='20' height='20'>" + String(repeating: "<rect/>", count: 2048) + "</svg>",
            "<svg width='20' height='20'><text>" + String(repeating: "x", count: InlineSVGDocument.boundByteLimit) + "</text></svg>"
        ]
        for xml in bad {
            do {
                _ = try await InlineCardSVG.render(bytes: Data(xml.utf8), frame: .attributes([:]))
                XCTFail("Accepted unsupported XML")
            } catch {}
        }
    }
}
