import XCTest
@testable import MiaoChat

final class AssistantTextPacerTests: XCTestCase {
    private let configuration = AssistantTextPacingConfiguration(
        catchUpSeconds: 0.22,
        finishSeconds: 0.09,
        minimumCharactersPerSecond: 10,
        maximumCharactersPerSecond: 1_000,
        longGapSeconds: 0.35,
        commitInterval: .milliseconds(33),
        emergencyBacklogCharacters: 1_200
    )

    func testBurstIsSpreadAndConserved() {
        var core = AssistantTextPacingCore(configuration: configuration)
        let input = String(repeating: "流", count: 400)
        XCTAssertTrue(core.push(input))

        let first = core.frame(elapsedSeconds: 0.033) ?? ""
        XCTAssertGreaterThan(first.count, 0)
        XCTAssertLessThan(first.count, input.count)

        var output = first
        for _ in 0..<300 where core.pendingCharacterCount > 0 {
            output += core.frame(elapsedSeconds: 0.033) ?? ""
        }
        XCTAssertEqual(output, input)
        XCTAssertEqual(core.pendingCharacterCount, 0)
    }

    func testWallClockControlsRate() {
        let input = String(repeating: "a", count: 600)
        let fast = emittedCount(input: input, elapsed: 0.016, frames: 30)
        let slow = emittedCount(input: input, elapsed: 0.080, frames: 6)
        // Same acceptance window as Weir's wall-clock regression test.
        XCTAssertLessThanOrEqual(abs(fast - slow), 24)
    }

    func testFlushVisibleRemainsOpen() {
        var core = AssistantTextPacingCore(configuration: configuration)
        core.push("first")
        XCTAssertEqual(core.catchUp(), "first")
        XCTAssertEqual(core.phase, .accepting)

        core.push("second")
        XCTAssertEqual(core.catchUp(), "second")
        XCTAssertEqual(core.phase, .accepting)
    }

    func testFinishUsesBoundedTailAndSettles() {
        var core = AssistantTextPacingCore(configuration: configuration)
        let input = String(repeating: "尾", count: 100)
        core.push(input)
        core.beginFinishing()

        var output = ""
        output += core.frame(elapsedSeconds: 0.033) ?? ""
        output += core.frame(elapsedSeconds: 0.033) ?? ""
        output += core.frame(elapsedSeconds: 0.033) ?? ""

        XCTAssertEqual(output, input)
        XCTAssertEqual(core.phase, .settled)
    }

    func testLongGapCatchesUpImmediately() {
        var core = AssistantTextPacingCore(configuration: configuration)
        let input = String(repeating: "x", count: 300)
        core.push(input)
        XCTAssertEqual(core.frame(elapsedSeconds: 0.36), input)
        XCTAssertEqual(core.pendingCharacterCount, 0)
    }

    func testInactivePresentationCatchesUpAndLaterAccepts() {
        var core = AssistantTextPacingCore(configuration: configuration)
        core.push("background")
        XCTAssertEqual(core.setPresentationActive(false), "background")
        XCTAssertEqual(core.phase, .accepting)

        core.push("more")
        XCTAssertEqual(core.catchUp(), "more")
        XCTAssertNil(core.setPresentationActive(true))
    }

    func testAuthoritativeSnapshotDropsStalePendingTail() {
        var core = AssistantTextPacingCore(configuration: configuration)
        core.push("stale")
        core.resetAfterAuthoritativeSnapshot()
        XCTAssertEqual(core.pendingCharacterCount, 0)
        XCTAssertNil(core.catchUp())

        core.push("fresh")
        XCTAssertEqual(core.catchUp(), "fresh")
    }

    func testCancelPolicies() {
        var keep = AssistantTextPacingCore(configuration: configuration)
        keep.push("partial")
        XCTAssertEqual(keep.cancel(dropPending: false), "partial")
        XCTAssertEqual(keep.phase, .cancelled)
        XCTAssertFalse(keep.push("late"))

        var drop = AssistantTextPacingCore(configuration: configuration)
        drop.push("obsolete")
        XCTAssertNil(drop.cancel(dropPending: true))
        XCTAssertEqual(drop.pendingCharacterCount, 0)
        XCTAssertEqual(drop.phase, .cancelled)
    }

