#if os(iOS) && canImport(ChatLayout)
import ChatLayout
import SwiftUI
import UIKit

@MainActor
struct ChatLayoutTimelineRow: Identifiable {
    let id: String
    let messageID: String?
    let content: AnyView
    var bottomHitTestPadding: CGFloat = 0

    init<Content: View>(id: String, messageID: String? = nil, @ViewBuilder content: () -> Content) {
        self.id = id
        self.messageID = messageID
        self.content = AnyView(content())
    }
}

/// ChatLayout bounds each SwiftUI row inside one collection cell. Floating
/// message actions extend 23 points into the existing 40-point inter-row gap,
/// so that part of the gap must belong to the preceding cell for UIKit to hit
/// the visible buttons. Moving the same amount out of `interItemSpacing` keeps
/// every following row origin and the total timeline height unchanged.
@MainActor
enum ChatLayoutTimelineSpacing {
    static let bottomHitTestPadding = MessageActionRole.user.visibleActionOffsetY

    static func compensatedInterItemSpacing(base: CGFloat) -> CGFloat {
        max(0, base - bottomHitTestPadding)
    }

    static func compensating(_ rows: [ChatLayoutTimelineRow]) -> [ChatLayoutTimelineRow] {
        guard rows.count > 1 else { return rows }
        return rows.enumerated().map { index, original in
            var row = original
            row.bottomHitTestPadding = index == rows.count - 1 ? 0 : bottomHitTestPadding
            return row
        }
    }
}

/// iOS-only message timeline backed by ChatLayout. Each stable row ID owns one
/// UIHostingController for as long as the row remains in the transcript. Cells
/// may be reused without recreating the SwiftUI bubble's local state.
@MainActor
struct ChatLayoutTimelineView: UIViewControllerRepresentable {
    let rows: [ChatLayoutTimelineRow]
    var rewriteTarget: String? = nil
    /// Commands reach the controller directly through `scrollModel.commandSink`;
    /// `update` also reads the latest one so a command issued before the
    /// controller existed, or in the same transaction as a rows change, is kept.
    let scrollModel: MessageTimelineScrollModel
    let sessionRevision: UInt64
    let historyPrefetchCompletionRevision: UInt64
    let onMetricsChange: (ScrollMetrics) -> Void
    let onFollowStateChange: (MessageTimelineFollowState) -> Void
    let onCommandHandled: (UInt64) -> Void
    let onCommandCancelled: (UInt64) -> Void
    let onHistoryPrefetchRequested: () -> Bool

    func makeUIViewController(context: Context) -> ChatLayoutTimelineController {
        let controller = ChatLayoutTimelineController()
        installCommandSink(on: controller)
        return controller
    }

    private func installCommandSink(on controller: ChatLayoutTimelineController) {
        scrollModel.commandSink = { [weak controller] command, sessionRevision in
            controller?.deliverCommand(command, sessionRevision: sessionRevision)
        }
    }

    func updateUIViewController(
        _ controller: ChatLayoutTimelineController,
        context: Context
    ) {
        installCommandSink(on: controller)
        controller.update(
            rows: rows,
            rewriteTarget: rewriteTarget,
            command: scrollModel.latestCommand,
            sessionRevision: sessionRevision,
            historyPrefetchCompletionRevision: historyPrefetchCompletionRevision,
            onMetricsChange: onMetricsChange,
            onFollowStateChange: onFollowStateChange,
            onCommandHandled: onCommandHandled,
            onCommandCancelled: onCommandCancelled,
            onHistoryPrefetchRequested: onHistoryPrefetchRequested
        )
    }
}

