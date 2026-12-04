import XCTest
@testable import MiaoChat

final class RoleplayWindowSelectionTests: XCTestCase {
    private func normal(_ id: String) -> SidebarConversation {
        SidebarConversation(id: id, title: id, preview: "hi", time: "12:00")
    }

    private func roleplay(_ id: String) -> SidebarConversation {
        SidebarConversation(id: id, title: "A roleplay window", preview: "", time: "12:00",
                            mode: "codex-p", model: "test-model", effort: "high",
                            sessionType: "roleplay", roleplayCardID: "rpc_1")
    }

    private func draft(_ suffix: String = "one") -> RPWindowDraft {
        RPWindowDraft(cardID: "rpc_1", draftID: "rp_\(suffix)")
    }

    func testOpeningLocalDraftKeepsAppearanceWithoutBackendOrSidebarIdentity() {
        var selection = RoleplayWindowSelection()
        let draft = draft()
        selection.open(draft, model: "test-model", effort: "high")
        selection.select(draft.localID)
        let rows = selection.keepingStartedWindow(in: [normal("conv_a")])
        let selected = selection.conversation(for: draft.localID, in: rows)
        XCTAssertEqual(rows.map(\.id), ["conv_a"])
        XCTAssertEqual(selection.draft(for: draft.localID), draft)
        XCTAssertEqual(selected?.id, draft.localID)
        XCTAssertEqual(selected?.mode, "codex-p")
        XCTAssertEqual(selected?.model, "test-model")
        XCTAssertEqual(selected?.effort, "high")
        XCTAssertEqual(RoleplayChatScope.activeCardID(otherPageCoversChat: false,
                                                     cardsPageCoversChat: false, isHome: false,
                                                     selected: selected), "rpc_1")
    }

    func testLeavingLocalDraftDiscardsItWithoutARecord() {
        var selection = RoleplayWindowSelection()
        let draft = draft()
        selection.open(draft, model: nil, effort: nil)
        selection.select("conv_a")
        let rows = [normal("conv_a")]
        XCTAssertNil(selection.draft(for: draft.localID))
        XCTAssertNil(selection.conversation(for: draft.localID, in: rows))
        XCTAssertEqual(selection.recordingMessage(conversationID: draft.localID,
                                                   preview: "late", in: rows), rows)
    }

    func testRepeatedLocalDraftsNeverEnterSidebar() {
        var selection = RoleplayWindowSelection()
        for suffix in ["one", "two", "three"] {
            let draft = draft(suffix)
            selection.open(draft, model: nil, effort: nil)
            selection.select(draft.localID)
            XCTAssertTrue(selection.keepingStartedWindow(in: []).isEmpty)
            XCTAssertEqual(selection.draft(for: draft.localID), draft)
        }
        XCTAssertNil(selection.conversation(for: draft("one").localID, in: []))
    }

    func testFirstMessageWaitsForBackendMaterializationThenPromotesOnce() {
        var selection = RoleplayWindowSelection()
        let draft = draft()
        selection.open(draft, model: "test-model", effort: "high")
        let initial = [normal("conv_a")]
        let beforeAccepted = selection.recordingMessage(
            conversationID: draft.localID, preview: "hello", in: initial
        )
        XCTAssertEqual(beforeAccepted, initial)
        XCTAssertEqual(selection.conversation(for: draft.localID, in: initial)?.preview, "hello")

        let materialized = selection.materializeDraft(
            localID: draft.localID, conversationID: "conv_rp"
        )
        XCTAssertEqual(materialized?.id, "conv_rp")
        XCTAssertEqual(materialized?.preview, "hello")
        XCTAssertEqual(materialized?.model, "test-model")
        XCTAssertEqual(materialized?.effort, "high")
        XCTAssertTrue(materialized?.isRoleplay == true)
        XCTAssertNil(selection.draft(for: "conv_rp"))

        let listed = selection.keepingStartedWindow(in: initial)
        XCTAssertEqual(listed.map(\.id), ["conv_rp", "conv_a"])
        XCTAssertEqual(selection.keepingStartedWindow(in: listed), listed)
    }

