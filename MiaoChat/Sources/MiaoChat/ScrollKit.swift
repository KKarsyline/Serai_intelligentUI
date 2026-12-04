import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

#if canImport(UIKit)
@MainActor
enum MessageTextSelectionActivity {   // 手机侧栏手势也用它避让文字选择
    static var isAdjustingSelection: Bool {
        FirstResponderLookup.current = nil
        UIApplication.shared.sendAction(
            #selector(UIResponder.mc_captureAsCurrentFirstResponder(_:)),
            to: nil,
            from: nil,
            for: nil
        )
        guard let textView = FirstResponderLookup.current as? UITextView else { return false }
        guard textView.selectedRange.length > 0 else { return false }

        let interactionGestures = textView.interactions
            .compactMap { $0 as? UITextInteraction }
            .flatMap(\.gesturesForFailureRequirements)
        if interactionGestures.contains(where: \.isActivelyRecognizing) {
            return true
        }

        if #available(iOS 17.0, *) {
            let handleGestures = textView.interactions
                .compactMap { $0 as? UITextSelectionDisplayInteraction }
                .flatMap(\.handleViews)
                .flatMap { $0.gestureRecognizers ?? [] }
            return handleGestures.contains(where: \.isActivelyRecognizing)
        }
        return false
    }
}

@MainActor
private enum FirstResponderLookup {
    static weak var current: UIResponder?
}

private extension UIResponder {
    @objc func mc_captureAsCurrentFirstResponder(_ sender: Any?) {
        FirstResponderLookup.current = self
    }
}

private extension UIGestureRecognizer {
    var isActivelyRecognizing: Bool {
        state == .began || state == .changed
    }
}
#endif

struct ScrollMetrics: Equatable {
    var scrolledUp: Bool = false
    var fraction: CGFloat = 0
    var visible: CGFloat = 1
    var isScrollable: Bool = false
    var isScrolling: Bool = false
    var isUserInteracting: Bool = false
    var fadesTop: Bool = false
    var fadesBottom: Bool = false
}

/// The native message timeline deliberately keeps geometry as threshold state.
/// Publishing raw offsets here would make a long streaming reply continuously
/// invalidate the chat tree.
struct MessageTimelineThresholds: Equatable {
    var bottomFollowTolerance: CGFloat = 8
    var manualRejoinThreshold: CGFloat = 24
    var historyPrefetchViewportMultiplier: CGFloat = 3
}

struct MessageTimelineGeometryState: Equatable {
    var isScrollable: Bool
    var isAwayFromBottom: Bool
    var isNearBottom: Bool
    var isNearHistoryThreshold: Bool
    var fadesTop: Bool
    var fadesBottom: Bool

    static func make(
        contentHeight: CGFloat,
        containerHeight: CGFloat,
        contentOffsetY: CGFloat,
        topInset: CGFloat = 0,
        bottomInset: CGFloat = 0,
        thresholds: MessageTimelineThresholds = .init()
    ) -> Self {
        // ScrollGeometry offsets include the scroll content insets.  The
        // normalized range is therefore [-topInset, content-bottom+bottomInset]
        // rather than [0, content-bottom], which matters for safe areas and an
        // interactively dismissed keyboard.
        let minOffset = -topInset
        let maxOffset = max(contentHeight - containerHeight + bottomInset, minOffset)
        let offset = min(max(contentOffsetY, minOffset), maxOffset)
        let distanceFromBottom = max(maxOffset - offset, 0)
        let distanceFromTop = max(offset - minOffset, 0)
        let isScrollable = (maxOffset - minOffset) > 1
        return Self(
            isScrollable: isScrollable,
            isAwayFromBottom: isScrollable && distanceFromBottom > thresholds.manualRejoinThreshold,
            isNearBottom: !isScrollable || distanceFromBottom <= thresholds.bottomFollowTolerance,
            // History loading is only meaningful once the reader is no longer
            // following the bottom.  This keeps a short initial transcript from
            // immediately loading older pages just because it fits in 3 screens.
            isNearHistoryThreshold: isScrollable
                && distanceFromBottom > thresholds.manualRejoinThreshold
                && distanceFromTop <= containerHeight * thresholds.historyPrefetchViewportMultiplier,
            fadesTop: isScrollable && distanceFromTop > 1,
            fadesBottom: isScrollable && distanceFromBottom > 1
        )
    }

    func scrollMetrics(userScrollSessionActive: Bool) -> ScrollMetrics {
        ScrollMetrics(
            scrolledUp: isAwayFromBottom,
            isScrollable: isScrollable,
            isUserInteracting: userScrollSessionActive,
            fadesTop: fadesTop,
            fadesBottom: fadesBottom
        )
    }
}

struct MessageTimelineCommand: Equatable {
    enum Target: Equatable {
        case bottom(animated: Bool, afterLayout: Bool)
        case message(id: String, anchor: UnitPoint, animated: Bool)
        case resetToBottom
    }

    var revision: UInt64
    var target: Target
}

/// Scroll state shared between `MessagesView` and its scroll-state readers.
/// `MessagesView.body` must never read the observed properties here: the
/// button overlay and the edge-fade mask are small child views that do, so
/// scroll-state changes never rebuild message rows. Everything that body
/// does not need is `@ObservationIgnored`.
@Observable @MainActor
final class MessageTimelineScrollModel {
    /// Read only by the scroll-to-bottom overlay and the ChatLayout edge fade.
    var scrollMetrics = ScrollMetrics()
    /// Latest command for the SwiftUI-native host only (observed by its wrapper).
    var swiftUICommand: MessageTimelineCommand?

    /// Latest issued command; handed to the ChatLayout controller in `update`.
    @ObservationIgnored var latestCommand: MessageTimelineCommand?
    @ObservationIgnored var nativeCommandRevision: UInt64 = 0
    @ObservationIgnored var pendingNativeSearchRevision: UInt64?
    @ObservationIgnored var nativeFollowState = MessageTimelineFollowState()
    /// Delivers a command (and the session revision it was issued under) straight
    /// to the ChatLayout controller without a SwiftUI body pass.
    @ObservationIgnored var commandSink: ((MessageTimelineCommand, UInt64) -> Void)?
}

enum MessageTimelineTarget {
    static func history(_ messageID: String) -> String { "history:\(messageID)" }
    static func systemNotice(_ noticeID: String) -> String { "system-notice:\(noticeID)" }
    static let backgroundWorkFooter = "background-work-footer"
}

enum MessageTimelineScrollPhase: Equatable {
    case idle
    case tracking
    case interacting
    case decelerating
    case animating
    case other

    init(_ phase: ScrollPhase) {
        switch phase {
        case .idle: self = .idle
        case .tracking: self = .tracking
        case .interacting: self = .interacting
        case .decelerating: self = .decelerating
        case .animating: self = .animating
        @unknown default: self = .other
        }
    }
}

struct MessageTimelineFollowState: Equatable {
    var followsBottom = true
    var isNearBottom = true
    var userScrollSessionActive = false
    var phase: MessageTimelineScrollPhase = .idle
}

/// Pure ownership reducer.  The view owns the 90 ms task; this type decides
/// whether that task is still allowed to issue its next command.
struct MessageTimelineReducer {
    private(set) var state = MessageTimelineFollowState()
    private var hasRecentUserScroll = false
    private var historyPrefetchChainActive = false

    mutating func geometryChanged(_ geometry: MessageTimelineGeometryState) {
        state.isNearBottom = geometry.isNearBottom
        if !geometry.isNearHistoryThreshold {
            historyPrefetchChainActive = false
        }
    }

    mutating func phaseChanged(_ phase: MessageTimelineScrollPhase) -> Bool {
        let previous = state.phase
        state.phase = phase
        switch phase {
        case .tracking, .interacting:
            let beginsUserSession = !state.userScrollSessionActive
            state.userScrollSessionActive = true
            state.followsBottom = false
            if beginsUserSession {
                hasRecentUserScroll = true
                historyPrefetchChainActive = false
            }
            return beginsUserSession
        case .decelerating:
            let beginsUserSession = !state.userScrollSessionActive
            state.userScrollSessionActive = true
            if beginsUserSession {
                hasRecentUserScroll = true
                historyPrefetchChainActive = false
            }
            return beginsUserSession
        case .idle:
            if state.userScrollSessionActive {
                state.followsBottom = state.isNearBottom
                state.userScrollSessionActive = false
            }
            return false
        case .animating, .other:
            // Programmatic animation never steals the user's intent.
            _ = previous
            return false
        }
    }

    mutating func beginSearch() {
        state.followsBottom = false
        state.userScrollSessionActive = false
        hasRecentUserScroll = false
        historyPrefetchChainActive = false
    }

    mutating func resetToBottom() {
        state.followsBottom = true
        state.isNearBottom = true
        state.userScrollSessionActive = false
        state.phase = .idle
        hasRecentUserScroll = false
        historyPrefetchChainActive = false
    }

