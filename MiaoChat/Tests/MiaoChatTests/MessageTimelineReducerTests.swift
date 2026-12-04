import XCTest
@testable import MiaoChat

final class MessageTimelineReducerTests: XCTestCase {
    private let atBottom = MessageTimelineGeometryState.make(
        contentHeight: 1_000,
        containerHeight: 300,
        contentOffsetY: 700
    )
    private let awayFromBottom = MessageTimelineGeometryState.make(
        contentHeight: 1_000,
        containerHeight: 300,
        contentOffsetY: 500
    )

    func testContentGrowthGeometryDoesNotCancelFollowIntent() {
        var reducer = MessageTimelineReducer()
        reducer.geometryChanged(awayFromBottom)
        XCTAssertTrue(reducer.state.followsBottom)
        XCTAssertFalse(reducer.state.isNearBottom)
    }

    func testGrowthCrossingReleasesFollowUntilBottomCommand() {
        var reducer = MessageTimelineReducer()
        reducer.geometryChanged(awayFromBottom)
        XCTAssertTrue(reducer.releaseFollowAfterGrowthCrossing())
        XCTAssertFalse(reducer.state.followsBottom)
        XCTAssertFalse(reducer.permitsStreamingFollow())
        // Already released: nothing more to do.
        XCTAssertFalse(reducer.releaseFollowAfterGrowthCrossing())
        reducer.acceptBottomCommand()
        XCTAssertTrue(reducer.state.followsBottom)
        XCTAssertTrue(reducer.permitsStreamingFollow())
    }

    func testGrowthCrossingDoesNotTouchActiveUserSession() {
        var reducer = MessageTimelineReducer()
        _ = reducer.phaseChanged(.decelerating)
        XCTAssertTrue(reducer.state.followsBottom)
        XCTAssertFalse(reducer.releaseFollowAfterGrowthCrossing())
        XCTAssertTrue(reducer.state.followsBottom)
    }

    func testResetToBottomRestoresFollowAfterGrowthCrossing() {
        var reducer = MessageTimelineReducer()
        reducer.releaseFollowAfterGrowthCrossing()
        reducer.resetToBottom()
        XCTAssertTrue(reducer.state.followsBottom)
    }

    func testTrackingImmediatelyCancelsFollow() {
        var reducer = MessageTimelineReducer()
        XCTAssertTrue(reducer.phaseChanged(.tracking))
        XCTAssertTrue(reducer.state.userScrollSessionActive)
        XCTAssertFalse(reducer.state.followsBottom)
    }

    func testDecelerationKeepsUserOwnershipAndIdleAtBottomRejoins() {
        var reducer = MessageTimelineReducer()
        _ = reducer.phaseChanged(.interacting)
        _ = reducer.phaseChanged(.decelerating)
        XCTAssertTrue(reducer.state.userScrollSessionActive)
        reducer.geometryChanged(atBottom)
        _ = reducer.phaseChanged(.idle)
        XCTAssertFalse(reducer.state.userScrollSessionActive)
        XCTAssertTrue(reducer.state.followsBottom)
        XCTAssertFalse(atBottom.scrollMetrics(userScrollSessionActive: reducer.state.userScrollSessionActive).isUserInteracting)
    }

    func testIdleAwayFromBottomDoesNotRejoin() {
        var reducer = MessageTimelineReducer()
        _ = reducer.phaseChanged(.tracking)
        reducer.geometryChanged(awayFromBottom)
        _ = reducer.phaseChanged(.idle)
        XCTAssertFalse(reducer.state.followsBottom)
    }

    func testProgrammaticAnimationDoesNotChangeOwnership() {
        var reducer = MessageTimelineReducer()
        _ = reducer.phaseChanged(.tracking)
        _ = reducer.phaseChanged(.animating)
        XCTAssertFalse(reducer.state.followsBottom)
        XCTAssertTrue(reducer.state.userScrollSessionActive)
    }

    func testSearchAndResetHaveExpectedOwnership() {
        var reducer = MessageTimelineReducer()
        reducer.beginSearch()
        XCTAssertFalse(reducer.permitsStreamingFollow())
        reducer.resetToBottom()
        XCTAssertTrue(reducer.permitsStreamingFollow())
    }