@MainActor
final class ChatLayoutTimelineController: UIViewController {
    private let chatLayout = CollectionViewChatLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: chatLayout)
    private lazy var dataSource = makeDataSource()
    private let hostStore = ChatLayoutRowHostStore()
    private let rowUpdateQueue = MessageTimelineLatestValueSerialQueue<[ChatLayoutTimelineRow]>()

    private var requestedRewriteTarget: String?
    private var appliedRewriteTarget: String?
    private var anchorBeforeRewrite: (original: String, index: Int, screenY: CGFloat)?
    private var rows: [ChatLayoutTimelineRow] = []
    private var rowsByID: [String: ChatLayoutTimelineRow] = [:]

    private var reducer = MessageTimelineReducer()
    private var geometryState = MessageTimelineGeometryState(
        isScrollable: false,
        isAwayFromBottom: false,
        isNearBottom: true,
        isNearHistoryThreshold: false,
        fadesTop: false,
        fadesBottom: false
    )
    private var thresholds = MessageTimelineThresholds(historyPrefetchViewportMultiplier: 1.5)
    private var lastMetrics: ScrollMetrics?
    private var lastPublishedFollowState: MessageTimelineFollowState?
    /// True while the apply being processed changes the row ID list
    /// (history prepend, insert, delete, initial load).
    private var applyChangesRowIDs = false
    /// True from the first row-ID-changing apply until the geometry report that
    /// follows the queue draining (and after a session reset). A
    /// not-scrollable to scrollable crossing observed while this is true was
    /// caused by an ID change (user message appended, history load), not by
    /// streaming growth.
    private var rowIDsChangedSinceGeometryReport = false
    private var lastReportedContentHeight: CGFloat = 0
    private var lastReportedContainerHeight: CGFloat = 0
    private var contentSizeObservation: NSKeyValueObservation?
    private var contentSizeReportScheduled = false

    /// Duration of the visual upward movement when a row grows while the list
    /// follows the bottom (see `animateFollowShift`).
    static let followGrowthAnimationDuration: CFTimeInterval = 0.12
    /// Latest laid-out content height reported by each hosted row's SwiftUI content.
    private var reportedContentHeights: [String: CGFloat] = [:]
    /// Rows whose reported height changed and still need to be compared with their cell.
    private var catchUpCandidateIDs: Set<String> = []
    private var catchUpFlushScheduled = false
    /// Stale rows found by `flushCatchUp`; consumed by the catch-up `applyRows` that follows,
    /// which re-measures only these cells.
    private var pendingCatchUpRowIDs: Set<String> = []
    /// True while the apply being processed is an internal catch-up (hosts keep their rootViews).
    private var applyIsCatchUp = false
    private var followAnimationEndsAt: CFTimeInterval = 0

    private var commandArbiter = MessageTimelineCommandArbiter()
    private var currentSessionRevision: UInt64?
    private var needsSessionReset = false
    private var historyPrefetchInFlight = false
    private var historyRequestRejected = false
    /// After a search jump lands, the target's top is kept at its landed place in
    /// the viewport while late layout changes (Markdown, measured rows) move it.
    private struct SearchHold {
        var rowID: String
        var topInViewport: CGFloat
        var deadline: CFTimeInterval
    }
    private var searchHold: SearchHold?
    private var searchHoldRepinScheduled = false
    /// Visible-target jump whose animation is running; converged in `scrollViewDidEndScrollingAnimation`.
    private var pendingAnimatedSearch: (rowID: String, position: UICollectionView.ScrollPosition)?
    static let searchHoldDuration: CFTimeInterval = 1.5
    private var lastHistoryPrefetchCompletionRevision: UInt64?

    private var onMetricsChange: (ScrollMetrics) -> Void = { _ in }
    private var onFollowStateChange: (MessageTimelineFollowState) -> Void = { _ in }
    private var onCommandHandled: (UInt64) -> Void = { _ in }
    private var onCommandCancelled: (UInt64) -> Void = { _ in }
    private var onHistoryPrefetchRequested: () -> Bool = { false }

    #if DEBUG
    var debugRowIDs: [String] { rows.map(\.id) }
    var debugHostedControllerCount: Int { hostStore.count }
    var debugIsApplyingRows: Bool { rowUpdateQueue.isApplying }
    /// Number of internal catch-up applies (hosted content grew outside an apply).
    private(set) var debugCatchUpApplyCount = 0
    /// Number of hosts whose rootView the most recent `applyRows` pass refreshed.
    private(set) var debugLastHostUpdateCount = 0
    /// Cumulative number of index paths passed to `chatLayout.reconfigureItems(at:)`.
    private(set) var debugReconfiguredItemCount = 0
    /// Row IDs of the most recent `reconfigureItems` call.
    private(set) var debugLastReconfiguredRowIDs: [String] = []
    var debugVisibleRowIDs: [String] {
        collectionView.indexPathsForVisibleItems.compactMap { dataSource.itemIdentifier(for: $0) }
    }
    func debugItemFrame(rowID: String) -> CGRect? {
        guard let indexPath = dataSource.indexPath(for: rowID) else { return nil }
        return collectionView.layoutAttributesForItem(at: indexPath)?.frame
    }
    var debugContentOffsetY: CGFloat { collectionView.contentOffset.y }
    var debugFollowsBottom: Bool { reducer.state.followsBottom }
    /// Drives a full user scroll session (begin drag, move, end drag without deceleration).
    func debugSimulateUserScroll(toOffsetY y: CGFloat) {
        scrollViewWillBeginDragging(collectionView)
        collectionView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        collectionView.layoutIfNeeded()
        scrollViewDidEndDragging(collectionView, willDecelerate: false)
    }
    /// Test hook: lets a delayed intrinsic-size change of hosted content reach the cell.
    /// Production keeps `.enabled`.
    func debugSetSelfSizingInvalidationIncludingConstraints() {
        if #available(iOS 16.0, *) {
            collectionView.selfSizingInvalidation = .enabledIncludingConstraints
        }
    }
    var debugMaxContentOffsetY: CGFloat {
        max(collectionView.contentSize.height - collectionView.bounds.height + collectionView.adjustedContentInset.bottom,
            -collectionView.adjustedContentInset.top)
    }
    // DIAGNOSTIC (DEBUG only, read-only except the force switch): used by the instrumented
    // reading-position tests.
    var debugCollectionView: UICollectionView { collectionView }
    var debugKeepOffsetFlag: Bool { chatLayout.keepContentOffsetAtBottomOnBatchUpdates }
    /// Emulates the old controller: `keepContentOffsetAtBottomOnBatchUpdates` is true permanently.
    var debugForceKeepContentOffsetAtBottom = false
    /// Called from `viewDidLayoutSubviews` and `scrollViewDidScroll`.
    var debugOnLayout: ((String) -> Void)?
    func debugIndexPath(rowID: String) -> IndexPath? { dataSource.indexPath(for: rowID) }
    // JUMP-DIAG (DEBUG only, active only with launch argument --jump-diag).
    static weak var diagActive: ChatLayoutTimelineController?
    fileprivate var diagBegin: JumpDiagSnapshot?
    fileprivate var diagBeginUptime: TimeInterval?
    fileprivate var diagLastLayoutBoundsH: CGFloat?
    fileprivate var diagLastLayoutInsetBottom: CGFloat?
    fileprivate var diagLastOffsetY: CGFloat?
    fileprivate var diagLastContentH: CGFloat?
    fileprivate var diagEvent = "init"
    fileprivate var diagFirstHeightRows = Set<String>()
    fileprivate var diagJumpPendingID: String?
    fileprivate let diagEstimateHeight: CGFloat = 96
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        debugOnLayout?("viewDidLayout")
        diagLayoutChanged()
    }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        chatLayout.settings.interItemSpacing = ChatLayoutTimelineSpacing.compensatedInterItemSpacing(
            base: MessageSpacing.betweenMessages
        )
        chatLayout.settings.interSectionSpacing = 0
        chatLayout.settings.additionalInsets = UIEdgeInsets(top: 14, left: 0, bottom: 14, right: 0)
        chatLayout.keepContentOffsetAtBottomOnBatchUpdates = true
        // Short conversations start at the top inset and grow downward.
        chatLayout.keepContentAtBottomOfVisibleArea = false
        chatLayout.processOnlyVisibleItemsOnAnimatedBatchUpdates = false
        chatLayout.delegate = self

        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.showsVerticalScrollIndicator = true
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.keyboardDismissMode = .interactive
        collectionView.decelerationRate = .normal
        collectionView.isPrefetchingEnabled = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.automaticallyAdjustsScrollIndicatorInsets = false
        collectionView.verticalScrollIndicatorInsets.right = 5
        collectionView.delegate = self
        hostStore.onContentHeightChange = { [weak self] rowID, height in
            self?.hostedContentHeightChanged(rowID: rowID, height: height)
        }
        collectionView.register(ChatLayoutHostingCell.self, forCellWithReuseIdentifier: ChatLayoutHostingCell.reuseIdentifier)
        if #available(iOS 16.0, *) {
            collectionView.selfSizingInvalidation = .enabled
            chatLayout.supportSelfSizingInvalidation = true
        }

        // Delayed self-sizing (Markdown) changes the content height outside any
        // apply and, with compensation off, without any scroll callback. Observe
        // it so a crossing of the viewport height is noticed.
        contentSizeObservation = collectionView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                #if DEBUG
                self?.diagContentSizeChanged()
                #endif
                self?.scheduleSearchHoldRepin()
                self?.scheduleContentSizeReport()
            }
        }

        #if DEBUG
        diagActivate()
        #endif
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    func update(
        rows: [ChatLayoutTimelineRow],
        rewriteTarget: String? = nil,
        command: MessageTimelineCommand?,
        sessionRevision: UInt64,
        historyPrefetchCompletionRevision: UInt64,
        onMetricsChange: @escaping (ScrollMetrics) -> Void,
        onFollowStateChange: @escaping (MessageTimelineFollowState) -> Void,
        onCommandHandled: @escaping (UInt64) -> Void,
        onCommandCancelled: @escaping (UInt64) -> Void,
        onHistoryPrefetchRequested: @escaping () -> Bool
    ) {
        self.onMetricsChange = onMetricsChange
        self.onFollowStateChange = onFollowStateChange
        self.onCommandHandled = onCommandHandled
        self.onCommandCancelled = onCommandCancelled
        self.onHistoryPrefetchRequested = onHistoryPrefetchRequested
        commandArbiter.register(command, sessionRevision: sessionRevision)

        if currentSessionRevision != sessionRevision {
            requestedRewriteTarget = nil
            appliedRewriteTarget = nil
            anchorBeforeRewrite = nil
            collectionView.contentInset.bottom = 0
            currentSessionRevision = sessionRevision
            needsSessionReset = true
            endSearchHold()
            historyPrefetchInFlight = false
            historyRequestRejected = false
            #if DEBUG
            diagEvent = "update-session-reset"
            #endif
            reducer.resetToBottom()
            rowIDsChangedSinceGeometryReport = true
            syncBottomCompensation()
            hostStore.removeAll()
            reportedContentHeights.removeAll()
            catchUpCandidateIDs.removeAll()
            #if DEBUG
            diagFirstHeightRows.removeAll()
            #endif
        }

        if lastHistoryPrefetchCompletionRevision == nil {
            lastHistoryPrefetchCompletionRevision = historyPrefetchCompletionRevision
        } else if lastHistoryPrefetchCompletionRevision != historyPrefetchCompletionRevision {
            lastHistoryPrefetchCompletionRevision = historyPrefetchCompletionRevision
            historyPrefetchInFlight = false
        }

        requestedRewriteTarget = rewriteTarget
        enqueue(rows)
    }

    /// Direct command path: no SwiftUI body pass. While rows are applying,
    /// `finishApplyingRows()` resolves the registered command afterwards.
    /// A command issued under a session revision this controller has not seen
    /// yet stays registered for the `update` that carries that revision.
    func deliverCommand(_ command: MessageTimelineCommand, sessionRevision: UInt64) {
        commandArbiter.register(command, sessionRevision: sessionRevision)
        guard sessionRevision == currentSessionRevision,
              !rowUpdateQueue.isApplying else { return }
        handleLatestCommand()
    }

    private func enqueue(_ newRows: [ChatLayoutTimelineRow]) {
        let compensatedRows = ChatLayoutTimelineSpacing.compensating(newRows)
        guard let nextRows = rowUpdateQueue.enqueue(compensatedRows) else { return }
        applyRows(nextRows)
    }

    private func applyRows(_ nextRows: [ChatLayoutTimelineRow], isCatchUp: Bool = false) {
        applyIsCatchUp = isCatchUp
        let catchUpRowIDs = pendingCatchUpRowIDs
        pendingCatchUpRowIDs = []
        let oldIDs = rows.map(\.id)
        let newIDs = nextRows.map(\.id)
        #if DEBUG
        diagEvent = "applyRows"
        diagApplyBegin(sameID: oldIDs == newIDs, rowCount: newIDs.count, oldIDs: oldIDs, newIDs: newIDs, isCatchUp: isCatchUp)
        #endif
        let folding = requestedRewriteTarget != nil && requestedRewriteTarget != appliedRewriteTarget
        let expanding = requestedRewriteTarget == nil && appliedRewriteTarget != nil
            && nextRows.contains { $0.messageID == appliedRewriteTarget }
        if requestedRewriteTarget == nil, appliedRewriteTarget != nil, !expanding {
            anchorBeforeRewrite = nil
            endSearchHold()
        }
        if folding, let target = requestedRewriteTarget,
           let index = rows.firstIndex(where: { $0.messageID == target }),
           let attributes = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0)) {
            let screenY = attributes.frame.minY - collectionView.contentOffset.y
            anchorBeforeRewrite = (target, index, screenY)
            endSearchHold()
            animateFold(startingAt: index)
        }
        appliedRewriteTarget = requestedRewriteTarget
        rows = nextRows
        rowsByID = Dictionary(uniqueKeysWithValues: nextRows.map { ($0.id, $0) })
        // Only hosts of currently visible rows are refreshed. Every path that
        // puts a row on screen (prefetching is off) goes through the cell
        // provider, which calls `hostStore.controller(for:parent:)` and sets a
        // fresh rootView, so off-screen hosts catch up when they come back.
        // The visible IDs come from the data source's current (pre-apply) snapshot.
        let visibleIDs = Set(collectionView.indexPathsForVisibleItems.compactMap { dataSource.itemIdentifier(for: $0) })
        // A catch-up apply only re-measures cells; the hosts already hold the current rootView.
        let updatedHostCount = isCatchUp ? 0 : hostStore.updateExisting(with: rowsByID, onlyIDs: visibleIDs)
        #if DEBUG
        debugLastHostUpdateCount = updatedHostCount
        #endif
        hostStore.prune(keeping: Set(newIDs))
        let liveIDs = Set(newIDs)
        reportedContentHeights = reportedContentHeights.filter { liveIDs.contains($0.key) }
        catchUpCandidateIDs.formIntersection(liveIDs)

        // ChatLayout keeps the distance to the bottom constant while rows resize.
        // That is only wanted while the user follows the bottom, or while the ID
        // list changes (history prepend). See `syncBottomCompensation()`.
        let isSameIDApply = oldIDs == newIDs
        applyChangesRowIDs = !isSameIDApply
        if !isSameIDApply { rowIDsChangedSinceGeometryReport = true }
        syncBottomCompensation()

        if isSameIDApply {
            // Same IDs: bottomHitTestPadding is position-based, so it cannot
            // change. A regular same-ID apply only refreshed the visible hosts'
            // rootViews above; no cell is reconfigured. A host whose content height
            // changed reports it (`hostedContentHeightChanged`) once it lays out
            // while this apply is in flight, and `finishApplyingRows` hands such
            // rows to a catch-up apply. That catch-up apply is the only one that
            // reconfigures cells, and only the stale rows (`catchUpRowIDs`).
            let offsetBefore = collectionView.contentOffset.y
            if isCatchUp {
                reconfigureVisibleRows(onlyIDs: catchUpRowIDs) { [weak self] in
                    self?.animateFollowShift(offsetBefore: offsetBefore)
                    self?.finishApplyingRows()
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    // Lets the hosts lay out so their height reports arrive while the
                    // apply is still in flight and are drained by `finishApplyingRows`.
                    self?.collectionView.layoutIfNeeded()
                    self?.animateFollowShift(offsetBefore: offsetBefore)
                    self?.finishApplyingRows()
                }
            }
            return
        }

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(newIDs, toSection: 0)

        let completion = { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                collectionView.layoutIfNeeded()
                if let anchor = anchorBeforeRewrite, folding || expanding {
                    let targetIndex = expanding ? nextRows.firstIndex { $0.messageID == anchor.original } : anchor.index
                    if let index = targetIndex, nextRows.indices.contains(index),
                       let attr = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0)) {
                        let y = max(-collectionView.adjustedContentInset.top, attr.frame.minY - anchor.screenY)
                        collectionView.contentInset.bottom = max(0, y + collectionView.bounds.height - collectionView.contentSize.height)
                        searchHold = SearchHold(rowID: nextRows[index].id,
                                                topInViewport: anchor.screenY - collectionView.adjustedContentInset.top,
                                                deadline: folding ? .infinity : CACurrentMediaTime() + Self.searchHoldDuration)
                        collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: y), animated: false)
                        if expanding { animateRestoredRows(startingAt: index) }
                    }
                }
                if appliedRewriteTarget == nil { anchorBeforeRewrite = nil }
                finishApplyingRows()
            }
        }

        if oldIDs.isEmpty {
            dataSource.applySnapshotUsingReloadData(snapshot, completion: completion)
        } else {
            UIView.performWithoutAnimation {
                dataSource.apply(snapshot, animatingDifferences: false, completion: completion)
            }
        }
    }

    // Snapshot only visible cells. Off-screen history never needs to be hosted for a fold.
    private func animateFold(startingAt index: Int) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let cells = collectionView.indexPathsForVisibleItems.filter { $0.item >= index }.compactMap { collectionView.cellForItem(at: $0) }
        guard let top = cells.map({ $0.convert($0.bounds, to: view).minY }).min() else { return }
        let region = CGRect(x: 0, y: max(0, top), width: view.bounds.width, height: max(0, view.bounds.height - max(0, top)))
        guard !region.isEmpty, let ghost = view.resizableSnapshotView(from: region, afterScreenUpdates: true, withCapInsets: .zero) else { return }
        ghost.isUserInteractionEnabled = false
        ghost.frame = region
        view.addSubview(ghost)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            ghost.center.y = region.minY + 0.06 * region.height
            ghost.transform = CGAffineTransform(scaleX: 1, y: 0.12)
            ghost.alpha = 0
        } completion: { _ in ghost.removeFromSuperview() }
    }

    private func animateRestoredRows(startingAt index: Int) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let cells = collectionView.indexPathsForVisibleItems.filter { $0.item >= index }.compactMap { collectionView.cellForItem(at: $0) }
        guard let top = cells.map({ $0.frame.minY }).min() else { return }
        for cell in cells {
            let distance = cell.center.y - top
            cell.contentView.transform = CGAffineTransform(translationX: 0, y: -0.75 * distance).scaledBy(x: 1, y: 0.25)
            cell.contentView.alpha = 0
        }
        UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            for cell in cells { cell.contentView.transform = .identity; cell.contentView.alpha = 1 }
        }
    }

    private func finishApplyingRows() {
        #if DEBUG
        diagEvent = "finishApplyingRows"
        diagApplyEnd()
        #endif
        if let nextRows = rowUpdateQueue.finishCurrent() {
            applyRows(nextRows)
            return
        }
        applyChangesRowIDs = false
        applyIsCatchUp = false
        syncBottomCompensation()
        reportGeometry()
        rowIDsChangedSinceGeometryReport = false
        // A height change that landed during the apply was not acted on; re-check it now.
        if !catchUpCandidateIDs.isEmpty { scheduleCatchUpFlush() }
        if needsSessionReset {
            needsSessionReset = false
            scrollToBottom(animated: false)
        }
        handleLatestCommand()
        requestRearmedHistoryIfEligible()
        scheduleSearchHoldRepin()
    }

    /// Re-measures visible cells. With `onlyIDs` non-nil only the visible cells of those
    /// rows are reconfigured; otherwise every visible cell is.
    private func reconfigureVisibleRows(
        onlyIDs: Set<String>? = nil,
        completion: @escaping @MainActor @Sendable () -> Void
    ) {
        var visible = collectionView.indexPathsForVisibleItems
        var visibleIDs = visible.compactMap { dataSource.itemIdentifier(for: $0) }
        if let onlyIDs {
            let matching = visible.compactMap { indexPath -> (IndexPath, String)? in
                guard let id = dataSource.itemIdentifier(for: indexPath), onlyIDs.contains(id) else { return nil }
                return (indexPath, id)
            }
            visible = matching.map(\.0)
            visibleIDs = matching.map(\.1)
        }
        guard !visible.isEmpty, !visibleIDs.isEmpty else {
            DispatchQueue.main.async(execute: completion)
            return
        }
        var snapshot = dataSource.snapshot()
        let snapshotIDs = Set(snapshot.itemIdentifiers)
        let reconfigurableIDs = visibleIDs.filter(snapshotIDs.contains)
        guard !reconfigurableIDs.isEmpty else {
            DispatchQueue.main.async(execute: completion)
            return
        }
        #if DEBUG
        debugReconfiguredItemCount += visible.count
        debugLastReconfiguredRowIDs = visibleIDs
        #endif
        chatLayout.reconfigureItems(at: visible)
        snapshot.reconfigureItems(reconfigurableIDs)
        UIView.performWithoutAnimation {
            dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    self?.collectionView.layoutIfNeeded()
                    completion()
                }
            }
        }
    }

    // MARK: Catch-up of delayed hosted content growth

    /// Called by a hosted row when its SwiftUI content's laid-out height changes.
    /// The streaming Markdown view publishes its new layout after an apply, so the
    /// cell would otherwise keep its old height until the next commit.
    private func hostedContentHeightChanged(rowID: String, height: CGFloat) {
        reportedContentHeights[rowID] = height
        #if DEBUG
        diagFirstHeight(rowID: rowID, height: height, source: "content")
        #endif
        scheduleSearchHoldRepin()
        guard !rowUpdateQueue.isApplying else {
            // Reported while an apply is in flight: remember the row, `finishApplyingRows`
            // re-checks it against its cell once the queue drains.
            catchUpCandidateIDs.insert(rowID)
            return
        }
        guard cellNeedsCatchUp(rowID: rowID) else { return }
        catchUpCandidateIDs.insert(rowID)
        scheduleCatchUpFlush()
    }

    private func cellNeedsCatchUp(rowID: String) -> Bool {
        guard let reported = reportedContentHeights[rowID],
              let indexPath = dataSource.indexPath(for: rowID),
              collectionView.indexPathsForVisibleItems.contains(indexPath),
              let hostHeight = hostStore.hostViewHeight(rowID: rowID) else { return false }
        return abs(ceil(reported) - hostHeight) >= 0.5
    }

    private func scheduleCatchUpFlush() {
        guard !catchUpFlushScheduled else { return }
        catchUpFlushScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.flushCatchUp()
        }
    }

    private func flushCatchUp() {
        catchUpFlushScheduled = false
        // Re-checked after the queue drains (`finishApplyingRows`).
        guard !rowUpdateQueue.isApplying else { return }
        let candidates = catchUpCandidateIDs
        catchUpCandidateIDs.removeAll()
        let stale = candidates.filter(cellNeedsCatchUp)
        guard !stale.isEmpty, let nextRows = rowUpdateQueue.enqueue(rows) else { return }
        #if DEBUG
        debugCatchUpApplyCount += 1
        for id in stale.sorted() {
            diagLog("catchup", "row=\(String(id.suffix(8))) old=\(diagF(hostStore.hostViewHeight(rowID: id) ?? -1)) new=\(diagF(ceil(reportedContentHeights[id] ?? -1))) follow=\(reducer.state.followsBottom) animated=\(followShiftWouldAnimate)")
        }
        #endif
        pendingCatchUpRowIDs = Set(stale)
        applyRows(nextRows, isCatchUp: true)
    }

    private var followShiftWouldAnimate: Bool {
        reducer.state.followsBottom && geometryState.isScrollable && !reducer.state.userScrollSessionActive
    }

    /// While following the bottom, ChatLayout's compensation moves the offset up
    /// by the growth in one step. The model offset stays exact (geometry, commands
    /// and tests see the final value at once); only what is drawn eases from the
    /// old offset to the new one, as an additive animation on the scroll view's
    /// bounds. Additive animations add up, so rapid successive growth cannot
    /// accumulate lag.
    private func animateFollowShift(offsetBefore: CGFloat) {
        let delta = collectionView.contentOffset.y - offsetBefore
        #if DEBUG
        if abs(delta) >= 0.5 {
            diagLog("follow-shift", "delta=\(diagF(delta)) animated=\(followShiftWouldAnimate && delta > 0)")
        }
        #endif
        guard delta >= 0.5, followShiftWouldAnimate else { return }
        let animation = CABasicAnimation(keyPath: "bounds.origin")
        animation.isAdditive = true
        animation.fromValue = NSValue(cgPoint: CGPoint(x: 0, y: -delta))
        animation.toValue = NSValue(cgPoint: .zero)
        animation.duration = Self.followGrowthAnimationDuration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        collectionView.layer.add(animation, forKey: nil)
        followAnimationEndsAt = CACurrentMediaTime() + Self.followGrowthAnimationDuration
    }

    private func cancelFollowShiftAnimation() {
        guard CACurrentMediaTime() < followAnimationEndsAt else { return }
        followAnimationEndsAt = 0
        collectionView.layer.removeAllAnimations()
    }

    private func makeDataSource() -> UICollectionViewDiffableDataSource<Int, String> {
        UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView) { [weak self] collectionView, indexPath, rowID in
            guard let self,
                  let row = rowsByID[rowID],
                  let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: ChatLayoutHostingCell.reuseIdentifier,
                    for: indexPath
                  ) as? ChatLayoutHostingCell else {
                return UICollectionViewCell()
            }
            #if DEBUG
            let diagT0 = ProcessInfo.processInfo.systemUptime
            let diagIsNewHost = JumpDiagWriter.shared != nil && !hostStore.contains(rowID)
            #endif
            let host = hostStore.controller(for: row, parent: self)
            #if DEBUG
            if diagIsNewHost {
                diagFirstHost(rowID: rowID, index: indexPath.item, ms: (ProcessInfo.processInfo.systemUptime - diagT0) * 1000)
            }
            #endif
            cell.install(host.view)
            return cell
        }
    }

    private func handleLatestCommand() {
        guard !rowUpdateQueue.isApplying,
              let currentSessionRevision else { return }
        switch commandArbiter.resolve(
            currentSessionRevision: currentSessionRevision,
            userScrollSessionActive: reducer.state.userScrollSessionActive
        ) {
        case .none:
            return
        case .cancel(let revision):
            #if DEBUG
            diagLog("command", "cancelled-by-arbiter rev=\(revision)")
            #endif
            onCommandCancelled(revision)
            return
        case .perform(let command):
            perform(command)
        }
    }

    private func perform(_ command: MessageTimelineCommand) {
        #if DEBUG
        diagEvent = "perform-command"
        diagLog("command", "perform rev=\(command.revision) target=\(command.target)")
        #endif
        historyPrefetchInFlight = false
        historyRequestRejected = false
        anchorBeforeRewrite = nil
        if appliedRewriteTarget == nil {
            collectionView.contentInset.bottom = min(collectionView.contentInset.bottom,
                max(0, collectionView.contentOffset.y + collectionView.bounds.height - collectionView.contentSize.height))
        }
        endSearchHold()

        switch command.target {
        case .resetToBottom:
            reducer.resetToBottom()
            scrollToBottom(animated: false)
            onCommandHandled(command.revision)
        case .bottom(let animated, _):
            reducer.acceptBottomCommand()
            scrollToBottom(animated: animated)
            onCommandHandled(command.revision)
        case .message(let id, let anchor, let animated):
            reducer.beginSearch()
            guard let indexPath = dataSource.indexPath(for: id) else {
                onCommandCancelled(command.revision)
                publishState()
                return
            }
            let position: UICollectionView.ScrollPosition
            if anchor.y <= 0.25 {
                position = .top
            } else if anchor.y >= 0.75 {
                position = .bottom
            } else {
                position = .centeredVertically
            }
            #if DEBUG
            diagLog("command", "scrollToItem index=\(indexPath.item) position=\(position.rawValue) animated=\(animated)")
            #endif
            #if DEBUG
            diagJumpBegin(id: id, indexPath: indexPath, position: position)
            #endif
            landSearchTarget(id: id, position: position, animated: animated)
            onCommandHandled(command.revision)
        }
        publishState()
    }

    // MARK: Search jump landing and hold

    private func clampedOffsetY(_ y: CGFloat) -> CGFloat {
        let inset = collectionView.adjustedContentInset
        let minY = -inset.top
        let maxY = max(collectionView.contentSize.height - collectionView.bounds.height + inset.bottom, minY)
        return min(max(y, minY), maxY)
    }

    /// Offset that puts `frame` where a search jump wants it. Rows that fit the
    /// viewport follow `position`; taller rows show their start below the edge
    /// fade (`MessageScrollAnchor.fadeLength`, the length `ChatLayoutEdgeFadeMask` uses).
    private func searchDesiredOffsetY(frame: CGRect, position: UICollectionView.ScrollPosition) -> CGFloat {
        let inset = collectionView.adjustedContentInset
        let viewportHeight = collectionView.bounds.height - inset.top - inset.bottom
        let margin = MessageScrollAnchor.fadeLength
        let topInViewport: CGFloat
        if frame.height > viewportHeight {
            topInViewport = margin
        } else if position == .top {
            topInViewport = margin
        } else if position == .bottom {
            topInViewport = viewportHeight - frame.height - margin
        } else {
            topInViewport = (viewportHeight - frame.height) / 2
        }
        return frame.minY - topInViewport - inset.top
    }

    private func landSearchTarget(id: String, position: UICollectionView.ScrollPosition, animated: Bool) {
        let cv = collectionView
        if animated,
           let indexPath = dataSource.indexPath(for: id),
           cv.indexPathsForVisibleItems.contains(indexPath),
           let frame = cv.layoutAttributesForItem(at: indexPath)?.frame {
            let desired = clampedOffsetY(searchDesiredOffsetY(frame: frame, position: position))
            if abs(desired - cv.contentOffset.y) >= 0.5 {
                pendingAnimatedSearch = (id, position)
                cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: desired), animated: true)
                return
            }
        }
        convergeSearchLanding(id: id, position: position)
        finishSearchLanding(id: id)
    }

    /// Real row heights replace the 96 pt estimates only once rows are laid out, so one
    /// jump is not enough: scroll, lay out, re-read the target's real frame, and correct.
    private func convergeSearchLanding(id: String, position: UICollectionView.ScrollPosition) {
        let cv = collectionView
        for iteration in 1...4 {
            guard let indexPath = dataSource.indexPath(for: id) else { return }
            cv.scrollToItem(at: indexPath, at: .top, animated: false)
            cv.layoutIfNeeded()
            guard let frame = cv.layoutAttributesForItem(at: indexPath)?.frame else { return }
            cv.setContentOffset(
                CGPoint(x: cv.contentOffset.x, y: clampedOffsetY(searchDesiredOffsetY(frame: frame, position: position))),
                animated: false
            )
            cv.layoutIfNeeded()
            guard let indexPath = dataSource.indexPath(for: id),
                  let measured = cv.layoutAttributesForItem(at: indexPath)?.frame else { return }
            let desired = clampedOffsetY(searchDesiredOffsetY(frame: measured, position: position))
            let delta = desired - cv.contentOffset.y
            #if DEBUG
            diagLog("search-jump-iter", "n=\(iteration) delta=\(diagF(delta))")
            #endif
            if abs(delta) < 1 { return }
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: desired), animated: false)
            cv.layoutIfNeeded()
        }
    }

    private func finishSearchLanding(id: String) {
        let cv = collectionView
        if let indexPath = dataSource.indexPath(for: id),
           let frame = cv.layoutAttributesForItem(at: indexPath)?.frame {
            searchHold = SearchHold(
                rowID: id,
                topInViewport: frame.minY - (cv.contentOffset.y + cv.adjustedContentInset.top),
                deadline: CACurrentMediaTime() + Self.searchHoldDuration
            )
        }
        #if DEBUG
        diagJumpScheduleChecks(id: id)
        #endif
    }

    private func endSearchHold() {
        searchHold = nil
        pendingAnimatedSearch = nil
    }

    /// At most one re-pin per run-loop turn; no timer, the 1.5 s deadline is checked lazily.
    private func scheduleSearchHoldRepin() {
        guard searchHold != nil, !searchHoldRepinScheduled else { return }
        searchHoldRepinScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.repinSearchHold()
        }
    }

    private func repinSearchHold() {
        searchHoldRepinScheduled = false
        guard var hold = searchHold else { return }
        let cv = collectionView
        guard CACurrentMediaTime() <= hold.deadline,
              !cv.isTracking, !cv.isDragging,
              let indexPath = dataSource.indexPath(for: hold.rowID) else {
            searchHold = nil
            return
        }
        // An apply in flight reschedules this from `finishApplyingRows`.
        guard !rowUpdateQueue.isApplying else { return }
        cv.layoutIfNeeded()
        guard let frame = cv.layoutAttributesForItem(at: indexPath)?.frame else { return }
        let requestedY = frame.minY - hold.topInViewport - cv.adjustedContentInset.top
        if appliedRewriteTarget != nil {
            let bottom = max(0, requestedY + cv.bounds.height - cv.contentSize.height)
            if abs(cv.contentInset.bottom - bottom) > 0.5 { cv.contentInset.bottom = bottom }
        }
        let desired = clampedOffsetY(requestedY)
        guard abs(desired - cv.contentOffset.y) >= 0.5 else { return }
        cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: desired), animated: false)
        cv.layoutIfNeeded()
        if appliedRewriteTarget == nil { hold.deadline = CACurrentMediaTime() + Self.searchHoldDuration }
        searchHold = hold
    }

    private func scrollToBottom(animated: Bool) {
        if appliedRewriteTarget == nil, collectionView.contentInset.bottom > 0 { collectionView.contentInset.bottom = 0 }
        guard let lastID = rows.last?.id,
              let indexPath = dataSource.indexPath(for: lastID) else {
            return
        }
        #if DEBUG
        diagLog("command", "scrollToBottom animated=\(animated) lastIndex=\(indexPath.item)")
        #endif
        collectionView.scrollToItem(at: indexPath, at: .bottom, animated: animated)
        if !animated {
            collectionView.layoutIfNeeded()
            reportGeometry()
        }
    }

    private var currentContentHeight: CGFloat {
        max(chatLayout.collectionViewContentSize.height, collectionView.contentSize.height)
    }

    private func scheduleContentSizeReport() {
        guard !contentSizeReportScheduled else { return }
        contentSizeReportScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            contentSizeReportScheduled = false
            // An apply reports geometry itself when its queue drains.
            guard !rowUpdateQueue.isApplying else { return }
            reportGeometry()
        }
    }

    private func currentGeometry() -> MessageTimelineGeometryState {
        MessageTimelineGeometryState.make(
            contentHeight: currentContentHeight,
            containerHeight: collectionView.bounds.height,
            contentOffsetY: collectionView.contentOffset.y,
            topInset: collectionView.adjustedContentInset.top,
            bottomInset: collectionView.adjustedContentInset.bottom,
            thresholds: thresholds
        )
    }

    private func reportGeometry() {
        guard collectionView.bounds.height > 0 else { return }
        let previousGeometry = geometryState
        let contentHeight = currentContentHeight
        let containerHeight = collectionView.bounds.height
        geometryState = currentGeometry()
        reducer.geometryChanged(geometryState)
        // A reply that grows past the viewport keeps the top where it is.
        // Only same-row growth counts: not an ID change, not a viewport resize.
        if !previousGeometry.isScrollable,
           geometryState.isScrollable,
           !rowIDsChangedSinceGeometryReport,
           lastReportedContainerHeight > 0,
           containerHeight == lastReportedContainerHeight,
           contentHeight > lastReportedContentHeight {
            reducer.releaseFollowAfterGrowthCrossing()
        }
        lastReportedContentHeight = contentHeight
        lastReportedContainerHeight = containerHeight
        if !geometryState.isNearHistoryThreshold {
            historyRequestRejected = false
        }
        publishState()
        requestInitialHistoryIfEligible()
    }

    /// ChatLayout turns every height change of a visible row (including late
    /// self-sizing after an apply has finished) into a contentOffset adjustment
    /// while `keepContentOffsetAtBottomOnBatchUpdates` is true. That is wanted
    /// while following the bottom and during an apply that changes row IDs; a
    /// reader's offset must not move when a row grows. Called from every place
    /// the follow state can change: `publishState()` (geometry reports, scroll
    /// delegate callbacks, commands), the session reset in `update`, the scroll
    /// delegate callbacks right after `phaseChanged`, and `applyRows` /
    /// `finishApplyingRows` for the ID-change exception.
    private func syncBottomCompensation() {
        // Content that fits the viewport has no bottom to keep: compensating
        // there would move the top at the moment streaming growth crosses the
        // viewport height.
        let computedWanted = appliedRewriteTarget == nil && anchorBeforeRewrite == nil && (applyChangesRowIDs || (reducer.state.followsBottom && geometryState.isScrollable))
        #if DEBUG
        let wanted = debugForceKeepContentOffsetAtBottom ? true : computedWanted
        #else
        let wanted = computedWanted
        #endif
        if chatLayout.keepContentOffsetAtBottomOnBatchUpdates != wanted {
            #if DEBUG
            diagLog("follow-change", "keep \(chatLayout.keepContentOffsetAtBottomOnBatchUpdates) -> \(wanted) cause=\(diagEvent) applyChangesRowIDs=\(applyChangesRowIDs) followsBottom=\(reducer.state.followsBottom) isScrollable=\(geometryState.isScrollable) forced=\(debugForceKeepContentOffsetAtBottom)")
            #endif
            chatLayout.keepContentOffsetAtBottomOnBatchUpdates = wanted
        }
    }

    private func publishState() {
        syncBottomCompensation()
        let metrics = geometryState.scrollMetrics(userScrollSessionActive: reducer.state.userScrollSessionActive)
        if metrics != lastMetrics {
            lastMetrics = metrics
            onMetricsChange(metrics)
        }
        if reducer.state != lastPublishedFollowState {
            #if DEBUG
            diagLog("follow-change", "state \(lastPublishedFollowState.map { "\($0)" } ?? "nil") -> \(reducer.state) cause=\(diagEvent)")
            #endif
            lastPublishedFollowState = reducer.state
            onFollowStateChange(reducer.state)
        }
    }

    private func requestInitialHistoryIfEligible() {
        guard !historyPrefetchInFlight,
              !historyRequestRejected,
              reducer.beginHistoryPrefetch(geometryState) else {
            return
        }
        if onHistoryPrefetchRequested() {
            historyPrefetchInFlight = true
        } else {
            historyRequestRejected = true
        }
    }

    private func requestRearmedHistoryIfEligible() {
        guard !historyPrefetchInFlight,
              !historyRequestRejected,
              reducer.canRearmHistoryPrefetch(geometryState) else {
            return
        }
        if onHistoryPrefetchRequested() {
            historyPrefetchInFlight = true
        } else {
            historyRequestRejected = true
        }
    }
}