    /// Called when content that did not fill the viewport grew past it through
    /// same-row growth (streaming), without a user scroll session. The view
    /// keeps its top where it is and stops following until a bottom command.
    @discardableResult
    mutating func releaseFollowAfterGrowthCrossing() -> Bool {
        guard state.followsBottom, !state.userScrollSessionActive else { return false }
        state.followsBottom = false
        return true
    }

    mutating func acceptBottomCommand() {
        state.followsBottom = true
        state.isNearBottom = true
        state.userScrollSessionActive = false
        hasRecentUserScroll = false
        historyPrefetchChainActive = false
    }

    mutating func beginHistoryPrefetch(_ geometry: MessageTimelineGeometryState) -> Bool {
        guard geometry.isNearHistoryThreshold,
              hasRecentUserScroll
        else { return false }
        historyPrefetchChainActive = true
        return true
    }

    func canRearmHistoryPrefetch(_ geometry: MessageTimelineGeometryState) -> Bool {
        historyPrefetchChainActive
            && hasRecentUserScroll
            && geometry.isNearHistoryThreshold
    }

    func permitsStreamingFollow() -> Bool {
        state.followsBottom && !state.userScrollSessionActive
    }

}

enum MessageTimelineFeature {
    static func usesChatLayout(
        arguments: [String],
        releaseDefault: Bool = false
    ) -> Bool {
        !arguments.contains("--legacy-message-scroll")
            && (releaseDefault || arguments.contains("--chatlayout-message-scroll"))
    }

    static func usesNativeScroll(arguments: [String]) -> Bool {
        (arguments.contains("--native-message-scroll") || usesChatLayout(arguments: arguments))
            && !arguments.contains("--legacy-message-scroll")
    }

    static var usesChatLayout: Bool {
        #if os(iOS)
        #if DEBUG
        usesChatLayout(arguments: ProcessInfo.processInfo.arguments)
        #else
        usesChatLayout(
            arguments: ProcessInfo.processInfo.arguments,
            releaseDefault: true
        )
        #endif
        #else
        false
        #endif
    }

    static var usesNativeScroll: Bool {
        #if os(iOS)
        usesChatLayout
            || (ProcessInfo.processInfo.arguments.contains("--native-message-scroll")
                && !ProcessInfo.processInfo.arguments.contains("--legacy-message-scroll"))
        #else
        ProcessInfo.processInfo.arguments.contains("--native-message-scroll")
            && !ProcessInfo.processInfo.arguments.contains("--legacy-message-scroll")
        #endif
    }
}

struct MessageTimelineDeferredCommandEligibility {
    static func allows(
        commandRevision: UInt64,
        currentCommandRevision: UInt64?,
        sessionRevision: UInt64,
        currentSessionRevision: UInt64,
        userScrollSessionActive: Bool,
        taskCancelled: Bool
    ) -> Bool {
        commandRevision == currentCommandRevision
            && sessionRevision == currentSessionRevision
            && !userScrollSessionActive
            && !taskCancelled
    }
}

/// Serializes UIKit/diffable row transactions while retaining only the newest
/// SwiftUI value that arrives during an in-flight apply. `finishCurrent()`
/// hands the next value directly to the same apply lane, so no geometry or
/// semantic command can observe an intermediate transcript.
@MainActor
final class MessageTimelineLatestValueSerialQueue<Value> {
    private(set) var isApplying = false
    private var pendingValue: Value?

    var hasPendingValue: Bool { pendingValue != nil }

    func enqueue(_ value: Value) -> Value? {
        guard isApplying else {
            isApplying = true
            return value
        }
        pendingValue = value
        return nil
    }

    func finishCurrent() -> Value? {
        if let pendingValue {
            self.pendingValue = nil
            return pendingValue
        }
        isApplying = false
        return nil
    }
}

struct MessageTimelineCommandArbiter {
    struct Pending: Equatable {
        var command: MessageTimelineCommand
        var sessionRevision: UInt64
    }

    enum Decision: Equatable {
        case none
        case perform(MessageTimelineCommand)
        case cancel(UInt64)
    }

    private var pending: Pending?
    private(set) var lastResolvedRevision: UInt64 = 0

    var pendingRevision: UInt64? { pending?.command.revision }

    mutating func register(_ command: MessageTimelineCommand?, sessionRevision: UInt64) {
        guard let command,
              command.revision != lastResolvedRevision,
              command.revision != pending?.command.revision else {
            return
        }
        pending = Pending(command: command, sessionRevision: sessionRevision)
    }

    mutating func cancelForUserInteraction() -> UInt64? {
        guard let pending else { return nil }
        self.pending = nil
        lastResolvedRevision = pending.command.revision
        return pending.command.revision
    }

    mutating func resolve(
        currentSessionRevision: UInt64,
        userScrollSessionActive: Bool
    ) -> Decision {
        guard let pending else { return .none }
        self.pending = nil
        lastResolvedRevision = pending.command.revision
        guard pending.sessionRevision == currentSessionRevision,
              !userScrollSessionActive else {
            return .cancel(pending.command.revision)
        }
        return .perform(pending.command)
    }
}

/// Internal-only layout gate for prepend chaining.  The public metrics path
/// remains threshold-based; raw height only decides when a completed page has
/// actually entered the ScrollView's layout.
struct MessageTimelineHistoryPrefetchRearmGate: Equatable {
    private(set) var requestStartContentHeight: CGFloat?
    private(set) var awaitingLayout = false

    mutating func acceptRequest(contentHeight: CGFloat) {
        requestStartContentHeight = contentHeight
        awaitingLayout = false
    }

    mutating func completionArrived(observedContentHeight: CGFloat) -> Bool {
        guard let start = requestStartContentHeight else { return false }
        if observedContentHeight != start {
            clear()
            return true
        }
        awaitingLayout = true
        return false
    }

    mutating func observedLayout(contentHeight: CGFloat) -> Bool {
        guard awaitingLayout,
              let start = requestStartContentHeight,
              contentHeight != start
        else { return false }
        clear()
        return true
    }

    mutating func clear() {
        requestStartContentHeight = nil
        awaitingLayout = false
    }
}

struct MessageTimelineGeometryObservationPolicy {
    static func reportedContentHeight(
        actualContentHeight: CGFloat,
        cachedContentHeight: CGFloat,
        currentState: MessageTimelineGeometryState,
        nextState: MessageTimelineGeometryState,
        historyPrefetchInFlight: Bool,
        awaitingPrefetchLayout: Bool
    ) -> CGFloat {
        if currentState != nextState || historyPrefetchInFlight || awaitingPrefetchLayout {
            return actualContentHeight
        }
        return cachedContentHeight
    }
}

private final class MessageTimelineGeometryCache {
    var contentHeight: CGFloat = 0
}

struct MobileHistoryWindowCompactionPolicy {
    static func shouldCompact(
        pending: Bool,
        visibleHistoryLimit: Int,
        initialPageSize: Int,
        usesNativeScroll: Bool,
        followsBottom: Bool
    ) -> Bool {
        guard pending || visibleHistoryLimit > initialPageSize else { return false }
        return !usesNativeScroll || followsBottom
    }
}

private struct MessageContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct MessageScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct MessageScrollPosition: Equatable {
    var topOffset: CGFloat? = nil
    var bottomMaxY: CGFloat? = nil
}

private struct MessageScrollPositionKey: PreferenceKey {
    static let defaultValue = MessageScrollPosition()

    static func reduce(value: inout MessageScrollPosition, nextValue: () -> MessageScrollPosition) {
        let next = nextValue()
        if next.topOffset != nil {
            value.topOffset = next.topOffset
        }
        if next.bottomMaxY != nil {
            value.bottomMaxY = next.bottomMaxY
        }
    }
}

private struct ScrollEdgeState: Equatable {
    var metrics: ScrollMetrics
    var nearTop: Bool
}

private struct MessageTimelineGeometryObservation: Equatable {
    var state: MessageTimelineGeometryState
    var contentHeight: CGFloat
}

/// Kept only as a source reference while the manual engine remains the
/// rollback path.  `MessageTimelineScrollView` below is the gated native host.
private struct LegacyNativeMessageScrollView<Content: View>: View {
    @State private var scrollPosition = ScrollPosition(edge: .bottom)

    let scrollToBottomRequest: Int
    let scrollToFractionRequest: Int
    let scrollToFraction: CGFloat
    let scrollToItemRequest: Int
    let scrollToItemID: String?
    let contentPrependRequest: Int
    let onMetricsChange: (ScrollMetrics) -> Void
    var onReachTop: (() -> Void)? = nil
    let content: Content

