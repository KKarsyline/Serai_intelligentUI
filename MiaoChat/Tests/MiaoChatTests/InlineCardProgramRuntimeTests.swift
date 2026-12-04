import XCTest
@testable import MiaoChat

@MainActor
final class InlineCardProgramRuntimeTests: XCTestCase {
    private func card(_ source: String, state: [String: JSONValue], revision: Int = 1) -> InlineUICard {
        .init(id: "program", segmentIndex: 0, offset: 0, revision: revision,
              summary: "program",
              components: [
                ["id": .string("root"), "component": .string("Column"),
                 "children": .array([.string("serai_logic"), .string("answer"), .string("run")])],
                ["id": .string("serai_logic"), "component": .string("Text"), "text": .string(source)],
                ["id": .string("answer"), "component": .string("Text"),
                 "text": .object(["@path": .string("/derived/out")])],
                ["id": .string("run"), "component": .string("Button"),
                 "child": .string("label"), "action": .object(["event": .object([
                    "name": .string("serai_run"), "context": .object(["name": .string("apply")])])])],
                ["id": .string("label"), "component": .string("Text"), "text": .string("Run")]
              ], state: state, stateRevision: revision)
    }

    func testUnicodeDerivationReactsToInputState() {
        let runtime = CardRuntime()
        runtime.apply(card("({derive:s=>({out:(s.text||'').toUpperCase()})})",
                           state: ["text": .string("你好 🐈")]))
        XCTAssertEqual(runtime.surface?.dataModel.get("/derived/out")?.stringValue, "你好 🐈")
        runtime.surface?.dataModel.set("/text", value: .string("café"))
        XCTAssertEqual(runtime.surface?.dataModel.get("/derived/out")?.stringValue, "CAFÉ")
    }

    func testNamedActionAppliesPatchAndFailedActionRollsBack() {
        let runtime = CardRuntime()
        runtime.apply(card("({actions:{apply:(s,ctx)=>({count:s.count+1,out:'完成'})}})",
                           state: ["count": .number(2)]))
        runtime.activate(component: "run", name: "serai_run", label: nil, context: ["name": .string("apply")])
        XCTAssertEqual(runtime.surface?.dataModel.get("/count")?.doubleValue, 3)
        XCTAssertEqual(runtime.surface?.dataModel.get("/out")?.stringValue, "完成")
        let prior = runtime.surface?.dataModel.get("/count")?.doubleValue
        runtime.activate(component: "run", name: "serai_run", label: nil, context: ["name": .string("missing")])
        XCTAssertEqual(runtime.surface?.dataModel.get("/count")?.doubleValue, prior)
    }

    func testWeightedSplitRecomputesFromNovelWeights() {
        let runtime = CardRuntime()
        runtime.apply(card("({derive(s){const sum=s.weights.reduce((a,b)=>a+b,0);return {out:s.weights.map(w=>Math.round(s.cents*w/sum)).join(',')}}})",
                           state: ["cents": .number(900), "weights": .array([.number(1), .number(2)])]))
        XCTAssertEqual(runtime.surface?.dataModel.get("/derived/out")?.stringValue, "300,600")
        runtime.surface?.dataModel.set("/weights", value: .array([.number(3), .number(2), .number(1)]))
        XCTAssertEqual(runtime.surface?.dataModel.get("/derived/out")?.stringValue, "450,300,150")
    }

