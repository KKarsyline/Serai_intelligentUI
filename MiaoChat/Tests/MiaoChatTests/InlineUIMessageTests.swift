import XCTest
@testable import MiaoChat

@MainActor
final class InlineUIMessageTests: XCTestCase {
    private func card(_ id: String = "kit", _ offset: Int = 0, _ summary: String = "电量") -> InlineUICard {
        InlineUICard(id: id, segmentIndex: 0, offset: offset, revision: 1, summary: summary,
                     components: [], state: ["energy": .number(65)], stateRevision: 0)
    }

    func testOffsetsAreUTF8PerUntrimmedSegmentAndSurviveBadCard() {
        let prefix = "  👩🏽‍💻[user name]\n"
        let text = prefix + "电量 / 状态  "
        let cards = [card("invalid", 3, "错"), card("energy", prefix.utf8.count),
                     card("mood", (prefix + "电量 / ").utf8.count, "状态")]
        let pieces = InlineUIFragment.split(text, cards: cards)
        XCTAssertEqual(pieces.compactMap { if case .text(let t, _) = $0 { t } else { nil } }, [prefix," / ","  "])
        XCTAssertEqual(pieces.compactMap { if case .card(let c) = $0 { c.id } else { nil } }, ["energy","mood"])
    }

    func testHistorySkipsMalformedCardWithoutDroppingPage() throws {
        let json = #"{"items":[{"id":"m","role":"assistant","created_at":"","content":"电量","inline_cards":[42,{"id":"ok","segment_index":0,"offset":0,"revision":1,"summary":"电量","components":[],"state":{},"state_revision":0}]}]}"#
        let page = try APIConfig.makeDecoder().decode(MessagesResponse.self, from: Data(json.utf8))
        XCTAssertEqual(page.items.first?.inlineCards.map(\.id), ["ok"])
        XCTAssertEqual(page.items.first?.content.plainText, "电量")
    }