    init(
        scrollToBottomRequest: Int = 0,
        scrollToFractionRequest: Int = 0,
        scrollToFraction: CGFloat = 1,
        scrollToItemRequest: Int = 0,
        scrollToItemID: String? = nil,
        contentPrependRequest: Int = 0,
        onMetricsChange: @escaping (ScrollMetrics) -> Void = { _ in },
        onReachTop: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.scrollToBottomRequest = scrollToBottomRequest
        self.scrollToFractionRequest = scrollToFractionRequest
        self.scrollToFraction = scrollToFraction
        self.scrollToItemRequest = scrollToItemRequest
        self.scrollToItemID = scrollToItemID
        self.contentPrependRequest = contentPrependRequest
        self.onMetricsChange = onMetricsChange
        self.onReachTop = onReachTop
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 0) {
                    content
                        .frame(width: proxy.size.width, alignment: .top)
                    Color.clear
                        .frame(height: MessageScrollAnchor.bottomBleed)
                }
            }
            .scrollPosition($scrollPosition)
            .defaultScrollAnchor(.bottom)
            .onScrollGeometryChange(for: ScrollEdgeState.self) { geo in
                let maxOffset = max(geo.contentSize.height - geo.containerSize.height, 0)
                let y = min(max(geo.contentOffset.y, 0), maxOffset)
                return ScrollEdgeState(
                    metrics: ScrollMetrics(
                        scrolledUp: maxOffset > 1 && y < maxOffset - 2,
                        fraction: maxOffset > 0 ? y / maxOffset : 1,
                        visible: geo.contentSize.height > 0 ? min(1, geo.containerSize.height / geo.contentSize.height) : 1,
                        isScrollable: maxOffset > 1,
                        isScrolling: false
                    ),
                    nearTop: maxOffset > 1 && y <= geo.containerSize.height
                )
            } action: { old, new in
                onMetricsChange(new.metrics)
                if new.nearTop && !old.nearTop {
                    onReachTop?()
                }
            }
            .mask {
                EdgeFadeMask(
                    fadesTop: true,
                    fadesBottom: true,
                    fadeLength: MessageScrollAnchor.fadeLength
                )
            }
            .onAppear {
                onMetricsChange(ScrollMetrics())
            }
            .onChange(of: scrollToBottomRequest) { _, _ in
                withAnimation(.easeOut(duration: 0.24)) {
                    scrollPosition.scrollTo(edge: .bottom)
                }
            }
            .onChange(of: scrollToItemRequest) { _, _ in
                guard let scrollToItemID else { return }
                withAnimation(.easeOut(duration: 0.3)) {
                    scrollPosition.scrollTo(id: scrollToItemID, anchor: .center)
                }
            }
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            .settingsScrollbarInset(5)
            #else
            .softScroller(alpha: 0.28, thin: true, autohides: false, darkKnob: true)
            #endif
        }
    }

}

/// 流式内容的贴底跟随（思考面板用），规则直接复用聊天页的 `MessageTimelineReducer`：
/// 跟随时内容变高就滚到底，0.12 秒 easeOut，和 ChatLayout 的跟随动画同一个时长和曲线；
/// 手指一碰就不再跟随，松手停稳时离底 8 点以内重新跟随，否则停在原处。
/// 离底距离只算滚动带来的部分：人在底部时下面新长出来的行不算离开底部，
/// 不然拖回底部、松手停稳的那一瞬间正好长出一行，就会被判成不在底部。
/// 打开时正在流式就从底部开始看，已经结束就从顶部开始看。
struct StreamFollowScrollView<Content: View>: View {
    static var followAnimationDuration: Double { 0.12 }

    let isStreaming: Bool
    let content: Content

    @State private var position = ScrollPosition(edge: .top)
    @State private var reducer = MessageTimelineReducer()
    @State private var startsAtBottom: Bool
    /// 自己滚出来的离底距离（在底部附近时不算新长出来的内容）
    @State private var scrolledGap: CGFloat = 0
    private let tolerance = MessageTimelineThresholds().bottomFollowTolerance

    init(isStreaming: Bool, @ViewBuilder content: () -> Content) {
        self.isStreaming = isStreaming
        self.content = content()
        _startsAtBottom = State(initialValue: isStreaming)
    }

    private struct Observation: Equatable {
        var state: MessageTimelineGeometryState
        var contentHeight: CGFloat
        var distanceFromBottom: CGFloat
    }

    var body: some View {
        ScrollView(.vertical) {
            content
        }
        .scrollPosition($position)
        .defaultScrollAnchor(startsAtBottom ? .bottom : nil, for: .initialOffset)
        .onScrollGeometryChange(for: Observation.self) { geo in
            let topInset = geo.contentInsets.top
            let bottomInset = geo.contentInsets.bottom
            let maxOffset = max(geo.contentSize.height - geo.containerSize.height + bottomInset, -topInset)
            return Observation(
                state: MessageTimelineGeometryState.make(
                    contentHeight: geo.contentSize.height,
                    containerHeight: geo.containerSize.height,
                    contentOffsetY: geo.contentOffset.y,
                    topInset: topInset,
                    bottomInset: bottomInset
                ),
                contentHeight: geo.contentSize.height,
                distanceFromBottom: max(maxOffset - geo.contentOffset.y, 0)
            )
        } action: { old, new in
            // 离底距离的变化 = 内容变高 − 往下滚的量；减掉内容变高，剩下的就是滚动造成的
            if scrolledGap <= tolerance {
                let scrolled = (new.distanceFromBottom - old.distanceFromBottom) - (new.contentHeight - old.contentHeight)
                scrolledGap = max(0, scrolledGap + scrolled)
            } else {
                scrolledGap = new.distanceFromBottom
            }
            scrolledGap = min(scrolledGap, new.distanceFromBottom)
            var state = new.state
            state.isNearBottom = !state.isScrollable || scrolledGap <= tolerance
            reducer.geometryChanged(state)
            guard isStreaming,
                  new.contentHeight > old.contentHeight + 0.5,
                  new.state.isScrollable,
                  new.distanceFromBottom >= 0.5,
                  reducer.permitsStreamingFollow()
            else { return }
            withAnimation(.easeOut(duration: Self.followAnimationDuration)) {
                position.scrollTo(edge: .bottom)
            }
        }
        .onScrollPhaseChange { _, phase in
            _ = reducer.phaseChanged(MessageTimelineScrollPhase(phase))
        }
    }
}

/// Apple-native message host.  It owns system physics and scroll indicators;
/// callers only provide semantic commands and threshold observations.
struct MessageTimelineScrollView<Content: View>: View {
    @State private var scrollPosition = ScrollPosition(idType: String.self, edge: .bottom)
    @State private var reducer = MessageTimelineReducer()
    @State private var geometryState = MessageTimelineGeometryState(
        isScrollable: false,
        isAwayFromBottom: false,
        isNearBottom: true,
        isNearHistoryThreshold: false,
        fadesTop: false,
        fadesBottom: false
    )
    @State private var lastHandledCommandRevision: UInt64 = 0
    @State private var lastSessionRevision: UInt64 = 0
    @State private var pendingCommandTask: Task<Void, Never>?
    @State private var pendingCommandRevision: UInt64?
    @State private var historyPrefetchInFlight = false
    @State private var lastHistoryPrefetchCompletionRevision: UInt64 = 0
    @State private var geometryCache = MessageTimelineGeometryCache()
    @State private var historyPrefetchRearmGate = MessageTimelineHistoryPrefetchRearmGate()

    let command: MessageTimelineCommand?
    let sessionRevision: UInt64
    let historyPrefetchCompletionRevision: UInt64
    let onMetricsChange: (ScrollMetrics) -> Void
    let onFollowStateChange: (MessageTimelineFollowState) -> Void
    let onCommandHandled: (UInt64) -> Void
    let onCommandCancelled: (UInt64) -> Void
    var onHistoryPrefetchRequested: (() -> Bool)? = nil
    let content: Content

