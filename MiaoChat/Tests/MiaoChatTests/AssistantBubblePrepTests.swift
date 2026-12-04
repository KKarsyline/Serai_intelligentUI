import XCTest
@testable import MiaoChat

@MainActor
final class AssistantBubblePrepTests: XCTestCase {
    // MARK: - Fixtures

    private func message(
        id: String = "m1",
        content: MessageContent = .text("hello"),
        thinking: String? = nil,
        seconds: Int? = nil,
        tools: [ToolCallRecord]? = nil
    ) -> ChatMessage {
        ChatMessage(
            id: id,
            conversationId: nil,
            channelId: nil,
            role: "assistant",
            content: content,
            createdAt: "2026-08-18T09:30:00Z",
            thinkingContent: thinking,
            thinkingSeconds: seconds,
            toolCalls: tools,
            attachments: nil,
            siblingCount: nil,
            siblingIndex: nil,
            siblingIds: nil
        )
    }

    private func tool(
        _ name: String,
        id: String? = nil,
        round: Int? = nil,
        segment: Int? = nil,
        arguments: JSONValue? = nil,
        result: String? = nil
    ) -> ToolCallRecord {
        ToolCallRecord(
            round: round,
            segmentIndex: segment,
            id: id ?? name,
            name: name,
            arguments: arguments,
            result: result,
            resultLength: nil
        )
    }

    private func voiceCall(id: String, voiceID: String, segment: Int) -> ToolCallRecord {
        tool(
            "send_voice",
            id: id,
            round: 1,
            segment: segment,
            result: #"{"id":"\#(voiceID)","audio_url":"/api/v1/voice/\#(voiceID)/audio","spoken_text":"spoken \#(voiceID)"}"#
        )
    }

    private func blocks(_ items: [(String, Int?, String)]) -> MessageContent {
        .blocks(items.map { ContentBlock(type: $0.0, text: $0.2, segmentIndex: $0.1) })
    }

    private func toolParts(_ node: ThinkTimelineNode) -> (title: String, lines: [String])? {
        if case .tool(let title, let lines) = node { return (title, lines) }
        return nil
    }

    private func thoughtText(_ node: ThinkTimelineNode) -> String? {
        if case .thought(let text) = node { return text }
        return nil
    }

    // MARK: - make(from:)

    func testPlainText() {
        let prep = AssistantBubblePrep.make(from: message())
        XCTAssertEqual(prep.thinkParas, [])
        XCTAssertTrue(prep.topLevelThoughtNodes.isEmpty)
        XCTAssertTrue(prep.tools.isEmpty)
        XCTAssertNil(prep.rawArchiveEntry)
        XCTAssertTrue(prep.voices.isEmpty)
        XCTAssertEqual(prep.textSegs.map(\.index), [0])
        XCTAssertEqual(prep.textSegs.map(\.text), ["hello"])
        XCTAssertTrue(prep.thinkingSegs.isEmpty)
        XCTAssertTrue(prep.visibleTools.isEmpty)
        XCTAssertTrue(prep.visibleToolsBySegment.isEmpty)
        XCTAssertFalse(prep.hasStructuredActions)
        XCTAssertFalse(prep.hasMultipleSegments)
        XCTAssertNil(prep.bodyParts)
        XCTAssertTrue(prep.toolNodes.isEmpty)
        XCTAssertEqual(prep.thinkLabel, "思考过程")
    }

    func testThinkingOnlyWithSeconds() {
        let prep = AssistantBubblePrep.make(from: message(thinking: "A\n\nB\n\n  \n\nC", seconds: 7))
        XCTAssertEqual(prep.thinkParas, ["A", "B", "C"])
        XCTAssertEqual(prep.topLevelThoughtNodes.compactMap(thoughtText), ["A\n\nB\n\n  \n\nC"])
        XCTAssertEqual(prep.thinkLabel, "思考了 7 秒")
        XCTAssertFalse(prep.hasMultipleSegments)
        XCTAssertNil(prep.bodyParts)
    }

    func testThinkingLabelFallsBackWhenSecondsMissingOrZero() {
        XCTAssertEqual(AssistantBubblePrep.make(from: message(thinking: "x", seconds: 0)).thinkLabel, "思考过程")
        XCTAssertEqual(AssistantBubblePrep.make(from: message(thinking: "x", seconds: nil)).thinkLabel, "思考过程")
    }

