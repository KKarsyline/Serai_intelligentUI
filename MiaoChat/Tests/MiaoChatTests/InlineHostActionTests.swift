import XCTest
import SwiftUI
import ImageIO
@testable import MiaoChat

@MainActor final class InlineHostActionTests: XCTestCase {
    private func fixture() -> InlineUICard {
        InlineUICard(id:"host-test",segmentIndex:0,offset:0,revision:1,summary:"card",
            components:[
                ["id":.string("root"),"component":.string("Column"),"children":.array(["private","print","share","voice","action","serai_logic"].map(JSONValue.string))],
                ["id":.string("private"),"component":.string("Text"),"text":.object(["@path":.string("/memo")])],
                ["id":.string("print"),"component":.string("Column"),"children":.array([.string("answer")])],
                ["id":.string("answer"),"component":.string("Text"),"text":.object(["@path":.string("/word")])],
                ["id":.string("serai_logic"),"component":.string("Text"),"text":.string("({derive(s){return {reveal:s.host?.voice?.phase==='finished'}},actions:{save(s){return {saved:s.word}}}})")],
                button("share","serai_export",["target":.string("print")]),
                button("voice","serai_speak",["text":.object(["@path":.string("/word")])]),
                button("action","serai_run",["name":.string("save")]),
                ["id":.string("label"),"component":.string("Text"),"text":.string("Go")]
            ],state:["word":.string("Star"),"memo":.string("outside")],stateRevision:0)
    }

    private func button(_ id:String,_ name:String,_ context:[String:JSONValue])->[String:JSONValue] {
        ["id":.string(id),"component":.string("Button"),"child":.string("label"),"action":.object(["event":.object(["name":.string(name),"context":.object(context)])])]
    }

    func testHostStateIsTransientAndOnlyDeclaredTargetDispatches() {
        let runtime = CardRuntime()
        var exported:[String] = []
        runtime.onExport = { _,target in exported.append(target) }
        runtime.onAction = { _ in XCTFail("unexpected chat action") }
        var saved:[[String:JSONValue]] = []
        runtime.onStateChange = { snapshot,_ in saved.append(snapshot) }
        runtime.apply(fixture())
        XCTAssertEqual(runtime.surface?.dataModel.get("/host/voice/phase")?.stringValue,"idle")
        runtime.updateHost("voice","finished")
        XCTAssertEqual(runtime.surface?.dataModel.get("/derived/reveal")?.boolValue,true)
        runtime.flush()
        XCTAssertTrue(saved.isEmpty)
        runtime.activate(component:"share",name:"serai_export",label:nil,context:["target":.string("private")])
        XCTAssertTrue(exported.isEmpty)
        runtime.activate(component:"share",name:"serai_export",label:nil,context:["target":.string("print")])
        XCTAssertEqual(exported,["print"])
        runtime.activate(component:"action",name:"serai_run",label:nil,context:["name":.string("save")])
        XCTAssertEqual(saved.last,["word":.string("Star"),"saved":.string("Star"),"memo":.string("outside")])
        let other = CardRuntime()
        other.apply(fixture())
        XCTAssertEqual(other.surface?.dataModel.get("/derived/reveal")?.boolValue,false)
        XCTAssertEqual(other.surface?.dataModel.get("/host/voice/phase")?.stringValue,"idle")
    }

    func testRenderingOnlyBoundedTarget() throws {
        let runtime = CardRuntime()
        runtime.apply(fixture())
        XCTAssertThrowsError(try InlineCardExport.png(target:"missing",runtime:runtime,environment:.init()))
        runtime.exportSizes["print"] = CGSize(width:210,height:48)
        func frame() throws -> CGImage {
            let data = try InlineCardExport.png(target:"print",runtime:runtime,environment:.init())
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData,nil))
            return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        }
        let image = try frame()
        XCTAssertEqual(Double(image.width)/Double(image.height),210.0/48.0,accuracy:0.1)
        let before = try XCTUnwrap(image.dataProvider?.data) as Data
        runtime.surface?.dataModel.set("/memo", value:.string("different private note"))
        XCTAssertEqual(try frame().dataProvider?.data as Data?,before)
        runtime.surface?.dataModel.set("/word",value:.string("Another word"))
        XCTAssertNotEqual(try frame().dataProvider?.data as Data?,before,"Export should reflect the current title.")
    }

    func testOrdinaryCardGetsNoHostActions() {
        var card = fixture()
        card.components = [["id":.string("root"),"component":.string("Text"),"text":.string("Just a note")]]
        let runtime = CardRuntime()
        runtime.onExport = { _,_ in XCTFail("Undeclared export") }
        runtime.apply(card)
        XCTAssertFalse(runtime.hasExportButtons)
        XCTAssertNil(runtime.surface?.dataModel.get("/host"))
        runtime.activate(component:"root",name:"serai_export",label:nil,context:["target":.string("root")])
        runtime.activate(component:"root",name:"serai_speak",label:nil,context:["text":.string("hello")])
        XCTAssertNil(runtime.surface?.dataModel.get("/host"))
    }
}