    func testUnicodeRemainsExactAcrossFrames() {
        var core = AssistantTextPacingCore(configuration: configuration)
        let input = "中文，cafe\u{301} 🇨🇳 👩🏽‍💻 👨‍👩‍👧‍👦 结束"
        for character in input {
            core.push(String(character))
        }

        var output = ""
        for _ in 0..<300 where core.pendingCharacterCount > 0 {
            output += core.frame(elapsedSeconds: 0.033) ?? ""
        }
        XCTAssertEqual(output, input)
    }

    func testCombiningSequenceCanAssembleAcrossIncomingDeltas() {
        var core = AssistantTextPacingCore(configuration: configuration)
        core.push("e")
        core.push("\u{301}")
        core.push(" 👩")
        core.push("🏽")
        core.push("\u{200D}")
        core.push("💻")
        XCTAssertEqual(core.catchUp(), "e\u{301} 👩🏽‍💻")
    }

    func testSemanticFlushKeepsToolBoundaryBetweenAnswerSegments() {
        var core = AssistantTextPacingCore(configuration: configuration)
        var message = LocalAssistantMessage.mockSeed()

        core.push("工具前正文")
        message.answerSegments[message.answerSegments.count - 1] += core.catchUp() ?? ""
        let toolRound = message.actionRoundForNextNode()

        XCTAssertEqual(toolRound, 1)
        XCTAssertEqual(message.answerSegments, ["工具前正文", ""])

        core.push("工具后正文")
        message.answerSegments[message.answerSegments.count - 1] += core.catchUp() ?? ""
        XCTAssertEqual(message.answerSegments, ["工具前正文", "工具后正文"])
    }

    @MainActor
    func testDriverFinishWaitsForCommittedTail() async {
        let fastConfiguration = AssistantTextPacingConfiguration(
            catchUpSeconds: 0.02,
            finishSeconds: 0.003,
            minimumCharactersPerSecond: 100,
            maximumCharactersPerSecond: 10_000,
            longGapSeconds: 0.35,
            commitInterval: .milliseconds(1),
            emergencyBacklogCharacters: 10_000
        )
        var output = ""
        let pacer = AssistantTextPacer(configuration: fastConfiguration) { output += $0 }
        pacer.push("完整尾巴")
        await pacer.finish()
        XCTAssertEqual(output, "完整尾巴")
    }

    @MainActor
    func testCancellingPacerResumesFinishWaiter() async {
        let slowConfiguration = AssistantTextPacingConfiguration(
            catchUpSeconds: 1,
            finishSeconds: 1,
            minimumCharactersPerSecond: 1,
            maximumCharactersPerSecond: 10,
            longGapSeconds: 2,
            commitInterval: .seconds(1),
            emergencyBacklogCharacters: 10_000
        )
        var finishReturned = false
        let pacer = AssistantTextPacer(configuration: slowConfiguration) { _ in }
        pacer.push("pending")
        let waiter = Task { @MainActor in
            await pacer.finish()
            finishReturned = true
        }
        await Task.yield()
        pacer.cancel(.discardPending)
        await waiter.value
        XCTAssertTrue(finishReturned)
    }

    // MARK: - ThinkingDeltaBuffer / ThinkingDeltaCoalescer

    func testThinkingBufferPreservesOrderAcrossNodes() {
        let a = UUID()
        var buffer = ThinkingDeltaBuffer()
        buffer.append(assistantID: a, nodeID: "n1", chunk: "he")
        buffer.append(assistantID: a, nodeID: "n1", chunk: "llo")
        buffer.append(assistantID: a, nodeID: "n2", chunk: "x")
        buffer.append(assistantID: a, nodeID: "n1", chunk: "!")
        buffer.append(assistantID: a, nodeID: "n1", chunk: "")
        let drained = buffer.drain()
        XCTAssertEqual(drained.map(\.nodeID), ["n1", "n2", "n1"])
        XCTAssertEqual(drained.map(\.text), ["hello", "x", "!"])
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertEqual(buffer.drain(), [])
    }

