import Foundation
import IntelligentUI
import SwiftUI
import Testing

func readingCard() throws -> InlineUICard {
    let json = #"""
    {"id":"reading","segment_index":0,"offset":7,"revision":2,"summary":"〔一起读〕",
     "components":[{"id":"root","component":"Text","text":"一起读"}],
     "catalog_id":"urn:serai:catalog:v2","state":{"passage":""},"state_revision":0}
    """#
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(InlineUICard.self, from: Data(json.utf8))
}

@Test @MainActor func consumerCanMountCardAtUTF8Offset() throws {
    let card = try readingCard()
    let fragments = InlineUIFragment.split("正文 〔一起读〕", cards: [card])
    #expect(fragments.count == 2)
    guard case .card(let placed) = fragments.last else {
        Issue.record("The card did not replace its summary")
        return
    }
    #expect(placed == card)
    let sessions = InlineUISessions { _, _, _, state, revision, _ in
        var saved = card
        saved.state = state
        saved.stateRevision = revision + 1
        return saved
    }
    let view = IntelligentCardView(card: placed, conversationID: "reading", owner: "row",
                                   messageID: "message", sessions: sessions) { _, _, _ in true }
    _ = view.body
}
