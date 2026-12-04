import SwiftUI

/// A corrupt or future card payload must not make its surrounding history page unreadable.
@propertyWrapper
struct InlineCardList: Codable, Equatable, Sendable {
    var wrappedValue: [InlineUICard] = []
    init(wrappedValue: [InlineUICard] = []) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws {
        guard var items = try? decoder.unkeyedContainer() else { return }
        var ids = Set<String>()
        while !items.isAtEnd {
            let child = try items.superDecoder()
            if let card = try? InlineUICard(from: child), card.validPlacement, ids.insert(card.id).inserted {
                wrappedValue.append(card)
            }
        }
    }
    func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
}

extension KeyedDecodingContainer {
    func decode(_ type: InlineCardList.Type, forKey key: Key) throws -> InlineCardList {
        try decodeIfPresent(type, forKey: key) ?? InlineCardList()
    }
}

extension Array where Element == InlineUICard {
    mutating func accept(_ card: InlineUICard) {
        guard let i = firstIndex(where: { $0.id == card.id }) else { append(card); return }
        if card.hasNewerDefinition(than: self[i]) {
            var newer = card
            if self[i].stateRevision > newer.stateRevision {
                newer.state = self[i].state
                newer.stateRevision = self[i].stateRevision
            }
            self[i] = newer
        } else if card.revision == self[i].revision && card.stateRevision > self[i].stateRevision {
            self[i].state = card.state
            self[i].stateRevision = card.stateRevision
        }
    }
}

extension InlineUICard {
    fileprivate func hasNewerDefinition(than other: InlineUICard) -> Bool {
        revision > other.revision || (revision == other.revision && (catalogId == InlineUICard.pageCatalogId && other.catalogId != catalogId || catalogId != nil && other.catalogId == nil))
    }

    var validPlacement: Bool {
        !id.isEmpty && offset >= 0 && segmentIndex >= 0 && revision >= 0 && !summary.isEmpty
    }
}

public struct InlineUIRequestAction: Encodable, Sendable {
    public let sourceMessageId: String
    public let cardId: String
    public let componentId: String
    public let name: String
    public let userMessage: String?
    public let context: [String: JSONValue]
    public let stateRevision: Int
    public let cardRevision: Int?

    init(messageID: String, action: InlineUIAction, revision: Int, cardRevision: Int? = nil) {
        sourceMessageId = messageID
        cardId = action.cardID
        componentId = action.componentID
        name = action.name
        userMessage = action.userMessage
        context = action.context
        stateRevision = revision
        self.cardRevision = cardRevision
    }
}

/// Offsets are relative to the *untrimmed* UTF-8 segment. On incompatible data show
/// the existing human-readable summary instead of carving an unrelated range out of prose.
public enum InlineUIFragment: Identifiable {
    case text(String, Int)
    case card(InlineUICard)

    public var id: String {
        switch self {
        case .text(_, let start): return "text-\(start)"
        case .card(let card): return "card-\(card.id)"
        }
    }

    public static func split(_ text: String, cards: [InlineUICard]) -> [Self] {
        let bytes = text.utf8
        var result: [Self] = []
        var cursor = bytes.startIndex
        var consumed = 0
        for card in cards.sorted(by: { $0.offset < $1.offset }) {
            guard card.offset >= consumed,
                  let start = bytes.index(cursor, offsetBy: card.offset - consumed, limitedBy: bytes.endIndex),
                  let end = bytes.index(start, offsetBy: card.summary.utf8.count, limitedBy: bytes.endIndex),
                  bytes[start..<end].elementsEqual(card.summary.utf8) else { continue }
            if cursor < start {
                result.append(.text(String(decoding: bytes[cursor..<start], as: UTF8.self), consumed))
            }
            result.append(.card(card))
            cursor = end
            consumed = card.offset + card.summary.utf8.count
        }
        if cursor < bytes.endIndex {
            result.append(.text(String(decoding: bytes[cursor...], as: UTF8.self), consumed))
        }
        return result
    }
}

struct InlineUIHost: Sendable {
    let conversationID: String
    let canSend: Bool
    let sessions: InlineUISessions
    var currentTip: @MainActor () -> String? = { nil }
    var uploadImage: IntelligentCardView.Upload?
    var speak: IntelligentCardView.Speech?
    let send: @MainActor (String, InlineUIRequestAction, [ComposerAttachment]) -> Bool
}

private struct InlineUIContextKey: EnvironmentKey {
    static let defaultValue: InlineUIContext? = nil
}

struct InlineUIContext: Sendable {
    let host: InlineUIHost
    let owner: String
    let messageID: String?
}