    @MainActor
    func testThinkingCoalescerFirstPushIsImmediateThenBuffers() {
        let a = UUID()
        var calls: [(String, String)] = []
        let coalescer = ThinkingDeltaCoalescer(window: .seconds(60)) { _, node, chunk in calls.append((node, chunk)) }
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "a")
        XCTAssertEqual(calls.map(\.1), ["a"])
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "b")
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "c")
        XCTAssertEqual(calls.map(\.1), ["a"])
        XCTAssertTrue(coalescer.hasPending)
        coalescer.flush()
        XCTAssertEqual(calls.map(\.1), ["a", "bc"])
        XCTAssertFalse(coalescer.hasPending)
        coalescer.discard()
    }

    @MainActor
    func testThinkingCoalescerFlushOrderAcrossNodesAndIdempotence() {
        let a = UUID()
        var calls: [String] = []
        let coalescer = ThinkingDeltaCoalescer(window: .seconds(60)) { _, node, chunk in calls.append("\(node):\(chunk)") }
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "1")
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "2")
        coalescer.push(assistantID: a, nodeID: "n2", chunk: "3")
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "4")
        coalescer.flush()
        coalescer.flush()
        XCTAssertEqual(calls, ["n1:1", "n1:2", "n2:3", "n1:4"])
    }

    @MainActor
    func testThinkingCoalescerDiscardDropsPendingAndIsSilent() {
        let a = UUID()
        var calls: [String] = []
        let coalescer = ThinkingDeltaCoalescer(window: .seconds(60)) { _, _, chunk in calls.append(chunk) }
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "a")
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "b")
        coalescer.discard()
        coalescer.flush()
        XCTAssertEqual(calls, ["a"])
        XCTAssertFalse(coalescer.hasPending)
    }

    @MainActor
    func testThinkingCoalescerPushAfterFlushStartsNewWindow() {
        let a = UUID()
        var calls: [String] = []
        let coalescer = ThinkingDeltaCoalescer(window: .seconds(60)) { _, _, chunk in calls.append(chunk) }
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "a")
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "b")
        coalescer.flush()
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "c")   // immediate again
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "d")   // buffered
        XCTAssertEqual(calls, ["a", "b", "c"])
        coalescer.flush()
        XCTAssertEqual(calls, ["a", "b", "c", "d"])
    }

    @MainActor
    func testThinkingCoalescerInactivePresentationLandsImmediately() {
        let a = UUID()
        var calls: [String] = []
        let coalescer = ThinkingDeltaCoalescer(window: .seconds(60)) { _, _, chunk in calls.append(chunk) }
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "a")
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "b")
        coalescer.setPresentationActive(false)
        XCTAssertEqual(calls, ["a", "b"])
        coalescer.push(assistantID: a, nodeID: "n1", chunk: "c")
        XCTAssertEqual(calls, ["a", "b", "c"])
        coalescer.discard()
    }

    @MainActor
    func testThinkingCoalescerTimerDeliversBufferedTextAndConserves() async {
        let a = UUID()
        var output = ""
        let coalescer = ThinkingDeltaCoalescer(window: .milliseconds(10)) { _, _, chunk in output += chunk }
        let input = (0..<50).map { String($0 % 10) }
        for chunk in input { coalescer.push(assistantID: a, nodeID: "n1", chunk: chunk) }
        for _ in 0..<200 where output.count < input.count {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(output, input.joined())
        coalescer.discard()
    }

    private func emittedCount(input: String, elapsed: Double, frames: Int) -> Int {
        var core = AssistantTextPacingCore(configuration: configuration)
        core.push(input)
        var output = ""
        for _ in 0..<frames {
            output += core.frame(elapsedSeconds: elapsed) ?? ""
        }
        return output.count
    }
}
