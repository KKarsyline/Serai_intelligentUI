import Foundation
import Synchronization

extension AsyncThrowingStream where Element == AssistantStreamEvent, Failure == Error {
    func forCardPresentation(coalesce: Bool) -> InlineCardStreamInbox {
        InlineCardStreamInbox(upstream: self, coalesce: coalesce)
    }
}

/// The transport can keep reading full snapshots while the UI is laying out the previous one.
struct InlineCardStreamInbox: AsyncSequence {
    fileprivate let upstream: AsyncThrowingStream<AssistantStreamEvent, Error>

    fileprivate let coalesce: Bool

    private struct Anchor: Equatable {
        let run: String
        let source: String?
        let card: String
        let segment: Int
        let offset: Int
        let summary: String
    }

    private final class Slot: Sendable {
        private let pending: Mutex<AssistantStreamEvent?>

        init(_ event: AssistantStreamEvent) { pending = Mutex(event) }

        func replaceIfPending(with event: AssistantStreamEvent) -> Bool {
            pending.withLock {
                guard $0 != nil else { return false }
                $0 = event
                return true
            }
        }

        func take() -> AssistantStreamEvent {
            pending.withLock {
                // Each slot has exactly one delivery in this single-consumer stream.
                let event = $0!
                $0 = nil
                return event
            }
        }
    }

    private final class Pump {
        let task: Task<Void, Never>
        init(_ task: Task<Void, Never>) { self.task = task }
        deinit { task.cancel() }
    }

    typealias Element = AssistantStreamEvent

    struct Iterator: AsyncIteratorProtocol {
        private var direct: AsyncThrowingStream<Element, Error>.Iterator?
        private var deliveries: AsyncThrowingStream<@Sendable () -> Element, Error>.Iterator?
        private let pump: Pump?

        fileprivate init(upstream: AsyncThrowingStream<Element, Error>, coalesce: Bool) {
            guard coalesce else {
                direct = upstream.makeAsyncIterator()
                pump = nil
                return
            }
            let (stream, output) = AsyncThrowingStream<@Sendable () -> Element, Error>.makeStream()
            deliveries = stream.makeAsyncIterator()
            let task = Task.detached {
                var anchor: Anchor?
                var latest = (0, 0)
                var slot: Slot?
                do {
                    for try await event in upstream {
                        guard case .inlineUI(let card, let run, _, let source, _) = event else {
                            anchor = nil
                            slot = nil
                            output.yield { event }
                            continue
                        }
                        let current = Anchor(run: run, source: source, card: card.id, segment: card.segmentIndex,
                                             offset: card.offset, summary: card.summary)
                        let version = (card.revision, card.stateRevision)
                        if current != anchor {
                            anchor = current
                            latest = version
                            slot = nil
                            output.yield { event }
                        } else if version > latest {
                            latest = version
                            if slot?.replaceIfPending(with: event) == true { continue }
                            let next = Slot(event)
                            slot = next
                            output.yield { next.take() }
                        }
                    }
                    output.finish()
                } catch {
                    output.finish(throwing: error)
                }
            }
            pump = Pump(task)
            output.onTermination = { _ in task.cancel() }
        }

        mutating func next() async throws -> Element? {
            if direct != nil { return try await direct!.next() }
            if Task.isCancelled {
                pump?.task.cancel()
                return nil
            }
            return try await deliveries?.next()?()
        }
    }

    func makeAsyncIterator() -> Iterator { Iterator(upstream: upstream, coalesce: coalesce) }
}
