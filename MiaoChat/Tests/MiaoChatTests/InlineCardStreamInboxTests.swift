import Synchronization
import XCTest
@testable import MiaoChat

final class InlineCardStreamInboxTests: XCTestCase {
    private func snapshot(_ revision: Int, state: Int = 0, run: String = "run", owner: String? = nil,
                          id: String = "card", segment: Int = 0, offset: Int = 0) -> AssistantStreamEvent {
        let card = InlineUICard(id: id, segmentIndex: segment, offset: offset, revision: revision,
                                summary: "[card]", components: [], state: [:], stateRevision: state)
        return .inlineUI(card: card, runID: run, sequence: revision, sourceMessageID: owner, textSegments: nil)
    }

    func testDelayedConsumerKeepsFirstLatestAndEveryBarrierInOrder() async throws {
        let first = snapshot(1), latest = snapshot(12, state: 3)
        let other = snapshot(1, owner: "history")
        let otherLatest = snapshot(8, owner: "history")
        let owners = [snapshot(1, id: "second"), snapshot(1, run: "otherRun"),
                      snapshot(1, segment: 2), snapshot(1, offset: 9)]
        let barriers: [AssistantStreamEvent] = [.inlineTextDelta("answer", segment: 0), .thinkingDelta("think"),
                                                .textDelta("tail"), .done(assistantMessageID: "a", toolCalls: []),
                                                .error("error")]
        let source = [first, snapshot(2), snapshot(11), snapshot(12), latest, snapshot(10, state: 9),
                      snapshot(12, state: 1)] + barriers.prefix(1) + [snapshot(13), other,
                      snapshot(2, owner: "history"), otherLatest] + owners + barriers.dropFirst()
        let drained = expectation(description: "pump reached disconnection")
        let index = Mutex(0)
        let stream = AsyncThrowingStream<AssistantStreamEvent, Error>(unfolding: {
            let i = index.withLock { let i = $0; $0 += 1; return i }
            guard i < source.count else { drained.fulfill(); throw URLError(.networkConnectionLost) }
            return source[i]
        })
        var iterator = stream.forCardPresentation(coalesce: true).makeAsyncIterator()
        await fulfillment(of: [drained], timeout: 5)
        var observed: [AssistantStreamEvent] = []
        do {
            while let event = try await iterator.next() { observed.append(event) }
            XCTFail("Expected transport disconnection")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
        XCTAssertEqual(observed, [first, latest] + barriers.prefix(1) + [snapshot(13), other, otherLatest]
                        + owners + barriers.dropFirst())
    }

    func testResumingAnOpenBurstCreatesAFreshSlotAfterConsumption() async throws {
        let blocked = expectation(description: "two snapshots offered")
        let done = expectation(description: "second burst drained")
        let (gate, resume) = AsyncStream<Void>.makeStream()
        let events = (1...6).map { snapshot($0) }
        let index = Mutex(0)
        let stream = AsyncThrowingStream<AssistantStreamEvent, Error>(unfolding: {
            let i = index.withLock { let i = $0; $0 += 1; return i }
            if i == 2 {
                blocked.fulfill()
                for await _ in gate { break }
            }
            guard i < events.count else { done.fulfill(); return nil }
            return events[i]
        })
        var iterator = stream.forCardPresentation(coalesce: true).makeAsyncIterator()
        await fulfillment(of: [blocked], timeout: 5)
        let first = try await iterator.next()
        let second = try await iterator.next()
        XCTAssertEqual(first, events[0])
        XCTAssertEqual(second, events[1])
        resume.yield()
        resume.finish()
        await fulfillment(of: [done], timeout: 5)
        let last = try await iterator.next()
        let end = try await iterator.next()
        XCTAssertEqual(last, events[5])
        XCTAssertNil(end)
    }

    func testEarlyExitAndTaskCancellationStopAnOpenTransport() async throws {
        for earlyExit in [true, false] {
            let (stream, input) = AsyncThrowingStream<AssistantStreamEvent, Error>.makeStream()
            let stopped = expectation(description: "transport cancelled")
            input.onTermination = { reason in
                if case .cancelled = reason { stopped.fulfill() }
            }
            let began = expectation(description: "consumer started")
            let read = Task {
                for try await _ in stream.forCardPresentation(coalesce: true) {
                    began.fulfill()
                    if earlyExit { break }
                }
            }
            input.yield(.textDelta("one"))
            await fulfillment(of: [began], timeout: 5)
            if !earlyExit { read.cancel() }
            try await read.value
            await fulfillment(of: [stopped], timeout: 5)
        }
    }

    func testDirectIteratorDoesNotPrefetchOrCoalesce() async throws {
        let events = [snapshot(1), snapshot(2), snapshot(3)]
        let index = Mutex(0)
        let stream = AsyncThrowingStream<AssistantStreamEvent, Error>(unfolding: {
            let i = index.withLock { let i = $0; $0 += 1; return i }
            return i < events.count ? events[i] : nil
        })
        var iterator = stream.forCardPresentation(coalesce: false).makeAsyncIterator()
        XCTAssertEqual(index.withLock { $0 }, 0)
        for (i, expected) in events.enumerated() {
            let next = try await iterator.next()
            XCTAssertEqual(next, expected)
            XCTAssertEqual(index.withLock { $0 }, i + 1)
        }
    }
}