extension ChatLayoutTimelineController: UICollectionViewDelegate {
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        #if DEBUG
        diagEvent = "willBeginDragging"
        diagLog("drag", "willBeginDragging")
        #endif
        if let revision = commandArbiter.cancelForUserInteraction() {
            #if DEBUG
            diagLog("command", "cancelled-by-user-interaction rev=\(revision)")
            #endif
            onCommandCancelled(revision)
        }
        historyPrefetchInFlight = false
        historyRequestRejected = false
        endSearchHold()
        cancelFollowShiftAnimation()
        _ = reducer.phaseChanged(.interacting)
        syncBottomCompensation()
        reportGeometry()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        #if DEBUG
        debugOnLayout?("didScroll")
        diagEvent = "didScroll"
        diagOffsetChanged()
        #endif
        reportGeometry()
        if appliedRewriteTarget != nil {
            scheduleSearchHoldRepin()
        } else if scrollView.isDragging, scrollView.contentInset.bottom > 0 {
            let needed = max(0, scrollView.contentOffset.y + scrollView.bounds.height - scrollView.contentSize.height)
            if needed + 0.5 < scrollView.contentInset.bottom { scrollView.contentInset.bottom = needed }
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        #if DEBUG
        diagEvent = "didEndDragging(decelerate=\(decelerate))"
        diagLog("drag", "didEndDragging willDecelerate=\(decelerate)")
        #endif
        _ = reducer.phaseChanged(decelerate ? .decelerating : .idle)
        syncBottomCompensation()
        reportGeometry()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        #if DEBUG
        diagEvent = "didEndDecelerating"
        #endif
        _ = reducer.phaseChanged(.idle)
        syncBottomCompensation()
        reportGeometry()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        #if DEBUG
        diagEvent = "didEndScrollingAnimation"
        diagJumpCheckPending("endAnim")
        #endif
        if let pending = pendingAnimatedSearch {
            pendingAnimatedSearch = nil
            convergeSearchLanding(id: pending.rowID, position: pending.position)
            finishSearchLanding(id: pending.rowID)
        }
        _ = reducer.phaseChanged(.idle)
        syncBottomCompensation()
        reportGeometry()
    }
}