extension EnvironmentValues {
    var inlineUIContext: InlineUIContext? {
        get { self[InlineUIContextKey.self] }
        set { self[InlineUIContextKey.self] = newValue }
    }
}

/// Draft edits survive the live-row → backend-row transition. One queue per card
/// orders saves on both platforms; a chat action waits for the outstanding save.
@MainActor
public final class InlineUISessions {
    public typealias Save = @MainActor (String, String, String, [String: JSONValue], Int, UUID) async throws -> InlineUICard
    private let save: Save

    public init(save: @escaping Save) {
        self.save = save
    }


    #if os(iOS)
    let inkTouch = ChatInkTouch()
    #endif
    private enum Owner: Hashable {
        case run(String, String)
        case message(String, String)
    }

    private var entries = [Owner: [String: InlineUIEditSession]]()

    func session(conversation: String, owner: String, messageID: String?, card: InlineUICard) -> InlineUIEditSession {
        let provisional = Owner.run(conversation, card.runId ?? owner)
        let key = messageID.map { Owner.message(conversation, $0) } ?? provisional
        if let found = entries[key]?[card.id] { return found }
        // A history reload can render the committed row before the live row disappears.
        // Transfer its queue once. A second durable message, even one containing the
        // same copied run ID, always gets its own write destination.
        let session = messageID == nil ? nil : entries[provisional]?.removeValue(forKey: card.id)
        if entries[provisional]?.isEmpty == true { entries.removeValue(forKey: provisional) }
        let result = session ?? InlineUIEditSession(card: card, save: save)
        entries[key, default: [:]][card.id] = result
        return result
    }

    func release(conversation: String, owner: String, messageID: String?, source: InlineUICard, session: InlineUIEditSession, lease: UUID) {
        session.unmount(lease)
        let key = messageID.map { Owner.message(conversation, $0) } ?? .run(conversation, source.runId ?? owner)
        guard entries[key]?[source.id] === session, !session.hasMountedHost, session.isSettled,
              session.confirmed.stateRevision <= source.stateRevision else { return }
        entries[key]?.removeValue(forKey: source.id)
        if entries[key]?.isEmpty == true { entries.removeValue(forKey: key) }
    }

    public func updateSource(conversation: String, message: String, card: InlineUICard) {
        let durable = Owner.message(conversation, message)
        let session = entries[durable]?[card.id] ?? card.runId.flatMap { entries[.run(conversation, $0)]?[card.id] }
        session?.accept(card)
    }

    /// Leaving a chat cancels its uploads. Scrolling a cell off screen keeps its pending send alive.
    public func cancelImageSubmissions() {
        for cards in entries.values {
            for session in cards.values { session.cancelImageSubmission() }
        }
    }

    public func discardCandidate(_ localID: UUID, runID: String?, conversation: String) {
        entries.removeValue(forKey: .run(conversation, localID.uuidString))
        if let runID { entries.removeValue(forKey: .run(conversation, runID)) }
    }

    public func promote(_ local: UUID, runID: String?, to message: String?, conversation: String?) {
        guard let message, let conversation else { return }
        let destination = Owner.message(conversation, message)
        for id in [runID, local.uuidString].compactMap({ $0 }) {
            guard let moved = entries.removeValue(forKey: .run(conversation, id)) else { continue }
            for (cardID, session) in moved where entries[destination]?[cardID] == nil {
                entries[destination, default: [:]][cardID] = session
            }
        }
        guard let committed = entries[destination] else { return }
        for session in committed.values {
            session.attach(conversation: conversation, message: message)
        }
    }
}

@MainActor @Observable
final class InlineUIEditSession {
    private(set) var confirmed: InlineUICard
    private var saveError: String?
    private var actionError: String?
    var errorText: String? { saveError ?? actionError }
    private(set) var dispatching = false
    private var desired: [String: JSONValue]?
    private var desiredBase: Int?
    private var address: (conversation: String, message: String)?
    private var saving: Task<Void, Never>?
    private(set) var conflictCount = 0
    private var latestExternalRevision: Int
    @ObservationIgnored private var mountedHosts = Set<UUID>()

    func mount(_ lease: UUID) { mountedHosts.insert(lease) }
    @ObservationIgnored private var imageDispatch: Task<Void, Never>?
    func unmount(_ lease: UUID) { mountedHosts.remove(lease) }
    var submittingImage: Bool { imageDispatch != nil }
    func cancelImageSubmission() { imageDispatch?.cancel() }
    var hasMountedHost: Bool { !mountedHosts.isEmpty }
    private var pendingWrite: (id: UUID, state: [String: JSONValue], revision: Int)?

    private let save: InlineUISessions.Save

