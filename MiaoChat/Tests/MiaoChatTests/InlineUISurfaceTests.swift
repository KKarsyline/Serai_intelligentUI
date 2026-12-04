import SwiftUI
import XCTest
@testable import MiaoChat

@MainActor
final class InlineUISurfaceTests: XCTestCase {
    private func card() -> InlineUICard {
        .init(id: "user", segmentIndex: 0, offset: 0, revision: 1, summary: "猫",
              components: [
                ["id": .string("root"), "component": .string("Column"),
                 "children": .array([.string("feed"), .string("call"), .string("shape")])],
                ["id": .string("feed"), "component": .string("Button"), "child": .string("feedText"),
                 "action": .object(["event": .object(["name": .string("serai_state"),
                   "context": .object(["require": .object(["fish": .number(1)]), "add": .object(["fish": .number(-1)])])])])],
                ["id": .string("feedText"), "component": .string("Text"), "text": .string("投喂")],
                ["id": .string("call"), "component": .string("Button"), "child": .string("callText"),
                 "action": .object(["event": .object(["name": .string("call"), "userMessage": .string("呼叫[AI name]"),
                   "context": .object(["fish": .object(["@path": .string("/fish")])])])])],
                ["id": .string("callText"), "component": .string("Text"), "text": .string("呼叫[AI name]")],
                ["id": .string("shape"), "component": .string("Text"), "text": .string("serai:drawing")]
              ], state: ["fish": .number(1)], stateRevision: 0)
    }

