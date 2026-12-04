import XCTest
@testable import MiaoChat

final class InlineMarkdownLineTests: XCTestCase {
    func testClassifiesBulletsNumbersHeadingsAndParagraphs() {
        let lines = InlineMarkdownLine.classify("## 标题\n- 第一\n* 第二\n\n1. 先做\n12) 再做\n普通一行")
        XCTAssertEqual(lines, [.heading(2, "标题"), .bullet("第一"), .bullet("第二"), .blank,
                               .number("1.", "先做"), .number("12)", "再做"), .paragraph("普通一行")])
        XCTAssertEqual(lines?.filter(\.isBlock).count, 5)
    }

    func testSingleLineAndPlainParagraphsAreNotBlocks() {
        XCTAssertNil(InlineMarkdownLine.classify("- 只有一行"))
        XCTAssertEqual(InlineMarkdownLine.classify("甲\n乙")?.contains(where: \.isBlock), false)
        XCTAssertEqual(InlineMarkdownLine.classify("-不是列表\n#没有空格")?.contains(where: \.isBlock), false)
    }

    func testFallsBackForFencesTablesAndQuotes() {
        XCTAssertNil(InlineMarkdownLine.classify("- a\n```\ncode\n```"))
        XCTAssertNil(InlineMarkdownLine.classify("- a\n| x | y |"))
        XCTAssertNil(InlineMarkdownLine.classify("- a\n> quote"))
    }
}