    init(card: InlineUICard, save: @escaping InlineUISessions.Save) {
        self.confirmed = card
        self.latestExternalRevision = card.stateRevision
        self.save = save
    }

    func card(for source: InlineUICard) -> InlineUICard {
        var value = confirmed.hasNewerDefinition(than: source) ? confirmed : source
        if let desired {
            value.state = desired
            value.stateRevision = max(source.stateRevision, confirmed.stateRevision)
        } else if confirmed.stateRevision > source.stateRevision {
            value.state = confirmed.state
            value.stateRevision = confirmed.stateRevision
        }
        return value
    }

    func accept(_ source: InlineUICard) {
        if source.stateRevision > confirmed.stateRevision {
            // A refresh can observe our own in-flight write just before its PATCH response.
            let isOurWrite = pendingWrite.map { $0.state == source.state && $0.revision + 1 == source.stateRevision } ?? false
            if !isOurWrite {
                latestExternalRevision = source.stateRevision
            }
        }
        if source.hasNewerDefinition(than: confirmed) {
            var newer = source
            if confirmed.stateRevision > source.stateRevision {
                newer.state = confirmed.state
                newer.stateRevision = confirmed.stateRevision
            }
            confirmed = newer
        } else if source.stateRevision > confirmed.stateRevision {
            confirmed.state = source.state
            confirmed.stateRevision = source.stateRevision
        }
    }

    func attach(conversation: String, message: String) {
        if let address, address.conversation != conversation || address.message != message {
            imageDispatch?.cancel()
        }
        address = (conversation, message)
        startSaving()
    }

    func change(_ state: [String: JSONValue], baseRevision: Int? = nil) {
        let base = baseRevision ?? confirmed.stateRevision
        guard base >= latestExternalRevision else { return }
        if state == confirmed.state && pendingWrite == nil && saving == nil { return }
        desired = state
        // A rendering callback may still carry the previous revision after our own ACK.
        // Only rebase across writes confirmed by this queue, never across a foreign edit.
        desiredBase = max(base, confirmed.stateRevision)
        actionError = nil
        saveError = nil
        startSaving()
    }

    func retry() {
        saveError = nil
        startSaving()
    }

    private func startSaving() {
        guard let address, desired != nil, saving == nil, saveError == nil else { return }
        saving = Task { @MainActor in
            defer { saving = nil }
            while let state = desired {
                // Retain exactly the same UUID/body across uncertain network retries.
                let write = pendingWrite ?? (id: UUID(), state: state, revision: desiredBase ?? confirmed.stateRevision)
                pendingWrite = write
                do {
                    let saved = try await save(address.conversation, address.message, confirmed.id, write.state, write.revision, write.id)
                    // Replaying a committed operation can return the newer card from another
                    // device. A delayed successful response can also trail a history refresh.
                    guard saved.stateRevision == write.revision + 1, saved.state == write.state,
                          confirmed.stateRevision <= saved.stateRevision else {
                        adoptConflict(saved)
                        return
                    }
                    accept(saved)
                    pendingWrite = nil
                    if desired == write.state {
                        desired = nil
                        desiredBase = nil
                    } else if desiredBase == write.revision {
                        // The next local gesture was based on our in-flight write.
                        desiredBase = saved.stateRevision
                    }
                } catch InlineUIStateError.conflict(let current) {
                    adoptConflict(current)
                    return
                } catch {
                    saveError = error.localizedDescription
                    return
                }
            }
        }
    }

    private func adoptConflict(_ current: InlineUICard) {
        accept(current)
        latestExternalRevision = confirmed.stateRevision
        conflictCount += 1
        desired = nil
        desiredBase = nil
        pendingWrite = nil
        saveError = "这张卡已在另一端更新。"
    }

