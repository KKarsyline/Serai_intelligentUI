import XCTest
@testable import MiaoChat

private final class PassiveRefreshEventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [PassiveRefreshEvent] = []

    func append(_ event: PassiveRefreshEvent?) {
        guard let event else { return }
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    func all() -> [PassiveRefreshEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

@MainActor
private final class PassiveRefreshTestState {
    var generating = true
    var streamConversationID: String? = "conv_A"
}

final class PassiveRefreshTests: XCTestCase {
    func testAPNSParsesOnlyValidChatPayloads() throws {
        for key in ["msg_id", "message_id", "msgId"] {
            let request = try XCTUnwrap(PassiveRefreshEvent.chatRequest(from: [
                "conversation_id": "conv_123",
                key: " msg_456 ",
            ]))
            XCTAssertEqual(request.conversationID, "conv_123")
            XCTAssertEqual(request.messageID, "msg_456")
        }

        let nonChatPayloads: [[String: String]] = [
            ["route": "personal_dashboard", "letter_id": String(repeating: "a", count: 32)],
            ["refresh_type": "location_ping"],
            ["refresh_type": "health_sync"],
            ["route": "other_app", "conversation_id": "conv_123", "msg_id": "msg_456"],
            ["conversation_id": "conv_123", "msg_id": "  "],
        ]
        for payload in nonChatPayloads {
            XCTAssertNil(PassiveRefreshEvent.chatRequest(from: payload))
            XCTAssertNil(PassiveRefreshEvent.apnsEvent(from: payload))
        }
    }

    @MainActor
    func testAPNSDispatcherPostsChatRefreshEvent() async {
        let delivered = expectation(description: "chat refresh event dispatched")
        let received = PassiveRefreshEventBox()
        let observer = NotificationCenter.default.addObserver(
            forName: PassiveRefreshEvent.notification,
            object: nil,
            queue: .main
        ) { notification in
            received.append(notification.object as? PassiveRefreshEvent)
            delivered.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        PassiveRefreshEvent.postAPNS([
            "conversation_id": "conv_dispatch",
            "message_id": "msg_dispatch",
        ])
        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(
            received.all().first?.chatRequest(
                matching: "conv_dispatch",
                isEligiblePage: true
            )?.messageID,
            "msg_dispatch"
        )
    }

    func testChatEventMatchesOnlyTheSelectedEligibleConversation() throws {
        let event = try XCTUnwrap(PassiveRefreshEvent.apnsEvent(from: [
            "conversation_id": "conv_A",
            "msg_id": "msg_A",
        ]))
        XCTAssertEqual(event.chatRequest(matching: "conv_A", isEligiblePage: true)?.messageID, "msg_A")
        XCTAssertNil(event.chatRequest(matching: "conv_B", isEligiblePage: true))
        XCTAssertNil(event.chatRequest(matching: "conv_A", isEligiblePage: false))
    }

    @MainActor
    func testHistorySchedulerDefersStreamRetriesAndInvokesLoader() async {
        let state = PassiveRefreshTestState()
        var fetches = 0
        let isReady: @MainActor @Sendable () -> Bool = {
            !PassiveHistoryRefreshScheduler.isBlocked(
                isAssistantGenerating: state.generating,
                activeStreamConversationID: state.streamConversationID,
                targetConversationID: "conv_A"
            )
        }

        let deferred = await PassiveHistoryRefreshScheduler.run(isCurrent: isReady) {
            fetches += 1
            return true
        }
        XCTAssertFalse(deferred)
        XCTAssertEqual(fetches, 0)

        state.generating = false
        state.streamConversationID = nil
        var attempts = 0
        let refreshed = await PassiveHistoryRefreshScheduler.run(isCurrent: isReady) {
            fetches += 1
            attempts += 1
            return attempts == 2
        }
        XCTAssertTrue(refreshed)
        XCTAssertEqual(fetches, 2)
        XCTAssertFalse(PassiveHistoryRefreshScheduler.isBlocked(
            isAssistantGenerating: true,
            activeStreamConversationID: "conv_B",
            targetConversationID: "conv_A"
        ))
    }

    @MainActor
    func testHistorySchedulerDoesNotLoadAfterConversationSwitch() async {
        var selectedConversationID = "conv_A"
        var fetches = 0
        let task = Task { @MainActor in
            await PassiveHistoryRefreshScheduler.run(isCurrent: {
                selectedConversationID == "conv_A"
            }, load: {
                fetches += 1
                return true
            })
        }
        selectedConversationID = "conv_B"
        let refreshed = await task.value
        XCTAssertFalse(refreshed)
        XCTAssertEqual(fetches, 0)
    }

    @MainActor
    func testCancelledFetchDoesNotReportSuccess() async {
        var fetchStarted = false
        let task = Task { @MainActor in
            await PassiveHistoryRefreshScheduler.run(isCurrent: { true }) {
                fetchStarted = true
                try? await Task.sleep(for: .seconds(10))
                return true
            }
        }
        while !fetchStarted { await Task.yield() }
        task.cancel()
        let refreshed = await task.value
        XCTAssertFalse(refreshed)
    }
}
