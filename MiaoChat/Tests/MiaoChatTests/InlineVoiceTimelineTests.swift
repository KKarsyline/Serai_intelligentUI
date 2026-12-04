import XCTest
@testable import MiaoChat

final class InlineVoiceTimelineTests: XCTestCase {
    func testThreeConsecutiveVoicesPreserveToolCallOrderInOneSlot() {
        let timeline = InlineVoiceTimeline(toolCalls: [
            voiceCall(callID: "call-1", voiceID: "v1", round: 1, segmentIndex: 0),
            voiceCall(callID: "call-2", voiceID: "v2", round: 2, segmentIndex: 0),
            voiceCall(callID: "call-3", voiceID: "v3", round: 3, segmentIndex: 0)
        ])

        XCTAssertEqual(timeline.slots.map(\.segmentIndex), [0])
        XCTAssertEqual(timeline.voices(at: 0).map(\.voiceID), ["v1", "v2", "v3"])
        XCTAssertEqual(timeline.voices.map(\.sourceOrdinal), [0, 1, 2])
        XCTAssertEqual(timeline.loadOrder.map(\.voiceID), ["v1", "v2", "v3"])
    }

    func testSegmentOneVoiceBelongsToSecondTextBoundary() {
        let timeline = InlineVoiceTimeline(toolCalls: [
            voiceCall(callID: "between", voiceID: "v-between", round: 9, segmentIndex: 1)
        ])

        XCTAssertTrue(timeline.voices(at: 0).isEmpty)
        XCTAssertEqual(timeline.voices(at: 1).map(\.voiceID), ["v-between"])
        XCTAssertEqual(timeline.maxSegmentIndex, 1)
    }

    func testPureVoiceTailRetainsItsEmptyTextBoundary() {
        let timeline = InlineVoiceTimeline(toolCalls: [
            voiceCall(callID: "tail", voiceID: "v-tail", round: 2, segmentIndex: 2)
        ])

        XCTAssertEqual(timeline.segmentIndices, [2])
        XCTAssertEqual(timeline.voices(at: 2).map(\.voiceID), ["v-tail"])
    }

    func testMissingSegmentIndexDoesNotUseToolRound() {
        let timeline = InlineVoiceTimeline(toolCalls: [
            voiceCall(callID: "legacy", voiceID: "v-legacy", round: 7, segmentIndex: nil)
        ])

        XCTAssertEqual(timeline.voices.single?.segmentIndex, 0)
    }

    func testMalformedAndNonVoiceCallsAreIgnored() {
        let malformed = ToolCallRecord(
            round: 1,
            segmentIndex: 0,
            id: "bad",
            name: "send_voice",
            arguments: nil,
            result: #"{"id":"missing-fields"}"#,
            resultLength: nil
        )
        let normal = ToolCallRecord(
            round: 1,
            segmentIndex: 0,
            id: "search",
            name: "search",
            arguments: nil,
            result: "ok",
            resultLength: 2
        )

        XCTAssertTrue(InlineVoiceTimeline(toolCalls: [malformed, normal]).voices.isEmpty)
    }

    func testDisplayKeepsDuplicateAudioReferencesWhileLoadOrderDeduplicates() {
        let timeline = InlineVoiceTimeline(toolCalls: [
            voiceCall(callID: "first", voiceID: "shared", round: 1, segmentIndex: 0),
            voiceCall(callID: "second", voiceID: "other", round: 2, segmentIndex: 1),
            voiceCall(callID: "third", voiceID: "shared", round: 3, segmentIndex: 1)
        ])

        XCTAssertEqual(timeline.voices.map(\.voiceID), ["shared", "other", "shared"])
        XCTAssertEqual(timeline.loadOrder.map(\.voiceID), ["shared", "other"])
        XCTAssertEqual(Set(timeline.voices.map(\.id)).count, 3)
        XCTAssertEqual(Set(timeline.voices.map(\.playbackID)).count, 3)
    }

    func testDoneReconcileRestoresAuthoritativeVoiceOrder() {
        let first = voiceCall(callID: "call-1", voiceID: "v1", round: 1, segmentIndex: 0)
        let second = voiceCall(callID: "call-2", voiceID: "v2", round: 2, segmentIndex: 0)
        let third = voiceCall(callID: "call-3", voiceID: "v3", round: 3, segmentIndex: 0)
        var message = LocalAssistantMessage.mockSeed()
        message.nodes = []
        message.answerSegments = [""]
        message.toolCalls = [third, first, second]

        message.reconcileCompletedToolCalls([first, second, third])

        XCTAssertEqual(
            InlineVoiceTimeline(toolCalls: message.toolCalls).voices.map(\.voiceID),
            ["v1", "v2", "v3"]
        )
    }

    func testPureVoiceCountsAsRenderableAssistantContent() {
        var message = LocalAssistantMessage.mockSeed()
        message.nodes = []
        message.answerSegments = [""]
        message.toolCalls = [voiceCall(callID: "voice", voiceID: "v1", round: 1, segmentIndex: 0)]

        XCTAssertTrue(message.hasRenderableContent)
    }

    private func voiceCall(
        callID: String,
        voiceID: String,
        round: Int,
        segmentIndex: Int?
    ) -> ToolCallRecord {
        ToolCallRecord(
            round: round,
            segmentIndex: segmentIndex,
            id: callID,
            name: "send_voice",
            arguments: nil,
            result: #"{"id":"\#(voiceID)","audio_url":"/api/v1/voice/\#(voiceID)/audio","spoken_text":"spoken \#(voiceID)"}"#,
            resultLength: nil
        )
    }
}

private extension Array {
    var single: Element? { count == 1 ? first : nil }
}
