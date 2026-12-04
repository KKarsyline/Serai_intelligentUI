import SwiftUI

public struct ComposerAttachment: Equatable, Sendable {
    public let localURL: URL
    public let serverID: String
}

enum CardHostError: LocalizedError {
    case uploadUnavailable, speechUnavailable
    var errorDescription: String? {
        switch self {
        case .uploadUnavailable: "此应用尚未提供图片上传。"
        case .speechUnavailable: "此应用尚未提供助手语音。"
        }
    }
}

public extension EnvironmentValues {
    @Entry var isDraggingMessageList = false
}

/// Displays a card inside its originating message. Keep sessions alive for the conversation.
public struct IntelligentCardView: View {
    public typealias Upload = @MainActor (URL) async throws -> String
    public typealias Speech = @MainActor (String, String) async throws -> Data
    public typealias Send = @MainActor (String, InlineUIRequestAction, [ComposerAttachment]) -> Bool

    private let card: InlineUICard
    private let context: InlineUIContext

    public init(card: InlineUICard, conversationID: String, owner: String, messageID: String?,
                sessions: InlineUISessions, canSend: Bool = true,
                currentTip: @escaping @MainActor () -> String? = { nil },
                uploadImage: Upload? = nil, speak: Speech? = nil, send: @escaping Send) {
        self.card = card
        let host = InlineUIHost(conversationID: conversationID, canSend: canSend, sessions: sessions,
                                currentTip: currentTip, uploadImage: uploadImage, speak: speak, send: send)
        context = InlineUIContext(host: host, owner: owner, messageID: messageID)
    }

    public var body: some View {
        HostedInlineUICard(source: card).environment(\.inlineUIContext, context)
    }
}