    func testAcceptedBottomCommandRestoresFollowIntent() {
        var reducer = MessageTimelineReducer()
        _ = reducer.phaseChanged(.tracking)
        XCTAssertFalse(reducer.permitsStreamingFollow())
        reducer.acceptBottomCommand()
        XCTAssertTrue(reducer.permitsStreamingFollow())
    }

    func testGeometryThresholdsAreDiscrete() {
        let state = MessageTimelineGeometryState.make(
            contentHeight: 3_000,
            containerHeight: 300,
            contentOffsetY: 2_695
        )
        XCTAssertTrue(state.isNearBottom)
        XCTAssertFalse(state.isAwayFromBottom)
        XCTAssertFalse(state.isNearHistoryThreshold)
    }

    func testInitialBottomNeverRequestsHistoryEvenForShortTranscript() {
        let initialBottom = MessageTimelineGeometryState.make(
            contentHeight: 1_000,
            containerHeight: 300,
            contentOffsetY: 700
        )
        XCTAssertFalse(initialBottom.isNearHistoryThreshold)
        var reducer = MessageTimelineReducer()
        XCTAssertFalse(reducer.beginHistoryPrefetch(initialBottom))
    }

    func testHistoryThresholdRequiresUserSessionAndRemainsEligibleForRearm() {
        let nearTop = MessageTimelineGeometryState.make(
            contentHeight: 2_000,
            containerHeight: 300,
            contentOffsetY: 0
        )
        XCTAssertTrue(nearTop.isNearHistoryThreshold)
        var reducer = MessageTimelineReducer()
        XCTAssertFalse(reducer.beginHistoryPrefetch(nearTop))
        _ = reducer.phaseChanged(.tracking)
        XCTAssertTrue(reducer.beginHistoryPrefetch(nearTop))
        XCTAssertTrue(reducer.canRearmHistoryPrefetch(nearTop))
    }

    func testSecondUserSessionCanPageAgainWhileStillNearTop() {
        let nearTop = MessageTimelineGeometryState.make(
            contentHeight: 2_000,
            containerHeight: 300,
            contentOffsetY: 0
        )
        var reducer = MessageTimelineReducer()
        XCTAssertTrue(reducer.phaseChanged(.tracking))
        XCTAssertTrue(reducer.beginHistoryPrefetch(nearTop))
        _ = reducer.phaseChanged(.interacting)
        XCTAssertTrue(reducer.canRearmHistoryPrefetch(nearTop))
        _ = reducer.phaseChanged(.idle)
        XCTAssertTrue(reducer.phaseChanged(.tracking))
        XCTAssertTrue(reducer.beginHistoryPrefetch(nearTop))
    }

    func testHistoryPrefetchStopsOutsideThreshold() {
        let nearTop = MessageTimelineGeometryState.make(
            contentHeight: 2_000,
            containerHeight: 300,
            contentOffsetY: 0
        )
        let awayFromThreshold = MessageTimelineGeometryState.make(
            contentHeight: 2_000,
            containerHeight: 300,
            contentOffsetY: 1_200
        )
        var reducer = MessageTimelineReducer()
        _ = reducer.phaseChanged(.tracking)
        XCTAssertTrue(reducer.beginHistoryPrefetch(nearTop))
        reducer.geometryChanged(awayFromThreshold)
        XCTAssertFalse(reducer.canRearmHistoryPrefetch(awayFromThreshold))
    }

    func testHistoryPrefetchCompletionWaitsForPrependLayout() {
        var gate = MessageTimelineHistoryPrefetchRearmGate()
        gate.acceptRequest(contentHeight: 1_000)
        XCTAssertFalse(gate.completionArrived(observedContentHeight: 1_000))
        XCTAssertTrue(gate.awaitingLayout)
        XCTAssertFalse(gate.observedLayout(contentHeight: 1_000))
        XCTAssertTrue(gate.observedLayout(contentHeight: 1_240))
        XCTAssertFalse(gate.awaitingLayout)
    }

    func testHistoryPrefetchCompletionRearmsWhenLayoutAlreadyChanged() {
        var gate = MessageTimelineHistoryPrefetchRearmGate()
        gate.acceptRequest(contentHeight: 1_000)
        XCTAssertTrue(gate.completionArrived(observedContentHeight: 1_240))
        XCTAssertFalse(gate.awaitingLayout)
    }

