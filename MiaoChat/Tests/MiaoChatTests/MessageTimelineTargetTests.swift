import XCTest
@testable import MiaoChat

final class MessageTimelineTargetTests: XCTestCase {
    func testFeatureFlagDefaultsToLegacyAndLegacyOverridesNative() {
        XCTAssertFalse(MessageTimelineFeature.usesNativeScroll(arguments: []))
        XCTAssertTrue(MessageTimelineFeature.usesNativeScroll(arguments: ["--native-message-scroll"]))
        XCTAssertTrue(MessageTimelineFeature.usesChatLayout(arguments: ["--chatlayout-message-scroll"]))
        XCTAssertTrue(MessageTimelineFeature.usesNativeScroll(arguments: ["--chatlayout-message-scroll"]))
        XCTAssertTrue(MessageTimelineFeature.usesChatLayout(arguments: [], releaseDefault: true))
        XCTAssertFalse(
            MessageTimelineFeature.usesNativeScroll(
                arguments: ["--native-message-scroll", "--legacy-message-scroll"]
            )
        )
        XCTAssertFalse(
            MessageTimelineFeature.usesChatLayout(
                arguments: ["--chatlayout-message-scroll", "--legacy-message-scroll"]
            )
        )
        XCTAssertFalse(
            MessageTimelineFeature.usesChatLayout(
                arguments: ["--legacy-message-scroll"],
                releaseDefault: true
            )
        )
    }

    func testHistoryTargetUsesStableDisplayIdentity() {
        XCTAssertEqual(MessageTimelineTarget.history("srv-123"), "history:srv-123")
    }

    func testSpecialRowsHaveStableTargets() {
        XCTAssertEqual(MessageTimelineTarget.systemNotice("notice-9"), "system-notice:notice-9")
        XCTAssertEqual(MessageTimelineTarget.backgroundWorkFooter, "background-work-footer")
    }

    func testRepeatedMessageTargetsRemainDistinctCommands() {
        let first = MessageTimelineCommand(
            revision: 10,
            target: .message(id: MessageTimelineTarget.history("same"), anchor: .center, animated: true)
        )
        let second = MessageTimelineCommand(
            revision: 11,
            target: .message(id: MessageTimelineTarget.history("same"), anchor: .center, animated: true)
        )
        XCTAssertNotEqual(first, second)
    }
}
