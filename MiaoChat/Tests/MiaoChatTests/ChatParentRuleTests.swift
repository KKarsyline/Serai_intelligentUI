import XCTest
@testable import MiaoChat

@MainActor
final class ChatParentRuleTests: XCTestCase {
    private func message(_ id: String, role: String) -> ChatMessage {
        ChatMessage(id: id, conversationId: "conv_1", channelId: nil, role: role, content: .text("x"),
                    createdAt: "2026-10-29T01:00:00Z", thinkingContent: nil, thinkingSeconds: nil, toolCalls: nil,
                    attachments: nil, siblingCount: nil, siblingIndex: nil, siblingIds: nil)
    }

    // 发送规则

    func testUserTipSendsNoParent() {
        XCTAssertNil(ChatParentRule.normalSendParentID(tip: "msg_user", role: "user"))
    }

    func testAssistantTipSendsParent() {
        XCTAssertEqual(ChatParentRule.normalSendParentID(tip: "msg_asst", role: "assistant"), "msg_asst")
    }

    func testEmptyUnknownOrOtherRoleTipSendsNoParent() {
        XCTAssertNil(ChatParentRule.normalSendParentID(tip: nil, role: "assistant"))
        XCTAssertNil(ChatParentRule.normalSendParentID(tip: "", role: "assistant"))
        XCTAssertNil(ChatParentRule.normalSendParentID(tip: "msg_x", role: nil))
        XCTAssertNil(ChatParentRule.normalSendParentID(tip: "msg_x", role: "system"))
        XCTAssertNil(ChatParentRule.normalSendParentID(tip: "msg_x", role: "tool"))
    }

    func testRoleLookupUsesHistoryThenLocalAssistantIDs() {
        let history = [message("u1", role: "user"), message("a1", role: "assistant")]
        XCTAssertEqual(ChatParentRule.role(of: "u1", history: history, localAssistantBackendIDs: []), "user")
        XCTAssertEqual(ChatParentRule.role(of: "a1", history: history, localAssistantBackendIDs: []), "assistant")
        // 历史刷新失败时，刚完成的回复只存在于本地气泡里
        XCTAssertEqual(ChatParentRule.role(of: "a2", history: history, localAssistantBackendIDs: ["a2"]), "assistant")
        XCTAssertNil(ChatParentRule.role(of: "ghost", history: history, localAssistantBackendIDs: ["a2"]))
        XCTAssertNil(ChatParentRule.role(of: nil, history: history, localAssistantBackendIDs: ["a2"]))
    }

    func testSendParentResolvedFromHistory() {
        let history = [message("u1", role: "user"), message("a1", role: "assistant"), message("u2", role: "user")]
        XCTAssertEqual(
            ChatParentRule.normalSendParentID(tip: "a1", history: history, localAssistantBackendIDs: []), "a1")
        XCTAssertNil(
            ChatParentRule.normalSendParentID(tip: "u2", history: history, localAssistantBackendIDs: []))
        XCTAssertNil(
            ChatParentRule.normalSendParentID(tip: "not-loaded", history: history, localAssistantBackendIDs: []))
    }

    // 带表情的发送：parent 仍是那条 assistant id，表情的 target 与 parent 相同

    func testReactionSendKeepsAssistantParentAndTarget() throws {
        let suiteName = "ChatParentRuleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserReactionStore(defaults: defaults)
        XCTAssertTrue(store.setReaction("🥺", conversationID: "conv_1", assistantMessageID: "a1"))

        let history = [message("u1", role: "user"), message("a1", role: "assistant")]
        let parent = ChatParentRule.normalSendParentID(tip: "a1", history: history, localAssistantBackendIDs: [])
        XCTAssertEqual(parent, "a1")

        let reaction = store.reactionForNextMessage(mode: "codex-p", conversationID: "conv_1", parentMessageID: parent)
        XCTAssertEqual(reaction, MessageReaction(targetMessageId: "a1", emoji: "🥺"))

        let request = APIClient.chatCompletionRequest(
            conversationID: "conv_1",
            parentMessageID: parent,
            userText: "hi",
            options: ChatRequestOptions(mode: "codex-p"),
            userReaction: reaction
        )
        XCTAssertEqual(request.parentMessageId, "a1")
        XCTAssertEqual(request.userReaction?.targetMessageId, request.parentMessageId)
    }

    func testUserTipDropsParentAndReactionTogether() throws {
        let suiteName = "ChatParentRuleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserReactionStore(defaults: defaults)
        XCTAssertTrue(store.setReaction("🥺", conversationID: "conv_1", assistantMessageID: "a1"))

        let history = [message("a1", role: "assistant"), message("u2", role: "user")]
        let parent = ChatParentRule.normalSendParentID(tip: "u2", history: history, localAssistantBackendIDs: [])
        XCTAssertNil(parent)
        XCTAssertNil(store.reactionForNextMessage(mode: "codex-p", conversationID: "conv_1", parentMessageID: parent))
    }

    // 漏洞 1：done 没带 assistant id，tip 不能保留用户消息 id

    func testDoneWithoutAssistantIDClearsTip() {
        XCTAssertNil(ChatParentRule.tipAfterDone(assistantMessageID: nil))
        XCTAssertNil(ChatParentRule.tipAfterDone(assistantMessageID: ""))
        XCTAssertEqual(ChatParentRule.tipAfterDone(assistantMessageID: "a9"), "a9")
    }

    // 漏洞 2 / 3：历史在回复落库前加载（或断流后拉到的是用户消息结尾），tip 不能是用户消息

    func testHistoryEndingWithUserMessageGivesNoTip() {
        let beforeReplyLanded = [message("u1", role: "user"), message("a1", role: "assistant"), message("u2", role: "user")]
        XCTAssertNil(ChatParentRule.tipID(fromLoaded: beforeReplyLanded))
    }

    func testHistoryEndingWithAssistantGivesItsID() {
        let landed = [message("u1", role: "user"), message("a1", role: "assistant")]
        XCTAssertEqual(ChatParentRule.tipID(fromLoaded: landed), "a1")
        XCTAssertNil(ChatParentRule.tipID(fromLoaded: []))
        XCTAssertNil(ChatParentRule.tipID(fromLoaded: [message("s1", role: "system")]))
    }

    // 漏洞 4：切走再切回，缓存里是旧的（以用户消息结尾）历史，tip 同样不能落在用户消息上

    func testStaleCachedHistoryEndingWithUserMessageGivesNoParent() {
        let staleCache = [message("a1", role: "assistant"), message("u2", role: "user")]
        let tip = ChatParentRule.tipID(fromLoaded: staleCache)
        XCTAssertNil(tip)
        XCTAssertNil(ChatParentRule.normalSendParentID(tip: tip, history: staleCache, localAssistantBackendIDs: []))
    }
}
