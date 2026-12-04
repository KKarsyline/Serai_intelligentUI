import XCTest
@testable import MiaoChat

@MainActor
final class InlineCardPaintQueueTests: XCTestCase {
    private func card(_ rev: Int, stateRevision: Int = 0) -> InlineUICard {
        InlineUICard(id: "art", segmentIndex: 0, offset: 0, revision: rev, summary: "〔画〕",
                     components: [], state: [:], stateRevision: stateRevision)
    }

    func testBurstPreservesFirstNewestAndBarriers() {
        let queue = InlineCardPaintQueue(interval: .seconds(10))
        var trace = [String]()
        queue.offer(card(1), run: "r", source: nil) { trace.append("first") }
        queue.offer(card(2), run: "r", source: nil) { trace.append("superseded") }
        queue.offer(card(3), run: "r", source: nil) { trace.append("latest") }
        queue.offer(card(2), run: "r", source: nil) { trace.append("stale") }
        XCTAssertEqual(trace, ["first"])
        queue.offer(card(1), run: "r", source: "previous-message") { trace.append("other surface") }
        queue.offer(card(1,stateRevision: 1), run: "r", source: "previous-message") { trace.append("state update") }
        queue.flush()
        trace.append("following text")
        queue.offer(card(4), run: "r", source: nil) { trace.append("after text") }
        queue.offer(card(5), run: "r", source: nil) { trace.append("discarded") }
        queue.discard()
        queue.flush()
        XCTAssertEqual(trace, ["first","latest","other surface","state update","following text","after text"])
    }

    func testQuietStreamStillPaintsLatestRevision() async {
        let queue = InlineCardPaintQueue(interval: .milliseconds(25))
        var trace = [Int]()
        let visible = expectation(description: "pending snapshot paints without another network event")
        queue.offer(card(1), run: "r", source: nil) { trace.append(1) }
        queue.offer(card(2), run: "r", source: nil) { trace.append(2) }
        queue.offer(card(3), run: "r", source: nil) { trace.append(3); visible.fulfill() }
        await fulfillment(of: [visible], timeout: 2)
        XCTAssertEqual(trace, [1,3])
    }
}