    func testMultipleThoughtSegmentsAndParagraphs() {
        let raw = "[[codex_reflection]]first\n\nsecond[[codex_reflection_end]][[codex_reflection]]third[[codex_reflection_end]]"
        let prep = AssistantBubblePrep.make(from: message(thinking: raw, seconds: 3))
        XCTAssertEqual(prep.topLevelThoughtNodes.compactMap(thoughtText), ["first\n\nsecond", "third"])
        XCTAssertEqual(prep.thinkParas, ["first", "secondthird"])
        XCTAssertEqual(prep.thinkLabel, "思考了 3 秒")
    }

    func testOneTool() {
        let call = tool("search", result: "ok")
        let prep = AssistantBubblePrep.make(from: message(tools: [call]))
        XCTAssertEqual(prep.tools, [call])
        XCTAssertEqual(prep.visibleTools, [call])
        XCTAssertEqual(prep.visibleToolsBySegment.keys.sorted(), [1])   // no segmentIndex, no round -> 1
        XCTAssertFalse(prep.hasStructuredActions)
        XCTAssertFalse(prep.hasMultipleSegments)
        XCTAssertNil(prep.bodyParts)
        XCTAssertEqual(prep.toolNodes.count, 1)
        let parts = toolParts(prep.toolNodes[0])
        XCTAssertEqual(parts?.title, "调用 search")
        XCTAssertEqual(parts?.lines, ["结果", "ok"])
    }

    func testToolWithArgumentsAndEmptyTool() {
        let withArgs = tool("a", arguments: .object(["q": .string("x")]), result: "r")
        let empty = tool("b")
        let prep = AssistantBubblePrep.make(from: message(tools: [withArgs, empty]))
        let first = toolParts(prep.toolNodes[0])
        XCTAssertEqual(first?.title, "调用 a")
        XCTAssertEqual(first?.lines.count, 4)
        XCTAssertEqual(first?.lines.first, "参数")
        XCTAssertEqual(first?.lines.dropFirst(2).first, "结果")
        XCTAssertEqual(first?.lines.last, "r")
        XCTAssertEqual(toolParts(prep.toolNodes[1])?.lines, ["（无参数 / 无返回）"])
    }

    func testSeveralToolsGroupedByRoundWithAllTimelineNodes() {
        let t1 = tool("a", round: 1)
        let t2 = tool("b", round: 2)
        let t3 = tool("c", round: 2)
        let prep = AssistantBubblePrep.make(from: message(thinking: "think", tools: [t1, t2, t3]))
        XCTAssertEqual(prep.visibleToolsBySegment.keys.sorted(), [1, 2])
        XCTAssertEqual(prep.visibleToolsBySegment[1]?.map(\.name), ["a"])
        XCTAssertEqual(prep.visibleToolsBySegment[2]?.map(\.name), ["b", "c"])
        XCTAssertEqual(prep.toolNodes.compactMap { toolParts($0)?.title }, ["调用 a", "调用 b", "调用 c"])
        XCTAssertEqual(prep.allTimelineNodes.count, 4)
        XCTAssertEqual(thoughtText(prep.allTimelineNodes[0]), "think")
        XCTAssertFalse(prep.hasStructuredActions)
        XCTAssertFalse(prep.hasMultipleSegments)
    }

    func testSegmentIndexWinsOverRoundInGrouping() {
        let prep = AssistantBubblePrep.make(from: message(tools: [tool("a", round: 5, segment: 0), tool("b", round: 5)]))
        XCTAssertEqual(prep.visibleToolsBySegment[0]?.map(\.name), ["a"])
        XCTAssertEqual(prep.visibleToolsBySegment[5]?.map(\.name), ["b"])
        XCTAssertTrue(prep.hasStructuredActions)
    }