extension ChatLayoutTimelineController: ChatLayoutDelegate {
    func sizeForItem(_ chatLayout: CollectionViewChatLayout, at indexPath: IndexPath) -> ItemSize {
        .estimated(CGSize(width: chatLayout.layoutFrame.width, height: 96))
    }

    func alignmentForItem(_ chatLayout: CollectionViewChatLayout, at indexPath: IndexPath) -> ChatItemAlignment {
        .fullWidth
    }

    func initialLayoutAttributesForInsertedItem(
        _ chatLayout: CollectionViewChatLayout,
        at indexPath: IndexPath,
        modifying originalAttributes: ChatLayoutAttributes,
        on state: InitialAttributesRequestType
    ) {
        originalAttributes.alpha = 1
    }

    func finalLayoutAttributesForDeletedItem(
        _ chatLayout: CollectionViewChatLayout,
        at indexPath: IndexPath,
        modifying originalAttributes: ChatLayoutAttributes
    ) {
        originalAttributes.alpha = 1
    }
}

@MainActor
struct ChatLayoutHostedRow: View {
    let rowID: String
    let content: AnyView
    let bottomHitTestPadding: CGFloat
    var onContentHeightChange: ((String, CGFloat) -> Void)?

    var body: some View {
        ChatLayoutTopAnchoredLayout {
            content
                .id(rowID)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, bottomHitTestPadding)
                // Placed with a nil height proposal, so this is the ideal height the
                // cell has to reach.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [rowID, onContentHeightChange] height in
                    onContentHeightChange?(rowID, height)
                }
        }
    }
}