    func testCardEventAndSegmentOffsetsSurviveEditAndRegenerate() {
        let json = #"{"event":"inline_ui","run_id":"run1","seq":8,"card":{"id":"ok","segment_index":0,"offset":0,"revision":1,"summary":"卡","components":[],"state":{},"state_revision":0}}"#
        guard case .inlineUI(let c, "run1", 8, nil, nil) = APIClient.parseSSEPayload(json) else { return XCTFail() }
        XCTAssertEqual(c.summary,"卡")
        XCTAssertEqual(APIClient.parseSSEPayload(json), APIClient.parseSSEPayload(json, isRewrite: true))
        let withSegments = json.replacingOccurrences(of: #""seq":8"#, with: #""seq":8,"inline_text_segments":["工具前","卡"]"#)
        guard case .inlineUI(_,_,_,nil,let segments) = APIClient.parseSSEPayload(withSegments) else { return XCTFail() }
        XCTAssertEqual(segments, ["工具前","卡"])
        XCTAssertEqual(APIClient.parseSSEPayload(withSegments), APIClient.parseSSEPayload(withSegments, isRewrite: true))
        let delta = #"{"event":"delta","text":"hello","inline_segment_index":3}"#
        XCTAssertEqual(APIClient.parseSSEPayload(delta), .inlineTextDelta("hello", segment: 3))
        XCTAssertEqual(APIClient.parseSSEPayload(delta, isRewrite: true), .inlineTextDelta("hello",segment:3))
    }

    func testChangedStateSavedBeforeOneChatEvent() async {
        let original = card()
        var writes = 0
        var inbound: [InlineUIRequestAction] = []
        let session = InlineUIEditSession(card: original) { _, _, _, state, rev, _ in
            writes += 1
            XCTAssertEqual(state["energy"], .number(23))
            XCTAssertEqual(rev,0)
            var result = original
            result.state = state
            result.stateRevision = rev + 1
            return result
        }
        session.change(["energy": .number(23)])
        XCTAssertEqual(writes,0)
        session.attach(conversation: "conv_a",message:"msg_a")
        let sent = expectation(description: "button delivered")
        let host = InlineUIHost(conversationID: "conv_a", canSend: true, sessions: InlineUISessions()) { _, action, attachments in
            XCTAssertTrue(attachments.isEmpty)
            XCTAssertNil(action.cardRevision)
            inbound.append(action)
            sent.fulfill()
            return true
        }
        let action = InlineUIAction(cardID:"kit",componentID:"call",name:"share",userMessage:"呼叫[AI name]",
                                    context:["energy": .number(23)],stateRevision:0,stateAtTap:["energy":.number(23)])
        session.send(action,message:"msg_a",host:host)
        session.send(action,message:"msg_a",host:host)
        await fulfillment(of:[sent],timeout:3)
        XCTAssertEqual(writes,1)
        XCTAssertEqual(inbound.count,1)
        XCTAssertEqual(inbound.first?.stateRevision,1)
        XCTAssertEqual(inbound.first?.context["energy"],.number(23))
    }
    private func imageSubmission() -> (InlineUICard, InlineUIAction) {
        var source = card()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="24"><rect width="32" height="24" fill="red"/></svg>"#
        source.components = [["id": .string("root"), "component": .string("Column"), "children": .array([.string("sketch")])],
                             ["id": .string("sketch"), "component": .string("Image"),
                              "url": .string("data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString())]]
        let action = InlineUIAction(cardID: source.id, componentID: "submit", name: "serai_submit_image",
                                    userMessage: "看看这张图", context: ["target": .string("sketch")],
                                    stateRevision: 0, stateAtTap: source.state)
        return (source, action)
    }

    func testImageSubmissionRetriesFailedUploadWithoutAnEmptyTurnOrDuplicateTap() async throws {
        let (card, action) = imageSubmission()
        let session = InlineUIEditSession(card: card)
        session.attach(conversation: "conv_a", message: "m")
        var uploads: [URL] = []
        var turns: [UserMessageDraft] = []
        let host = InlineUIHost(conversationID: "conv_a", canSend: true, sessions: InlineUISessions(), uploadImage: { url in
            uploads.append(url)
            XCTAssertEqual(try Data(contentsOf: url).prefix(8), Data([137, 80, 78, 71, 13, 10, 26, 10]))
            if uploads.count == 1 { throw URLError(.timedOut) }
            return "att_42"
        }) { origin, request, attachments in
            XCTAssertEqual(origin, "conv_a")
            XCTAssertEqual(request.sourceMessageId, "m")
            XCTAssertEqual(request.name, "serai_submit_image")
            XCTAssertEqual(request.cardRevision, card.revision)
            turns.append(UserMessageDraft(text: request.userMessage ?? "", uploadedAttachments: attachments))
            return true
        }
        let failed = try XCTUnwrap(session.send(action, source: card, message: "m", host: host))
        XCTAssertNil(session.send(action, source: card, message: "m", host: host))
        await failed.value
        XCTAssertTrue(turns.isEmpty)
        XCTAssertNotNil(session.errorText)
        let failedFile = try XCTUnwrap(uploads.first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: failedFile.path))
        await session.send(action, source: card, message: "m", host: host)?.value
        defer { for url in uploads { try? FileManager.default.removeItem(at: url) } }
        XCTAssertEqual(uploads.count, 2)
        XCTAssertNil(session.errorText)
        XCTAssertEqual(turns.count, 1)
        let turn = try XCTUnwrap(turns.first)
        XCTAssertEqual(turn.text, "看看这张图")
        XCTAssertEqual(turn.attachmentIDs, ["att_42"])
        XCTAssertEqual(turn.attachments.count, 1)
        if let localURL = turn.urls.first {
            XCTAssertTrue(FileManager.default.fileExists(atPath: localURL.path))
        } else { XCTFail("Missing local bubble preview") }
    }

    func testImageSendsFrozenDrawingWhileAnotherStrokeIsSaving() async throws {
        var source = card()
        source.components = [
            ["id": .string("root"), "component": .string("Column"), "children": .array([.string("drawing")])],
            ["id": .string("drawing"), "component": .string("Text"), "text": .string("serai:canvas:/art")]
        ]
        func drawing(_ marks: [JSONValue]) -> [String: JSONValue] {
            ["art": .object(["background": .string("#FFFFFF"), "strokes": .array(marks)])]
        }
        let red: JSONValue = .object(["points": .string("gAgA"), "color": .string("#FF0000"), "width": .number(0.1)])
        let blue: JSONValue = .object(["points": .string("QARA"), "color": .string("#0000FF"), "width": .number(0.1)])
        source.state = drawing([])
        let tapped = drawing([red])
        let later = drawing([red, blue])
        let expected = try await InlineCardSnapshot.png(card: source, target: "drawing", state: tapped)
        let laterPNG = try await InlineCardSnapshot.png(card: source, target: "drawing", state: later)
        XCTAssertNotEqual(expected, laterPNG)

        var releaseSave: CheckedContinuation<Void, Never>?
        let session = InlineUIEditSession(card: source) { _, _, _, state, revision, _ in
            if revision == 0 { await withCheckedContinuation { releaseSave = $0 } }
            var saved = source
            saved.state = state
            saved.stateRevision = revision + 1
            return saved
        }
        session.attach(conversation: "conv_a", message: "m")
        session.change(tapped)
        let action = InlineUIAction(cardID: source.id, componentID: "submit", name: "serai_submit_image", userMessage: "看画",
                                    context: ["target": .string("drawing")], stateRevision: 0, stateAtTap: tapped)
        let began = expectation(description: "uploads while first save is pending")
        var releaseUpload: CheckedContinuation<String, Never>?
        var delivered: [ComposerAttachment] = []
        let host = InlineUIHost(conversationID: "conv_a", canSend: true, sessions: InlineUISessions(), uploadImage: { _ in
            await withCheckedContinuation {
                releaseUpload = $0
                began.fulfill()
            }
        }) { _, request, attachments in
            XCTAssertEqual(request.cardRevision, source.revision)
            XCTAssertEqual(request.stateRevision, 0)
            delivered.append(contentsOf: attachments)
            return true
        }
        let sending = try XCTUnwrap(session.send(action, source: source, message: "m", host: host))
        await fulfillment(of: [began], timeout: 3)
        guard let releaseUpload else {
            sending.cancel()
            releaseSave?.resume()
            return
        }
        session.change(later)
        releaseUpload.resume(returning: "att_frozen")
        await sending.value
        releaseSave?.resume()
        await session.waitForSave()
        XCTAssertEqual(session.confirmed.state, later)
        XCTAssertEqual(delivered.map(\.serverID), ["att_frozen"])
        let file = try XCTUnwrap(delivered.first?.localURL)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Data(contentsOf: file), expected)
    }

    func testImageUploadFinishingAfterOwnerLeavesCannotDispatch() async throws {
        let (card, action) = imageSubmission()
        let sessions = InlineUISessions()
        let session = sessions.session(conversation: "conv_a", owner: "m", messageID: "m", card: card)
        session.attach(conversation: "conv_a", message: "m")
        let started = expectation(description: "PNG handed to uploader")
        var finish: CheckedContinuation<String, Never>?
        var uploadedFile: URL?
        let host = InlineUIHost(conversationID: "conv_a", canSend: true, sessions: sessions, uploadImage: { url in
            uploadedFile = url
            return await withCheckedContinuation {
                finish = $0
                started.fulfill()
            }
        }) { _, _, _ in XCTFail("Sent after leaving the source"); return false }
        let sending = try XCTUnwrap(session.send(action, source: card, message: "m", host: host))
        await fulfillment(of: [started], timeout: 3)
        sessions.cancelImageSubmissions()
        finish?.resume(returning: "att_after_cancel")
        await sending.value
        XCTAssertFalse(session.dispatching)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(uploadedFile).path))
    }

