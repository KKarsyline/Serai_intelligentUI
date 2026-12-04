import SwiftUI
import SwiftStreamingMarkdown
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

@MainActor
private func assistantAvatarView(size: CGFloat = 36) -> some View {
    ZStack {
        // roleplay 窗口：该卡自己的 [AI name] 头像优先（RoleplayChatSurface 只在聊天页可见且选中 roleplay 窗口时才有值）
        if let img = RoleplayChatSurface.shared.avatar ?? AvatarRuntime.shared.assistantThumb ?? AvatarRuntime.shared.assistantImage {
            img.resizable()
                .interpolation(.high)
                .antialiased(true)
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 0.5))
        } else {
            Circle()
                .fill(Theme.assistantAvatar)
                .frame(width: size, height: size)
            Text("N")
                .font(AppFont.garamond(size * 0.47))
                .italic()
                .foregroundStyle(Theme.assistantAvatarText)
        }
    }
    .offset(x: MessageBubbleMetrics.assistantAvatarHorizontalOffset)
}

struct CatBubbleBackground: View {
    var body: some View {
        GeometryReader { proxy in
            let topExtension: CGFloat = 8
            // 高光层已删（原本右下角一团白色光晕）；只留气泡本体
            stretchedBubble(width: proxy.size.width, height: proxy.size.height + topExtension)
                .offset(y: -topExtension)
        }
    }

    private func stretchedBubble(width: CGFloat, height: CGFloat) -> some View {
        let insets = EdgeInsets(top: 36, leading: 45, bottom: 12, trailing: 10)
        return Group {
            // 所有主题：图只做形状，统一用 userBubbleFill 染色（2026-11-16 提亮+实心）
            catBubbleImage
                .renderingMode(.template)
                .resizable(capInsets: insets, resizingMode: .stretch)
                .interpolation(.high)
                .foregroundStyle(Theme.userBubbleFill)
        }
        .frame(width: width, height: height)
    }

    private var catBubbleImage: Image {
        #if canImport(UIKit)
        if let url = resourceURL(named: "cat-bubble@2x.png"),
           let uiImage = UIImage(contentsOfFile: url.path) {
            return Image(uiImage: uiImage)
        }
        #elseif canImport(AppKit)
        if let url = resourceURL(named: "cat-bubble@2x.png"),
           let nsImage = NSImage(contentsOf: url) {
            return Image(nsImage: nsImage)
        }
        #endif

        return Image("cat-bubble", bundle: .module)
    }

