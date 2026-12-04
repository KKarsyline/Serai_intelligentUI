import XCTest
@testable import MiaoChat

final class ChatHistoryDecodingTests: XCTestCase {
    func testMixedEngineHistoryIgnoresUnusedUsageMetadata() throws {
        for flag in ["true", "false", "0", "1", "null", nil] as [String?] {
            let usageField = flag.map { #","usage_known":\#($0)"# } ?? ""
            let data = Data(#"""
                {"items":[
                    {"id":"u1","role":"user","created_at":"t1","content":"first"},
                    {"id":"a1","role":"assistant","created_at":"t2","content":[{"type":"text","text":"API reply"}]\#(usageField)},
                    {"id":"u2","role":"user","created_at":"t3","content":"again"},
                    {"id":"a2","role":"assistant","created_at":"t4","content":"Codex reply"}
                ]}
                """#.utf8)
            let page = try APIConfig.makeDecoder().decode(MessagesResponse.self, from: data)
            XCTAssertEqual(page.items.map(\.id), ["u1", "a1", "u2", "a2"])
            XCTAssertEqual(page.items.map(\.content.plainText), ["first", "API reply", "again", "Codex reply"])
        }
    }
}