    init(
        command: MessageTimelineCommand?,
        sessionRevision: UInt64,
        historyPrefetchCompletionRevision: UInt64 = 0,
        onMetricsChange: @escaping (ScrollMetrics) -> Void = { _ in },
        onFollowStateChange: @escaping (MessageTimelineFollowState) -> Void = { _ in },
        onCommandHandled: @escaping (UInt64) -> Void = { _ in },
        onCommandCancelled: @escaping (UInt64) -> Void = { _ in },
        onHistoryPrefetchRequested: (() -> Bool)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.command = command
        self.sessionRevision = sessionRevision
        self.historyPrefetchCompletionRevision = historyPrefetchCompletionRevision
        self.onMetricsChange = onMetricsChange
        self.onFollowStateChange = onFollowStateChange
        self.onCommandHandled = onCommandHandled
        self.onCommandCancelled = onCommandCancelled
        self.onHistoryPrefetchRequested = onHistoryPrefetchRequested
        self.content = content()
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            // `content` is the message-row VStack itself and carries
            // scrollTargetLayout.  Do not insert a wrapper here: that would
            // register the entire transcript as one target instead of each row.
            content
        }
        .scrollPosition($scrollPosition, anchor: .top)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .onScrollGeometryChange(for: MessageTimelineGeometryObservation.self) { geometry in
            let nextState = MessageTimelineGeometryState.make(
                contentHeight: geometry.contentSize.height,
                containerHeight: geometry.containerSize.height,
                contentOffsetY: geometry.contentOffset.y,
                topInset: geometry.contentInsets.top,
                bottomInset: geometry.contentInsets.bottom
            )
            return MessageTimelineGeometryObservation(
                state: nextState,
                contentHeight: MessageTimelineGeometryObservationPolicy.reportedContentHeight(
                    actualContentHeight: geometry.contentSize.height,
                    cachedContentHeight: geometryCache.contentHeight,
                    currentState: geometryState,
                    nextState: nextState,
                    historyPrefetchInFlight: historyPrefetchInFlight,
                    awaitingPrefetchLayout: historyPrefetchRearmGate.awaitingLayout
                )
            )
        } action: { old, new in
            geometryCache.contentHeight = new.contentHeight
            if geometryState != new.state {
                reducer.geometryChanged(new.state)
                geometryState = new.state
                publish(geometry: new.state)
            }
            if !new.state.isNearHistoryThreshold {
                historyPrefetchRearmGate.clear()
            } else if historyPrefetchRearmGate.observedLayout(contentHeight: new.contentHeight) {
                requestRearmedHistoryPrefetchIfEligible()
            }
            if new.state.isNearHistoryThreshold,
               !old.state.isNearHistoryThreshold {
                requestInitialHistoryPrefetchIfEligible()
            }
        }
        .onScrollPhaseChange { _, phase in
            let beginsUserSession = reducer.phaseChanged(MessageTimelineScrollPhase(phase))
            if beginsUserSession {
                cancelPendingCommandTask(notifyCancellation: true)
                // A previous page may have completed without adding rows.  It
                // deliberately produced no rearm revision; a fresh gesture is
                // allowed to make one new, guarded attempt.
                historyPrefetchInFlight = false
                historyPrefetchRearmGate.clear()
                // A new gesture can begin while geometry is already inside the
                // top threshold after a previous page.  Treat this as a fresh
                // pagination opportunity without admitting initial layout.
                requestInitialHistoryPrefetchIfEligible()
            }
            // Geometry may be unchanged when a drag settles.  Publish metrics
            // anyway so the parent clears isUserInteracting at .idle and can
            // resume a later 90 ms streaming follow.
            publish(geometry: geometryState)
        }
        .mask {
            EdgeFadeMask(
                fadesTop: geometryState.fadesTop,
                fadesBottom: geometryState.fadesBottom,
                fadeLength: MessageScrollAnchor.fadeLength
            )
        }
        .onAppear {
            lastSessionRevision = sessionRevision
            lastHistoryPrefetchCompletionRevision = historyPrefetchCompletionRevision
            publishFollowState()
            handle(command)
        }
        .onChange(of: command?.revision) { _, _ in
            handle(command)
        }
        .onChange(of: sessionRevision) { _, revision in
            guard revision != lastSessionRevision else { return }
            cancelPendingCommandTask(notifyCancellation: true)
            lastSessionRevision = revision
            historyPrefetchInFlight = false
            historyPrefetchRearmGate.clear()
            reducer.resetToBottom()
            scrollPosition = ScrollPosition(idType: String.self, edge: .bottom)
            scrollPosition.scrollTo(edge: .bottom)
            publishFollowState()
        }
        .onChange(of: historyPrefetchCompletionRevision) { _, revision in
            guard revision != lastHistoryPrefetchCompletionRevision else { return }
            lastHistoryPrefetchCompletionRevision = revision
            historyPrefetchInFlight = false
            // The parent increments only after an eligible page was applied.
            // This rearm cannot spin when a request was rejected or exhausted.
            if historyPrefetchRearmGate.completionArrived(observedContentHeight: geometryCache.contentHeight) {
                requestRearmedHistoryPrefetchIfEligible()
            }
        }
        .onDisappear {
            cancelPendingCommandTask(notifyCancellation: true)
            historyPrefetchInFlight = false
            historyPrefetchRearmGate.clear()
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        .settingsScrollbarInset(5)
        #else
        .softScroller(alpha: 0.28, thin: true, autohides: false, darkKnob: true)
        #endif
    }

    private func handle(_ command: MessageTimelineCommand?) {
        guard let command, command.revision != lastHandledCommandRevision else { return }
        cancelPendingCommandTask(notifyCancellation: true)
        lastHandledCommandRevision = command.revision
        switch command.target {
        case .resetToBottom:
            historyPrefetchInFlight = false
            historyPrefetchRearmGate.clear()
            reducer.resetToBottom()
            scrollPosition = ScrollPosition(idType: String.self, edge: .bottom)
            scrollPosition.scrollTo(edge: .bottom)
            onCommandHandled(command.revision)
        case .bottom(let animated, let afterLayout):
            historyPrefetchInFlight = false
            historyPrefetchRearmGate.clear()
            reducer.acceptBottomCommand()
            let scroll = { scrollPosition.scrollTo(edge: .bottom) }
            if afterLayout {
                scheduleDeferredCommand(command) {
                    if animated { withAnimation(.easeOut(duration: 0.24), scroll) } else { scroll() }
                }
            } else if animated {
                withAnimation(.easeOut(duration: 0.24), scroll)
                onCommandHandled(command.revision)
            } else {
                scroll()
                onCommandHandled(command.revision)
            }
        case .message(let id, let anchor, let animated):
            historyPrefetchInFlight = false
            historyPrefetchRearmGate.clear()
            reducer.beginSearch()
            let scroll = { scrollPosition.scrollTo(id: id, anchor: anchor) }
            scheduleDeferredCommand(command) {
                if animated { withAnimation(.easeOut(duration: 0.3), scroll) } else { scroll() }
            }
        }
        publishFollowState()
    }

    private func publish(geometry: MessageTimelineGeometryState) {
        onMetricsChange(geometry.scrollMetrics(userScrollSessionActive: reducer.state.userScrollSessionActive))
        publishFollowState()
    }

    private func publishFollowState() {
        onFollowStateChange(reducer.state)
    }

    private func requestInitialHistoryPrefetchIfEligible() {
        guard !historyPrefetchInFlight,
              reducer.beginHistoryPrefetch(geometryState),
              onHistoryPrefetchRequested?() == true
        else { return }
        historyPrefetchInFlight = true
        historyPrefetchRearmGate.acceptRequest(contentHeight: geometryCache.contentHeight)
    }

    private func requestRearmedHistoryPrefetchIfEligible() {
        guard !historyPrefetchInFlight,
              reducer.canRearmHistoryPrefetch(geometryState),
              onHistoryPrefetchRequested?() == true
        else { return }
        historyPrefetchInFlight = true
        historyPrefetchRearmGate.acceptRequest(contentHeight: geometryCache.contentHeight)
    }

    private func scheduleDeferredCommand(
        _ command: MessageTimelineCommand,
        perform: @escaping @MainActor () -> Void
    ) {
        let scheduledSessionRevision = lastSessionRevision
        pendingCommandRevision = command.revision
        pendingCommandTask = Task { @MainActor in
            await Task.yield()
            guard MessageTimelineDeferredCommandEligibility.allows(
                commandRevision: command.revision,
                currentCommandRevision: self.command?.revision,
                sessionRevision: scheduledSessionRevision,
                currentSessionRevision: self.lastSessionRevision,
                userScrollSessionActive: self.reducer.state.userScrollSessionActive,
                taskCancelled: Task.isCancelled
            ) else {
                finishDeferredCommand(command.revision, handled: false)
                return
            }
            perform()
            finishDeferredCommand(command.revision, handled: true)
        }
    }

    private func cancelPendingCommandTask(notifyCancellation: Bool) {
        let revision = pendingCommandRevision
        pendingCommandTask?.cancel()
        pendingCommandTask = nil
        pendingCommandRevision = nil
        if notifyCancellation, let revision {
            onCommandCancelled(revision)
        }
    }

    private func finishDeferredCommand(_ revision: UInt64, handled: Bool) {
        guard pendingCommandRevision == revision else { return }
        pendingCommandTask = nil
        pendingCommandRevision = nil
        if handled {
            onCommandHandled(revision)
        } else {
            onCommandCancelled(revision)
        }
    }
}

enum MessageScrollAnchor {
    static let coordinateSpace = "messageNativeScrollSpace"
    static let top = "messageNativeScrollTop"
    static let bottom = "messageNativeScrollBottom"
    static let fraction = "messageNativeScrollFraction"
    static let fadeLength: CGFloat = 24
    #if os(iOS)
    static let bottomBleed: CGFloat = 34
    #else
    static let bottomBleed: CGFloat = 22
    #endif
}