    private func resourceURL(named name: String) -> URL? {
        [
            Bundle.main.resourceURL?.appendingPathComponent("MiaoChat_MiaoChat.bundle/\(name)"),
            Bundle.module.resourceURL?.appendingPathComponent(name)
        ]
        .compactMap { $0 }
        .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

enum MessageBubbleMetrics {
    #if os(iOS)
    static let textFontSize: CGFloat = 14.5
    static let lineSpacing: CGFloat = 5
    static let markdownBlockSpacing: CGFloat = 15
    static let userTextMaxWidth: CGFloat = 280
    static let userHorizontalPadding: CGFloat = 18
    static let bubbleTopPadding: CGFloat = 12
    static let bubbleBottomPadding: CGFloat = 14
    static let assistantBubbleVerticalPadding: CGFloat = 16
    static let assistantTextMaxWidth: CGFloat = 340
    static let assistantHorizontalPadding: CGFloat = 18
    static let assistantAvatarSize: CGFloat = 32
    static let assistantAvatarSpacing: CGFloat = 0   // 原 8：气泡往左加宽 8（头像本身视觉上左偏 8，间距看起来仍是 8）
    static let assistantAvatarHorizontalOffset: CGFloat = -12   // 原 -8：头像单独往左再挪 4（离屏幕左边约 16），气泡不动
    static let assistantTrailingBleed: CGFloat = 8
    static let userTrailingBleed: CGFloat = 8   // [user name]气泡往右挪 8，右边距缩小   // 气泡往右多伸 8，和[user name]气泡右缘对齐
    #else
    static let textFontSize: CGFloat = 13.5
    static let lineSpacing: CGFloat = 5.5
    static let markdownBlockSpacing: CGFloat = 5.5
    static let userTextMaxWidth: CGFloat = 420
    static let userHorizontalPadding: CGFloat = 18
    static let bubbleTopPadding: CGFloat = 13
    static let bubbleBottomPadding: CGFloat = 13
    static let assistantBubbleVerticalPadding: CGFloat = 13
    static let assistantTextMaxWidth: CGFloat = 560
    static let assistantHorizontalPadding: CGFloat = 17
    static let assistantAvatarSize: CGFloat = 36
    static let assistantAvatarSpacing: CGFloat = 12
    static let assistantAvatarHorizontalOffset: CGFloat = 0
    static let assistantTrailingBleed: CGFloat = 0
    static let userTrailingBleed: CGFloat = 0
    #endif

    static var bubbleInsets: EdgeInsets {
        EdgeInsets(
            top: assistantBubbleVerticalPadding,
            leading: assistantHorizontalPadding,
            bottom: assistantBubbleVerticalPadding,
            trailing: assistantHorizontalPadding
        )
    }

    static var userBubbleInsets: EdgeInsets {
        EdgeInsets(
            top: bubbleTopPadding,
            leading: userHorizontalPadding,
            bottom: bubbleBottomPadding,
            trailing: userHorizontalPadding
        )
    }

    static var markdownLineHeight: CGFloat {
        ceil(markdownRegularFont.ascender - markdownRegularFont.descender + markdownRegularFont.leading) + lineSpacing
    }

    static var markdownRegularFont: MDFont {
        notoFont(size: textFontSize, weight: .regular)
    }

    static var markdownBoldFont: MDFont {
        notoFont(size: textFontSize, weight: .semibold)
    }

    /// The chat body font; inline cards use the same name.
    static let bodyFontName = "Noto Sans SC"

    private static func notoFont(size: CGFloat, weight: MDFont.Weight) -> MDFont {
        MDFont(name: bodyFontName, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }
}

struct UserTextBubbleCore: View {
    let text: String

    var body: some View {
        Group {
            if text.usesCompactUserBubble {
                Text(text)
                    .font(AppFont.noto(MessageBubbleMetrics.textFontSize))
                    .foregroundStyle(Theme.userText)
                    .lineSpacing(MessageBubbleMetrics.lineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(text)
                    .font(AppFont.noto(MessageBubbleMetrics.textFontSize))
                    .foregroundStyle(Theme.userText)
                    .lineSpacing(MessageBubbleMetrics.lineSpacing)
                    .frame(maxWidth: MessageBubbleMetrics.userTextMaxWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(MessageBubbleMetrics.userBubbleInsets)
        .padding(.top, 0)
        .frame(minHeight: 46)
        .background { CatBubbleBackground() }
    }
}

struct UserBubble: View {
    let text: String
    let time: String
    var bubbleVisible: Bool = true
    var showsActions: Bool = true   // 引用窗口里的只读原文气泡传 false：不挂编辑/复制操作栏
    var branchInfo: MessageBranchInfo? = nil
    var branchSwitchDisabled: Bool = false
    var reaction: UserReactionDisplay? = nil
    var onEdit: (String, [AttachmentItem]) -> Void = { _, _ in }
    var onSwitchBranch: (String) -> Void = { _ in }

    var body: some View {
        userRow.padding(.trailing, -MessageBubbleMetrics.userTrailingBleed)   // 手机：[user name]气泡右边距缩小
    }

    private var userRow: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Spacer()
            Text(time)
                .font(AppFont.arOneRegular(11))
                .foregroundStyle(Theme.convTime)
                .wallpaperLabelGlow()
                .frame(width: 36, alignment: .leading)
            bubble
                .opacity(bubbleVisible ? 1 : 0)
                .scaleEffect(bubbleVisible ? 1 : 0.92, anchor: .bottomTrailing)
                .offset(x: bubbleVisible ? 0 : 18, y: bubbleVisible ? 0 : 14)
                .animation(UserSendReveal.bubbleAnimation, value: bubbleVisible)
        }
    }

    @ViewBuilder
    private var bubble: some View {
        let core = UserTextBubbleCore(text: text)
            .reactionSticker(reaction)
        if showsActions {
            core.messageActions(
                role: .user,
                alignment: .trailing,
                copyText: text,
                extraOffset: ReactionStickerStyle.user.actionBarOffset(for: reaction),
                branchInfo: branchInfo,
                branchSwitchDisabled: branchSwitchDisabled,
                onEdit: onEdit,
                onSwitchBranch: onSwitchBranch
            )
        } else {
            core
        }
    }
}

enum CallDurationInitiator: String, Codable, Equatable, Sendable {
    case user
    case assistant
}

struct CallDurationPresentation: Identifiable, Equatable, Sendable {
    let id: String
    let initiator: CallDurationInitiator
    let durationSeconds: Int
    let createdAt: Date
}

struct CallDurationBubble: View {
    let call: CallDurationPresentation

    var body: some View {
        switch call.initiator {
        case .user:
            HStack(alignment: .bottom, spacing: 10) {
                Spacer()
                Text(RelativeTime.clock(call.createdAt))
                    .font(AppFont.arOneRegular(11))
                    .foregroundStyle(Theme.convTime)
                    .wallpaperLabelGlow()
                    .frame(width: 36, alignment: .leading)
                callContent(foreground: Theme.userText)
                    .padding(MessageBubbleMetrics.userBubbleInsets)
                    .padding(.top, 0)
                    .frame(minHeight: 46)
                    .background { CatBubbleBackground() }
            }
        case .assistant:
            HStack(alignment: .top, spacing: MessageBubbleMetrics.assistantAvatarSpacing) {
                assistantAvatarView(size: MessageBubbleMetrics.assistantAvatarSize)
                callContent(foreground: Theme.bubbleText)
                    .padding(MessageBubbleMetrics.bubbleInsets)
                    .assistantBubbleGlass()
                Spacer()
            }
        }
    }

    private func callContent(foreground: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "phone.fill")
                .font(.system(size: 14, weight: .regular))
            Text("通话时长 \(durationText)")
                .font(AppFont.noto(MessageBubbleMetrics.textFontSize))
                .monospacedDigit()
        }
        .foregroundStyle(foreground)
        .fixedSize(horizontal: true, vertical: true)
    }

    private var durationText: String {
        let seconds = max(0, call.durationSeconds)
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

enum ChipIconKind { case think, tool }

enum AssistantBodyPart: Identifiable {
    case thinkChip(segmentIndex: Int, text: String, paragraphs: [String], timelineNodes: [ThinkTimelineNode]?, chipIcon: ChipIconKind)
    case toolChipGroup(round: Int, chipText: String, timelineNodes: [ThinkTimelineNode])
    case text(String, segmentIndex: Int)
    case voice(segmentIndex: Int)

    var id: String {
        switch self {
        case .thinkChip(let segmentIndex, _, _, _, _): return "think:\(segmentIndex)"
        case .toolChipGroup(let round, _, _): return "tool-round:\(round)"
        case .text(_, let idx): return "text:\(idx)"
        case .voice(let idx): return "voice:\(idx)"
        }
    }
}

struct AssistantBubble: View {
    let thinkText: String
    let messageText: String
    var thinkingParagraphs: [String] = [
        "先比较参考图中的字号、间距和背景色。",
        "再检查浅色和深色背景上的正文对比度。"
    ]
    var singleToolNode: ThinkTimelineNode? = nil   // 情况3：单次工具调用，单段格式里塞工具内容（无圆点）
    // 手机端：点思考胶囊改成从底部上拉面板（Chat M4），把段落交给上层；桌面端仍原地展开。
    var onShowThinkChain: ([String]) -> Void = { _ in }
    var timelineNodes: [ThinkTimelineNode]? = nil
    var onShowThinkTimeline: ([ThinkTimelineNode]) -> Void = { _ in }
    var rawArchiveEntry: RawArchiveEntry? = nil   // 非 nil 则气泡右下角显示文件夹，点击弹出该轮原文
    var onOpenRawArchive: (RawArchiveEntry) -> Void = { _ in }
    var rawArchiveOpen: Bool = false   // 该条 raw archive 弹窗是否打开（驱动文件夹开合）
    var bubbleVisible: Bool = true   // [AI name]整条气泡从左下方弹出；mock 默认直接显示，真实回复时由 false→true 触发
    var showThinkPill: Bool = true   // false：没思考记录的回复，不显示思考胶囊（只留正文）
    var chipIcon: ChipIconKind = .think   // chip 用思考星星(.think) 还是工具扳手(.tool)
    var branchInfo: MessageBranchInfo? = nil
    var branchSwitchDisabled: Bool = false
    var voiceState: MessageVoiceActionState = .idle
    var inlineVoiceSpokenText: String? = nil
    var inlineVoiceWaveform: [CGFloat] = []
    var inlineVoiceDuration: Int = 0
    var inlineVoiceProgress: CGFloat = 0
    var inlineVoicePlaying: Bool = false
    var onInlineVoicePlayPause: () -> Void = {}
    var inlineVoices: [InlineVoicePresentation] = []
    var onRoll: () -> Void = {}
    var onVoice: () -> Void = {}
    var onSwitchBranch: (String) -> Void = { _ in }
    var bodyParts: [AssistantBodyPart]? = nil
    var inlineCards: [InlineUICard] = []
    var messageTime: String = ""   // richmedia:纯图消息的时间戳(镜像[user name]侧)
    var onOpenImageLightbox: ([AttachmentItem], Int) -> Void = { _, _ in }
    @Environment(\.assistantReaction) private var assistantReaction
    @State private var isExpanded = false
    @State private var isThinkPanelVisible = false
    @State private var expandedChipIDs: Set<String> = []
    @State private var visibleChipPanelIDs: Set<String> = []

    var body: some View {
        bubbleRow.padding(.trailing, -MessageBubbleMetrics.assistantTrailingBleed)   // 手机：气泡往右多伸
    }

    @ViewBuilder
    private var bubbleRow: some View {
        if let bodyParts,
           bodyParts.contains(where: {
               if case .toolChipGroup = $0 { return true }
               if case .voice = $0 { return true }
               return false
           }) || !inlineCards.isEmpty || bodyParts.filter({ if case .text = $0 { return true }; return false }).count > 1 || !inlineVoices.isEmpty {
            multiSegmentBody(bodyParts)
        } else {
            singleSegmentBody
        }
    }

    private func voices(for segmentIndex: Int) -> [InlineVoicePresentation] {
        if !inlineVoices.isEmpty {
            return inlineVoices.filter { $0.segmentIndex == segmentIndex }
        }
        guard segmentIndex == 0,
              let spokenText = inlineVoiceSpokenText,
              !inlineVoiceWaveform.isEmpty
        else { return [] }
        return [InlineVoicePresentation(
            voice: InlineVoiceData(voiceID: "legacy-inline", audioURL: "", spokenText: spokenText, segmentIndex: 0),
            waveform: inlineVoiceWaveform,
            duration: inlineVoiceDuration,
            progress: inlineVoiceProgress,
            isPlaying: inlineVoicePlaying,
            onPlayPause: onInlineVoicePlayPause
        )]
    }

    @ViewBuilder
    private func voiceBars(_ voices: [InlineVoicePresentation]) -> some View {
        ForEach(Array(voices.enumerated()), id: \.element.id) { index, voice in
            if index > 0 {
                VoiceFadingSeparator().padding(.vertical, 8)
            }
            VoiceBar(
                spokenText: voice.voice.spokenText,
                durationSeconds: voice.duration,
                waveformSamples: voice.waveform,
                progress: voice.progress,
                isPlaying: voice.isPlaying,
                onPlayPause: voice.onPlayPause
            )
        }
    }

    @ViewBuilder
    private func multiSegmentBody(_ parts: [AssistantBodyPart]) -> some View {
        let allText = parts.compactMap { part -> String? in
            if case .text(let t, _) = part { return t }
            return nil
        }.joined(separator: "\n")

        HStack(alignment: .top, spacing: MessageBubbleMetrics.assistantAvatarSpacing) {
            assistantAvatarView(size: MessageBubbleMetrics.assistantAvatarSize)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(parts.enumerated()), id: \.element.id) { idx, part in
                    switch part {
                    case .thinkChip(_, let chipText, let paragraphs, let nodes, let icon):
                        multiSegmentChip(chipID: part.id, chipText: chipText, paragraphs: paragraphs, timelineNodes: nodes, chipIcon: icon)
                            .padding(.bottom, MessageSpacing.assistantThinkGroupToBody)

                    case .toolChipGroup(_, let chipText, let nodes):
                        multiSegmentChip(chipID: part.id, chipText: chipText, paragraphs: nil, timelineNodes: nodes, chipIcon: .tool)
                            .padding(.bottom, MessageSpacing.assistantThinkGroupToBody)

                    case .text(let t, let segmentIndex):
                        let cards = inlineCards.filter { $0.segmentIndex == segmentIndex }
                        if cards.isEmpty {
                            historyTextSegment(t, index: idx, segmentIndex: segmentIndex, parts: parts, allText: allText)
                        } else {
                            let fragments = InlineUIFragment.split(t, cards: cards)
                            if !voices(for: segmentIndex).isEmpty {
                                voiceOnlySegment(voices: voices(for: segmentIndex))
                            }
                            ForEach(fragments) { fragment in
                                switch fragment {
                                case .text(let text, _):
                                    historyTextSegment(text, index: idx, segmentIndex: segmentIndex, parts: parts, allText: allText, includeVoices: false)
                                case .card(let card):
                                    HostedInlineUICard(source: card).padding(.bottom, MessageSpacing.assistantThinkGroupToBody)
                                }
                            }
                        }
                    case .voice(let segmentIndex):
                        voiceOnlySegment(voices: voices(for: segmentIndex))
                            .padding(.bottom, MessageSpacing.assistantThinkGroupToBody)
                    }
                }
                // 网页卡固定收口:跟在所有正文气泡+思考chip 的尾部
                let tailPages = extractArtifactMedia(from: allText).pages
                if !tailPages.isEmpty {
                    AssistantArtifactPageCards(pages: tailPages)
                        .padding(.top, 6)
                }
            }
            // step3:多段顶层占位挂载 —— 尾巴是正文/chip/网页卡,
            // 条子都在整条消息最后一个元素下面([user name]的规范,完整落地)
            .reactionSticker(assistantReaction?.display, style: .assistant, onTap: assistantReaction.map { context in { context.onReact(nil) } })
            .messageActions(
                role: .assistant,
                alignment: .leading,
                copyText: allText,
                reserveSpace: true,
                branchInfo: branchInfo,
                branchSwitchDisabled: branchSwitchDisabled,
                pinned: voiceState.isActive,
                voiceState: voiceState,
                onSwitchBranch: onSwitchBranch,
                onRoll: onRoll,
                onVoice: onVoice,
                onReact: assistantReaction.map { context in { context.onReact($0) } }
            )
            Spacer()
        }
        .opacity(bubbleVisible ? 1 : 0)
        .scaleEffect(bubbleVisible ? 1 : 0.92, anchor: .bottomLeading)
        .offset(x: bubbleVisible ? 0 : -18, y: bubbleVisible ? 0 : 14)
        .animation(UserSendReveal.bubbleAnimation, value: bubbleVisible)
    }

    @ViewBuilder
    private func historyTextSegment(_ t: String, index idx: Int, segmentIndex: Int, parts: [AssistantBodyPart], allText: String, includeVoices: Bool = true) -> some View {
        let media = extractArtifactMedia(from: t)
        let trimmed = media.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let segmentVoices = includeVoices ? voices(for: segmentIndex) : []
        // 图跟正文段:小叠卡在该段正文上方;chip 自带下间距,
        // 图片头永远排在间距之后,不挤不贴(多段同理,各跟各段)
        if !media.images.isEmpty {
            AssistantArtifactAttachments(
                refs: media.images,
                hasText: true,
                onOpenImageLightbox: onOpenImageLightbox
            )
            .padding(.bottom, 12)
        }
        if !trimmed.isEmpty {
            let isLast = isLastTextPart(at: idx, in: parts)
            if isLast {
                lastTextSegment(text: trimmed, copyText: allText, voices: segmentVoices)
                    .padding(.bottom, MessageSpacing.assistantThinkGroupToBody)
            } else {
                textSegmentBubble(text: trimmed, voices: segmentVoices)
                    .padding(.bottom, MessageSpacing.assistantThinkGroupToBody)
            }
        } else if !segmentVoices.isEmpty {
            voiceOnlySegment(voices: segmentVoices)
                .padding(.bottom, MessageSpacing.assistantThinkGroupToBody)
        }
    }

    private func isLastTextPart(at index: Int, in parts: [AssistantBodyPart]) -> Bool {
        for i in stride(from: parts.count - 1, through: index + 1, by: -1) {
            if case .text(let t, _) = parts[i], !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return false
            }
        }
        if case .text(let t, _) = parts[index], !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    @ViewBuilder
    private func lastTextSegment(text: String, copyText: String, voices: [InlineVoicePresentation]) -> some View {
        if !voices.isEmpty {
            if text.isEmpty {
                voiceOnlySegment(voices: voices)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    voiceBars(voices)
                    VoiceFadingSeparator().padding(.vertical, 8)
                    Text(text)
                        .font(AppFont.noto(MessageBubbleMetrics.textFontSize))
                        .foregroundStyle(Theme.bubbleText)
                        .lineSpacing(MessageBubbleMetrics.lineSpacing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: MessageBubbleMetrics.assistantTextMaxWidth, alignment: .leading)
                .padding(MessageBubbleMetrics.bubbleInsets)
                .assistantBubbleGlass()
                .overlay(alignment: .bottomTrailing) {
                    if let entry = rawArchiveEntry {
                        RawArchiveFolder(scale: 0.13, onActivate: { onOpenRawArchive(entry) }, expanded: rawArchiveOpen)
                            .offset(x: 16, y: 14)
                    }
                }
            }
        } else {
            HStack(alignment: .bottom, spacing: 8) {
                AssistantAnswerText(text, renderer: .plainText)
                    .padding(MessageBubbleMetrics.bubbleInsets)
                    .assistantBubbleGlass()
                    .overlay(alignment: .bottomTrailing) {
                        if let entry = rawArchiveEntry {
                            RawArchiveFolder(scale: 0.13, onActivate: { onOpenRawArchive(entry) }, expanded: rawArchiveOpen)
                                .offset(x: 16, y: 14)
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func textSegmentBubble(text: String, voices: [InlineVoicePresentation]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !voices.isEmpty {
                voiceBars(voices)
                VoiceFadingSeparator().padding(.vertical, 8)
            }
            AssistantAnswerText(text, renderer: .plainText)
        }
        .frame(maxWidth: MessageBubbleMetrics.assistantTextMaxWidth, alignment: .leading)
        .padding(MessageBubbleMetrics.bubbleInsets)
        .assistantBubbleGlass()
    }

    @ViewBuilder
    private func voiceOnlySegment(voices: [InlineVoicePresentation]) -> some View {
        if !voices.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                voiceBars(voices)
            }
            .frame(maxWidth: MessageBubbleMetrics.assistantTextMaxWidth, alignment: .leading)
            .padding(MessageBubbleMetrics.bubbleInsets)
            .assistantBubbleGlass()
        }
    }

    @ViewBuilder
    private func multiSegmentChip(chipID: String, chipText: String, paragraphs: [String]?, timelineNodes: [ThinkTimelineNode]?, chipIcon: ChipIconKind) -> some View {
        let chipExpanded = expandedChipIDs.contains(chipID)
        let chipPanelVisible = visibleChipPanelIDs.contains(chipID)

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                ChipMorphIcon(
                    state: ChipIconState(glyph: chipIcon == .tool ? .forToolChipText(chipText) : .cloud, still: true),
                    animatesChanges: false
                )
                Text(chipText)
                    .font(AppFont.noto(12))
                    .foregroundStyle(Theme.thinkText)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.themed(Palette.gray8A949E, Color(hex: "AFC4C2"), Color(hex: "B0A5A8"), Palette.gray8A949E))
                    .rotationEffect(.degrees(chipExpanded ? 180 : 0))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Theme.thinkPillBg))
            .glassEffect(ThemeRuntime.shared.kind == .green ? .regular : .regular.tint(Theme.themed(Color.white, Color(hex: "F3F1EF"), Color(hex: "E0DCD8"), Color(hex: "EEECE8"))), in: .capsule)
            .contentShape(Capsule())
            .onTapGesture {
                #if os(iOS)
                if let nodes = timelineNodes {
                    onShowThinkTimeline(nodes)
                } else if let paragraphs {
                    onShowThinkChain(paragraphs)
                }
                #else
                toggleChipPanel(chipID)
                #endif
            }

            #if !os(iOS)
            if chipExpanded {
                let singleTool: ThinkTimelineNode? = {
                    guard let nodes = timelineNodes, nodes.count == 1, case .tool = nodes[0] else { return nil }
                    return nodes[0]
                }()
                let timeline: [ThinkTimelineNode]? = {
                    guard let nodes = timelineNodes, (nodes.count > 1 || (nodes.count == 1 && singleTool == nil)) else { return nil }
                    return nodes
                }()
                VStack(spacing: 0) {
                    chipPanel(paragraphs: paragraphs, singleToolNode: singleTool, timelineNodes: timeline)
                        .opacity(chipPanelVisible ? 1 : 0)
                        .scaleEffect(x: 1, y: chipPanelVisible ? 1 : 0.985, anchor: .top)
                        .scaleEffect(x: chipPanelVisible ? 1 : 0.985, y: 1, anchor: .leading)
                }
                .compositingGroup()
            }
            #endif
        }
    }

    private func toggleChipPanel(_ chipID: String) {
        if expandedChipIDs.contains(chipID) {
            withAnimation(.easeInOut(duration: 0.24)) {
                _ = visibleChipPanelIDs.remove(chipID)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
                withAnimation(.easeInOut(duration: 0.22)) {
                    _ = self.expandedChipIDs.remove(chipID)
                }
            }
        } else {
            withAnimation(.easeInOut(duration: 0.24)) {
                _ = expandedChipIDs.insert(chipID)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
                withAnimation(.easeInOut(duration: 0.24)) {
                    _ = self.visibleChipPanelIDs.insert(chipID)
                }
            }
        }
    }

    private var singleSegmentBody: some View {
        HStack(alignment: .top, spacing: MessageBubbleMetrics.assistantAvatarSpacing) {
            // Avatar
            assistantAvatarView(size: MessageBubbleMetrics.assistantAvatarSize)

            VStack(alignment: .leading, spacing: 0) {
                if showThinkPill {
                VStack(alignment: .leading, spacing: 7) {
                    // Think pill —— 点击展开/折叠思考链
                    // Think pill —— 钉死不动，点击展开/折叠
                    HStack(spacing: 7) {
                        ChipMorphIcon(
                            state: ChipIconState(glyph: chipIcon == .tool ? .forToolChipText(thinkText) : .cloud, still: true),
                            animatesChanges: false
                        )
                        Text(thinkText)
                            .font(AppFont.noto(12))
                            .foregroundStyle(Theme.thinkText)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9))
                            .foregroundStyle(Theme.themed(Palette.gray8A949E, Color(hex: "AFC4C2"), Color(hex: "B0A5A8"), Palette.gray8A949E))
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Theme.thinkPillBg))
                    .glassEffect(ThemeRuntime.shared.kind == .green ? .regular : .regular.tint(Theme.themed(Color.white, Color(hex: "F3F1EF"), Color(hex: "E0DCD8"), Color(hex: "EEECE8"))), in: .capsule)
                    .contentShape(Capsule())
                    .onTapGesture {
                        #if os(iOS)
                        if let timelineNodes {
                            onShowThinkTimeline(timelineNodes)
                        } else if let singleToolNode {
                            // 单个工具调用也在时间线面板中展示。
                            onShowThinkTimeline([singleToolNode])
                        } else {
                            onShowThinkChain(thinkingParagraphs)   // 手机：上拉 Chat M4 面板
                        }
                        #else
                        toggleThinkPanel()                     // 桌面：原地卷帘展开
                        #endif
                    }

                    if isExpanded {
                        VStack(spacing: 0) {
                            thinkPanel
                                .opacity(isThinkPanelVisible ? 1 : 0)
                                .scaleEffect(
                                    x: 1,
                                    y: isThinkPanelVisible ? 1 : 0.985,
                                    anchor: .top
                                )
                                .scaleEffect(
                                    x: isThinkPanelVisible ? 1 : 0.985,
                                    y: 1,
                                    anchor: .leading
                                )
                        }
                        .compositingGroup()
                    }
                }
                .padding(.bottom, MessageSpacing.assistantThinkGroupToBody)
                }

                if let spokenText = inlineVoiceSpokenText, !inlineVoiceWaveform.isEmpty {
                    if messageText.isEmpty {
                        HStack(alignment: .bottom, spacing: 8) {
                            VoiceBar(
                                spokenText: spokenText,
                                durationSeconds: inlineVoiceDuration,
                                waveformSamples: inlineVoiceWaveform,
                                progress: inlineVoiceProgress,
                                isPlaying: inlineVoicePlaying,
                                onPlayPause: onInlineVoicePlayPause
                            )
                            .frame(maxWidth: MessageBubbleMetrics.assistantTextMaxWidth, alignment: .leading)
                            .padding(MessageBubbleMetrics.bubbleInsets)
                            .assistantBubbleGlass()
                        }
                    } else {
                        HStack(alignment: .bottom, spacing: 8) {
                            VStack(alignment: .leading, spacing: 0) {
                                VoiceBar(
                                    spokenText: spokenText,
                                    durationSeconds: inlineVoiceDuration,
                                    waveformSamples: inlineVoiceWaveform,
                                    progress: inlineVoiceProgress,
                                    isPlaying: inlineVoicePlaying,
                                    onPlayPause: onInlineVoicePlayPause
                                )
                                VoiceFadingSeparator()
                                    .padding(.vertical, 8)
                                Text(messageText)
                                    .font(AppFont.noto(MessageBubbleMetrics.textFontSize))
                                    .foregroundStyle(Theme.bubbleText)
                                    .lineSpacing(MessageBubbleMetrics.lineSpacing)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: MessageBubbleMetrics.assistantTextMaxWidth, alignment: .leading)
                            .padding(MessageBubbleMetrics.bubbleInsets)
                            .assistantBubbleGlass()
                            .overlay(alignment: .bottomTrailing) {
                                if let entry = rawArchiveEntry {
                                    RawArchiveFolder(scale: 0.13, onActivate: { onOpenRawArchive(entry) }, expanded: rawArchiveOpen)
                                        .offset(x: 16, y: 14)
                                }
                            }
                        }
                    }
                } else if !messageText.isEmpty {
                    // Bubble (no inline voice)。richmedia-20260703 v3:正文里的
                    // ![图](url) 照[user name]三种 preview 结构镜像(纯图单张/叠放带
                    // 时间,图文小叠卡+引线在正文上方);artifacts 网页链接抽成
                    // 独立小卡,跟在整条消息气泡后面([user name]参考图样式)。
                    let media = extractArtifactMedia(from: messageText)
                    if !media.images.isEmpty, media.text.isEmpty, media.pages.isEmpty {
                        AssistantArtifactAttachments(
                            refs: media.images,
                            time: messageTime,
                            hasText: false,
                            onOpenImageLightbox: onOpenImageLightbox
                        )
                    } else {
                        // 图片头+正文+网页卡是一个整体:messageActions 挂在整体
                        // 上,edit 悬浮条浮现在网页卡下面([user name]定的结构)
                        VStack(alignment: .leading, spacing: 10) {
                            if !media.images.isEmpty {
                                AssistantArtifactAttachments(
                                    refs: media.images,
                                    hasText: true,
                                    onOpenImageLightbox: onOpenImageLightbox
                                )
                                .padding(.bottom, 2)
                            }
                            if !media.text.isEmpty {
                                HStack(alignment: .bottom, spacing: 8) {
                                    assistantTextBubble(media.text)
                                        .overlay(alignment: .bottomTrailing) {
                                            if let entry = rawArchiveEntry {
                                                RawArchiveFolder(scale: 0.13, onActivate: { onOpenRawArchive(entry) }, expanded: rawArchiveOpen)
                                                    .offset(x: 16, y: 14)
                                            }
                                        }
                                }
                            }
                            if !media.pages.isEmpty {
                                AssistantArtifactPageCards(pages: media.pages)
                            }
                        }
                    }
                }
            }
            // step2:单段顶层占位挂载 —— edit 栏跟整条消息走,
            // 尾巴是正文/语音/网页卡,条子都在最后一个元素下面
            .reactionSticker(assistantReaction?.display, style: .assistant, onTap: assistantReaction.map { context in { context.onReact(nil) } })
            .messageActions(
                role: .assistant,
                alignment: .leading,
                copyText: messageText.isEmpty ? (inlineVoiceSpokenText ?? "") : messageText,
                reserveSpace: true,
                branchInfo: branchInfo,
                branchSwitchDisabled: branchSwitchDisabled,
                pinned: voiceState.isActive,
                voiceState: voiceState,
                onSwitchBranch: onSwitchBranch,
                onRoll: onRoll,
                onVoice: onVoice,
                onReact: assistantReaction.map { context in { context.onReact($0) } }
            )
            Spacer()
        }
        .opacity(bubbleVisible ? 1 : 0)
        .scaleEffect(bubbleVisible ? 1 : 0.92, anchor: .bottomLeading)
        .offset(x: bubbleVisible ? 0 : -18, y: bubbleVisible ? 0 : 14)
        .animation(UserSendReveal.bubbleAnimation, value: bubbleVisible)
    }

    private func toggleThinkPanel() {
        if isExpanded {
            withAnimation(.easeInOut(duration: 0.24)) {
                isThinkPanelVisible = false
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
                withAnimation(.easeInOut(duration: 0.22)) {
                    isExpanded = false
                }
            }
        } else {
            withAnimation(.easeInOut(duration: 0.24)) {
                isExpanded = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
                withAnimation(.easeInOut(duration: 0.24)) {
                    isThinkPanelVisible = true
                }
            }
        }
    }

    private var thinkPanel: some View {
        chipPanel(paragraphs: thinkingParagraphs, singleToolNode: singleToolNode, timelineNodes: timelineNodes)
    }

    @ViewBuilder
    private func chipPanel(paragraphs: [String]?, singleToolNode: ThinkTimelineNode?, timelineNodes: [ThinkTimelineNode]?) -> some View {
        Group {
            if let timelineNodes, timelineNodes.count > 1 {
                ThinkTimelinePanel(nodes: timelineNodes)
            } else {
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.thinkBarLine)
                        .frame(width: 2)

                    VStack(alignment: .leading, spacing: 7) {
                        if let singleToolNode, case .tool(let title, let lines) = singleToolNode {
                            ToolCallBlock(title: title, lines: lines, bodyColor: Theme.thinkBodyText)
                        } else if let timelineNodes, timelineNodes.count == 1 {
                            switch timelineNodes[0] {
                            case .thought(let text):
                                Text(ThinkingPresentation.displayText(text))
                                    .font(AppFont.noto(12.5))
                                    .foregroundStyle(Theme.thinkBodyText)
                                    .lineSpacing(6)
                                    .fixedSize(horizontal: false, vertical: true)
                            case .tool(let title, let lines):
                                ToolCallBlock(title: title, lines: lines, bodyColor: Theme.thinkBodyText)
                            }
                        } else if let paragraphs {
                            ForEach(paragraphs.indices, id: \.self) { i in
                                Text(paragraphs[i])
                                    .font(AppFont.noto(12.5))
                                    .foregroundStyle(Theme.thinkBodyText)
                                    .lineSpacing(6)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(maxWidth: MessageBubbleMetrics.assistantTextMaxWidth, alignment: .leading)
        .background {
            ZStack {
                UnevenRoundedRectangle(cornerRadii: .init(topLeading: 8, bottomLeading: 20, bottomTrailing: 20, topTrailing: 20))
                    .fill(.ultraThinMaterial)
                UnevenRoundedRectangle(cornerRadii: .init(topLeading: 8, bottomLeading: 20, bottomTrailing: 20, topTrailing: 20))
                    .fill(.white.opacity(0.55))
            }
        }
        .overlay(
            UnevenRoundedRectangle(cornerRadii: .init(topLeading: 8, bottomLeading: 20, bottomTrailing: 20, topTrailing: 20))
                .stroke(.white.opacity(0.95), lineWidth: 0.6)
        )
    }

    @ViewBuilder
    private func assistantTextBubble(_ text: String) -> some View {
        AssistantAnswerText(text, renderer: .plainText)
            .padding(MessageBubbleMetrics.bubbleInsets)
            .assistantBubbleGlass()
    }
}

struct StreamingBubble: View {
    var body: some View {
        HStack(alignment: .top, spacing: MessageBubbleMetrics.assistantAvatarSpacing) {
            assistantAvatarView(size: MessageBubbleMetrics.assistantAvatarSize)
            HStack(spacing: 7) {
                ThinkIcon(isDone: false)
                Text("正在思考…")
                    .font(AppFont.noto(12))
                    .foregroundStyle(Theme.thinkText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Theme.thinkPillBg))
            .glassEffect(ThemeRuntime.shared.kind == .green ? .regular : .regular.tint(Theme.themed(Color.white, Color(hex: "F3F1EF"), Color(hex: "E0DCD8"), Color(hex: "EEECE8"))), in: .capsule)
            Spacer()
        }
    }
}

struct MessageBranchSwitcher: View {
    let info: MessageBranchInfo
    var isDisabled = false
    let onSwitch: (String) -> Void

    var body: some View {
        HStack(spacing: 5) {
            Text(info.label)
            branchButton(title: "<", targetID: info.targetID(delta: -1))
            branchButton(title: ">", targetID: info.targetID(delta: 1))
        }
        .font(AppFont.arOneRegular(11))
        .foregroundStyle(Theme.convTime)
        .frame(height: 14)
        .fixedSize()
        .opacity(isDisabled ? 0.55 : 1)
    }

    @ViewBuilder
    private func branchButton(title: String, targetID: String?) -> some View {
        Button {
            if let targetID, !isDisabled {
                onSwitch(targetID)
            }
        } label: {
            Text(title)
                .font(AppFont.arOneRegular(11))
                .foregroundStyle(Theme.convTime.opacity(targetID == nil || isDisabled ? 0.32 : 1))
                .frame(width: 8, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(targetID == nil || isDisabled)
    }
}

struct LiveAssistantBubble: View {
    let message: LocalAssistantMessage
    var onRoll: () -> Void = {}
    var onSwitchBranch: (String) -> Void = { _ in }
    var onShowLiveThinkTimeline: (UUID, [LiveThinkNode]) -> Void = { _, _ in }   // 带上消息 id：sheet 反查内容认准被点的这条，不再猜「当前流式那条」
    var inlineVoiceSpokenText: String? = nil
    var inlineVoiceWaveform: [CGFloat] = []
    var inlineVoiceDuration: Int = 0
    var inlineVoiceProgress: CGFloat = 0
    var inlineVoicePlaying: Bool = false
    var onInlineVoicePlayPause: () -> Void = {}
    var inlineVoices: [InlineVoicePresentation] = []
    var onOpenImageLightbox: ([AttachmentItem], Int) -> Void = { _, _ in }
    #if os(iOS)
    @State private var isExpanded = false
    #else
    @State private var isExpanded = true
    #endif
    @State private var expandedLiveChipIDs: Set<String> = []
    @Environment(\.assistantReaction) private var assistantReaction

    private var runningToolName: String? {
        for node in visibleNodes {
            if case .tool(let name, .running) = node.kind {
                return node.toolDetail ?? name
            }
        }
        return nil
    }

    private var isMultiSegment: Bool {
        if inlineVoices.contains(where: { $0.segmentIndex > 0 }) { return true }
        guard message.answerSegments.count > 1 else { return false }
        return message.answerSegments.dropLast().contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    // send_voice 由语音条自己呈现，不进任何工具胶囊也不进思考面板——分轮那份一直是
    // 这么过滤的，单段与前导组也要一样，否则会写成「调用了 send_voice」、
    // 面板里还会摊开它的原始 JSON。
    private var visibleNodes: [LiveThinkNode] {
        message.nodes.filter { node in
            if case .tool(let name, _) = node.kind { return name != "send_voice" }
            return true
        }
    }

    private var leadingActionNodes: [LiveThinkNode] {
        visibleNodes.filter { $0.toolRound == nil }
    }

    private var toolNodesByRound: [Int: [LiveThinkNode]] {
        Dictionary(grouping: message.nodes.filter { $0.toolRound != nil }, by: { $0.toolRound! })
    }

    private func voices(for segmentIndex: Int) -> [InlineVoicePresentation] {
        if !inlineVoices.isEmpty {
            return inlineVoices.filter { $0.segmentIndex == segmentIndex }
        }
        guard segmentIndex == 0,
              let spokenText = inlineVoiceSpokenText,
              !inlineVoiceWaveform.isEmpty
        else { return [] }
        return [InlineVoicePresentation(
            voice: InlineVoiceData(voiceID: "legacy-live-inline", audioURL: "", spokenText: spokenText, segmentIndex: 0),
            waveform: inlineVoiceWaveform,
            duration: inlineVoiceDuration,
            progress: inlineVoiceProgress,
            isPlaying: inlineVoicePlaying,
            onPlayPause: onInlineVoicePlayPause
        )]
    }

    private var hasInlineVoice: Bool {
        !inlineVoices.isEmpty || (inlineVoiceSpokenText != nil && !inlineVoiceWaveform.isEmpty)
    }

    @ViewBuilder
    private func voiceBars(_ voices: [InlineVoicePresentation]) -> some View {
        ForEach(Array(voices.enumerated()), id: \.element.id) { index, voice in
            if index > 0 {
                VoiceFadingSeparator().padding(.vertical, 8)
            }
            VoiceBar(
                spokenText: voice.voice.spokenText,
                durationSeconds: voice.duration,
                waveformSamples: voice.waveform,
                progress: voice.progress,
                isPlaying: voice.isPlaying,
                onPlayPause: voice.onPlayPause
            )
        }
    }

    var body: some View {
        liveRow.padding(.trailing, -MessageBubbleMetrics.assistantTrailingBleed)   // 手机：气泡往右多伸
    }

    private var liveRow: some View {
        HStack(alignment: .top, spacing: MessageBubbleMetrics.assistantAvatarSpacing) {
            assistantAvatarView(size: MessageBubbleMetrics.assistantAvatarSize)

            if message.inlineCards.isEmpty {
                liveSegments
            } else {
                liveSegments
                    .reactionSticker(assistantReaction?.display, style: .assistant, onTap: assistantReaction.map { context in { context.onReact(nil) } })
                    .messageActions(
                        role: .assistant, alignment: .leading, copyText: message.answerText,
                        reserveSpace: true, branchInfo: message.branchInfo,
                        branchSwitchDisabled: message.branchSwitchDisabled,
                        onSwitchBranch: onSwitchBranch, onRoll: onRoll,
                        onReact: assistantReaction.map { context in { context.onReact($0) } }
                    )
            }

            Spacer()
        }
        .opacity(message.bubbleVisible ? 1 : 0)
        .scaleEffect(message.bubbleVisible ? 1 : 0.92, anchor: .bottomLeading)
        .offset(x: message.bubbleVisible ? 0 : -18, y: message.bubbleVisible ? 0 : 14)
        .animation(UserSendReveal.bubbleAnimation, value: message.bubbleVisible)
    }

    // 单段回复中思考和工具节点共用的胶囊。
    @ViewBuilder
    private var liveSegments: some View {
        VStack(alignment: .leading, spacing: 0) { liveBodyContent }
    }

    private var liveSingleChip: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                liveChipContent
                Image(systemName: "chevron.down")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.themed(Palette.gray8A949E, Color(hex: "AFC4C2"), Color(hex: "B0A5A8"), Palette.gray8A949E))
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Theme.thinkPillBg))
            .glassEffect(ThemeRuntime.shared.kind == .green ? .regular : .regular.tint(Theme.themed(Color.white, Color(hex: "F3F1EF"), Color(hex: "E0DCD8"), Color(hex: "EEECE8"))), in: .capsule)
            .contentShape(Capsule())
            .onTapGesture {
                #if os(iOS)
                onShowLiveThinkTimeline(message.id, visibleNodes)
                #else
                withAnimation(.easeInOut(duration: 0.22)) {
                    isExpanded.toggle()
                }
                #endif
            }

            #if !os(iOS)
            if isExpanded, !visibleNodes.isEmpty {
                liveChipPanel(nodes: visibleNodes)
                    .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
            }
            #endif
        }
        .padding(.bottom, MessageSpacing.assistantThinkGroupToBody)
    }

    // 单段与多段共用同一副骨架：顶部胶囊槽 + ForEach(0...maxIdx)。第 i 段的回答气泡
    // 在两种形态、末段/非末段之间始终是同一个结构位置、同一条视图路径（liveAnswerSegment），
    // 差别全部以「值」表达，所以单段→多段、末段→非末段都不会重建 AssistantAnswerText，
    // 流式 Markdown 源也不会从空文档重新解析。胶囊没有重状态，仍按形态 if/else。
    @ViewBuilder
    private var liveBodyContent: some View {
        let multi = isMultiSegment || !message.inlineCards.isEmpty
        let hasLeadingActions = !leadingActionNodes.isEmpty
        let maxSeg = message.answerSegments.count - 1
        let maxToolRound = toolNodesByRound.keys.max() ?? 0
        let maxVoiceSegment = inlineVoices.map(\.segmentIndex).max() ?? 0
        let maxIdx = multi ? max(maxSeg, max(maxToolRound, maxVoiceSegment)) : 0
        let lastAnswerIndex = message.answerSegments.lastIndex {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let lastVoiceIndex = inlineVoices.map(\.segmentIndex).max()
        let lastContentIndex = max(lastAnswerIndex ?? -1, lastVoiceIndex ?? -1)

        if multi {
            // 只在真有前导节点时才画这颗胶囊：原来那个 || 分支会在「工具跑完但流没结束」
            // 时凭空画一颗空胶囊，done 时又消失，气泡跟着上下跳两次。
            // 走 liveToolChip 是为了让开场就调工具的那组显示工具名和 MCP 图标，
            // 而不是一律写成「思考过程」——它自己会按组内节点判断文案与活动态。
            if hasLeadingActions {
                liveToolChip(nodes: leadingActionNodes, round: 0)
                    .padding(.bottom, MessageSpacing.assistantThinkGroupToBody)
            }
        } else if !visibleNodes.isEmpty {
            liveSingleChip
        }

        ForEach(0...maxIdx, id: \.self) { i in
            let segText = multi
                ? (i < message.answerSegments.count
                    ? message.answerSegments[i].trimmingCharacters(in: .whitespacesAndNewlines)
                    : "")
                : message.answerText
            let segmentVoices = voices(for: i)
            let hasContent = multi
                ? (!segText.isEmpty || !segmentVoices.isEmpty)
                : (!message.answerText.isEmpty || hasInlineVoice)
            let cards = message.inlineCards.filter { $0.segmentIndex == i }
            if !cards.isEmpty, message.answerSegments.indices.contains(i) {
                let fragments = InlineUIFragment.split(message.answerSegments[i], cards: cards)
                ForEach(fragments) { fragment in
                    switch fragment {
                    case .text(let text, _):
                        liveAnswerSegment(text: text, copyOverride: message.answerText, inMultiSegment: true,
                                          isFinal: i == lastContentIndex && fragment.id == fragments.last?.id,
                                          voices: [])
                    case .card(let card):
                        HostedInlineUICard(source: card).padding(.bottom, MessageSpacing.assistantThinkGroupToBody)
                    }
                }
                if !segmentVoices.isEmpty { voiceBars(segmentVoices) }
            } else if hasContent {
                liveAnswerSegment(
                    text: segText,
                    copyOverride: multi && !message.answerText.isEmpty ? message.answerText : nil,
                    inMultiSegment: multi,
                    isFinal: !multi || i == lastContentIndex,
                    voices: segmentVoices
                )
            }
            if multi {
                let round = i + 1
                if let roundNodes = toolNodesByRound[round]?.filter({ if case .tool(let n, _) = $0.kind { return n != "send_voice" }; return true }), !roundNodes.isEmpty {
                    liveToolChip(nodes: roundNodes, round: round)
                        .padding(.bottom, MessageSpacing.assistantThinkGroupToBody)
                }
            }
        }
    }

    // 一段回答。末段（isFinal）与非末段、单段与多段走同一条视图路径，差别只是值：
    // - 下间距：多段每段 assistantThinkGroupToBody，单段 0（padding 0 不占位）。
    // - 语音+正文外层 frame：只有末段带语音时限宽，其余 maxWidth: nil（与不加 frame 等价）。
    // - 贴纸与功能条：只末段有（reaction 传 nil、messageActions isEnabled=false 均为惰性）。
    // copyOverride：多段时功能条要复制整条回复，不是当前这一段。
    // 整体裹一层 VStack —— ViewBuilder 吐多个兄弟视图时，调用点的 .padding 会
    // 逐个作用到每一个上面，包一层才让外面那份下间距只加一次。
    // inMultiSegment：多段时图卡一律用小叠卡（历史侧 multiSegmentBody 写死 hasText: true），
    // 单段则照历史单段那样，只有「图片之外什么都没有」才用大卡。
    @ViewBuilder
    private func liveAnswerSegment(text: String, copyOverride: String? = nil, inMultiSegment: Bool, isFinal: Bool, voices: [InlineVoicePresentation]) -> some View {
        let media = extractArtifactMedia(from: text)
        let bodyText = media.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ownsActions = isFinal && message.inlineCards.isEmpty
        let copyText = copyOverride ?? (text.isEmpty ? (voices.first?.voice.spokenText ?? inlineVoiceSpokenText ?? "") : text)
        let imageHasText = inMultiSegment || !(bodyText.isEmpty && media.pages.isEmpty)
        VStack(alignment: .leading, spacing: 0) {
            if !media.images.isEmpty {
                AssistantArtifactAttachments(
                    refs: media.images,
                    hasText: imageHasText,
                    onOpenImageLightbox: onOpenImageLightbox
                )
                .padding(.bottom, 12)
            }

            if !bodyText.isEmpty || !voices.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if !voices.isEmpty {
                        voiceBars(voices)
                        if !bodyText.isEmpty {
                            VoiceFadingSeparator()
                                .padding(.vertical, 8)
                        }
                    }
                    if !bodyText.isEmpty {
                        AssistantAnswerText(bodyText)
                    }
                }
                .frame(maxWidth: isFinal && !voices.isEmpty ? MessageBubbleMetrics.assistantTextMaxWidth : nil, alignment: .leading)
                .padding(MessageBubbleMetrics.bubbleInsets)
                .assistantBubbleGlass()
            }

            if !media.pages.isEmpty {
                AssistantArtifactPageCards(pages: media.pages)
                    .padding(.top, 6)
            }
        }
        // 功能条挂在「图+正文+网页卡」这一整组上，与历史侧同构：挂在内层气泡上的话，
        // 正文被 artifact 抽空时整条功能条会消失，有网页卡时又会被卡片压住。
        .reactionSticker(ownsActions ? assistantReaction?.display : nil, style: .assistant, onTap: ownsActions ? assistantReaction.map { context in { context.onReact(nil) } } : nil)
        .messageActions(
            role: .assistant,
            alignment: .leading,
            copyText: copyText,
            branchInfo: message.branchInfo,
            branchSwitchDisabled: message.branchSwitchDisabled,
            onSwitchBranch: onSwitchBranch,
            onRoll: onRoll,
            onReact: assistantReaction.map { context in { context.onReact($0) } },
            isEnabled: ownsActions
        )
        .padding(.bottom, inMultiSegment ? MessageSpacing.assistantThinkGroupToBody : 0)
    }

    @ViewBuilder
    private func liveChipPanel(nodes: [LiveThinkNode]) -> some View {
        let allNodes: [ThinkTimelineNode] = nodes.compactMap { node in
            switch node.kind {
            case .thought(let text, _):
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return .thought(text)
            case .tool(let name, let status):
                switch status {
                case .finished(let lines): return .tool(title: "调用 \(name)", lines: lines)
                case .running: return .tool(title: "正在调用 \(name)", lines: ["运行中…"])
                case .failed(let msg): return .tool(title: "调用 \(name)", lines: ["失败：\(msg)"])
                }
            }
        }

        Group {
            if allNodes.count > 1 {
                ThinkTimelinePanel(nodes: allNodes)
            } else if allNodes.count == 1 {
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.thinkBarLine)
                        .frame(width: 2)
                    VStack(alignment: .leading, spacing: 7) {
                        switch allNodes[0] {
                        case .thought(let text):
                            Text(ThinkingPresentation.displayText(text))
                                .font(AppFont.noto(12.5))
                                .foregroundStyle(Theme.thinkBodyText)
                                .lineSpacing(6)
                                .fixedSize(horizontal: false, vertical: true)
                        case .tool(let title, let lines):
                            ToolCallBlock(title: title, lines: lines, bodyColor: Theme.thinkBodyText)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(maxWidth: MessageBubbleMetrics.assistantTextMaxWidth, alignment: .leading)
        .background {
            ZStack {
                UnevenRoundedRectangle(cornerRadii: .init(topLeading: 8, bottomLeading: 20, bottomTrailing: 20, topTrailing: 20))
                    .fill(.ultraThinMaterial)
                UnevenRoundedRectangle(cornerRadii: .init(topLeading: 8, bottomLeading: 20, bottomTrailing: 20, topTrailing: 20))
                    .fill(.white.opacity(0.55))
            }
        }
        .overlay(
            UnevenRoundedRectangle(cornerRadii: .init(topLeading: 8, bottomLeading: 20, bottomTrailing: 20, topTrailing: 20))
                .stroke(.white.opacity(0.95), lineWidth: 0.6)
        )
    }

    // 单段胶囊的状态：完成 → 静止云朵「思考过程」；有工具在跑 → 该工具的图标；
    // 正在思考 → 云朵动画；思考停了、正文已经在出 → 回到静止云朵（不再一直显示「正在思考」）。
    private var singleChipStatus: ChipStatus {
        if message.isDone {
            return ChipStatus(icon: ChipIconState(glyph: .cloud, still: true), label: "思考过程")
        }
        if let runningToolName {
            return ChipStatus(icon: ChipIconState(glyph: .forTool(runningToolName), still: false),
                              label: "正在调用 \(ChipToolName.display(runningToolName))")
        }
        let isThinking = visibleNodes.contains { node in
            if case .thought(_, true) = node.kind { return true }
            return false
        }
        if !isThinking, !message.answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ChipStatus(icon: ChipIconState(glyph: .cloud, still: true), label: "思考过程")
        }
        return ChipStatus(icon: ChipIconState(glyph: .cloud, still: false), label: "正在思考")
    }

    private var liveChipContent: some View {
        ChipStatusLabel(target: singleChipStatus)
    }

    @ViewBuilder
    private func liveToolChip(nodes: [LiveThinkNode], round: Int) -> some View {
        let chipID = "live-tool:\(round)"
        // round 0 是前导组，与单段路径是同一颗胶囊的两种形态，展开态必须共用
        // isExpanded（桌面默认展开）；否则单段转多段那一刻，正在读的思考面板会当场收起。
        let chipExpanded = round == 0 ? isExpanded : expandedLiveChipIDs.contains(chipID)
        let toolNames = nodes.compactMap { node -> String? in
            if case .tool(let name, _) = node.kind { return node.toolDetail ?? name }
            return nil
        }
        let names = ChipToolName.joined(toolNames)
        let isActive = nodes.contains { node in
            switch node.kind {
            case .thought(_, let isStreaming): return isStreaming
            case .tool(_, .running): return true
            default: return false
            }
        }
        let runningTool = nodes.lazy.compactMap { node -> String? in
            if case .tool(let name, .running) = node.kind { return node.toolDetail ?? name }
            return nil
        }.first
        let status: ChipStatus = {
            if toolNames.isEmpty {
                return ChipStatus(icon: ChipIconState(glyph: .cloud, still: !isActive), label: isActive ? "正在思考" : "思考过程")
            }
            let glyph = ChipGlyph.forTool(runningTool ?? toolNames[0])
            return ChipStatus(icon: ChipIconState(glyph: glyph, still: !isActive),
                              label: isActive ? "正在调用 \(names)" : "调用了 \(names)")
        }()

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                ChipStatusLabel(target: status)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.themed(Palette.gray8A949E, Color(hex: "AFC4C2"), Color(hex: "B0A5A8"), Palette.gray8A949E))
                    .rotationEffect(.degrees(chipExpanded ? 180 : 0))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Theme.thinkPillBg))
            .glassEffect(ThemeRuntime.shared.kind == .green ? .regular : .regular.tint(Theme.themed(Color.white, Color(hex: "F3F1EF"), Color(hex: "E0DCD8"), Color(hex: "EEECE8"))), in: .capsule)
            .contentShape(Capsule())
            .onTapGesture {
                #if os(iOS)
                onShowLiveThinkTimeline(message.id, nodes)
                #else
                withAnimation(.easeInOut(duration: 0.22)) {
                    if round == 0 {
                        isExpanded.toggle()
                    } else if chipExpanded {
                        _ = expandedLiveChipIDs.remove(chipID)
                    } else {
                        _ = expandedLiveChipIDs.insert(chipID)
                    }
                }
                #endif
            }

            #if !os(iOS)
            if chipExpanded, !nodes.isEmpty {
                liveChipPanel(nodes: nodes)
                    .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
            }
            #endif
        }
    }
}

