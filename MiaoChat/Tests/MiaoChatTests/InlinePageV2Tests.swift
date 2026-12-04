import SwiftUI
import XCTest
@testable import MiaoChat

@MainActor
final class InlinePageV2Tests: XCTestCase {
    func testRichPageAndBoundChartUpdate() throws {
        let payload = #"""
        {"id":"report","offset":0,"segment_index":0,"revision":1,"state_revision":0,"summary":"Report",
         "catalog_id":"urn:serai:catalog:v2","state":{"series":[["Mon",3],["Tue",5]]},"components":[
         {"id":"root","component":"Card","child":"body"},
         {"id":"body","component":"Column","children":["cover","title","rail","chart","table"]},
         {"id":"cover","component":"Frame","aspect":"16:9","edge":"full","child":"ink"},
         {"id":"ink","component":"Overlay","base":"imageTitle","layer":"badge","align":"topTrailing"},
         {"id":"imageTitle","component":"Text","text":"Weekly"},
         {"id":"badge","component":"Text","role":"note","text":"New"},
         {"id":"title","component":"Text","role":"title","text":"Report"},
         {"id":"rail","component":"List","direction":"horizontal","visible":1.2,"snap":true,"children":["stat"]},
         {"id":"stat","component":"Card","style":"emphasis","child":"number"},
         {"id":"number","component":"Text","role":"metric","text":"42"},
         {"id":"chart","component":"Chart","kind":"line","data":{"@path":"/series"}},
         {"id":"table","component":"Table","header":["Day","Total"],"rows":[["Mon","3"]]}]}
        """#
        let card = try APIConfig.makeDecoder().decode(InlineUICard.self, from: Data(payload.utf8))
        let runtime = CardRuntime()
        runtime.apply(card)
        XCTAssertEqual(runtime.surface?.rootNode?.type,"Card")
        XCTAssertEqual(runtime.renderCatalog.id,InlineUICard.pageCatalogId)
        XCTAssertEqual(runtime.layout.headingID,"title")
        XCTAssertEqual(runtime.layout.cards["stat"],.emphasis)
        XCTAssertEqual(runtime.layout.fullBleedFrames,["cover"])
        XCTAssertEqual(runtime.layout.topBleedFrame,"cover")
        let frame = try XCTUnwrap(runtime.node(id:"cover"))
        XCTAssertEqual(frame.string(for:"aspect"),"16:9")
        XCTAssertEqual(frame.child(for:"child")?.child(for:"layer")?.id,"badge")
        let rail = try XCTUnwrap(runtime.node(id:"rail"))
        XCTAssertEqual(rail.double(for:"visible"),1.2)
        XCTAssertEqual(rail.bool(for:"snap"),true)
        let table = try XCTUnwrap(runtime.node(id:"table"))
        XCTAssertEqual(table.array(for:"header")?.compactMap { $0 as? String },["Day","Total"])
        let chart = try XCTUnwrap(runtime.node(id:"chart"))
        XCTAssertEqual(chart.jsonValue(for:"data")?.arrayValue?.count,2)
        runtime.surface?.dataModel.set("/series",value:.array([.array([.string("Fri"),.number(12)])]))
        XCTAssertEqual(runtime.node(id:"chart")?.jsonValue(for:"data")?.arrayValue?.count,1)
    }
    func testOpenIconNamesAndBoundSymbols() throws {
        XCTAssertEqual(InlinePageIcon.symbolName("sf:moon.stars.fill"),"moon.stars.fill")
        XCTAssertEqual(InlinePageIcon.symbolName("motion_photos_on"),"livephoto")
        XCTAssertEqual(InlinePageIcon.symbolName("palette"),"paintpalette")
        XCTAssertEqual(InlinePageIcon.symbolName("cloud"),"cloud")
        XCTAssertEqual(InlinePageIcon.symbolName("storage"),"internaldrive")
        XCTAssertEqual(InlinePageIcon.symbolName("no.such.serai.glyph"),"questionmark.circle")
        let json = #"""
        {"id":"icons","offset":0,"segment_index":0,"revision":1,"state_revision":0,"summary":"Icons",
         "catalog_id":"urn:serai:catalog:v2","state":{"glyph":"moon.stars.fill"},"components":[
         {"id":"root","component":"Row","children":["a","b","c"]},
         {"id":"a","component":"Icon","name":"made.up.glyph"},
         {"id":"b","component":"Icon","name":{"@path":"/glyph"}},
         {"id":"c","component":"Icon","name":{"svgPath":"M2 2h20v20H2Z"}}]}
        """#
        let runtime = CardRuntime()
        runtime.apply(try APIConfig.makeDecoder().decode(InlineUICard.self, from: Data(json.utf8)))
        XCTAssertEqual(runtime.surface?.rootNode?.children(for:"children").count,3)
        let bound = try XCTUnwrap(runtime.node(id:"b"))
        XCTAssertEqual(bound.string(for:"name") ?? bound.jsonValue(for:"name")?.stringValue,"moon.stars.fill")
        runtime.surface?.dataModel.set("/glyph",value:.string("palette"))
        let updated = try XCTUnwrap(runtime.node(id:"b"))
        XCTAssertEqual(updated.string(for:"name") ?? updated.jsonValue(for:"name")?.stringValue,"palette")
    }

    // MARK: Chart colours

    private let white = InlineRGB(white: 1)
    private let darkSurface = InlineRGB(hex: "1C1C1E")!

    private func deg(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }

    func testChartSeriesCountAndClampedBase() {
        let base = InlineRGB(hex: "2E6B4F")!
        for surface in [white, darkSurface] {
            for count in [1, 2, 4, 8] {
                XCTAssertEqual(InlineChartColors.series(count: count, base: base, authored: [], surface: surface).count, count)
            }
            XCTAssertTrue(InlineChartColors.series(count: 0, base: base, authored: [], surface: surface).isEmpty)
            XCTAssertTrue(InlineChartColors.series(count: -3, base: base, authored: [], surface: surface).isEmpty)
        }
        let light = InlineChartColors.series(count: 5, base: base, authored: [], surface: white)
        let lch = base.oklch
        let first = light[0].oklch
        XCTAssertEqual(first.l, min(0.68, max(0.40, lch.l)), accuracy: 0.01)
        XCTAssertEqual(deg(first.h, lch.h), 0, accuracy: 3)
        let pale = InlineRGB(hex: "BFE3D0")!
        let dark = InlineChartColors.series(count: 5, base: pale, authored: [], surface: darkSurface)
        XCTAssertEqual(dark[0].oklch.l, min(0.85, max(0.62, pale.oklch.l)), accuracy: 0.01)
    }

    func testChartSeriesRampIsMonotonicDistinctAndKeepsHue() {
        let base = InlineRGB(hex: "3A6EA5")!
        for surface in [white, darkSurface] {
            let light = surface.luminance >= 0.5
            let colors = InlineChartColors.series(count: 8, base: base, authored: [], surface: surface)
            for (a, b) in zip(colors, colors.dropFirst()) {
                if light { XCTAssertGreaterThan(b.oklch.l, a.oklch.l) } else { XCTAssertLessThan(b.oklch.l, a.oklch.l) }
            }
            XCTAssertEqual(Set(colors.map { "\($0.r),\($0.g),\($0.b)" }).count, 8)
            for color in colors {
                XCTAssertEqual(deg(color.oklch.h, base.oklch.h), 0, accuracy: 6)
                XCTAssertNotEqual(color, surface)
            }
        }
    }

    func testChartSeriesAuthoredColoursComeFirst() {
        let base = InlineRGB(hex: "2E6B4F")!
        let one = InlineRGB(hex: "FF0000")!, two = InlineRGB(hex: "0000FF80")!
        for surface in [white, darkSurface] {
            let colors = InlineChartColors.series(count: 5, base: base, authored: [one, two], surface: surface)
            XCTAssertEqual(colors.count, 5)
            XCTAssertEqual(colors[0], one.over(surface))
            XCTAssertEqual(colors[1], two.over(surface))
            XCTAssertEqual(Set(colors.map { "\($0.r),\($0.g),\($0.b)" }).count, 5)
            XCTAssertEqual(deg(colors[2].oklch.h, base.oklch.h), 0, accuracy: 3)
            let truncated = InlineChartColors.series(count: 1, base: base, authored: [one, two], surface: surface)
            XCTAssertEqual(truncated, [one.over(surface)])
        }
    }

    func testChartSeriesGreyBaseGivesDistinctGreys() {
        for surface in [white, darkSurface] {
            let colors = InlineChartColors.series(count: 6, base: InlineRGB(white: 0.5), authored: [], surface: surface)
            XCTAssertEqual(colors.count, 6)
            XCTAssertEqual(Set(colors.map { "\($0.r),\($0.g),\($0.b)" }).count, 6)
            for color in colors { XCTAssertLessThan(color.oklch.c, 0.02) }
        }
    }

    func testChartColorsListRoundTripsThroughStyle() throws {
        let json = #"""
        {"id":"c","offset":0,"segment_index":0,"revision":1,"state_revision":0,"summary":"c",
         "catalog_id":"urn:serai:catalog:v2","state":{"seraiStyle":{"nodes":{"chart":{"colors":["#2E6B4F","nope","#5E9C7A"]},"solo":{"colors":"#112233"}}}},
         "components":[{"id":"root","component":"Chart","kind":"donut","data":[["a",1]]}]}
        """#
        let card = try APIConfig.makeDecoder().decode(InlineUICard.self, from: Data(json.utf8))
        let appearance = InlineCardAppearance(card.state["seraiStyle"])
        XCTAssertEqual(appearance.node("chart").rgbList("colors"), [InlineRGB(hex: "2E6B4F")!, InlineRGB(hex: "5E9C7A")!])
        XCTAssertEqual(appearance.node("solo").rgbList("colors"), [InlineRGB(hex: "112233")!])
        XCTAssertTrue(appearance.node("missing").rgbList("colors").isEmpty)
    }
}

#if os(macOS)
import AppKit

/// Offscreen renders of the real card views. Runs only when INLINE_RENDER_DIR is set.
@MainActor
final class InlinePageChartRenderTests: XCTestCase {
    private func chart(_ kind: String, _ rows: [(String, Double)], style: String = "{}", dark: Bool = false) -> String {
        let data = rows.map { "[\"\($0.0)\",\($0.1)]" }.joined(separator: ",")
        let surface = dark ? "\"background\":\"#1C1C1E\",\"text\":\"#F5F5F7\"," : ""
        return #"{"id":"r","offset":0,"segment_index":0,"revision":1,"state_revision":0,"summary":"r","catalog_id":"urn:serai:catalog:v2","state":{"seraiStyle":{\#(surface)"nodes":{"chart":\#(style)}}},"components":[{"id":"root","component":"Card","child":"col"},{"id":"col","component":"Column","children":["t","chart"]},{"id":"t","component":"Text","role":"title","text":"\#(kind)"},{"id":"chart","component":"Chart","kind":"\#(kind)","data":\#("[" + data + "]")}]}"#
    }

    private func render(_ json: String, name: String, dark: Bool, dir: String, width: CGFloat = 340) throws {
        let card = try APIConfig.makeDecoder().decode(InlineUICard.self, from: Data(json.utf8))
        let bg = dark ? Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255) : Color.white
        let view = InlineUICardView(card: card, canSend: false, onAction: { _ in }, onStateChange: { _, _ in })
            .padding(16).frame(width: width).background(bg)
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        host.layoutSubtreeIfNeeded()
        let height = ceil(host.fittingSize.height)
        window.setContentSize(NSSize(width: width, height: height))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        window.orderOut(nil)
    }

    func testRenderCharts() throws {
        guard let dir = ProcessInfo.processInfo.environment["INLINE_RENDER_DIR"] else { throw XCTSkip("INLINE_RENDER_DIR not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let week: [(String, Double)] = [("一", 3), ("二", 5), ("三", 2), ("四", 8), ("五", 6), ("六", 4), ("日", 7)]
        let four: [(String, Double)] = [("Rent and utilities for the whole month, long label that must truncate somewhere", 1200), ("Food", 640), ("Transport", 0), ("Fun", 260)]
        let eight: [(String, Double)] = (1...8).map { ("项目\($0)", Double(10 + $0 * 3)) }
        let six = Array(eight.prefix(6))
        let green = ##"{"accent":"#2E6B4F"}"##
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            try render(chart("bar", four, style: green, dark: dark), name: "bar4-\(tag)", dark: dark, dir: dir)
            try render(chart("column", week, style: green, dark: dark), name: "column7-\(tag)", dark: dark, dir: dir)
            try render(chart("line", week, style: green, dark: dark), name: "line7-\(tag)", dark: dark, dir: dir)
            try render(chart("area", week, style: green, dark: dark), name: "area7-\(tag)", dark: dark, dir: dir)
            try render(chart("point", week, style: green, dark: dark), name: "point7-\(tag)", dark: dark, dir: dir)
            try render(chart("donut", Array(eight.prefix(4)), style: green, dark: dark), name: "donut4-\(tag)", dark: dark, dir: dir)
            try render(chart("donut", eight, style: green, dark: dark), name: "donut8-\(tag)", dark: dark, dir: dir)
            try render(chart("pie", six, style: green, dark: dark), name: "pie6-\(tag)", dark: dark, dir: dir)
            try render(chart("donut", Array(eight.prefix(5)), style: ##"{"colors":["#C2410C","#1D4ED8"]}"##, dark: dark), name: "donut-authored-\(tag)", dark: dark, dir: dir)
        }
        let overlay = ##"{"id":"o","offset":0,"segment_index":0,"revision":1,"state_revision":0,"summary":"o","catalog_id":"urn:serai:catalog:v2","state":{"seraiStyle":{"nodes":{"base":{"background":"#5E9C7A"}}}},"components":[{"id":"root","component":"Column","children":["frame","long"]},{"id":"frame","component":"Frame","aspect":"16:9","child":"ov"},{"id":"ov","component":"Overlay","base":"base","layer":"badge","align":"topLeading"},{"id":"base","component":"Card","style":"emphasis","child":"bt"},{"id":"bt","component":"Text","text":"Base area"},{"id":"badge","component":"Card","style":"group","child":"badgeText"},{"id":"badgeText","component":"Text","role":"note","text":"New"},{"id":"long","component":"Overlay","base":"base2","layer":"badge2","align":"bottomTrailing"},{"id":"base2","component":"Text","text":"Second base"},{"id":"badge2","component":"Card","style":"group","child":"lt"},{"id":"lt","component":"Text","text":"A much longer badge text that has to wrap inside the width of its base instead of overflowing the card edge"}]}"##
        try render(overlay, name: "overlay-light", dark: false, dir: dir)
        try render(overlay, name: "overlay-dark", dark: true, dir: dir)
    }
}
#endif