    func testLateProgramPreservesInputAndRestoreOnlyRecomputes() throws {
        let runtime = CardRuntime()
        let js = "({derive(s){ if(s.fail)throw Error('bad'); return {out:Array.from(s.text,c=>({A:'𝐀',b:'𝐛'}[c]||c)).join('')} },actions:{apply(s,c){return c.fail?{fail:true}:{saved:c.result}}}})"
        var ready = card(js, state: ["text": .string("")], revision: 2)
        var partial = ready
        partial.revision = 1
        partial.components.removeAll { $0["id"] == .string("serai_logic") }
        partial.components[0]["children"] = .array([.string("answer"), .string("run")])
        runtime.apply(partial)
        XCTAssertFalse(runtime.enabled(component:"run"))
        runtime.surface?.dataModel.set("/text",value:.string("Ab猫🐾"))
        runtime.apply(ready)
        XCTAssertTrue(runtime.enabled(component:"run"))
        XCTAssertEqual(runtime.surface?.dataModel.get("/derived/out")?.stringValue,"𝐀𝐛猫🐾")
        var saves = [[String:JSONValue]]()
        runtime.onStateChange = { state,_ in saves.append(state) }
        runtime.activate(component:"run",name:"serai_run",label:nil,context:["name":.string("apply"),"result":.string("𝐀𝐛猫🐾")])
        ready.state = try XCTUnwrap(saves.last)
        XCTAssertEqual(ready.state["saved"],.string("𝐀𝐛猫🐾"))
        XCTAssertNil(ready.state["derived"])
        let count = saves.count
        runtime.activate(component:"run",name:"serai_run",label:nil,context:["name":.string("apply"),"fail":.bool(true)])
        XCTAssertNotNil(runtime.programError)
        XCTAssertNil(runtime.surface?.dataModel.get("/fail"))
        XCTAssertEqual(saves.count,count)
        let restored = CardRuntime()
        restored.onAction = {_ in XCTFail("restore dispatched an event")}
        restored.onStateChange = {_,_ in XCTFail("restore wrote state")}
        restored.apply(ready)
        restored.flush()
        XCTAssertEqual(restored.surface?.dataModel.get("/derived/out")?.stringValue,"𝐀𝐛猫🐾")
    }

    func testRemovingProgramLeavesLegacyDerivedFieldIntact() {
        let runtime = CardRuntime()
        var legacy = card("({derive(){return {out:'calculated'}}})", state: [:])
        runtime.apply(legacy)
        XCTAssertEqual(runtime.surface?.dataModel.get("/derived/out")?.stringValue, "calculated")
        legacy.revision += 1
        legacy.components[0]["children"] = .array([.string("answer"), .string("run")])
        legacy.components.removeAll { $0["id"] == .string("serai_logic") }
        legacy.state["derived"] = .string("ordinary legacy data")
        runtime.apply(legacy)
        XCTAssertEqual(runtime.surface?.dataModel.get("/derived")?.stringValue, "ordinary legacy data")
        XCTAssertFalse(runtime.enabled(component: "run"))
    }

    func testRunawayAndInvalidResultsDoNotPoisonNextCard() throws {
        for body in ["while(true){}", "return Promise.resolve({})", "return {n:Infinity}", "let x={};x.x=x;return x",
                     "return {s:'x'.repeat(300000)}", "return new ArrayBuffer(32000000)"] {
            XCTAssertThrowsError(try InlineCardProgram.evaluate(source:"({derive(){"+body+"}})",state:[:],action:nil,context:[:]))
        }
        let valid = try InlineCardProgram.evaluate(source:"({derive(){return {r:typeof fetch+':'+typeof document+':'+typeof std}}})",
                                                   state:[:],action:nil,context:[:])
        XCTAssertEqual(valid.values["r"], .string("undefined:undefined:undefined"))
    }

    func testDateGroupingDeduplicatesRepeatedDates() {
        let runtime = CardRuntime()
        let js = "({derive(s){const groups={};for(const d of [...new Set(s.dates)].sort()){(groups[d.slice(0,7)]??=[]).push(d.slice(8))}return {out:Object.entries(groups).map(([m,days])=>m+': '+days.join(',')).join(' | ')}}})"
        runtime.apply(card(js, state: ["dates": .array([.string("2026-12-02"), .string("2026-11-29"), .string("2026-11-28"), .string("2026-11-29")])]))
        XCTAssertEqual(runtime.surface?.dataModel.get("/derived/out")?.stringValue, "2026-11: 28,29 | 2026-12: 02")
    }
}