    @discardableResult
    func send(_ action: InlineUIAction, source: InlineUICard? = nil, message: String, host: InlineUIHost) -> Task<Void, Never>? {
        guard host.canSend, !dispatching else { return nil }
        let visual = action.name == "serai_submit_image"
        let tappedCard = source ?? confirmed
        let conflictsAtClick = conflictCount
        let tipAtClick = host.currentTip()
        dispatching = true
        let task = Task { @MainActor in
            defer { dispatching = false; imageDispatch = nil }
            guard !Task.isCancelled else { return }
            actionError = nil
            guard visual else {
                await saving?.value
                guard conflictsAtClick == conflictCount, desired == nil else { return }
                guard confirmed.state == action.stateAtTap else {
                    conflictCount += 1
                    actionError = "卡片状态已更新，请确认数值后再发送。"
                    return
                }
                saveError = nil
                let request = InlineUIRequestAction(messageID: message, action: action, revision: confirmed.stateRevision)
                if !host.send(host.conversationID, request, []) {
                    actionError = "当前无法发送，稍后可再点一次卡片按钮。"
                }
                return
            }
            let request = InlineUIRequestAction(messageID: message, action: action, revision: action.stateRevision,
                                               cardRevision: tappedCard.revision)
            guard case .string(let target) = action.context["target"], !target.isEmpty else {
                actionError = "卡片没有指定要发送的图像。"
                return
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("att-\(UUID().uuidString)-卡片.png")
            var delivered = false
            defer { if !delivered { try? FileManager.default.removeItem(at: url) } }
            do {
                let png = try await InlineCardSnapshot.png(card: tappedCard, target: target, state: action.stateAtTap,
                                                          displayedMedia: action.displayedMedia)
                try Task.checkCancellation()
                try png.write(to: url, options: .atomic)
                guard let uploadImage = host.uploadImage else { throw CardHostError.uploadUnavailable }
                let serverID = try await uploadImage(url)
                try Task.checkCancellation()
                guard !serverID.isEmpty else { throw URLError(.badServerResponse) }
                guard confirmed.revision == tappedCard.revision else {
                    actionError = "卡片已更新，请确认后再发送图像。"
                    return
                }
                guard host.currentTip() == tipAtClick else {
                    actionError = "对话已更新，请确认后再发送图像。"
                    return
                }
                delivered = host.send(host.conversationID, request, [.init(localURL: url, serverID: serverID)])
                if !delivered { actionError = "当前无法发送，稍后可再点一次卡片按钮。" }
            } catch {
                if !Task.isCancelled { actionError = "图像发送失败，可再点一次重试。\(error.localizedDescription)" }
            }
        }
        if visual { imageDispatch = task }
        return task
    }

    var canRetry: Bool { desired != nil }
    var isSettled: Bool { desired == nil && saving == nil && !dispatching }
    func waitForSave() async { await saving?.value }
}

public enum InlineUIStateError: Error { case conflict(InlineUICard) }

struct HostedInlineUICard: View {
    @State private var lease = UUID()
    @Environment(\.self) private var environment
    let source: InlineUICard
    @Environment(\.inlineUIContext) private var context

    var body: some View {
        if let context {
            let session = context.host.sessions.session(conversation: context.host.conversationID, owner: context.owner, messageID: context.messageID, card: source)
            let card = session.card(for: source)
            let palette = InlineCardPalette.make(InlineCardAppearance(card.state["seraiStyle"]), environment: environment)
            VStack(alignment: .leading, spacing: 4) {
                InlineUICardView(card: card, canSend: context.host.canSend && context.messageID != nil && !session.dispatching,
                    onAction: { action in
                        if let message = context.messageID { session.send(action, source: card, message: message, host: context.host) }
                    },
                    onStateChange: { state, base in session.change(state, baseRevision: base) }, speak: context.host.speak)
                    #if os(iOS)
                    .environment(\.chatInkTouch, context.host.sessions.inkTouch)
                    #endif
                    .id(card.catalogId)
                    .id(session.conflictCount)
                    .disabled(session.dispatching && !session.submittingImage)
                if let error = session.errorText {
                    Text(error).font(InlineCardType.font(13)).foregroundStyle(palette.secondaryInk.color)
                    if session.canRetry { Button("重试保存") { session.retry() } }
                }
            }
            .onAppear { session.mount(lease) }
            .onDisappear {
                context.host.sessions.release(conversation: context.host.conversationID, owner: context.owner, messageID: context.messageID, source: source, session: session, lease: lease)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(card.rootProvidesPageInset ? 0 : 16)
            .modifier(InlinePageHostClip(enabled: card.catalogId == InlineUICard.pageCatalogId))
            .background {
                let shape = RoundedRectangle(cornerRadius: InlineCardRadius.host, style: .continuous)
                let background = shape.fill(palette.surface.color)
                    .overlay { shape.strokeBorder(palette.hairline.color, lineWidth: 1) }
                if InlineCardPolish.enabled {
                    background
                } else {
                    background.shadow(color: Color.black.opacity(0.09), radius: 5, y: 2)
                }
            }
            .onChange(of: source, initial: true) { _, latest in session.accept(latest) }
            .onChange(of: context.messageID, initial: true) { _, message in
                if let message { session.attach(conversation: context.host.conversationID, message: message) }
            }
            .id(ObjectIdentifier(session))
        } else {
            Text(source.summary)
        }
    }
}

private struct InlinePageHostClip: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.clipShape(RoundedRectangle(cornerRadius: InlineCardRadius.host, style: .continuous)) }
        else { content }
    }
}