    func testUncertainRetryKeepsOperationAndUsesNextRevisionForLaterEdit() async {
        let initial = card()
        var attempts = [(UUID, Int, [String: JSONValue])]()
        let session = InlineUIEditSession(card: initial) { _, _, _, state, revision, operation in
            attempts.append((operation, revision, state))
            if attempts.count == 1 { throw URLError(.timedOut) }
            var result = initial
            result.state = state
            result.stateRevision = revision + 1
            return result
        }
        session.attach(conversation: "conv_a", message: "m")
        session.change(["energy": .number(23)])
        await session.waitForSave()
        XCTAssertTrue(session.canRetry)
        session.change(["energy": .number(40)])
        await session.waitForSave()
        XCTAssertEqual(attempts.count, 3)
        guard attempts.count == 3 else { return }
        XCTAssertEqual(attempts[0].0, attempts[1].0)
        XCTAssertEqual(attempts[0].2, attempts[1].2)
        XCTAssertNotEqual(attempts[1].0, attempts[2].0)
        XCTAssertEqual(attempts[2].1, 1)
        XCTAssertEqual(session.confirmed.state["energy"], .number(40))
    }

    func testConflictAdoptsCurrentValue() async {
        let initial = card()
        var concurrent = initial
        concurrent.stateRevision = 3
        concurrent.state = ["energy": .number(99)]
        let session = InlineUIEditSession(card: initial) { _, _, _, _, _, _ in
            throw InlineUIStateError.conflict(concurrent)
        }
        session.attach(conversation: "conv_a", message: "m")
        session.change(["energy": .number(36)])
        await session.waitForSave()
        XCTAssertEqual(session.card(for: initial).state, concurrent.state)
        XCTAssertFalse(session.canRetry)
        XCTAssertNotNil(session.errorText)
    }

