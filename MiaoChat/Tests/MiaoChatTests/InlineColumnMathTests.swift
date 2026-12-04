import SwiftUI
import XCTest
@testable import MiaoChat

final class InlineColumnMathTests: XCTestCase {
    private func assertFinite(_ result: (frames: [CGRect], size: CGSize), file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(result.size.width.isFinite && result.size.height.isFinite, file: file, line: line)
        for frame in result.frames {
            XCTAssertTrue([frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite), file: file, line: line)
        }
    }

    func testInfiniteProposalAndFlexibleChildStayFinite() {
        let flexible = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
        let result = InlineColumnMath.arrange(sizes: [CGSize(width: 100, height: 20), flexible, CGSize(width: CGFloat.nan, height: 10)],
                                              gaps: [0, 8, 8], width: CGFloat.infinity, alignment: .leading)
        assertFinite(result)
        XCTAssertEqual(result.size.height, 30 + 8, accuracy: 0.001)
    }

    func testNilProposalUsesWidestFiniteChild() {
        let result = InlineColumnMath.arrange(sizes: [CGSize(width: 80, height: 20), CGSize(width: CGFloat.infinity, height: 20)],
                                              gaps: [0, 12], width: nil, alignment: .leading)
        assertFinite(result)
        XCTAssertEqual(result.size.width, 80, accuracy: 0.001)
        XCTAssertEqual(result.frames[1].width, 80, accuracy: 0.001)
    }

    func testAbsentChildrenAddNoGapAndHairlinesSurvive() {
        let sizes = [CGSize(width: 50, height: 10), CGSize(width: 50, height: 0), CGSize(width: 50, height: 1.0 / 3), CGSize(width: 50, height: 10)]
        let result = InlineColumnMath.arrange(sizes: sizes, gaps: [0, 12, 12, 8], width: 100, alignment: .leading)
        assertFinite(result)
        XCTAssertEqual(result.frames[3].minY, 10 + 12 + 1.0 / 3 + 8, accuracy: 0.001)
    }

    func testTrailingAlignmentPlacesAtOwnWidth() {
        let result = InlineColumnMath.arrange(sizes: [CGSize(width: 40, height: 10)], gaps: [0], width: 100, alignment: .trailing)
        XCTAssertEqual(result.frames[0].minX, 60, accuracy: 0.001)
    }
}
