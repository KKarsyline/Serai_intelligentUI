#if DEBUG
import SwiftUI

/// 调试：固定样卡画廊。用 `--inline-card-gallery <name>`（可加 `--inline-card-gallery-bottom`）启动，
/// 把一张样卡用真实的 HostedInlineUICard 画在聊天页底色上，方便改版前后截图对照。
/// messageID 恒为 nil，所以不会有任何状态保存到网络。
enum InlineCardGalleryLaunch {
    static var request: (name: String, bottom: Bool)? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--inline-card-gallery"), i + 1 < args.count else { return nil }
        return (args[i + 1], args.contains("--inline-card-gallery-bottom"))
    }

    static var background: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--inline-card-gallery-bg"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// `--inline-card-gallery-offset <pt>`：滚到指定纵向位置，长卡分段截图后拼接用。
    static var offset: CGFloat? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--inline-card-gallery-offset"), i + 1 < args.count,
              let value = Double(args[i + 1]), value.isFinite, value >= 0 else { return nil }
        return CGFloat(value)
    }
}

/// 启动参数存在时盖满整个窗口的入口；没有参数时什么都不画。
struct InlineCardGalleryOverlay: View {
    var body: some View {
        if let request = InlineCardGalleryLaunch.request {
            InlineCardGalleryPage(name: request.name, scrollToBottom: request.bottom)
        }
        #if os(iOS)
        InlineCardPageOverlay()
        #endif
    }
}

struct InlineCardGalleryPage: View {
    let name: String
    let scrollToBottom: Bool
    @State private var sessions = InlineUISessions()
    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
        ZStack {
            // `--inline-card-gallery-bg <hex>`：换纯色底，白底黑底各拍一张可以算出带阴影的透明图。
            if let hex = InlineCardGalleryLaunch.background, let color = InlineCardAppearance.color(hex: hex) {
                color.ignoresSafeArea()
            } else {
                #if os(iOS)
                Color(.systemBackground).ignoresSafeArea()
                #else
                Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
                #endif
            }
            if let card = InlineCardGalleryFixtures.card(named: name) {
                ScrollViewReader { proxy in
                    ScrollView {
                        HostedInlineUICard(source: card)
                            .environment(\.inlineUIContext, InlineUIContext(
                                host: InlineUIHost(conversationID: "gallery", canSend: true, sessions: sessions, galleryPreview: true, send: { _, _, _ in false }),
                                owner: "gallery-\(name)", messageID: nil))
                            // 手机上 [AI name] 消息里的卡：左侧让出头像列（约 62pt），右侧约 45pt
                            #if os(iOS)
                            .padding(.leading, 62).padding(.trailing, 45)
                            #else
                            .padding(.leading, MessageBubbleMetrics.assistantAvatarSize + MessageBubbleMetrics.assistantAvatarSpacing + 24)
                            .padding(.trailing, 24)
                            .frame(maxWidth: MessageBubbleMetrics.assistantTextMaxWidth + 100, alignment: .leading)
                            #endif
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 70)
                            .padding(.bottom, 40)
                        Color.clear.frame(height: 1).id("gallery-bottom")
                    }
                    .scrollPosition($position)
                    .onAppear {
                        // Images and charts can still grow after the first pass; repeat the jump once they settle.
                        for delay in [0.8, 3.0, 6.0] {
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                if let y = InlineCardGalleryLaunch.offset { position.scrollTo(y: y) }
                                else if scrollToBottom { proxy.scrollTo("gallery-bottom", anchor: .bottom) }
                            }
                        }
                    }
                }
            }
        }
    }
}
#endif
