import Foundation
import Testing
@testable import IntelligentUI

@Test @MainActor func actionUsesRevisionConfirmedByHostSave() async throws {
    let card = try readingCard()
    var savedOperations = [UUID]()
    let sessions = InlineUISessions { conversation, message, cardID, state, revision, operation in
        #expect(conversation == "reading")
        #expect(message == "message")
        #expect(cardID == card.id)
        #expect(revision == 0)
        savedOperations.append(operation)
        var saved = card
        saved.state = state
        saved.stateRevision = revision + 1
        return saved
    }
    let editor = sessions.session(conversation: "reading", owner: "row", messageID: "message", card: card)
    editor.attach(conversation: "reading", message: "message")
    let state = ["passage": JSONValue.string("一段原文")]
    editor.change(state, baseRevision: 0)
    var sent: InlineUIRequestAction?
    let host = InlineUIHost(conversationID: "reading", canSend: true, sessions: sessions,
                            send: { _, action, _ in sent = action; return true })
    let tap = InlineUIAction(cardID: card.id, componentID: "share", name: "read_together", userMessage: nil,
                             context: state, stateRevision: 0, stateAtTap: state)
    await editor.send(tap, message: "message", host: host)?.value
    #expect(savedOperations.count == 1)
    #expect(sent?.stateRevision == 1)
    #expect(sent?.sourceMessageId == "message")
    #expect(sent?.context == state)
}