/// Reports the content's ideal height when asked for it (so the hosting view's
/// intrinsic size, and with it the fitted cell height, is unchanged), but answers a
/// concrete height proposal with exactly that height and keeps the content at the top.
/// While the cell has not yet caught up with newly grown content the hosting view is
/// shorter than the content; a plain SwiftUI root would be centred in it and the whole
/// row would shift up by half of the overflow.
struct ChatLayoutTopAnchoredLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let ideal = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

@MainActor
final class ChatLayoutRowHostStore {
    private var controllers: [String: UIHostingController<ChatLayoutHostedRow>] = [:]

    var count: Int { controllers.count }
    var onContentHeightChange: ((String, CGFloat) -> Void)?

    private func makeRoot(_ row: ChatLayoutTimelineRow) -> ChatLayoutHostedRow {
        ChatLayoutHostedRow(
            rowID: row.id,
            content: row.content,
            bottomHitTestPadding: row.bottomHitTestPadding,
            onContentHeightChange: { [weak self] id, height in self?.onContentHeightChange?(id, height) }
        )
    }

    /// Current height of the hosting view inside its cell (nil when not installed).
    func hostViewHeight(rowID: String) -> CGFloat? {
        guard let view = controllers[rowID]?.view, view.superview != nil else { return nil }
        return view.bounds.height
    }

