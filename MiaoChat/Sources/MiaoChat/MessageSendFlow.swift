import SwiftUI

struct UserMessageDraft {
    let text: String
    let urls: [URL]
    let attachments: [AttachmentItem]
    let attachmentIDs: [String]

    @MainActor
    init(text: String, uploadedAttachments: [ComposerAttachment]) {
        self.text = text
        self.urls = uploadedAttachments.map(\.localURL)
        self.attachments = urls.map { ChatPhoto.attachmentItem(from: $0) }
        self.attachmentIDs = uploadedAttachments.map(\.serverID)
    }

    var preview: String {
        text.isEmpty ? "[图片]" : text
    }

    func localMessage(time: String = RelativeTime.clock(Date()), bubbleVisible: Bool = false) -> LocalUserMessage {
        LocalUserMessage(text: text, attachments: attachments, time: time, bubbleVisible: bubbleVisible, createdAt: Date())
    }
}

enum UserSendReveal {
    static let bubbleDelay: TimeInterval = 0.3
    static let bubbleDelayNanoseconds: UInt64 = 300_000_000
    static let bubbleAnimation = Animation.spring(response: 0.50, dampingFraction: 0.72)

    @MainActor
    static func animate(_ updates: @escaping @MainActor () -> Void) {
        withAnimation(bubbleAnimation) {
            updates()
        }
    }

    @MainActor
    static func schedule(_ updates: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: bubbleDelayNanoseconds)
            animate(updates)
        }
    }
}