    func testMediaAcceptsInlineAndExtensionlessStaticSVG() async throws {
        let xml = ##"<svg xmlns="http://www.w3.org/2000/svg" width="48" height="32"><circle cx="24" cy="16" r="10" fill="#ff7299"/></svg>"##
        let bytes = Data(xml.utf8)
        let percent = try XCTUnwrap(xml.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        for uri in ["data:image/svg+xml;charset=utf-8," + percent, "data:image/svg+xml;base64," + bytes.base64EncodedString()] {
            guard case .vector(let svg) = try await InlineCardMedia.load(uri) else {
                return XCTFail("Expected a vector document")
            }
            XCTAssertEqual(svg.size, CGSize(width: 48, height: 32))
        }
        guard case .vector = try InlineCardMedia.decode(bytes, mime: "image/svg+xml", suffix: "") else {
            return XCTFail("An extensionless URL with SVG content should render")
        }
        XCTAssertThrowsError(try InlineCardMedia.decode(Data("broken".utf8), mime: "image/svg+xml", suffix: "svg"))
    }

    func testAuthoredTextSizesAreOptionalAndIndependentOfImageDimensions() {
        let style = InlineCardAppearance(.object(["fontSize": .number(15), "nodes": .object([
            "title": .object(["fontSize": .number(20)]),
            "note": .object(["fontSize": .number(13)]),
            "energy": .object(["valueFontSize": .number(26)]),
            "invalid": .object(["fontSize": .string("large"), "valueFontSize": .number(-2)])
        ])]))
        XCTAssertEqual(style.fontSize, 15)
        XCTAssertEqual(style.node("title").fontSize, 20)
        XCTAssertEqual(style.node("note").fontSize, 13)
        XCTAssertEqual(style.node("energy").valueFontSize, 26)
        XCTAssertNil(style.node("energy").fontSize)
        XCTAssertNil(style.node("invalid").fontSize)
        XCTAssertNil(style.node("invalid").valueFontSize)
        XCTAssertNil(style.node("title").dimension("width"))
        XCTAssertNil(InlineCardAppearance().fontSize)
    }

    func testCustomPaletteAndImageGeometry() {
        let style = InlineCardAppearance(.object(["background": .string("#FFF"), "nodes": .object([
            "avatar": .object(["radius": .number(0), "width": .number(72), "height": .number(60)]),
            "action": .object(["text": .string("#EEDDCC88")])])]))
        XCTAssertEqual(style.color("background"), InlineCardAppearance.color(hex: "#FFFFFFFF"))
        XCTAssertNotNil(style.node("action").color("text"))
        if let picked = InlineCardAppearance.color(hex: "#D96C9B88") {
            XCTAssertEqual(InlineCardAppearance.hex(picked, in: EnvironmentValues()), "#D96C9B88")
        } else { XCTFail("The picker must accept arbitrary translucent colors") }
        XCTAssertNil(InlineCardAppearance.color(hex: "ZZZ"))
        XCTAssertNil(style.node("missing").dimension("width"))
        XCTAssertEqual(style.node("avatar").dimension("width"),72)
        XCTAssertEqual(style.node("avatar").dimension("height"),60)
        XCTAssertEqual(style.node("avatar").dimension("radius"),0)
    }

    func testStreamingSnapshotsPreserveBindingsAndRecoverFromRejectedUpdates() throws {
        let runtime = CardRuntime()
        var snapshot = card()
        runtime.apply(snapshot)
        let surface = try XCTUnwrap(runtime.surface)
        var publications = 0
        let subscription = surface.componentsModel.componentsPublisher.sink { _ in publications += 1 }
        defer { subscription.cancel() }

        // A fresh revision may only carry state. It should leave the component graph alone.
        snapshot.revision += 1
        snapshot.state["fish"] = .number(2)
        runtime.apply(snapshot)
        XCTAssertEqual(surface.dataModel.get("/fish")?.doubleValue, 2)
        XCTAssertEqual(publications, 1)

        // A rejected component batch does not suppress a separate valid state update.
        snapshot.revision += 1
        snapshot.state["fish"] = .number(4)
        snapshot.components.append(snapshot.components[0])
        runtime.apply(snapshot)
        XCTAssertEqual(surface.dataModel.get("/fish")?.doubleValue, 4)
        XCTAssertEqual(publications, 1)
        snapshot.components.removeLast()

        // Reorder child references, remove a button, and add a label in one full snapshot.
        surface.dataModel.set("/fish", value: .number(7))
        snapshot.revision += 1
        snapshot.state["fish"] = .number(3)
        snapshot.components[0]["children"] = .array([.string("shape"), .string("call"), .string("new")])
        snapshot.components.removeAll { [.string("feed"), .string("feedText")].contains($0["id"]) }
        snapshot.components.insert(["id": .string("new"), "component": .string("Text"),
                                    "text": .string("Added")], at: 1)
        runtime.apply(snapshot)
        XCTAssertTrue(surface === runtime.surface)
        XCTAssertEqual(surface.dataModel.get("/fish")?.doubleValue, 7)
        XCTAssertEqual(surface.rootNode?.children(for: "children").map(\.id), ["shape", "call", "new"])

        // The SDK must reject the entire duplicate-ID batch, then accept the corrected definition.
        snapshot.revision += 1
        snapshot.components[1]["text"] = .string("Edited")
        snapshot.components.append(snapshot.components[1])
        runtime.apply(snapshot)
        XCTAssertEqual(surface.componentsModel.get("new")?.properties["text"]?.stringValue, "Added")
        snapshot.revision += 1
        snapshot.components.removeLast()
        runtime.apply(snapshot)
        XCTAssertEqual(surface.componentsModel.get("new")?.properties["text"]?.stringValue, "Edited")

        // Restore a previously omitted child and move it to a different position.
        snapshot.revision += 1
        let original = card()
        snapshot.components.append(contentsOf: original.components[1...2])
        snapshot.components[0]["children"] = .array([.string("new"), .string("feed"), .string("call")])
        runtime.apply(snapshot)
        XCTAssertEqual(surface.rootNode?.children(for: "children").map(\.id), ["new", "feed", "call"])
        XCTAssertEqual(surface.dataModel.get("/fish")?.doubleValue, 7)
    }

    func testGestureCapturesStateWhenSDKResolvesEventFields() async throws {
        let runtime = CardRuntime()
        var action: InlineUIAction?
        runtime.canSend = true
        runtime.onAction = { action = $0 }
        runtime.apply(card())
        let root = try XCTUnwrap(runtime.surface?.rootNode)
        let button = try XCTUnwrap(root.children(for: "children").first { $0.id == "call" })
        let tap = try XCTUnwrap(button.action(for: "action", userActivation: true))
        tap()
        // The next UI event must not change the state paired with the first tap.
        runtime.surface?.dataModel.set("/fish", value: .number(9))
        for _ in 0..<20 where action == nil { await Task.yield() }
        XCTAssertEqual(action?.context["fish"], .number(1))
        XCTAssertEqual(action?.stateAtTap["fish"], .number(1))
    }

    func testLocalFeedingAndCallUseRealSDKActions() async throws {
        let runtime = CardRuntime()
        var sent: [InlineUIAction] = []
        var saved: [[String: JSONValue]] = []
        runtime.canSend = true
        runtime.onAction = { sent.append($0) }
        runtime.onStateChange = { values, _ in saved.append(values) }
        runtime.apply(card())
        let root = try XCTUnwrap(runtime.surface?.rootNode)
        let buttons = root.children(for: "children")
        let feed = try XCTUnwrap(buttons.first { $0.id == "feed" }?.action(for: "action", userActivation: true))
        feed()
        for _ in 0..<20 where saved.isEmpty { await Task.yield() }
        XCTAssertEqual(saved.last?["fish"], .number(0))
        XCTAssertTrue(sent.isEmpty)
        XCTAssertFalse(runtime.enabled(component: "feed"))
        let call = try XCTUnwrap(buttons.first { $0.id == "call" }?.action(for: "action", userActivation: true))
        call()
        for _ in 0..<20 where sent.isEmpty { await Task.yield() }
        XCTAssertEqual(sent.map(\.context), [["fish": .number(0)]])
        XCTAssertEqual(sent.first?.userMessage, "呼叫[AI name]")
    }
}