#if canImport(UIKit)
private struct NativeMessageScrollRepresentable: UIViewRepresentable {
    let rootView: AnyView
    let scrollToBottomRequest: Int
    let scrollToFractionRequest: Int
    let scrollToFraction: CGFloat
    let contentPrependRequest: Int
    let onMetricsChange: (ScrollMetrics) -> Void
    var onReachTop: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onMetricsChange: onMetricsChange, onReachTop: onReachTop)
    }

    func makeUIView(context: Context) -> NativeMessageUIScrollView {
        let scrollView = NativeMessageUIScrollView()
        scrollView.backgroundColor = .clear
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.delegate = context.coordinator
        scrollView.onLayout = { [weak coordinator = context.coordinator] scrollView in
            coordinator?.applyPendingScroll(in: scrollView)
        }

        let hostingController = UIHostingController(rootView: rootView)
        hostingController.view.backgroundColor = .clear
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(hostingController.view)
        NSLayoutConstraint.activate([
            hostingController.view.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            hostingController.view.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            hostingController.view.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
        context.coordinator.hostingController = hostingController
        context.coordinator.updateInputs(
            scrollToBottomRequest: scrollToBottomRequest,
            scrollToFractionRequest: scrollToFractionRequest,
            scrollToFraction: scrollToFraction,
            contentPrependRequest: contentPrependRequest,
            in: scrollView
        )
        return scrollView
    }

    func updateUIView(_ scrollView: NativeMessageUIScrollView, context: Context) {
        context.coordinator.onMetricsChange = onMetricsChange
        context.coordinator.onReachTop = onReachTop
        context.coordinator.hostingController?.rootView = rootView
        context.coordinator.updateInputs(
            scrollToBottomRequest: scrollToBottomRequest,
            scrollToFractionRequest: scrollToFractionRequest,
            scrollToFraction: scrollToFraction,
            contentPrependRequest: contentPrependRequest,
            in: scrollView
        )
        DispatchQueue.main.async {
            scrollView.setNeedsLayout()
            scrollView.layoutIfNeeded()
            context.coordinator.applyPendingScroll(in: scrollView)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var hostingController: UIHostingController<AnyView>?
        var onMetricsChange: (ScrollMetrics) -> Void
        var onReachTop: (() -> Void)?

        private var didSetInitialOffset = false
        private var lastScrollToBottomRequest = 0
        private var lastScrollToFractionRequest = 0
        private var lastContentPrependRequest = 0
        private var pendingScrollToBottom = false
        private var pendingFraction: CGFloat?
        private var prependBaseHeight: CGFloat?
        private var isScrolling = false
        private var scrollEndTask: DispatchWorkItem?
        private var lastPublishedMetrics = ScrollMetrics()

        init(onMetricsChange: @escaping (ScrollMetrics) -> Void, onReachTop: (() -> Void)?) {
            self.onMetricsChange = onMetricsChange
            self.onReachTop = onReachTop
        }

        func updateInputs(
            scrollToBottomRequest: Int,
            scrollToFractionRequest: Int,
            scrollToFraction: CGFloat,
            contentPrependRequest: Int,
            in scrollView: UIScrollView
        ) {
            if contentPrependRequest != lastContentPrependRequest {
                prependBaseHeight = scrollView.contentSize.height
                lastContentPrependRequest = contentPrependRequest
            }
            if scrollToFractionRequest != lastScrollToFractionRequest {
                pendingFraction = min(max(scrollToFraction, 0), 1)
                lastScrollToFractionRequest = scrollToFractionRequest
            }
            if scrollToBottomRequest != lastScrollToBottomRequest {
                pendingScrollToBottom = true
                lastScrollToBottomRequest = scrollToBottomRequest
            }
        }

        func applyPendingScroll(in scrollView: UIScrollView) {
            let maxOffset = max(scrollView.contentSize.height - scrollView.bounds.height, 0)

            if let base = prependBaseHeight {
                let delta = scrollView.contentSize.height - base
                if delta > 0 {
                    setOffset(scrollView.contentOffset.y + delta, in: scrollView, animated: false)
                }
                prependBaseHeight = nil
            } else if !didSetInitialOffset, scrollView.contentSize.height > 0, scrollView.bounds.height > 0 {
                setOffset(maxOffset, in: scrollView, animated: false)
                didSetInitialOffset = true
            }

            if let fraction = pendingFraction {
                setOffset(fraction * maxOffset, in: scrollView, animated: true)
                pendingFraction = nil
                markScrolling()
            }

            if pendingScrollToBottom {
                setOffset(maxOffset, in: scrollView, animated: true)
                pendingScrollToBottom = false
                markScrolling()
            }

            publishMetrics(for: scrollView)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if scrollView.contentOffset.y <= 24 {
                onReachTop?()
            }
            publishMetrics(for: scrollView)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            markScrolling()
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { scheduleScrollEnd() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            scheduleScrollEnd()
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            scheduleScrollEnd()
        }

        private func setOffset(_ y: CGFloat, in scrollView: UIScrollView, animated: Bool) {
            let maxOffset = max(scrollView.contentSize.height - scrollView.bounds.height, 0)
            let target = min(max(y, 0), maxOffset)
            scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: animated)
        }

        private func publishMetrics(for scrollView: UIScrollView) {
            let maxOffset = max(scrollView.contentSize.height - scrollView.bounds.height, 0)
            let y = min(max(scrollView.contentOffset.y, 0), maxOffset)
            let next = ScrollMetrics(
                scrolledUp: y < maxOffset - 2,
                fraction: maxOffset > 0 ? y / maxOffset : 0,
                visible: scrollView.contentSize.height > 0 ? min(1, scrollView.bounds.height / scrollView.contentSize.height) : 1,
                isScrollable: maxOffset > 1,
                isScrolling: isScrolling
            )
            guard next != lastPublishedMetrics else { return }
            lastPublishedMetrics = next
            onMetricsChange(next)
        }

        private func markScrolling() {
            isScrolling = true
            scrollEndTask?.cancel()
            scheduleScrollEnd(after: 0.55)
        }

        private func scheduleScrollEnd(after delay: TimeInterval = 0.25) {
            scrollEndTask?.cancel()
            let task = DispatchWorkItem { [weak self] in
                self?.isScrolling = false
            }
            scrollEndTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
        }
    }
}

private final class NativeMessageUIScrollView: UIScrollView {
    var onLayout: ((UIScrollView) -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(self)
    }
}
#elseif canImport(AppKit)
private struct NativeMessageScrollRepresentable: NSViewRepresentable {
    let rootView: AnyView
    let scrollToBottomRequest: Int
    let scrollToFractionRequest: Int
    let scrollToFraction: CGFloat
    let contentPrependRequest: Int
    let onMetricsChange: (ScrollMetrics) -> Void
    var onReachTop: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onMetricsChange: onMetricsChange, onReachTop: onReachTop)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = false
        scrollView.scrollerStyle = .overlay
        scrollView.scrollerInsets = NSEdgeInsetsZero
        scrollView.verticalScroller?.controlSize = .mini
        scrollView.verticalScroller?.knobStyle = .dark
        scrollView.verticalScroller?.alphaValue = 0.28
        scrollView.contentView.postsBoundsChangedNotifications = true

        let hostingView = NSHostingView(rootView: sizedRoot(for: scrollView))
        hostingView.isFlipped = true
        scrollView.documentView = hostingView
        context.coordinator.hostingView = hostingView
        context.coordinator.observe(scrollView)
        resizeDocument(in: scrollView, hostingView: hostingView)
        context.coordinator.updateInputs(
            scrollToBottomRequest: scrollToBottomRequest,
            scrollToFractionRequest: scrollToFractionRequest,
            scrollToFraction: scrollToFraction,
            contentPrependRequest: contentPrependRequest,
            in: scrollView
        )
        context.coordinator.applyPendingScroll(in: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onMetricsChange = onMetricsChange
        context.coordinator.onReachTop = onReachTop
        guard let hostingView = context.coordinator.hostingView else { return }
        hostingView.rootView = sizedRoot(for: scrollView)
        resizeDocument(in: scrollView, hostingView: hostingView)
        context.coordinator.updateInputs(
            scrollToBottomRequest: scrollToBottomRequest,
            scrollToFractionRequest: scrollToFractionRequest,
            scrollToFraction: scrollToFraction,
            contentPrependRequest: contentPrependRequest,
            in: scrollView
        )
        DispatchQueue.main.async {
            resizeDocument(in: scrollView, hostingView: hostingView)
            context.coordinator.applyPendingScroll(in: scrollView)
        }
    }

    private func sizedRoot(for scrollView: NSScrollView) -> AnyView {
        let width = max(scrollView.contentView.bounds.width, 1)
        let height = max(scrollView.contentView.bounds.height, 1)
        return AnyView(
            rootView
                .frame(width: width, alignment: .top)
                .frame(minHeight: height, alignment: .top)
        )
    }

    private func resizeDocument(in scrollView: NSScrollView, hostingView: NSHostingView<AnyView>) {
        let width = max(scrollView.contentView.bounds.width, 1)
        let fittingSize = hostingView.fittingSize
        hostingView.frame = NSRect(
            x: 0,
            y: 0,
            width: width,
            height: max(scrollView.contentView.bounds.height, fittingSize.height)
        )
        scrollView.documentView = hostingView
    }

    final class Coordinator {
        var hostingView: NSHostingView<AnyView>?
        var onMetricsChange: (ScrollMetrics) -> Void
        var onReachTop: (() -> Void)?

        private var observer: NSObjectProtocol?
        private weak var observedScrollView: NSScrollView?
        private var didSetInitialOffset = false
        private var lastScrollToBottomRequest = 0
        private var lastScrollToFractionRequest = 0
        private var lastContentPrependRequest = 0
        private var pendingScrollToBottom = false
        private var pendingFraction: CGFloat?
        private var prependBaseHeight: CGFloat?
        private var isScrolling = false
        private var scrollEndTask: DispatchWorkItem?
        private var lastPublishedMetrics = ScrollMetrics()

        init(onMetricsChange: @escaping (ScrollMetrics) -> Void, onReachTop: (() -> Void)?) {
            self.onMetricsChange = onMetricsChange
            self.onReachTop = onReachTop
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func observe(_ scrollView: NSScrollView) {
            guard observedScrollView !== scrollView else { return }
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
            observedScrollView = scrollView
            observer = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                guard let self, let scrollView else { return }
                self.isScrolling = true
                if scrollView.contentView.bounds.origin.y <= 24 {
                    self.onReachTop?()
                }
                self.publishMetrics(for: scrollView)
                self.scheduleScrollEnd()
            }
        }

        func updateInputs(
            scrollToBottomRequest: Int,
            scrollToFractionRequest: Int,
            scrollToFraction: CGFloat,
            contentPrependRequest: Int,
            in scrollView: NSScrollView
        ) {
            if contentPrependRequest != lastContentPrependRequest {
                prependBaseHeight = contentHeight(in: scrollView)
                lastContentPrependRequest = contentPrependRequest
            }
            if scrollToFractionRequest != lastScrollToFractionRequest {
                pendingFraction = min(max(scrollToFraction, 0), 1)
                lastScrollToFractionRequest = scrollToFractionRequest
            }
            if scrollToBottomRequest != lastScrollToBottomRequest {
                pendingScrollToBottom = true
                lastScrollToBottomRequest = scrollToBottomRequest
            }
        }

        func applyPendingScroll(in scrollView: NSScrollView) {
            let maxOffset = max(contentHeight(in: scrollView) - scrollView.contentView.bounds.height, 0)

            if let base = prependBaseHeight {
                let delta = contentHeight(in: scrollView) - base
                if delta > 0 {
                    setOffset(scrollView.contentView.bounds.origin.y + delta, in: scrollView)
                }
                prependBaseHeight = nil
            } else if !didSetInitialOffset, contentHeight(in: scrollView) > 0, scrollView.contentView.bounds.height > 0 {
                setOffset(maxOffset, in: scrollView)
                didSetInitialOffset = true
            }

            if let fraction = pendingFraction {
                setOffset(fraction * maxOffset, in: scrollView)
                pendingFraction = nil
                markScrolling()
            }

            if pendingScrollToBottom {
                setOffset(maxOffset, in: scrollView)
                pendingScrollToBottom = false
                markScrolling()
            }

            publishMetrics(for: scrollView)
        }

        private func setOffset(_ y: CGFloat, in scrollView: NSScrollView) {
            let maxOffset = max(contentHeight(in: scrollView) - scrollView.contentView.bounds.height, 0)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(y, 0), maxOffset)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        private func contentHeight(in scrollView: NSScrollView) -> CGFloat {
            scrollView.documentView?.frame.height ?? 0
        }

        private func publishMetrics(for scrollView: NSScrollView) {
            let contentHeight = contentHeight(in: scrollView)
            let viewportHeight = scrollView.contentView.bounds.height
            let maxOffset = max(contentHeight - viewportHeight, 0)
            let y = min(max(scrollView.contentView.bounds.origin.y, 0), maxOffset)
            let next = ScrollMetrics(
                scrolledUp: y < maxOffset - 2,
                fraction: maxOffset > 0 ? y / maxOffset : 0,
                visible: contentHeight > 0 ? min(1, viewportHeight / contentHeight) : 1,
                isScrollable: maxOffset > 1,
                isScrolling: isScrolling
            )
            guard next != lastPublishedMetrics else { return }
            lastPublishedMetrics = next
            onMetricsChange(next)
        }

        private func markScrolling() {
            isScrolling = true
            scrollEndTask?.cancel()
            scheduleScrollEnd(after: 0.55)
        }

        private func scheduleScrollEnd(after delay: TimeInterval = 0.25) {
            scrollEndTask?.cancel()
            let task = DispatchWorkItem { [weak self] in
                self?.isScrolling = false
            }
            scrollEndTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
        }
    }
}

#endif


extension EnvironmentValues {
    @Entry var isDraggingMessageList = false
}

struct ManualMessageScrollView<Content: View>: View {
    #if os(iOS)
    @Environment(\.chatInkTouch) private var inkTouch
    @State private var ignoredCardDragStart: CGPoint?
    #endif
    @State private var rewriteOffsetFloor: CGFloat = 0
    let retainingRewriteAnchor: Bool
    @State private var scrollOffset: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var didSetInitialOffset = false
    @State private var isScrolling = false
    @State private var scrollEndTask: DispatchWorkItem?
    @State private var isUserInteracting = false
    @State private var userInteractionEndTask: DispatchWorkItem?
    @State private var isDraggingScroll = false
    @State private var scrollDragStart: CGFloat = 0
    @State private var pendingScrollToBottom = false
    @State private var pendingScrollToBottomAfterLayout = false
    @State private var pendingResetToBottomAfterNextLayout = false
    // 「重置到底部」请求发出后的那一拍：显示层直接钉在当次 maxOffset 上
    // （替代原来往 scrollOffset 里塞 .greatestFiniteMagnitude 哨兵、靠显示层夹取压回底部的写法）
    @State private var pinBottomUntilNextLayout = false
    // viewport 高度的实时镜像：几处 DispatchQueue.main.async 里要算贴底值，
    // 而 body 捕获的 viewportHeight 是常量，async 执行前 viewport 变大就偏小了
    @State private var latestViewportHeight: CGFloat = 0
    // 裁剪框专用的 viewport 高度：手机端键盘弹起时 viewport 一帧就矮下去，
    // 裁剪跟着一帧收会把气泡/头像下半截当场切掉，而键盘本体和系统材质还在 0.25s 补间里，
    // 空窗期那道切口就露在外面。这份镜像带 0.25s 收敛，纯视觉，滚动数学一概不用它。
    @State private var clipViewportHeight: CGFloat = 0
    @State private var prependBaseHeight: CGFloat? = nil
    @State private var lastHandledContentPrependRequest = 0
    #if os(iOS)
    // iPad 分屏 / Stage Manager 这类 regular 布局会连续改 viewport，
    // 每帧重设补位动画会跟手滞后 —— 那边直接赋值，维持改前的瞬时跟随
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    let scrollToBottomRequest: Int
    let scrollToBottomAfterLayoutRequest: Int
    let resetToBottomAfterNextLayoutRequest: Int
    let scrollToFractionRequest: Int
    let scrollToFraction: CGFloat
    let contentPrependRequest: Int
    let onMetricsChange: (ScrollMetrics) -> Void
    var onReachTop: (() -> Void)? = nil
    let content: Content

    init(
        retainingRewriteAnchor: Bool = false,
        scrollToBottomRequest: Int = 0,
        scrollToBottomAfterLayoutRequest: Int = 0,
        resetToBottomAfterNextLayoutRequest: Int = 0,
        scrollToFractionRequest: Int = 0,
        scrollToFraction: CGFloat = 1,
        contentPrependRequest: Int = 0,
        onMetricsChange: @escaping (ScrollMetrics) -> Void = { _ in },
        onReachTop: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.retainingRewriteAnchor = retainingRewriteAnchor
        self.scrollToBottomRequest = scrollToBottomRequest
        self.scrollToBottomAfterLayoutRequest = scrollToBottomAfterLayoutRequest
        self.resetToBottomAfterNextLayoutRequest = resetToBottomAfterNextLayoutRequest
        self.scrollToFractionRequest = scrollToFractionRequest
        self.scrollToFraction = scrollToFraction
        self.contentPrependRequest = contentPrependRequest
        self.onMetricsChange = onMetricsChange
        self.onReachTop = onReachTop
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            let edgeBleed: CGFloat = 14
            let viewportHeight = proxy.size.height
            // 只喂给下面那道 .frame + .clipped + .mask；首帧镜像还是 0 就退回真实值，别把内容裁没了
            let clipViewport = clipViewportHeight > 0 ? clipViewportHeight : viewportHeight
            let maxOffset = max(contentHeight - viewportHeight, retainingRewriteAnchor ? scrollOffset : rewriteOffsetFloor, 0)
            // 真正画上去的位移：手机端不夹上界，viewport 变高的那一帧内容保持原位，
            // 由下面 onChange(viewportHeight) 的收敛动画平滑补位；钉底期间取当次 maxOffset
            let displayOffset = pinBottomUntilNextLayout ? maxOffset : visibleOffset(for: scrollOffset, maxOffset: maxOffset)
            // 指标 / 边缘渐隐仍按合法区间算，越界的那一小段不往外报
            let clampedOffset = min(displayOffset, maxOffset)
            let metrics = ScrollMetrics(
                scrolledUp: clampedOffset < maxOffset - 2,
                fraction: maxOffset > 0 ? clampedOffset / maxOffset : 0,
                visible: contentHeight > 0 ? min(1, viewportHeight / contentHeight) : 1,
                isScrollable: maxOffset > 1,
                isScrolling: isScrolling,
                isUserInteracting: isUserInteracting
            )

            ZStack(alignment: .trailing) {
                ZStack(alignment: .topLeading) {
                    content
                        #if os(iOS)
                        .environment(\.isDraggingMessageList, isDraggingScroll)
                        #endif
                        .frame(width: proxy.size.width, alignment: .top)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                        .background {
                            GeometryReader { contentProxy in
                                Color.clear.preference(
                                    key: MessageContentHeightKey.self,
                                    value: contentProxy.size.height
                                )
                            }
                        }
                        .offset(y: -displayOffset)
                }
                .offset(y: -edgeBleed)
                .frame(width: proxy.size.width, height: clipViewport + edgeBleed * 2, alignment: .topLeading)
                .clipped()
                .mask {
                    EdgeFadeMask(
                        fadesTop: metrics.isScrollable && clampedOffset > 1,
                        fadesBottom: metrics.isScrollable && clampedOffset < maxOffset - 1
                    )
                }
                .onPreferenceChange(MessageContentHeightKey.self) { height in
                    if contentPrependRequest != lastHandledContentPrependRequest {
                        prependBaseHeight = contentHeight
                        lastHandledContentPrependRequest = contentPrependRequest
                    }
                    if retainingRewriteAnchor { rewriteOffsetFloor = scrollOffset }
                    if height - viewportHeight >= rewriteOffsetFloor { rewriteOffsetFloor = 0 }
                    contentHeight = height
                    let nextMaxOffset = max(height - viewportHeight, rewriteOffsetFloor, 0)
                    if let base = prependBaseHeight {
                        let delta = height - base
                        if delta > 0 {
                            // 顶部补内容后视觉位置不动；夹一道上界，别让补偿值越过新的可滚区间
                            // （原来靠显示层夹取兜底，现在显示层不夹上界了）
                            scrollOffset = min(max(scrollOffset + delta, 0), nextMaxOffset)
                            scrollDragStart += delta
                        }
                        prependBaseHeight = nil
                    } else if pendingResetToBottomAfterNextLayout, height > 0, viewportHeight > 0 {
                        scrollOffset = nextMaxOffset
                        pendingResetToBottomAfterNextLayout = false
                        didSetInitialOffset = true
                    } else if pendingScrollToBottom || pendingScrollToBottomAfterLayout {
                        scrollOffset = nextMaxOffset
                        pendingScrollToBottom = false
                        pendingScrollToBottomAfterLayout = false
                    } else if !didSetInitialOffset, height > 0, viewportHeight > 0 {
                        scrollOffset = nextMaxOffset
                        didSetInitialOffset = true
                    } else {
                        scrollOffset = min(max(scrollOffset, 0), nextMaxOffset)
                    }
                }
                .background {
                    #if canImport(AppKit)
                    ScrollWheelMonitor { deltaY in
                        guard maxOffset > 0 else { return }
                        if !retainingRewriteAnchor { rewriteOffsetFloor = 0 }
                        beginUserScrollInteraction(clearAfter: 0.55)
                        scrollOffset = min(max(scrollOffset - deltaY * 2.2, 0), maxOffset)
                        if scrollOffset <= viewportHeight * 3 { onReachTop?() }
                        isScrolling = true
                        scrollEndTask?.cancel()
                        let task = DispatchWorkItem {
                            isScrolling = false
                        }
                        scrollEndTask = task
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: task)
                    }
                    #else
                    Color.clear
                    #endif
                }
                #if os(iOS)
                // 手机：拖动滚动只挂在内容区（不含右侧滚动条），避免和滚动条拖拽抢着写 scrollOffset
                .contentShape(Rectangle())
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            if inkTouch?.owner != nil || inkTouch?.isTouchingControl == true || ignoredCardDragStart == value.startLocation {
                                ignoredCardDragStart = value.startLocation
                                isDraggingScroll = false
                                return
                            }
                            guard !MessageTextSelectionActivity.isAdjustingSelection else {
                                isDraggingScroll = false
                                return
                            }
                            guard maxOffset > 0 else { return }
                            if !isDraggingScroll {
                                // 只认纵向明显的拖动；横向/斜向不滚（让给右拖唤侧栏）
                                guard abs(value.translation.height) > abs(value.translation.width) * 1.5 else { return }
                                isDraggingScroll = true
                                scrollDragStart = scrollOffset
                            }
                            beginUserScrollInteraction()
                            scrollOffset = min(max(scrollDragStart - value.translation.height, 0), maxOffset)
                            if scrollOffset <= viewportHeight * 3 { onReachTop?() }
                            isScrolling = true
                        }
                        .onEnded { value in
                            let consumedByCard = ignoredCardDragStart == value.startLocation || inkTouch?.owner != nil || inkTouch?.isTouchingControl == true
                            ignoredCardDragStart = nil
                            guard !consumedByCard, !MessageTextSelectionActivity.isAdjustingSelection else {
                                isDraggingScroll = false
                                return
                            }
                            let wasScrolling = isDraggingScroll
                            isDraggingScroll = false
                            // 只有真正纵向滚动过才做惯性，否则横向手势会拿过期起点把内容甩到顶
                            guard wasScrolling, maxOffset > 0 else { return }
                            let predicted = scrollDragStart - value.predictedEndTranslation.height
                            withAnimation(.easeOut(duration: 0.32)) {
                                scrollOffset = min(max(predicted, 0), maxOffset)
                            }
                            beginUserScrollInteraction(clearAfter: 0.4)
                            isScrolling = true
                            scrollEndTask?.cancel()
                            let task = DispatchWorkItem { isScrolling = false }
                            scrollEndTask = task
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: task)
                        }
                )
                #endif

                CustomMessageScrollbar(metrics: metrics) { fraction in
                    guard maxOffset > 0 else { return }
                    beginUserScrollInteraction(clearAfter: 0.65)
                    scrollOffset = min(max(fraction, 0), 1) * maxOffset
                    isScrolling = true
                    scrollEndTask?.cancel()
                    let task = DispatchWorkItem {
                        isScrolling = false
                    }
                    scrollEndTask = task
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: task)
                }
                #if os(iOS)
            // 手机：滚动条往屏内挪一点，不贴右屏边（桌面那份负值会顶出竖屏边缘）
            .padding(.trailing, 5)
            #else
            .padding(.trailing, -9)
            #endif
            }
            .onAppear {
                latestViewportHeight = viewportHeight   // 首帧就把镜像喂上，缩短它还是 0 的窗口期
                clipViewportHeight = viewportHeight     // 裁剪框同样首帧对齐真实值，之后只在 onChange 里维护
                onMetricsChange(metrics)
            }
            .onChange(of: metrics) { _, newMetrics in
                onMetricsChange(newMetrics)
            }
            .onChange(of: clampedOffset) { _, newOffset in
                guard metrics.isScrollable, metrics.scrolledUp, newOffset <= viewportHeight * 3 else { return }
                onReachTop?()
            }
            .onChange(of: contentHeight) { _, _ in
                guard metrics.isScrollable, metrics.scrolledUp, clampedOffset <= viewportHeight * 3 else { return }
                onReachTop?()
            }
            .onChange(of: viewportHeight) { _, newViewport in
                // 镜像两端都更新：下面几处 async 要拿它算当下的贴底值
                latestViewportHeight = newViewport
                // 裁剪框走自己的节奏：变矮（键盘弹起方向）在手机上补一段 0.25s 收敛，
                // 让切口跟着键盘曲线一起下来，而不是抢在材质盖上来之前就把气泡切掉；
                // 变高（收键盘方向）一律直接赋值，裁剪框立刻扩开，给内容的补位动画让路。
                // 桌面这两条路都是直接赋值，裁剪高度恒等于 viewportHeight，行为无差别。
                // 幅度门槛：只有键盘弹起那种一次性大跳变才值得补动画。200 这个值的依据：
                // 输入栏自身的所有变化都在它之下——换行 +19/行、编辑 tag +49、附件条 +74、
                // 双行附件 +148、粘贴长文撑满输入框 +171；而键盘最矮的机型（SE 类）也有 ~260。
                // 落在门槛之下的一律直接赋值走老路，避免裁剪框拖后落位、内容从负 padding
                // 的左侧沟探进输入栏那一行。
                if clipViewportHeight > 0, clipViewportHeight - newViewport > 200 {
                    #if os(iOS)
                    if horizontalSizeClass == .regular {
                        // iPad 分屏 / Stage Manager 连续改 viewport：每帧重设动画会跟手滞后，直接赋值
                        clipViewportHeight = newViewport
                    } else {
                        withAnimation(.easeOut(duration: 0.25)) { clipViewportHeight = newViewport }
                    }
                    #else
                    clipViewportHeight = newViewport
                    #endif
                } else {
                    clipViewportHeight = newViewport
                }
                #if os(iOS)
                // 收键盘后 viewport 变高，scrollOffset 会停在越界的旧值上：显示层不再夹上界，
                // 这里把它收回合法区间，补位动画贴近键盘曲线。
                // scrollOffset 没越界就不动它 —— 键盘弹起（viewport 变矮）和用户没贴底时收键盘都不受影响。
                // 桌面一律不收敛：那边显示层仍夹上界，越界旧值要原样留着，
                // 窗口拉高再缩回才能回到底部（收敛掉就变成停在中途）。
                guard !isDraggingScroll, contentHeight > 0, newViewport > 0 else { return }
                let nextMaxOffset = max(contentHeight - newViewport, 0)
                guard scrollOffset > nextMaxOffset else { return }
                if horizontalSizeClass == .regular {
                    // iPad 分屏 / Stage Manager 连续改 viewport：每帧重设动画会跟手滞后，直接赋值
                    scrollOffset = nextMaxOffset
                } else {
                    withAnimation(.easeOut(duration: 0.25)) { scrollOffset = nextMaxOffset }
                }
                #endif
            }
            .onChange(of: scrollToFractionRequest) { _, _ in
                guard maxOffset > 0 else { return }
                let target = min(max(scrollToFraction, 0), 1) * maxOffset
                withAnimation(.easeOut(duration: 0.3)) { scrollOffset = target }
                isScrolling = true
                scrollEndTask?.cancel()
                let task = DispatchWorkItem { isScrolling = false }
                scrollEndTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: task)
            }
            .onChange(of: contentPrependRequest) { _, _ in
                // 记下当前高度，等 onPreferenceChange 检测到增量后补偿 offset
                prependBaseHeight = contentHeight
                lastHandledContentPrependRequest = contentPrependRequest
            }
            .onChange(of: scrollToBottomRequest) { _, _ in
                pendingScrollToBottom = true
                guard maxOffset > 0 else { return }
                withAnimation(.easeOut(duration: 0.24)) {
                    scrollOffset = maxOffset
                }
                pendingScrollToBottom = false
                isScrolling = true
                scrollEndTask?.cancel()
                let task = DispatchWorkItem {
                    isScrolling = false
                }
                scrollEndTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: task)
            }
            .onChange(of: scrollToBottomAfterLayoutRequest) { _, _ in
                pendingScrollToBottomAfterLayout = true
                DispatchQueue.main.async {
                    let nextMaxOffset = max(contentHeight - asyncViewportHeight(fallback: viewportHeight), 0)
                    scrollOffset = nextMaxOffset
                    pendingScrollToBottomAfterLayout = false
                }
            }
            .onChange(of: resetToBottomAfterNextLayoutRequest) { _, _ in
                prependBaseHeight = nil
                pendingScrollToBottomAfterLayout = false
                pendingResetToBottomAfterNextLayout = true
                didSetInitialOffset = false
                // 这一拍显式钉底：内容高度中途怎么变，显示都取当次 maxOffset
                // （等价于原来的 .greatestFiniteMagnitude 哨兵 + 显示层夹取，但 scrollOffset 不再越界）
                pinBottomUntilNextLayout = true
                scrollOffset = max(contentHeight - viewportHeight, 0)
                DispatchQueue.main.async {
                    let nextMaxOffset = max(contentHeight - asyncViewportHeight(fallback: viewportHeight), 0)
                    scrollOffset = nextMaxOffset
                    pinBottomUntilNextLayout = false
                }
            }
        }
    }

    // async 里该用的 viewport：优先取实时镜像；首帧前镜像还是 0 就退回 body 捕获值
    private func asyncViewportHeight(fallback: CGFloat) -> CGFloat {
        latestViewportHeight > 0 ? latestViewportHeight : fallback
    }

    private func beginUserScrollInteraction(clearAfter delay: TimeInterval? = nil) {
        isUserInteracting = true
        userInteractionEndTask?.cancel()
        guard let delay else { return }
        let task = DispatchWorkItem {
            isUserInteracting = false
        }
        userInteractionEndTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    // 手机端只留下界：viewport 变高的那一帧不把内容夹到终点（瞬移的根），
    // 越界部分交给 onChange(viewportHeight) 用动画收回。
    // 桌面端保持原来的上下界夹取，窗口 resize 时列表跟随一帧到位。
    private func visibleOffset(for offset: CGFloat, maxOffset: CGFloat) -> CGFloat {
        #if os(iOS)
        return max(offset, 0)
        #else
        return min(max(offset, 0), maxOffset)
        #endif
    }
}