    func testContinuousGestureAfterOwnAcknowledgementUsesTheNextRevision() async {
        let initial = card()
        var server = initial
        var bases: [Int] = []
        let queue = InlineUIEditSession(card: initial) { _, _, _, state, base, _ in
            bases.append(base)
            guard base == server.stateRevision else { throw InlineUIStateError.conflict(server) }
            server.state = state
            server.stateRevision += 1
            return server
        }
        queue.attach(conversation: "c", message: "m")
        queue.change(["energy": .number(44)], baseRevision: 0)
        await queue.waitForSave()
        // SwiftUI can deliver the next gesture before it configures the renderer with rev 1.
        queue.change(["energy": .number(9)], baseRevision: 0)
        await queue.waitForSave()
        XCTAssertEqual(bases, [0, 1])
        XCTAssertEqual(server.state["energy"], .number(9))
    }

    func testConflictAlreadyReceivedBeforeTapCannotSendOldIntent() async {
        let initial = card()
        var remote = initial
        remote.state = ["energy": .number(44)]
        remote.stateRevision = 1
        let queue = InlineUIEditSession(card: initial) { _, _, _, _, _, _ in
            throw InlineUIStateError.conflict(remote)
        }
        queue.attach(conversation: "c", message: "m")
        queue.change(["energy": .number(9)], baseRevision: 0)
        await queue.waitForSave()
        let sent = expectation(description: "conflicted tap")
        sent.isInverted = true
        let host = InlineUIHost(conversationID: "c", canSend: true, sessions: InlineUISessions()) { _,_,_ in sent.fulfill(); return true }
        queue.send(.init(cardID:"kit", componentID:"call", name:"share_energy", userMessage:nil,
                         context:["energy":.number(9)], stateRevision:0,stateAtTap:["energy":.number(9)]), message:"m", host:host)
        await fulfillment(of:[sent], timeout:0.1)
    }

    func testLiveHostCannotEvictMountedHistorySession() {
        let registry = InlineUISessions()
        var initial = card()
        initial.runId = "run"
        let oldLease = UUID(), newLease = UUID()
        let live = registry.session(conversation: "conv", owner: "live", messageID: nil, card: initial)
        live.mount(oldLease)
        let history = registry.session(conversation: "conv", owner: "message", messageID: "message", card: initial)
        history.mount(newLease)
        registry.release(conversation: "conv", owner: "live", messageID: nil, source: initial, session: live, lease: oldLease)
        XCTAssertTrue(history === registry.session(conversation: "conv", owner: "message", messageID: "message", card: initial))
        registry.release(conversation: "conv", owner: "message", messageID: "message", source: initial, session: history, lease: newLease)
        XCTAssertFalse(history === registry.session(conversation: "conv", owner: "message", messageID: "message", card: initial))
    }

    func testHistoryRefreshRecognizesCardOnlyChanges() throws {
        let raw = #"{"items":[{"id":"m","role":"assistant","created_at":"","content":"电量","inline_cards":[{"id":"kit","segment_index":0,"offset":0,"revision":18,"summary":"电量","components":[],"state":{"energy":65},"state_revision":0}]}]}"#
        let cached = try APIConfig.makeDecoder().decode(MessagesResponse.self, from: Data(raw.utf8)).items
        var fresh = cached
        fresh[0].inlineCards[0].stateRevision = 1
        fresh[0].inlineCards[0].state["energy"] = .number(44)
        XCTAssertTrue(fresh.hasDifferentInlineCardRevisions(from: cached))
        XCTAssertFalse(fresh.hasDifferentInlineCardRevisions(from: fresh))
    }

    func testReplayReceiptCannotRebaseOverAnotherDevicesEdit() async {
        let original = card()
        var newer = original
        newer.state = ["energy": .number(88)]
        newer.stateRevision = 2
        var writes = 0
        let queue = InlineUIEditSession(card: original) { _, _, _, _, _, _ in
            writes += 1
            if writes == 1 { throw URLError(.networkConnectionLost) }
            return newer
        }
        queue.attach(conversation: "c", message: "m")
        queue.change(["energy": .number(44)], baseRevision: 0)
        await queue.waitForSave()
        queue.change(["energy": .number(9)], baseRevision: 0)
        await queue.waitForSave()
        XCTAssertEqual(writes, 2)
        XCTAssertEqual(queue.confirmed.state, newer.state)
        XCTAssertNotNil(queue.errorText)
    }