    func testMultiSegmentTextBuildsBodyParts() {
        let content = blocks([("text", 0, "one"), ("text", 1, "two")])
        let prep = AssistantBubblePrep.make(from: message(
            content: content,
            tools: [tool("a", round: 1, segment: 0), tool("b", round: 2, segment: 1)]
        ))
        XCTAssertEqual(prep.textSegs.map(\.text), ["one", "two"])
        XCTAssertTrue(prep.hasStructuredActions)
        XCTAssertTrue(prep.hasMultipleSegments)
        let parts = try! XCTUnwrap(prep.bodyParts)
        XCTAssertEqual(parts.map(\.id), ["tool-round:0", "text:0", "tool-round:1", "text:1"])
        if case .toolChipGroup(let round, let chip, let nodes) = parts[0] {
            XCTAssertEqual(round, 0)
            XCTAssertEqual(chip, "调用了 a")
            XCTAssertEqual(nodes.compactMap { toolParts($0)?.title }, ["调用 a"])
        } else {
            XCTFail("expected toolChipGroup")
        }
        if case .text(let text, let idx) = parts[3] {
            XCTAssertEqual(text, "two")
            XCTAssertEqual(idx, 1)
        } else {
            XCTFail("expected text")
        }
    }

    func testThinkingSegmentsBuildThinkChip() {
        let content = blocks([("thinking", 0, "p1\n\np2"), ("text", 0, "one"), ("text", 1, "two")])
        let prep = AssistantBubblePrep.make(from: message(content: content, thinking: nil))
        XCTAssertEqual(prep.thinkingSegs.map(\.text), ["p1\n\np2"])
        XCTAssertTrue(prep.hasStructuredActions)
        XCTAssertTrue(prep.hasMultipleSegments)
        let parts = try! XCTUnwrap(prep.bodyParts)
        XCTAssertEqual(parts.map(\.id), ["think:0", "text:0", "text:1"])
        if case .thinkChip(let idx, let text, let paragraphs, let nodes, _) = parts[0] {
            XCTAssertEqual(idx, 0)
            XCTAssertEqual(text, "思考过程")
            XCTAssertEqual(paragraphs, ["p1", "p2"])
            XCTAssertNil(nodes)
        } else {
            XCTFail("expected thinkChip")
        }
    }

    func testVoiceToolIsHiddenButProducesVoiceSegment() {
        let voice = voiceCall(id: "v-call", voiceID: "vid", segment: 1)
        let prep = AssistantBubblePrep.make(from: message(content: .text("hi"), tools: [voice]))
        XCTAssertEqual(prep.tools, [voice])
        XCTAssertTrue(prep.visibleTools.isEmpty)
        XCTAssertEqual(prep.voices.map(\.voiceID), ["vid"])
        XCTAssertEqual(prep.voiceSegmentIndices, [1])
        XCTAssertTrue(prep.hasStructuredActions)
        XCTAssertFalse(prep.hasMultipleSegments)
        let parts = try! XCTUnwrap(prep.bodyParts)
        XCTAssertEqual(parts.map(\.id), ["text:0", "voice:1"])
    }

    func testSubagentToolIsHidden() {
        XCTAssertTrue(BackgroundWorkPresentation.isSubagentTool("spawn_agent"))
        let spawn = tool("spawn_agent")
        let search = tool("search")
        let prep = AssistantBubblePrep.make(from: message(tools: [spawn, search]))
        XCTAssertEqual(prep.tools.map(\.name), ["spawn_agent", "search"])
        XCTAssertEqual(prep.visibleTools.map(\.name), ["search"])
        XCTAssertEqual(prep.toolNodes.compactMap { toolParts($0)?.title }, ["调用 search"])
    }

    func testRawArchiveEntryParsesTwoResults() {
        let result = """
        Result 1:
        Exact matched exchange:
        [archive time: 2026-08-18T09:30:00]
        - [user name]: "hello\\nworld"
        - [AI name]: "hi"
        Result 2:
        Exact matched exchange:
        [archive time: 2026-08-19T10:45:12]
        - [user name]: "second k"
        - [AI name]: "second n"
        """
        let prep = AssistantBubblePrep.make(from: message(tools: [tool("raw_archive_search", result: result)]))
        let entry = try! XCTUnwrap(prep.rawArchiveEntry)
        XCTAssertEqual(entry.exchanges.count, 2)
        XCTAssertEqual(entry.exchanges[0].date, "2026/08/18 09:30")
        XCTAssertEqual(entry.exchanges[0].userText, "hello\nworld")
        XCTAssertEqual(entry.exchanges[0].assistantText, "hi")
        XCTAssertEqual(entry.exchanges[0].userTime, "09:30")
        XCTAssertEqual(entry.exchanges[1].date, "2026/08/19 10:45")
        XCTAssertEqual(entry.exchanges[1].userText, "second k")
        XCTAssertEqual(entry.exchanges[1].assistantText, "second n")

        let noMatch = AssistantBubblePrep.make(from: message(tools: [tool("raw_archive_search", result: "nothing")]))
        XCTAssertNil(noMatch.rawArchiveEntry)
    }