#if canImport(AppKit)
struct ScrollWheelMonitor: NSViewRepresentable {
    var onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollWheelMonitorView {
        let view = ScrollWheelMonitorView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: ScrollWheelMonitorView, context: Context) {
        nsView.onScroll = onScroll
    }
}

final class ScrollWheelMonitorView: NSView {
    var onScroll: (CGFloat) -> Void = { _ in }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeMonitor()
        } else {
            installMonitor()
        }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.window, event.window === window else {
                return event
            }

            let point = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(point) else {
                return event
            }
            if let hitView = window.contentView?.hitTest(event.locationInWindow),
               hitView.hasAncestor(ofType: NSScrollView.self) {
                return event
            }

            self.onScroll(event.scrollingDeltaY)
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

private extension NSView {
    func hasAncestor<T: NSView>(ofType type: T.Type) -> Bool {
        var current: NSView? = self
        while let view = current {
            if view is T {
                return true
            }
            current = view.superview
        }
        return false
    }
}
#endif

struct CustomMessageScrollbar: View {
    let metrics: ScrollMetrics
    var onDragFraction: ((CGFloat) -> Void)? = nil
    // 跟手拖动：记下按下瞬间 thumb 的顶部位置，之后按手指位移相对移动（不再点哪跳哪）
    @State private var dragStartThumbTop: CGFloat? = nil