    func testColdSnapshotCarriesCardSegmentAndOldMessagesDecode() throws {
        let raw = #"{"event":"run_snapshot","conversation_id":"conv_1","run_id":"r","content":"前卡","inline_text_segments":["前","卡"],"inline_cards":[{"id":"x","segment_index":1,"offset":0,"revision":2,"summary":"卡","components":[],"state":{},"state_revision":0}]}"#
        guard case .runSnapshot(let snapshot) = APIClient.parseSSEPayload(raw) else { return XCTFail() }
        XCTAssertEqual(snapshot.inlineTextSegments, ["前","卡"])
        XCTAssertEqual(snapshot.inlineCards.first?.segmentIndex, 1)
        let old = #"{"items":[{"id":"old","role":"assistant","created_at":"","content":"hi"}]}"#
        XCTAssertTrue(try APIConfig.makeDecoder().decode(MessagesResponse.self, from: Data(old.utf8)).items[0].inlineCards.isEmpty)
    }
    func testStableRunIdentityAndSourceCardUpdate() {
        let sessions = InlineUISessions()
        var original = card()
        original.runId = "r1"
        let local = sessions.session(conversation: "conv", owner: UUID().uuidString, messageID: nil, card: original)
        var updated = original
        updated.revision += 1
        updated.components = [["id": .string("root"), "component": .string("Text"), "text": .string("新状态")]]
        sessions.updateSource(conversation: "conv", message: "msg_a", card: updated)
        XCTAssertTrue(local === sessions.session(conversation: "conv", owner: "msg_a", messageID: "msg_a", card: original))
        XCTAssertEqual(local.card(for: original).components, updated.components)
        let event = #"{"event":"inline_ui","seq":9,"run_id":"r2","source_message_id":"msg_a","card":{"run_id":"r1","id":"kit","segment_index":0,"offset":0,"revision":2,"summary":"卡","components":[],"state":{},"state_revision":0}}"#
        guard case .inlineUI(let c,"r2",9,"msg_a", nil) = APIClient.parseSSEPayload(event) else { return XCTFail() }
        XCTAssertEqual(c.runId, "r1")
        let payload = #"{"event":"run_snapshot","run_id":"r2","conversation_id":"conv_1","inline_source_updates":[{"source_message_id":"msg_a","card":{"id":"kit","run_id":"r1","segment_index":0,"offset":0,"revision":2,"summary":"卡","components":[],"state":{},"state_revision":0}}]}"#
        guard case .runSnapshot(let restored) = APIClient.parseSSEPayload(payload) else { return XCTFail() }
        XCTAssertEqual(restored.inlineSourceUpdates.count, 1)
        XCTAssertEqual(restored.inlineSourceUpdates.first?.card.runId, "r1")
        XCTAssertTrue(restored.inlineCards.isEmpty)
        guard case .runSnapshot(let candidate) = APIClient.parseSSEPayload(payload, isRewrite: true) else { return XCTFail() }
        XCTAssertEqual(candidate.inlineSourceUpdates,restored.inlineSourceUpdates)
    }
    func testRewriteStagesSourceChangesAndReplacesThemFromSnapshot() {
        var updates = InlineUIRewriteUpdates()
        var c = card()
        updates.stage(.init(sourceMessageID:"original",card:c))
        c.revision += 1
        updates.stage(.init(sourceMessageID:"original",card:c))
        XCTAssertEqual(updates.updates.map(\.card.revision), [c.revision])
        updates.restore([])  // authoritative checkpoint discarded the candidate patch
        XCTAssertTrue(updates.takeCommitted().isEmpty)
        updates.restore([.init(sourceMessageID:"original",card:c)])
        XCTAssertEqual(updates.takeCommitted().first?.sourceMessageID,"original")
        XCTAssertTrue(updates.takeCommitted().isEmpty)
    }