    func testAPIRoleplayDraftCarriesItsCardRuntimeThroughFirstSend() {
        var selection = RoleplayWindowSelection()
        let draft = draft()
        selection.open(draft, model: "gpt-codex", effort: "high")
        selection.updateDraftRuntime(id: draft.localID, model: "relay/model", effort: nil, mode: "api")
        _ = selection.recordingMessage(conversationID: draft.localID, preview: "hello", in: [])
        let row = selection.materializeDraft(localID: draft.localID, conversationID: "conv_rp")
        XCTAssertEqual(row?.mode, "codex-p")
        XCTAssertEqual(row?.model, "gpt-codex")
        XCTAssertEqual(row?.engine?.mode, "api")
        XCTAssertEqual(row?.engine?.model, "relay/model")
        XCTAssertEqual(row?.roleplayCardID, draft.cardID)
        let payload = RoleplayAPI.createWindowBody(draftID: draft.draftID, mode: row?.engine?.mode,
                                                  model: row?.engine?.model, effort: nil)
        XCTAssertEqual(payload["mode"] as? String, "api")
        XCTAssertEqual(payload["draft_id"] as? String, draft.draftID)
    }

    func testRuntimePickerChangesStayWithDraftThroughMaterialization() {
        var selection = RoleplayWindowSelection()
        let draft = draft()
        selection.open(draft, model: "old-model", effort: "low")
        selection.updateDraftRuntime(id: draft.localID, model: "new-model", effort: "xhigh")
        _ = selection.recordingMessage(conversationID: draft.localID, preview: "hello", in: [])
        let materialized = selection.materializeDraft(
            localID: draft.localID, conversationID: "conv_rp"
        )
        XCTAssertEqual(materialized?.model, "new-model")
        XCTAssertEqual(materialized?.effort, "xhigh")
        XCTAssertEqual(selection.keepingStartedWindow(in: []).first?.id, "conv_rp")
    }

    @MainActor
    func testAttachmentOnlyFirstMessageAlsoWaitsForMaterialization() {
        var selection = RoleplayWindowSelection()
        let draft = draft()
        selection.open(draft, model: nil, effort: nil)
        let message = UserMessageDraft(text: "", uploadedAttachments: [
            ComposerAttachment(localURL: URL(fileURLWithPath: "/tmp/roleplay-test.png"),
                               serverID: "att_test")
        ])
        XCTAssertEqual(message.attachmentIDs, ["att_test"])
        XCTAssertTrue(selection.recordingMessage(conversationID: draft.localID,
                                                 preview: message.preview, in: []).isEmpty)
        XCTAssertEqual(selection.materializeDraft(localID: draft.localID,
                                                  conversationID: "conv_rp")?.preview, "[图片]")
    }

    func testExistingBackendWindowStillPromotesAfterFirstMessage() {
        var selection = RoleplayWindowSelection()
        selection.open(roleplay("conv_rp"))
        let rows = selection.recordingMessage(conversationID: "conv_rp", preview: "hello", in: [])
        XCTAssertEqual(rows.map(\.id), ["conv_rp"])
        XCTAssertEqual(rows[0].preview, "hello")
    }

    func testOtherWindowMessageCannotMaterializeDraft() {
        var selection = RoleplayWindowSelection()
        let draft = draft()
        selection.open(draft, model: nil, effort: nil)
        XCTAssertTrue(selection.recordingMessage(conversationID: "conv_other",
                                                 preview: "hello", in: []).isEmpty)
        XCTAssertNil(selection.materializeDraft(localID: "another-local-id",
                                                conversationID: "conv_other"))
    }

    func testNormalWindowNeverGetsRoleplayFallbackOrPreservation() {
        var selection = RoleplayWindowSelection()
        selection.open(normal("conv_a"))
        XCTAssertNil(selection.conversation(for: "conv_a", in: []))
        XCTAssertTrue(selection.recordingMessage(conversationID: "conv_a",
                                                 preview: "hello", in: []).isEmpty)
    }

    func testDraftIdentifiersAreLocalAndBackendSafe() {
        let draft = RPWindowDraft(cardID: "rpc_1", draftID: RoleplayDraftID.make())
        XCTAssertTrue(RoleplayDraftID.isValid(draft.draftID))
        XCTAssertTrue(RPWindowDraft.isLocalID(draft.localID))
        XCTAssertFalse(draft.localID.hasPrefix("conv_"))
        XCTAssertFalse(RoleplayDraftID.isValid("bad id"))
    }
}
