import SwiftUI

extension Array where Element == ChatMessage {
    /// Message ids and text lengths do not change when a persisted card is edited.
    func hasDifferentInlineCardRevisions(from other: [ChatMessage]) -> Bool {
        !self.elementsEqual(other) { lhs, rhs in
            if lhs.inlineCards.isEmpty && rhs.inlineCards.isEmpty { return true }
            return lhs.id == rhs.id && lhs.inlineCards.elementsEqual(rhs.inlineCards) { a, b in
                a.id == b.id && a.revision == b.revision && a.stateRevision == b.stateRevision && a.catalogId == b.catalogId
            }
        }
    }
}


extension InlineUIRequestAction {
    func hasVisibleSource(history: [ChatMessage], live: [LocalAssistantMessage]) -> Bool {
        history.contains { row in row.id == sourceMessageId && row.role == "assistant" && row.inlineCards.contains { $0.id == cardId } }
            || live.contains { row in row.isDone && row.backendMessageID == sourceMessageId && row.inlineCards.contains { $0.id == cardId } }
    }
}

struct InlineUISourceUpdate: Equatable, Sendable {
    let sourceMessageID: String
    let card: InlineUICard

    @MainActor
    func apply(conversation: String, history: inout [ChatMessage], live: inout [LocalAssistantMessage], sessions: InlineUISessions) {
        sessions.updateSource(conversation: conversation, message: sourceMessageID, card: card)
        if let i = history.firstIndex(where: { $0.role == "assistant" && $0.id == sourceMessageID }),
           history[i].inlineCards.contains(where: { $0.id == card.id }) {
            history[i].inlineCards.accept(card)
        }
        if let i = live.firstIndex(where: { $0.backendMessageID == sourceMessageID }),
           live[i].inlineCards.contains(where: { $0.id == card.id }) {
            live[i].inlineCards.accept(card)
        }
    }
}

/// During edit/regenerate, the candidate may change a card in the still-visible
/// prefix. Publish those changes only after the history transaction succeeds.
struct InlineUIRewriteUpdates {
    private(set) var updates: [InlineUISourceUpdate] = []

    mutating func stage(_ update: InlineUISourceUpdate) {
        if let i = updates.firstIndex(where: { $0.sourceMessageID == update.sourceMessageID && $0.card.id == update.card.id }) {
            let prior = updates[i].card
            if (update.card.revision, update.card.stateRevision) >= (prior.revision, prior.stateRevision) {
                updates[i] = update
            }
        } else {
            updates.append(update)
        }
    }

    mutating func restore(_ snapshot: [InlineUISourceUpdate]) {
        updates.removeAll(keepingCapacity: true)
        snapshot.forEach { stage($0) }
    }

    mutating func takeCommitted() -> [InlineUISourceUpdate] {
        defer { updates.removeAll() }
        return updates
    }
}