    func contains(_ rowID: String) -> Bool {
        controllers[rowID] != nil
    }

    func controller(
        for row: ChatLayoutTimelineRow,
        parent: UIViewController
    ) -> UIHostingController<ChatLayoutHostedRow> {
        if let controller = controllers[row.id] {
            controller.rootView = makeRoot(row)
            return controller
        }
        let controller = UIHostingController(
            rootView: makeRoot(row)
        )
        controller.view.backgroundColor = .clear
        controller.view.isOpaque = false
        controller.sizingOptions = .intrinsicContentSize
        parent.addChild(controller)
        controller.didMove(toParent: parent)
        controllers[row.id] = controller
        return controller
    }

    @discardableResult
    func updateExisting(with rowsByID: [String: ChatLayoutTimelineRow], onlyIDs: Set<String>) -> Int {
        var updated = 0
        for (id, controller) in controllers {
            guard onlyIDs.contains(id), let row = rowsByID[id] else { continue }
            controller.rootView = makeRoot(row)
            updated += 1
        }
        return updated
    }

    func prune(keeping rowIDs: Set<String>) {
        let removedIDs = controllers.keys.filter { !rowIDs.contains($0) }
        for id in removedIDs {
            remove(id)
        }
    }

    func removeAll() {
        for id in Array(controllers.keys) {
            remove(id)
        }
    }