    func testHistoryPrefetchGateClearSuppressesStaleLayout() {
        var gate = MessageTimelineHistoryPrefetchRearmGate()
        gate.acceptRequest(contentHeight: 1_000)
        XCTAssertFalse(gate.completionArrived(observedContentHeight: 1_000))
        gate.clear()
        XCTAssertFalse(gate.observedLayout(contentHeight: 1_240))
    }

    func testGeometryObservationSuppressesStreamingOnlyHeightGrowth() {
        let state = MessageTimelineGeometryState(
            isScrollable: true,
            isAwayFromBottom: false,
            isNearBottom: true,
            isNearHistoryThreshold: false,
            fadesTop: false,
            fadesBottom: false
        )
        XCTAssertEqual(
            MessageTimelineGeometryObservationPolicy.reportedContentHeight(
                actualContentHeight: 1_120,
                cachedContentHeight: 1_000,
                currentState: state,
                nextState: state,
                historyPrefetchInFlight: false,
                awaitingPrefetchLayout: false
            ),
            1_000
        )
    }

    func testGeometryObservationReportsHeightForThresholdOrPrefetchWork() {
        let stable = MessageTimelineGeometryState(
            isScrollable: true,
            isAwayFromBottom: false,
            isNearBottom: true,
            isNearHistoryThreshold: false,
            fadesTop: false,
            fadesBottom: false
        )
        var thresholdChanged = stable
        thresholdChanged.isAwayFromBottom = true
        thresholdChanged.isNearBottom = false
        thresholdChanged.isNearHistoryThreshold = true
        thresholdChanged.fadesBottom = true
        XCTAssertEqual(
            MessageTimelineGeometryObservationPolicy.reportedContentHeight(
                actualContentHeight: 1_120,
                cachedContentHeight: 1_000,
                currentState: stable,
                nextState: thresholdChanged,
                historyPrefetchInFlight: false,
                awaitingPrefetchLayout: false
            ),
            1_120
        )
        XCTAssertEqual(
            MessageTimelineGeometryObservationPolicy.reportedContentHeight(
                actualContentHeight: 1_120,
                cachedContentHeight: 1_000,
                currentState: stable,
                nextState: stable,
                historyPrefetchInFlight: true,
                awaitingPrefetchLayout: false
            ),
            1_120
        )
        XCTAssertEqual(
            MessageTimelineGeometryObservationPolicy.reportedContentHeight(
                actualContentHeight: 1_120,
                cachedContentHeight: 1_000,
                currentState: stable,
                nextState: stable,
                historyPrefetchInFlight: false,
                awaitingPrefetchLayout: true
            ),
            1_120
        )
    }

    func testDeferredCommandEligibilityRejectsSupersessionAndUserTakeover() {
        XCTAssertTrue(
            MessageTimelineDeferredCommandEligibility.allows(
                commandRevision: 4,
                currentCommandRevision: 4,
                sessionRevision: 2,
                currentSessionRevision: 2,
                userScrollSessionActive: false,
                taskCancelled: false
            )
        )
        XCTAssertFalse(
            MessageTimelineDeferredCommandEligibility.allows(
                commandRevision: 4,
                currentCommandRevision: 5,
                sessionRevision: 2,
                currentSessionRevision: 2,
                userScrollSessionActive: false,
                taskCancelled: false
            )
        )
        XCTAssertFalse(
            MessageTimelineDeferredCommandEligibility.allows(
                commandRevision: 4,
                currentCommandRevision: 4,
                sessionRevision: 2,
                currentSessionRevision: 2,
                userScrollSessionActive: true,
                taskCancelled: false
            )
        )
        XCTAssertFalse(
            MessageTimelineDeferredCommandEligibility.allows(
                commandRevision: 4,
                currentCommandRevision: 4,
                sessionRevision: 2,
                currentSessionRevision: 2,
                userScrollSessionActive: false,
                taskCancelled: true
            )
        )
    }

    @MainActor
    func testLatestValueSerialQueueNeverExposesIntermediateRows() {
        let queue = MessageTimelineLatestValueSerialQueue<[Int]>()
        XCTAssertEqual(queue.enqueue([1]), [1])
        XCTAssertTrue(queue.isApplying)
        XCTAssertNil(queue.enqueue([1, 2]))
        XCTAssertNil(queue.enqueue([1, 2, 3]))
        XCTAssertTrue(queue.hasPendingValue)

        XCTAssertEqual(queue.finishCurrent(), [1, 2, 3])
        XCTAssertTrue(queue.isApplying)
        XCTAssertFalse(queue.hasPendingValue)
        XCTAssertNil(queue.finishCurrent())
        XCTAssertFalse(queue.isApplying)
    }