    var body: some View {
        GeometryReader { proxy in
            let bottomInset: CGFloat = 28
            let trackHeight = max(0, proxy.size.height - bottomInset)
            let thumbHeight = max(42, trackHeight * metrics.visible)
            let travel = max(0, trackHeight - thumbHeight)
            let opacity = metrics.isScrollable ? (metrics.isScrolling ? 0.72 : 0.28) : 0

            // 命中区填满整条（宽 22），但视觉细条仍贴右、宽度不变 → 好按又不丑
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.52),
                                Theme.scrollbarThumb.opacity(0.36)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(Capsule().stroke(.white.opacity(0.34), lineWidth: 0.5))
                    .frame(width: 6, height: thumbHeight)
                    .offset(y: travel * metrics.fraction)
                    .opacity(opacity)
                    .animation(.easeOut(duration: 0.18), value: metrics)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard travel > 0 else { return }
                        // 第一帧记下起点 thumb 位置，之后按位移相对挪动 → 跟手、不跳
                        let startTop = dragStartThumbTop ?? (travel * metrics.fraction)
                        if dragStartThumbTop == nil { dragStartThumbTop = startTop }
                        let newTop = min(max(startTop + value.translation.height, 0), travel)
                        onDragFraction?(newTop / travel)
                    }
                    .onEnded { _ in
                        dragStartThumbTop = nil
                    }
            )
        }
        .frame(width: 22)
        .allowsHitTesting(onDragFraction != nil)
    }
}

struct EdgeFadeMask: View {
    var fadesTop: Bool
    var fadesBottom: Bool
    var fadeLength: CGFloat = 18
    var topFadeLength: CGFloat? = nil   // 顶部单独的渐隐长度；nil 时和底部一样

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [
                    fadesTop ? .clear : .black,
                    .black
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: topFadeLength ?? fadeLength)

            Rectangle().fill(.black)

            LinearGradient(
                colors: [
                    .black,
                    fadesBottom ? .clear : .black
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: fadeLength)
        }
    }
}