    private func remove(_ id: String) {
        guard let controller = controllers.removeValue(forKey: id) else { return }
        controller.willMove(toParent: nil)
        controller.view.removeFromSuperview()
        controller.removeFromParent()
    }
}

@MainActor
private final class ChatLayoutHostingCell: UICollectionViewCell {
    static let reuseIdentifier = "ChatLayoutHostingCell"

    func install(_ hostedView: UIView) {
        if hostedView.superview === contentView {
            return
        }
        contentView.subviews.forEach { $0.removeFromSuperview() }
        hostedView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(hostedView)
        NSLayoutConstraint.activate([
            hostedView.topAnchor.constraint(equalTo: contentView.topAnchor),
            hostedView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            hostedView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            hostedView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentView.subviews.forEach { $0.removeFromSuperview() }
    }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        #if DEBUG
        let diagIncomingHeight = layoutAttributes.size.height
        #endif
        setNeedsLayout()
        layoutIfNeeded()
        let fittingSize = contentView.systemLayoutSizeFitting(
            CGSize(width: layoutAttributes.size.width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        layoutAttributes.size.height = ceil(fittingSize.height)
        #if DEBUG
        ChatLayoutTimelineController.diagActive?.diagFirstHeight(indexPath: layoutAttributes.indexPath, height: layoutAttributes.size.height)
        if abs(layoutAttributes.size.height - diagIncomingHeight) >= 0.5 {
            ChatLayoutTimelineController.diagActive?.diagPreferredSize(
                indexPath: layoutAttributes.indexPath,
                old: diagIncomingHeight,
                new: layoutAttributes.size.height
            )
        }
        #endif
        return layoutAttributes
    }
}

#if DEBUG
// MARK: - JUMP-DIAG (DEBUG only, enabled by launch argument --jump-diag)

struct JumpDiagRow {
    let id: String
    let index: Int
    let minY: CGFloat
    let height: CGFloat
}

struct JumpDiagSnapshot {
    let rows: [JumpDiagRow]
    let offsetY: CGFloat
    let contentH: CGFloat
}

/// Appends lines to Caches/jumpdiag.log from a background serial queue.
/// Process-wide: the file is created/truncated once per launch.
final class JumpDiagWriter: @unchecked Sendable {
    static let shared: JumpDiagWriter? = {
        guard ProcessInfo.processInfo.arguments.contains("--jump-diag") else { return nil }
        return JumpDiagWriter()
    }()

    private let queue = DispatchQueue(label: "jumpdiag.writer", qos: .utility)
    private let handle: FileHandle?
    private let t0 = ProcessInfo.processInfo.systemUptime
    let path: String

    private init() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let url = dir.appendingPathComponent("jumpdiag.log")
        path = url.path
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
    }

    var nowMs: String { String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - t0) * 1000) }

    /// Written immediately by the background queue (FileHandle has no user-space buffer).
    func write(_ line: String) {
        queue.async { [handle] in
            guard let data = (line + "\n").data(using: .utf8) else { return }
            try? handle?.write(contentsOf: data)
        }
    }
}

extension ChatLayoutTimelineController {
    fileprivate func diagF(_ v: CGFloat) -> String { String(format: "%.1f", Double(v)) }

    fileprivate var diagTag: String {
        String(UInt(bitPattern: ObjectIdentifier(self).hashValue) & 0xFFFF, radix: 16)
    }

    func diagActivate() {
        guard let writer = JumpDiagWriter.shared else { return }
        JumpDiagHitchMonitor.startIfNeeded()
        ChatLayoutTimelineController.diagActive = self
        writer.write("\(writer.nowMs) ctl=\(diagTag) controller-created path=\(writer.path)")
    }

    fileprivate func diagLog(_ event: String, _ fields: String) {
        guard let writer = JumpDiagWriter.shared else { return }
        writer.write("\(writer.nowMs) ctl=\(diagTag) \(event) \(fields)")
    }

    fileprivate var diagApplyInFlight: Bool { rowUpdateQueue.isApplying }

    fileprivate func diagStateFields() -> String {
        let cv = collectionView
        let off = cv.contentOffset.y
        let ch = cv.contentSize.height
        let bh = cv.bounds.height
        let dist = ch + cv.adjustedContentInset.bottom - (off + bh)
        return "follow=\(reducer.state.followsBottom) userSess=\(reducer.state.userScrollSessionActive) phase=\(reducer.state.phase) keep=\(chatLayout.keepContentOffsetAtBottomOnBatchUpdates) drag=\(cv.isDragging) decel=\(cv.isDecelerating) track=\(cv.isTracking) offY=\(diagF(off)) contentH=\(diagF(ch)) boundsH=\(diagF(bh)) distBottom=\(diagF(dist))"
    }

    fileprivate func diagSnapshot() -> JumpDiagSnapshot {
        let cv = collectionView
        let items: [JumpDiagRow] = cv.indexPathsForVisibleItems.sorted().compactMap { ip in
            guard let id = dataSource.itemIdentifier(for: ip),
                  let frame = cv.layoutAttributesForItem(at: ip)?.frame else { return nil }
            return JumpDiagRow(id: id, index: ip.item, minY: frame.minY, height: frame.height)
        }
        return JumpDiagSnapshot(rows: items, offsetY: cv.contentOffset.y, contentH: cv.contentSize.height)
    }

    private func diagShort(_ id: String) -> String { String(id.suffix(8)) }

    func diagApplyBegin(sameID: Bool, rowCount: Int, oldIDs: [String], newIDs: [String], isCatchUp: Bool) {
        guard JumpDiagWriter.shared != nil else { return }
        let snap = diagSnapshot()
        diagBegin = snap
        diagBeginUptime = ProcessInfo.processInfo.systemUptime
        var diffFields = ""
        if !sameID {
            let oldSet = Set(oldIDs)
            let newSet = Set(newIDs)
            let insertedIdx = newIDs.enumerated().filter { !oldSet.contains($0.element) }
            let removedIDs = oldIDs.filter { !newSet.contains($0) }
            let survivingIdx = newIDs.enumerated().filter { oldSet.contains($0.element) }.map(\.offset)
            var head = 0
            var tail = 0
            if let first = survivingIdx.first, let last = survivingIdx.last {
                head = insertedIdx.filter { $0.offset < first }.count
                tail = insertedIdx.filter { $0.offset > last }.count
            } else {
                head = insertedIdx.count
            }
            let insText = insertedIdx.prefix(6).map { diagShort($0.element) }.joined(separator: ",")
            let remText = removedIDs.prefix(6).map(diagShort).joined(separator: ",")
            diffFields = " inserted=\(insertedIdx.count) removed=\(removedIDs.count) insertedHead=\(head) insertedTail=\(tail) insertedIDs=[\(insText)] removedIDs=[\(remText)]"
        }
        let rowsText = snap.rows.map { "\(diagShort($0.id))@\($0.index) y=\(diagF($0.minY)) h=\(diagF($0.height))" }.joined(separator: "; ")
        diagLog("apply-begin", "sameID=\(sameID) rowCount=\(rowCount) catchUp=\(isCatchUp)\(diffFields) \(diagStateFields()) visible=\(snap.rows.count) rows=[\(rowsText)]")
    }

