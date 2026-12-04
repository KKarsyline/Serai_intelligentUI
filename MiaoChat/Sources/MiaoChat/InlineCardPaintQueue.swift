import Foundation

extension AssistantStreamEvent {
    var isInlineCardSnapshot: Bool {
        if case .inlineUI = self { return true }
        return false
    }
}

/// Each inline_ui event contains a full surface snapshot. Present the first immediately,
/// then use the newest consecutive revision for the next paint. Other events are barriers.
@MainActor
final class InlineCardPaintQueue {
    private struct Surface: Equatable {
        let run: String
        let source: String?
        let id: String
        let segment: Int
        let catalogId: String?
    }

    private let interval: Duration
    private var surface: Surface?
    private var newestVersion = (0, 0)
    private var nextPaint = ContinuousClock.now
    private var pending: (() -> Void)?
    private var timer: Task<Void, Never>?

    init(interval: Duration = .milliseconds(33)) {
        self.interval = interval
    }

    func offer(_ card: InlineUICard, run: String, source: String?, paint: @escaping () -> Void) {
        let key = Surface(run: run, source: source, id: card.id, segment: card.segmentIndex, catalogId: card.catalogId)
        let version = (card.revision, card.stateRevision)
        if surface != key {
            flush()
            surface = key
        } else if version <= newestVersion {
            return
        }
        newestVersion = version
        pending = paint
        if ContinuousClock.now >= nextPaint {
            paintPending()
        } else if timer == nil {
            let deadline = nextPaint
            timer = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard !Task.isCancelled else { return }
                self?.paintPending()
            }
        }
    }

    func flush() {
        guard surface != nil else { return }
        paintPending()
        discard()
    }

    func discard() {
        timer?.cancel()
        timer = nil
        pending = nil
        surface = nil
        nextPaint = .now
    }

    private func paintPending() {
        timer?.cancel()
        timer = nil
        let paint = pending
        pending = nil
        let spacing = surface?.catalogId == InlineUICard.pageCatalogId
            ? max(interval, .milliseconds(100))
            : interval
        nextPaint = .now.advanced(by: spacing)
        paint?()
    }
}