private enum AssistantAnswerRenderer {
    case plainText
    case streamingMarkdown
}

private struct AssistantAnswerText: View {
    let text: String
    let renderer: AssistantAnswerRenderer
    @StateObject private var source: MiaoMarkdownStreamSource
    @State private var browserPage: ArtifactPageRef?

    init(_ text: String, renderer: AssistantAnswerRenderer = .streamingMarkdown) {
        self.text = text
        self.renderer = renderer
        _source = StateObject(wrappedValue: MiaoMarkdownStreamSource(initialText: text))
    }

    var body: some View {
        Group {
            if text.usesCompactAssistantBubble {
                Text(text)
                    .font(AppFont.noto(MessageBubbleMetrics.textFontSize))
                    .foregroundStyle(Theme.bubbleText)
                    .lineSpacing(MessageBubbleMetrics.lineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            } else if renderer == .plainText {
                SynchronousMarkdownBubbleText(text: text, config: .miaoChatBubbleText)
                    .frame(minWidth: 0, maxWidth: MessageBubbleMetrics.assistantTextMaxWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                StreamedMarkdownView(source: source, config: .miaoChatBubbleText)
                    .frame(minWidth: 0, maxWidth: MessageBubbleMetrics.assistantTextMaxWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            source.update(text)
        }
        .onChange(of: text) { _, newValue in
            source.update(newValue)
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
                return .systemAction
            }
            browserPage = ArtifactPageRef(
                label: url.host ?? url.absoluteString,
                url: url.absoluteString
            )
            return .handled
        })
        #if os(iOS)
        .fullScreenCover(item: $browserPage) { page in
            ArtifactBrowserView(page: page)
        }
        #else
        .sheet(item: $browserPage) { page in
            ArtifactBrowserView(page: page)
                .frame(minWidth: 820, minHeight: 620)
        }
        #endif
    }
}

private struct SynchronousMarkdownBubbleText: View {
    let text: String
    let config: MarkdownRenderConfig
    @StateObject private var controller: SynchronousMarkdownBubbleTextController

    init(text: String, config: MarkdownRenderConfig) {
        self.text = text
        self.config = config
        _controller = StateObject(
            wrappedValue: SynchronousMarkdownBubbleTextController(text: text, config: config)
        )
    }

    var body: some View {
        DocumentView(renderableDocument: controller.renderableDocument, config: config)
            .onChange(of: text) { _, newValue in
                controller.update(text: newValue, config: config)
            }
    }
}

@MainActor
private final class SynchronousMarkdownBubbleTextController: ObservableObject {
    @Published private(set) var renderableDocument: RenderableDocument

    private let parser = MarkdownParserImpl()
    private var latestText: String

    init(text: String, config: MarkdownRenderConfig) {
        latestText = text
        renderableDocument = parser.parseSync(text: text, config: config)
    }

    func update(text: String, config: MarkdownRenderConfig) {
        guard text != latestText else { return }
        latestText = text
        renderableDocument = parser.parseSync(text: text, config: config)
    }
}

private extension String {
    var usesCompactUserBubble: Bool {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n") else { return false }
        #if canImport(AppKit)
        let font = NSFont(name: "NotoSansSC-Regular", size: MessageBubbleMetrics.textFontSize) ?? NSFont.systemFont(ofSize: MessageBubbleMetrics.textFontSize)
        #elseif canImport(UIKit)
        let font = UIFont(name: "NotoSansSC-Regular", size: MessageBubbleMetrics.textFontSize) ?? UIFont.systemFont(ofSize: MessageBubbleMetrics.textFontSize)
        #endif
        let width = (trimmed as NSString).size(withAttributes: [.font: font]).width
        return width <= MessageBubbleMetrics.userTextMaxWidth
    }

    var usesCompactAssistantBubble: Bool {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !contains("\n") else { return false }
        guard !hasAssistantMarkdownSyntax else { return false }
        #if canImport(AppKit)
        let font = NSFont.systemFont(ofSize: MessageBubbleMetrics.textFontSize)
        #elseif canImport(UIKit)
        let font = UIFont.systemFont(ofSize: MessageBubbleMetrics.textFontSize)
        #endif
        let width = (trimmed as NSString).size(withAttributes: [.font: font]).width
        return width <= MessageBubbleMetrics.assistantTextMaxWidth
    }

    var hasAssistantMarkdownSyntax: Bool {
        if contains("[") && contains("](") { return true }
        if contains("`") || contains("~~") || contains("\\") || contains("://") { return true }
        if hasPairedMarkdownDelimiter("*") || hasPairedMarkdownDelimiter("_") { return true }
        if contains("<") && contains(">") { return true }
        if range(of: #"&(?:#[0-9]+|#[xX][0-9A-Fa-f]+|[A-Za-z][A-Za-z0-9]+);"#, options: .regularExpression) != nil {
            return true
        }

        let blockPattern = #"^(?: {4}|\t| {0,3}(?:#{1,6}(?:[ \t]+|$)|>[ \t]+|[-+*][ \t]+|[0-9]+[.)][ \t]+)| {0,3}(?:(?:\*[ \t]*){3,}|(?:_[ \t]*){3,}|(?:-[ \t]*){3,})$)"#
        return range(of: blockPattern, options: .regularExpression) != nil
    }

    private func hasPairedMarkdownDelimiter(_ delimiter: Character) -> Bool {
        guard let first = firstIndex(of: delimiter) else { return false }
        return self[index(after: first)...].contains(delimiter)
    }
}

extension View {
    func assistantBubbleGlass() -> some View {
        frostedGlass(
            shape: UnevenRoundedRectangle(cornerRadii: .init(topLeading: 8, bottomLeading: 20, bottomTrailing: 20, topTrailing: 20)),
            tint: Theme.themed(Color.white, Color(hex: "F8F7F5"), Color(hex: "F5F2F0"), Color.white),
            tintOpacity: 0.88,   // [user name] 11-16：提亮实心 0.62→0.88；[user name] 10-05：调白（原 0.45）；薄荷 F3F1EF→F8F7F5、草莓可可 E0DCD8→F5F2F0 保留暖调；贴纸同步
            blurOpacity: 0.95,
            borderOpacity: 0.4
        )
    }
}

private final class MiaoMarkdownStreamSource: ObservableObject, StreamedMarkdownSource {
    let text: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation
    private var latestText: String

    init(initialText: String) {
        latestText = initialText
        var capturedContinuation: AsyncStream<String>.Continuation?
        text = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
        continuation.yield(initialText)
    }

    deinit {
        continuation.finish()
    }

    func update(_ newText: String) {
        guard newText != latestText else { return }
        latestText = newText
        continuation.yield(newText)
    }

}

private extension MarkdownRenderConfig {
    static var miaoChatBubbleText: MarkdownRenderConfig {
        let paragraphSize = MessageBubbleMetrics.textFontSize
        let paragraphFonts = TextFonts(
            normal: MessageBubbleMetrics.markdownRegularFont,
            italic: nil,
            bold: MessageBubbleMetrics.markdownBoldFont,
            boldItalic: nil,
            preferredLetterSpacing: nil,
            preferredLineHeight: MessageBubbleMetrics.markdownLineHeight
        )
        let codeFont = MDFont.monospacedSystemFont(ofSize: paragraphSize - 1, weight: .regular)
        let textStyle = MarkdownRenderConfig.MarkdownTextStyle(
            textFonts: paragraphFonts,
            textColor: Theme.bubbleText
        )
        let inlineStyle = MarkdownRenderConfig.MarkdownInlineTextStyle(
            boldTextColor: Theme.bubbleText,
            linkTextFont: paragraphFonts.normal,
            linkTextColor: Theme.headerModel,
            codeTextFont: codeFont,
            codeTextColor: Theme.bubbleText,
            codeBackgroundColor: Color.white.opacity(0.22),
            codeUnderlineColor: Color.clear
        )
        return MarkdownRenderConfig(
            shouldAnimateText: false,
            blockQuoteStyle: textStyle,
            headingStyle: MarkdownRenderConfig.defaultHeadingStyle,
            orderedListStyle: textStyle,
            paragraphStyle: textStyle,
            inlineStyle: inlineStyle,
            blockSpacing: MessageBubbleMetrics.markdownBlockSpacing
        )
    }
}

struct MCPIcon: View {
    var isDone: Bool = false
    var size: CGFloat = 16
    @State private var isVisible = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let wrenchPath = "M15.1 3.12a1 1 0 0 1 .706.71c.452 1.71.032 3.62-1.32 4.97a5.14 5.14 0 0 1-4.87 1.36a.34.34 0 0 0-.148-.006l-.025.008l-5.08 5.08a2.563 2.563 0 0 1-3.62 0a2.563 2.563 0 0 1 0-3.62l5.08-5.08l.008-.025a.34.34 0 0 0-.006-.148a5.16 5.16 0 0 1 1.366-4.88a5.11 5.11 0 0 1 4.97-1.32a1 1 0 0 1 .452 1.674l-2.1 2.1l.383 1.15l1.15.383l2.1-2.1a1 1 0 0 1 .968-.258zM5.81 6.55l.001-.002zm3.62 3.62l.002-.001zm4.34-2.07a4.16 4.16 0 0 1-3.93 1.1c-.396-.096-.827-.023-1.12.265l-5.08 5.08c-.607.608-1.6.608-2.21 0a1.57 1.57 0 0 1 0-2.21l5.08-5.08c.288-.288.361-.721.265-1.12a4.2 4.2 0 0 1-.043-1.78a4.2 4.2 0 0 1 1.14-2.15c.76-.76 1.74-1.16 2.73-1.2a4.3 4.3 0 0 1 1.28.137l-2.1 2.1a1 1 0 0 0-.242 1.02l.383 1.15c.1.299.334.533.632.632l1.15.383a.99.99 0 0 0 1.02-.242l2.1-2.1c.11.418.156.849.137 1.28a4.1 4.1 0 0 1-1.2 2.73z"

    var body: some View {
        let iconSize = size * 0.625
        Group {
            if shouldAnimate {
                TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { timeline in
                    iconBody(iconSize: iconSize,
                             ringRotation: ringRotation(at: timeline.date),
                             wrenchAngle: wrenchAngle(at: timeline.date))
                }
            } else {
                iconBody(iconSize: iconSize, ringRotation: 0, wrenchAngle: 0)
            }
        }
        .frame(width: size, height: size)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private var shouldAnimate: Bool {
        !isDone && isVisible && scenePhase == .active && !reduceMotion
    }

    private func iconBody(iconSize: CGFloat, ringRotation: Double, wrenchAngle: Double) -> some View {
        ZStack {
            if !isDone {
                Circle()
                    .trim(from: 0, to: 0.78)
                    .stroke(Theme.thinkIcon, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    .rotationEffect(.degrees(ringRotation))
            }
            wrenchGlyph(iconSize: iconSize)
                .rotationEffect(.degrees(isDone ? 0 : wrenchAngle))
        }
    }

    private func wrenchGlyph(iconSize: CGFloat) -> some View {
        let strokeWidth = max(0.35, iconSize / 16 * 0.55)
        return ZStack {
            SVGPath(d: wrenchPath, viewBox: 16)
                .fill(Theme.thinkIcon, style: FillStyle(eoFill: true))
            SVGPath(d: wrenchPath, viewBox: 16)
                .stroke(
                    Theme.thinkIcon,
                    style: StrokeStyle(lineWidth: strokeWidth, lineJoin: .round)
                )
        }
        .frame(width: iconSize, height: iconSize)
    }

    private func ringRotation(at date: Date) -> Double {
        let phase = date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: 1.6) / 1.6
        return phase * 360
    }

    private func wrenchAngle(at date: Date) -> Double {
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8)
        if t < 0.36 { return mix(0, -16, progress: t / 0.36) }
        if t < 0.68 { return mix(-16, 4, progress: (t - 0.36) / 0.32) }
        if t < 0.98 { return mix(4, 0, progress: (t - 0.68) / 0.30) }
        return 0
    }

    private func mix(_ from: Double, _ to: Double, progress: Double) -> Double {
        let p = progress * progress * (3 - 2 * progress)
        return from + (to - from) * p
    }
}

struct MCPPill: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            assistantAvatarView()
            HStack(spacing: 7) {
                MCPIcon(isDone: false)
                Text("正在调用 工具…")
                    .font(AppFont.noto(12))
                    .foregroundStyle(Theme.thinkText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Theme.thinkPillBg))
            .glassEffect(ThemeRuntime.shared.kind == .green ? .regular : .regular.tint(Theme.themed(Color.white, Color(hex: "F3F1EF"), Color(hex: "E0DCD8"), Color(hex: "EEECE8"))), in: .capsule)
            Spacer()
        }
    }
}