    func diagApplyEnd() {
        guard JumpDiagWriter.shared != nil else { return }
        let snap = diagSnapshot()
        let before = Dictionary(diagBegin?.rows.map { ($0.id, $0) } ?? [], uniquingKeysWith: { a, _ in a })
        var changed: [String] = []
        let rowsText = snap.rows.map { row -> String in
            var delta = "new"
            if let old = before[row.id] {
                let d = row.height - old.height
                delta = String(format: "%+.1f", Double(d))
                if abs(d) >= 0.5 { changed.append("\(diagShort(row.id))@\(row.index) \(diagF(old.height))->\(diagF(row.height))") }
            }
            return "\(diagShort(row.id))@\(row.index) y=\(diagF(row.minY)) h=\(diagF(row.height)) dH=\(delta)"
        }.joined(separator: "; ")
        let removed = Set(before.keys).subtracting(snap.rows.map(\.id)).map(diagShort).sorted()
        let offDelta = snap.offsetY - (diagBegin?.offsetY ?? snap.offsetY)
        let contentDelta = snap.contentH - (diagBegin?.contentH ?? snap.contentH)
        diagLog("apply-end", "durMs=\(diagBeginUptime.map { diagF(CGFloat((ProcessInfo.processInfo.systemUptime - $0) * 1000)) } ?? "?") offDelta=\(diagF(offDelta)) contentHDelta=\(diagF(contentDelta)) heightChanged=[\(changed.joined(separator: "; "))] leftVisible=\(removed) \(diagStateFields()) visible=\(snap.rows.count) rows=[\(rowsText)]")
    }

    func diagLayoutChanged() {
        guard JumpDiagWriter.shared != nil else { return }
        let cv = collectionView
        let h = cv.bounds.height
        let inset = cv.adjustedContentInset.bottom
        let oldH = diagLastLayoutBoundsH ?? h
        let oldInset = diagLastLayoutInsetBottom ?? inset
        let first = diagLastLayoutBoundsH == nil
        guard first || abs(h - oldH) >= 0.5 || abs(inset - oldInset) >= 0.5 else { return }
        diagLastLayoutBoundsH = h
        diagLastLayoutInsetBottom = inset
        diagLog("layout", "boundsH \(diagF(oldH))->\(diagF(h)) insetBottom \(diagF(oldInset))->\(diagF(inset)) offY=\(diagF(cv.contentOffset.y)) follow=\(reducer.state.followsBottom) keep=\(chatLayout.keepContentOffsetAtBottomOnBatchUpdates)")
    }

    /// Marker usable from SwiftUI views: `<nowMs> mark <name> <fields>`. No-op without --jump-diag.
    static func diagMark(_ name: String, _ fields: String = "") {
        guard let writer = JumpDiagWriter.shared else { return }
        writer.write("\(writer.nowMs) mark \(name) \(fields)")
    }

    func diagFirstHost(rowID: String, index: Int, ms: Double) {
        guard JumpDiagWriter.shared != nil else { return }
        diagLog("cell-first-host", "row=\(String(rowID.suffix(8))) index=\(index) ms=\(String(format: "%.2f", ms))")
    }

    func diagFirstHeight(indexPath: IndexPath, height: CGFloat) {
        guard JumpDiagWriter.shared != nil,
              let id = dataSource.itemIdentifier(for: indexPath) else { return }
        diagFirstHeight(rowID: id, height: height, source: "fit")
    }

    func diagFirstHeight(rowID: String, height: CGFloat, source: String) {
        guard JumpDiagWriter.shared != nil, diagFirstHeightRows.insert(rowID).inserted else { return }
        diagLog("cell-first-height", "row=\(String(rowID.suffix(8))) estimate=\(diagF(diagEstimateHeight)) real=\(diagF(height)) delta=\(diagF(height - diagEstimateHeight)) src=\(source)")
    }

    func diagJumpBegin(id: String, indexPath: IndexPath, position: UICollectionView.ScrollPosition) {
        guard JumpDiagWriter.shared != nil else { return }
        diagJumpPendingID = id
        diagLog("search-jump-begin", "index=\(indexPath.item) total=\(rows.count) position=\(position.rawValue) offY=\(diagF(collectionView.contentOffset.y)) contentH=\(diagF(currentContentHeight))")
    }

    func diagJumpScheduleChecks(id: String) {
        guard JumpDiagWriter.shared != nil else { return }
        for (label, delay) in [("0", 0.0), ("300ms", 0.3), ("1000ms", 1.0)] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                diagJumpCheck(label, id: id)
                if label == "1000ms", diagJumpPendingID == id { diagJumpPendingID = nil }
            }
        }
    }

    func diagJumpCheckPending(_ label: String) {
        guard JumpDiagWriter.shared != nil, let id = diagJumpPendingID else { return }
        diagJumpCheck(label, id: id)
    }

    func diagJumpCheck(_ label: String, id: String) {
        guard JumpDiagWriter.shared != nil else { return }
        let cv = collectionView
        guard let ip = dataSource.indexPath(for: id),
              let frame = cv.layoutAttributesForItem(at: ip)?.frame else {
            diagLog("search-jump-pos", "t=\(label) found=false")
            return
        }
        let inset = cv.adjustedContentInset
        let viewportH = cv.bounds.height - inset.top - inset.bottom
        let minY = frame.minY - cv.contentOffset.y - inset.top
        let centerError = minY + frame.height / 2 - viewportH / 2
        diagLog("search-jump-pos", "t=\(label) found=true rowMinYInViewport=\(diagF(minY)) rowH=\(diagF(frame.height)) viewportH=\(diagF(viewportH)) centerError=\(diagF(centerError)) offY=\(diagF(cv.contentOffset.y))")
    }

    func diagPreferredSize(indexPath: IndexPath, old: CGFloat, new: CGFloat) {
        guard JumpDiagWriter.shared != nil else { return }
        let id = dataSource.itemIdentifier(for: indexPath).map(diagShort) ?? "?"
        diagLog("preferred-size", "row=\(id) index=\(indexPath.item) old=\(diagF(old)) new=\(diagF(new)) applyInFlight=\(diagApplyInFlight) keep=\(chatLayout.keepContentOffsetAtBottomOnBatchUpdates)")
    }

    func diagOffsetChanged() {
        guard JumpDiagWriter.shared != nil else { return }
        let cv = collectionView
        let new = cv.contentOffset.y
        let old = diagLastOffsetY ?? new
        guard diagLastOffsetY == nil || abs(new - old) >= 0.5 else { return }
        diagLastOffsetY = new
        diagLog("offset-change", "old=\(diagF(old)) new=\(diagF(new)) delta=\(diagF(new - old)) drag=\(cv.isDragging) decel=\(cv.isDecelerating) track=\(cv.isTracking) keep=\(chatLayout.keepContentOffsetAtBottomOnBatchUpdates) follow=\(reducer.state.followsBottom) applyInFlight=\(diagApplyInFlight)")
    }

    func diagContentSizeChanged() {
        guard JumpDiagWriter.shared != nil else { return }
        let new = collectionView.contentSize.height
        let old = diagLastContentH ?? new
        diagLastContentH = new
        diagLog("contentsize-change", "old=\(diagF(old)) new=\(diagF(new)) applyInFlight=\(diagApplyInFlight) offY=\(diagF(collectionView.contentOffset.y))")
    }
}

/// Process-wide frame-gap logger (one CADisplayLink on the main run loop). Per-frame work is a
/// timestamp compare; the write only happens for gaps over 25 ms and goes through the writer queue.
final class JumpDiagHitchMonitor: NSObject {
    private static var instance: JumpDiagHitchMonitor?
    private var lastTimestamp: CFTimeInterval = 0

    static func startIfNeeded() {
        guard JumpDiagWriter.shared != nil, instance == nil else { return }
        let monitor = JumpDiagHitchMonitor()
        instance = monitor
        let link = CADisplayLink(target: monitor, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        defer { lastTimestamp = now }
        guard lastTimestamp > 0 else { return }
        let gapMs = (now - lastTimestamp) * 1000
        guard gapMs > 25, let writer = JumpDiagWriter.shared else { return }
        writer.write("\(writer.nowMs) hitch gapMs=\(String(format: "%.1f", gapMs))")
    }
}
#endif
#endif