    func testCommandArbiterBindsCommandsToSessionAndUserOwnership() {
        let first = MessageTimelineCommand(revision: 1, target: .resetToBottom)
        let stale = MessageTimelineCommand(revision: 2, target: .message(id: "history:old", anchor: .center, animated: true))
        let dragged = MessageTimelineCommand(revision: 3, target: .bottom(animated: false, afterLayout: true))
        var arbiter = MessageTimelineCommandArbiter()

        arbiter.register(first, sessionRevision: 10)
        XCTAssertEqual(
            arbiter.resolve(currentSessionRevision: 10, userScrollSessionActive: false),
            .perform(first)
        )
        XCTAssertEqual(
            arbiter.resolve(currentSessionRevision: 10, userScrollSessionActive: false),
            .none
        )

        arbiter.register(stale, sessionRevision: 10)
        XCTAssertEqual(
            arbiter.resolve(currentSessionRevision: 11, userScrollSessionActive: false),
            .cancel(stale.revision)
        )

        arbiter.register(dragged, sessionRevision: 11)
        XCTAssertEqual(arbiter.cancelForUserInteraction(), dragged.revision)
        XCTAssertNil(arbiter.pendingRevision)
    }

    func testCommandArbiterKeepsOnlyNewestPendingCommand() {
        let older = MessageTimelineCommand(revision: 20, target: .bottom(animated: false, afterLayout: true))
        let newer = MessageTimelineCommand(revision: 21, target: .message(id: "history:new", anchor: .center, animated: false))
        var arbiter = MessageTimelineCommandArbiter()
        arbiter.register(older, sessionRevision: 3)
        arbiter.register(newer, sessionRevision: 3)
        XCTAssertEqual(arbiter.pendingRevision, newer.revision)
        XCTAssertEqual(
            arbiter.resolve(currentSessionRevision: 3, userScrollSessionActive: false),
            .perform(newer)
        )
    }

    func testMobileCompactionPolicyHonorsNativeFollowIntent() {
        XCTAssertFalse(
            MobileHistoryWindowCompactionPolicy.shouldCompact(
                pending: true,
                visibleHistoryLimit: 20,
                initialPageSize: 12,
                usesNativeScroll: true,
                followsBottom: false
            )
        )
        XCTAssertTrue(
            MobileHistoryWindowCompactionPolicy.shouldCompact(
                pending: true,
                visibleHistoryLimit: 20,
                initialPageSize: 12,
                usesNativeScroll: true,
                followsBottom: true
            )
        )
        XCTAssertTrue(
            MobileHistoryWindowCompactionPolicy.shouldCompact(
                pending: true,
                visibleHistoryLimit: 20,
                initialPageSize: 12,
                usesNativeScroll: false,
                followsBottom: false
            )
        )
    }

    func testNonzeroInsetsNormalizeTopAndBottom() {
        let atInsetBottom = MessageTimelineGeometryState.make(
            contentHeight: 1_000,
            containerHeight: 300,
            contentOffsetY: 740,
            topInset: 20,
            bottomInset: 40
        )
        XCTAssertTrue(atInsetBottom.isNearBottom)
        XCTAssertFalse(atInsetBottom.isAwayFromBottom)

        let atInsetTop = MessageTimelineGeometryState.make(
            contentHeight: 1_000,
            containerHeight: 300,
            contentOffsetY: -20,
            topInset: 20,
            bottomInset: 40
        )
        XCTAssertTrue(atInsetTop.isNearHistoryThreshold)
        XCTAssertTrue(atInsetTop.fadesBottom)
        XCTAssertFalse(atInsetTop.fadesTop)
    }

    func testShortContentUsesNormalizedInsetRangeForScrollability() {
        let state = MessageTimelineGeometryState.make(
            contentHeight: 280,
            containerHeight: 300,
            contentOffsetY: -100,
            topInset: 100,
            bottomInset: 0
        )
        XCTAssertTrue(state.isScrollable)
        XCTAssertTrue(state.fadesBottom)
    }
}