    func testRollbackDiscardsDraftAndForksCannotShareCardQueue() {
        let store = InlineUISessions()
        let local = UUID()
        var c = card()
        c.runId = "attempt"
        let pending = store.session(conversation:"A",owner:local.uuidString,messageID:nil,card:c)
        pending.change(["energy": .number(25)],baseRevision:0)
        store.discardCandidate(local,runID:c.runId,conversation:"A")
        let next = store.session(conversation:"A",owner:"A1",messageID:"A1",card:c)
        XCTAssertFalse(next === pending)
        let copied = store.session(conversation:"B",owner:"B1",messageID:"B1",card:c)
        let other = store.session(conversation:"A",owner:"A2",messageID:"A2",card:c)
        XCTAssertFalse(next === copied)
        XCTAssertFalse(next === other)
        XCTAssertEqual(next.card(for:c).state,c.state)
    }

    func testRewriteSnapshotContainsCandidateCardsAndInterruptStillRollsBack() {
        let raw = #"{"event":"run_snapshot","conversation_id":"c","run_id":"rewrite_a","rewrite":{"client_request_id":"ff68f90e-3aa2-57fb-ae0a-63eb134cc524","kind":"refresh"},"status":"running","inline_text_segments":["先说","卡"],"inline_cards":[{"id":"kit","run_id":"rewrite_a","segment_index":1,"offset":0,"revision":1,"summary":"卡","components":[],"state":{},"state_revision":0}]}"#
        guard case .runSnapshot(let snapshot) = APIClient.parseSSEPayload(raw, isRewrite:true) else { return XCTFail() }
        XCTAssertEqual(snapshot.inlineCards.first?.runId,"rewrite_a")
        XCTAssertEqual(snapshot.inlineTextSegments,["先说","卡"])
        XCTAssertNotNil(snapshot.rewriteRequestID)
        guard case .interrupted = APIClient.parseSSEPayload(#"{"event":"done","finish_reason":"interrupted"}"#,isRewrite:true) else { return XCTFail() }
    }

    func testTextChatCapabilitiesSurviveServerSelectedEngine() {
        var options = ChatRequestOptions.empty
        XCTAssertEqual(options.inlineUIVersion, 1)
        for mode in ["api", "custom"] {
            options.mode = mode
            XCTAssertEqual(options.inlineUIVersion,1)
        }
        options.mode = nil
        XCTAssertEqual(options.inlineUIVersion, 1)
    }

    func testImageCapabilityAndAttachmentIDsReachChatRequestBody() throws {
        for mode: String? in [nil, "api", "custom"] {
            var options = ChatRequestOptions.empty
            options.mode = mode
            let request = APIClient.chatCompletionRequest(conversationID: "conv_a", userText: "看看这张图",
                                                          attachmentIDs: ["att_42"], options: options)
            let data = try APIConfig.makeEncoder().encode(request)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["attachment_ids"] as? [String], ["att_42"])
            XCTAssertEqual(body["inline_ui_version"] as? Int, 1)
            XCTAssertEqual(body["inline_canvas_version"] as? Int, 1)
        }
    }

    func testSwitchSelectsReturnedCardsAndOldSourceDoesNotSendOnNewPath() throws {
        let raw = #"{"ok":true,"active_leaf_message_id":"new-tail","active_path_ids":["prefix","new-tail"],"items":[{"id":"new-tail","role":"assistant","created_at":"","content":"卡","inline_cards":[{"id":"kit","run_id":"rewrite_ok","segment_index":0,"offset":0,"revision":1,"summary":"卡","components":[],"state":{"energy":79},"state_revision":2}]}]}"#
        let response = try APIConfig.makeDecoder().decode(APIClient.SwitchResponse.self, from: Data(raw.utf8))
        let rows = try XCTUnwrap(response.items)
        XCTAssertEqual(response.activeLeafMessageId,"new-tail")
        XCTAssertEqual(rows.first?.inlineCards.first?.state["energy"],.number(79))
        let event = InlineUIAction(cardID:"kit",componentID:"call",name:"share",userMessage:"tell",context:[:],stateRevision:2,stateAtTap:["energy":.number(79)])
        XCTAssertFalse(InlineUIRequestAction(messageID:"old-tail",action:event,revision:2).hasVisibleSource(history:rows,live:[]))
        XCTAssertTrue(InlineUIRequestAction(messageID:"new-tail",action:event,revision:2).hasVisibleSource(history:rows,live:[]))
        let legacy = try APIConfig.makeDecoder().decode(APIClient.SwitchResponse.self,from:Data(#"{"ok":true}"#.utf8))
        XCTAssertNil(legacy.items) // use the normal history request for older gateways
    }

}