    // MARK: - Cache

    func testSameMessageTwiceIsHit() {
        let cache = AssistantBubblePrepCache()
        let msg = message(thinking: "A\n\nB", seconds: 2)
        let first = cache.prep(for: msg)
        let second = cache.prep(for: msg)
        XCTAssertEqual(cache.computeCount, 1)
        XCTAssertEqual(cache.hitCount, 1)
        XCTAssertEqual(first.thinkParas, second.thinkParas)
        XCTAssertEqual(second.thinkParas, ["A", "B"])
    }

    func testChangedContentMisses() {
        let cache = AssistantBubblePrepCache()
        _ = cache.prep(for: message(content: .text("old")))
        let updated = cache.prep(for: message(content: .text("new")))
        XCTAssertEqual(cache.computeCount, 2)
        XCTAssertEqual(cache.hitCount, 0)
        XCTAssertEqual(updated.textSegs.map(\.text), ["new"])
    }

    func testChangedThinkingContentMisses() {
        let cache = AssistantBubblePrepCache()
        _ = cache.prep(for: message(thinking: "A"))
        let updated = cache.prep(for: message(thinking: "A\n\nB"))
        XCTAssertEqual(cache.computeCount, 2)
        XCTAssertEqual(cache.hitCount, 0)
        XCTAssertEqual(updated.thinkParas, ["A", "B"])
    }

    func testChangedToolResultMisses() {
        let cache = AssistantBubblePrepCache()
        _ = cache.prep(for: message(tools: [tool("search", result: "one")]))
        let updated = cache.prep(for: message(tools: [tool("search", result: "two")]))
        XCTAssertEqual(cache.computeCount, 2)
        XCTAssertEqual(cache.hitCount, 0)
        XCTAssertEqual(toolParts(updated.toolNodes[0])?.lines, ["结果", "two"])
    }

    func testChangedThinkingSecondsMisses() {
        let cache = AssistantBubblePrepCache()
        let first = cache.prep(for: message(thinking: "A", seconds: 1))
        let updated = cache.prep(for: message(thinking: "A", seconds: 9))
        XCTAssertEqual(cache.computeCount, 2)
        XCTAssertEqual(cache.hitCount, 0)
        XCTAssertEqual(first.thinkLabel, "思考了 1 秒")
        XCTAssertEqual(updated.thinkLabel, "思考了 9 秒")
    }

    func testDifferentIDsAreIndependent() {
        let cache = AssistantBubblePrepCache()
        _ = cache.prep(for: message(id: "a", content: .text("x")))
        _ = cache.prep(for: message(id: "b", content: .text("y")))
        _ = cache.prep(for: message(id: "a", content: .text("x")))
        _ = cache.prep(for: message(id: "b", content: .text("y")))
        XCTAssertEqual(cache.computeCount, 2)
        XCTAssertEqual(cache.hitCount, 2)
    }

    func testPruneRemovesOnlyIDsOutsideSet() {
        let cache = AssistantBubblePrepCache()
        for id in ["a", "b", "c"] { _ = cache.prep(for: message(id: id)) }
        XCTAssertEqual(cache.computeCount, 3)
        cache.prune(keeping: ["a", "c"])
        _ = cache.prep(for: message(id: "a"))
        _ = cache.prep(for: message(id: "c"))
        XCTAssertEqual(cache.computeCount, 3)
        XCTAssertEqual(cache.hitCount, 2)
        _ = cache.prep(for: message(id: "b"))
        XCTAssertEqual(cache.computeCount, 4)
    }
}
