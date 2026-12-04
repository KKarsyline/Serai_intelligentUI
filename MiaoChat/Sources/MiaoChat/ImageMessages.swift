import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

private enum ImageMessagePreviewStyle {
    static let mainCornerRadius: CGFloat = 12
    static let backCornerRadius: CGFloat = 11
    static let miniMainCornerRadius: CGFloat = 8
    static let miniBackCornerRadius: CGFloat = 7
}

// 附件项：图片 / 视频 / 文件（[user name]画的猫耳 file 图标）
enum AttachmentItem: Hashable {
    case image(String)
    case video(String)
    case file(String)
    var name: String { switch self { case .image(let n), .video(let n), .file(let n): return n } }
    var isFile: Bool { if case .file = self { return true } else { return false } }
    var isVideo: Bool { if case .video = self { return true } else { return false } }
}

// 文件图标的展示规则：永远等比缩放（高宽比恒为原图），不加圆角/裁剪/边框。
// AttachmentItem.file 的字符串是「文件名」；图标永远用 file-icon.png（[user name]画的猫耳文件）。
enum FileIconStyle {
    static let iconName = "file-icon.png"
    static let aspect: CGFloat = 1638.0 / 2292.0   // 原图 宽/高，竖向
    static let bubbleHeight: CGFloat = 100          // 气泡里作为前卡 / 单份时的高度（小一点）
    static func size(height: CGFloat) -> CGSize {
        CGSize(width: (height * aspect).rounded(), height: height)
    }
}

// 文件图标视图：直接用原图标（file-icon.png），高度给定、宽度按原比例等比；不加任何装饰
@MainActor
private func fileIconView(height: CGFloat) -> some View {
    let s = FileIconStyle.size(height: height)
    return ChatPhoto.preview(FileIconStyle.iconName, maxPixelSize: 520)
        .resizable()
        .scaledToFit()
        .frame(width: s.width, height: s.height)
}

struct VideoPlayBadge: View {
    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white.opacity(0.92))
            .frame(width: 34, height: 34)
            .background {
                Circle()
                    .fill(Color.black.opacity(0.28))
                Circle()
                    .stroke(.white.opacity(0.55), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
    }
}

// [user name]·附件消息①：单份（图片 = 圆角无框预览；文件 = 原样猫耳图标）
struct UserImageSingle: View {
    let item: AttachmentItem
    let time: String
    var bubbleVisible: Bool = true
    var branchInfo: MessageBranchInfo? = nil
    var branchSwitchDisabled: Bool = false
    var reaction: UserReactionDisplay? = nil
    var onOpenImageLightbox: ([AttachmentItem], Int) -> Void = { _, _ in }
    var onEdit: (String, [AttachmentItem]) -> Void = { _, _ in }
    var onSwitchBranch: (String) -> Void = { _ in }
    private var previewSize: CGSize {
        #if os(iOS)
        ChatPhoto.boundedPreviewSize(item.name, maxWidth: 200, maxHeight: 168)
        #else
        ChatPhoto.boundedPreviewSize(item.name, maxWidth: 248, maxHeight: 178)
        #endif
    }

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
            if item.isFile {
                // 文件：原样图标，不加圆角/裁剪/边框；点击打开大图预览（带文件名 + 下载）
                fileIconView(height: FileIconStyle.bubbleHeight)
                    .contentShape(Rectangle())
                    .onTapGesture { onOpenImageLightbox([item], 0) }
                    .reactionSticker(reaction)
                    .messageActions(
                        role: .imageOnly,
                        alignment: .trailing,
                        attachments: [item],
                        extraOffset: ReactionStickerStyle.user.actionBarOffset(for: reaction),
                        branchInfo: branchInfo,
                        branchSwitchDisabled: branchSwitchDisabled,
                        onEdit: onEdit,
                        onSwitchBranch: onSwitchBranch
                    )
                    .opacity(bubbleVisible ? 1 : 0)
                    .scaleEffect(bubbleVisible ? 1 : 0.92, anchor: .bottomTrailing)
                    .offset(x: bubbleVisible ? 0 : 18, y: bubbleVisible ? 0 : 14)
                    .animation(UserSendReveal.bubbleAnimation, value: bubbleVisible)
            } else {
                ChatPhoto.preview(item.name, maxPixelSize: 520)
                    .resizable()
                    .scaledToFill()
                    .frame(width: previewSize.width, height: previewSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.mainCornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.mainCornerRadius).stroke(.white.opacity(0.55), lineWidth: 1))
                    .overlay { if item.isVideo { VideoPlayBadge() } }
                    .shadow(color: Theme.imageShadow.opacity(0.2), radius: 11, y: 8)
                    .imagePreviewHeightLimited(width: previewSize.width, height: previewSize.height)
                    .contentShape(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.mainCornerRadius))
                    .onTapGesture {
                        onOpenImageLightbox([item], 0)
                    }
                    .reactionSticker(reaction)
                    .messageActions(
                        role: .imageOnly,
                        alignment: .trailing,
                        attachments: [item],
                        extraOffset: ReactionStickerStyle.user.actionBarOffset(for: reaction),
                        branchInfo: branchInfo,
                        branchSwitchDisabled: branchSwitchDisabled,
                        onEdit: onEdit,
                        onSwitchBranch: onSwitchBranch
                    )
                    .opacity(bubbleVisible ? 1 : 0)
                    .scaleEffect(bubbleVisible ? 1 : 0.92, anchor: .bottomTrailing)
                    .offset(x: bubbleVisible ? 0 : 18, y: bubbleVisible ? 0 : 14)
                    .animation(UserSendReveal.bubbleAnimation, value: bubbleVisible)
            }
        }
    }
}

// [user name]·附件消息②：多份叠放（图片 / 文件混合）。
// 文件背卡：高度同前卡、宽度按原比例等比、原样图标无装饰；文件前卡：正常大小、原样图标。
struct UserImageStack: View {
    let items: [AttachmentItem]
    let time: String
    var bubbleVisible: Bool = true
    var branchInfo: MessageBranchInfo? = nil
    var branchSwitchDisabled: Bool = false
    var reaction: UserReactionDisplay? = nil
    var onOpenImageLightbox: ([AttachmentItem], Int) -> Void = { _, _ in }
    var onEdit: (String, [AttachmentItem]) -> Void = { _, _ in }
    var onSwitchBranch: (String) -> Void = { _ in }
    // 设计稿基准：前景卡片 248×178，所有比例都相对它推导。手机窄屏下收小，避免叠图挤掉时间戳。
    #if os(iOS)
    private let baseFront = CGSize(width: 200, height: 168)
    #else
    private let baseFront = CGSize(width: 248, height: 178)
    #endif

    private var front: AttachmentItem { items[0] }
    private var back1: AttachmentItem? { items.count > 1 ? items[1] : nil }   // 上层背卡
    private var back2: AttachmentItem? { items.count > 2 ? items[2] : nil }   // 下层背卡

    // 前景卡片尺寸：图片在 [0.62,1.78] 区间内按原图比例、超出截断；文件用固定的「正常」高度。
    private var frontSize: CGSize {
        front.isFile
            ? FileIconStyle.size(height: FileIconStyle.bubbleHeight)
            : ChatPhoto.boundedPreviewSize(front.name, maxWidth: baseFront.width, maxHeight: baseFront.height)
    }
    private var frontOffset: CGSize {
        CGSize(width: frontSize.width * (40.0 / 248.0), height: frontSize.height * (6.0 / 178.0))
    }
    private var stackWidth: CGFloat { frontSize.width * (292.0 / 248.0) }
    private var stackHeight: CGFloat { frontSize.height * (196.0 / 178.0) }

    // 功能条换算到「前景卡片右下角」，再乘 imagePreviewHeightLimited 的缩放（与单图一致）。
    private var actionExtraOffset: CGSize {
        let gapRight = stackWidth - (frontOffset.width + frontSize.width)
        let gapBottom = stackHeight - (frontOffset.height + frontSize.height)
        let scale = min(1, ImagePreviewLayout.maxHeight / stackHeight)
        return CGSize(width: -gapRight * scale, height: -gapBottom * scale)
    }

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
            ZStack(alignment: .topLeading) {
                if let b2 = back2 {
                    backCard(b2, scale: 240.0 / 248.0, angle: -7, dxRatio: 2.0 / 248.0, dyRatio: 12.0 / 178.0)
                }
                if let b1 = back1 {
                    backCard(b1, scale: 244.0 / 248.0, angle: -3.5, dxRatio: 14.0 / 248.0, dyRatio: 8.0 / 178.0)
                }
                frontCard
            }
            .frame(width: stackWidth, height: stackHeight, alignment: .topLeading)
            .imagePreviewHeightLimited(width: stackWidth, height: stackHeight)
            .contentShape(Rectangle())
            .onTapGesture {
                onOpenImageLightbox(items, 0)   // 图片 + 文件都进大图预览
            }
            .reactionSticker(reaction, offset: actionExtraOffset)
            .messageActions(
                role: .imageOnly,
                alignment: .trailing,
                attachments: items,
                extraOffset: ReactionStickerStyle.user.actionBarOffset(for: reaction, base: actionExtraOffset),
                branchInfo: branchInfo,
                branchSwitchDisabled: branchSwitchDisabled,
                onEdit: onEdit,
                onSwitchBranch: onSwitchBranch
            )
            .opacity(bubbleVisible ? 1 : 0)
            .scaleEffect(bubbleVisible ? 1 : 0.92, anchor: .bottomTrailing)
            .offset(x: bubbleVisible ? 0 : 18, y: bubbleVisible ? 0 : 14)
            .animation(UserSendReveal.bubbleAnimation, value: bubbleVisible)
        }
    }

    // 前卡：图片 = 圆角描边柔影；文件 = 原样图标
    @ViewBuilder private var frontCard: some View {
        if front.isFile {
            fileIconView(height: frontSize.height)
                .offset(x: frontOffset.width, y: frontOffset.height)
        } else {
                ChatPhoto.preview(front.name, maxPixelSize: 520)
                    .resizable()
                    .scaledToFill()
                    .frame(width: frontSize.width, height: frontSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.mainCornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.mainCornerRadius).stroke(.white.opacity(0.55), lineWidth: 1))
                    .overlay { if front.isVideo { VideoPlayBadge() } }
                    .shadow(color: Theme.imageShadow.opacity(0.16), radius: 10, y: 6)
                .offset(x: frontOffset.width, y: frontOffset.height)
        }
    }

    // 背卡：图片 = 同比例截断 + 压暗 + 描边；文件 = 高度同前卡、宽度等比、原样图标无装饰
    @ViewBuilder private func backCard(_ item: AttachmentItem, scale: CGFloat, angle: Double, dxRatio: CGFloat, dyRatio: CGFloat) -> some View {
        if item.isFile {
            fileIconView(height: frontSize.height)
                .rotationEffect(.degrees(angle), anchor: .topLeading)
                .offset(x: frontSize.width * dxRatio, y: frontSize.height * dyRatio)
        } else {
                ChatPhoto.preview(item.name, maxPixelSize: 420)
                    .resizable()
                    .scaledToFill()
                    .frame(width: frontSize.width * scale, height: frontSize.height * scale)
                    .clipShape(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.backCornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.backCornerRadius).fill(Theme.imageBackDim.opacity(0.26)))
                    .overlay { if item.isVideo { VideoPlayBadge().scaleEffect(0.78) } }
                    .overlay(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.backCornerRadius).stroke(Theme.imageBackStroke, lineWidth: 1))
                .rotationEffect(.degrees(angle), anchor: .topLeading)
                .offset(x: frontSize.width * dxRatio, y: frontSize.height * dyRatio)
        }
    }
}

// [user name]·附件消息③：附件 + 文字（通用）。单份/多份、图片/文件都用这个气泡：
// 缩小的附件（最多叠前 3 张）+ 引线 + 绿猫耳文字气泡；单份时不叠背卡。点击大图里能看全部。
struct UserImageWithText: View {
    let items: [AttachmentItem]
    let text: String
    let time: String
    var bubbleVisible: Bool = true
    var branchInfo: MessageBranchInfo? = nil
    var branchSwitchDisabled: Bool = false
    var reaction: UserReactionDisplay? = nil
    var onOpenImageLightbox: ([AttachmentItem], Int) -> Void = { _, _ in }
    var onEdit: (String, [AttachmentItem]) -> Void = { _, _ in }
    var onSwitchBranch: (String) -> Void = { _ in }
    // 设计稿基准：前景小图 136×96，所有比例都相对它推导。
    private let baseFront = CGSize(width: 136, height: 96)

    private var front: AttachmentItem { items[0] }
    private var back1: AttachmentItem? { items.count > 1 ? items[1] : nil }
    private var back2: AttachmentItem? { items.count > 2 ? items[2] : nil }
    private var isMulti: Bool { items.count > 1 }

    // 前景小图：图片在区间内按原图比例、超出截断；文件用固定的小高度。
    private var frontSize: CGSize {
        front.isFile
            ? FileIconStyle.size(height: 96)
            : ChatPhoto.boundedPreviewSize(front.name, maxWidth: baseFront.width, maxHeight: baseFront.height)
    }
    // 单份没有背卡 → 前图不内移；多份才留位移、box 才放大。
    private var frontOffset: CGSize {
        guard isMulti else { return .zero }
        return CGSize(width: frontSize.width * (24.0 / 136.0), height: frontSize.height * (3.0 / 96.0))
    }
    private var boxWidth: CGFloat { isMulti ? frontSize.width * (162.0 / 136.0) : frontSize.width }
    private var boxHeight: CGFloat { isMulti ? frontSize.height * (106.0 / 96.0) : frontSize.height }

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
            VStack(alignment: .trailing, spacing: 12) {
                HStack(alignment: .top, spacing: 7) {
                    ZStack(alignment: .topLeading) {
                        if let b2 = back2 {
                            miniCard(b2, scale: 130.0 / 136.0, angle: -6, dxRatio: 0.0 / 136.0, dyRatio: 9.0 / 96.0)
                        }
                        if let b1 = back1 {
                            miniCard(b1, scale: 132.0 / 136.0, angle: -3, dxRatio: 8.0 / 136.0, dyRatio: 6.0 / 96.0)
                        }
                        frontCard
                    }
                    .frame(width: boxWidth, height: boxHeight, alignment: .topLeading)
                    .imagePreviewHeightLimited(width: boxWidth, height: boxHeight)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onOpenImageLightbox(items, 0)   // 点开看全部附件
                    }

                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.imageTextLeadLine.opacity(0.55))
                        .frame(width: 2, height: frontSize.height)
                        .offset(y: frontOffset.height)   // 与前图上下对齐（高度、位移都跟前景走）
                }

                // 复用[user name]现有的绿猫耳气泡
                UserTextBubbleCore(text: text)
                    .reactionSticker(reaction)
                    .messageActions(
                        role: .user,
                        alignment: .trailing,
                        copyText: text,
                        attachments: items,
                        extraOffset: ReactionStickerStyle.user.actionBarOffset(for: reaction),
                        branchInfo: branchInfo,
                        branchSwitchDisabled: branchSwitchDisabled,
                        onEdit: onEdit,
                        onSwitchBranch: onSwitchBranch
                    )
            }
            .opacity(bubbleVisible ? 1 : 0)
            .scaleEffect(bubbleVisible ? 1 : 0.92, anchor: .bottomTrailing)
            .offset(x: bubbleVisible ? 0 : 18, y: bubbleVisible ? 0 : 14)
            .animation(UserSendReveal.bubbleAnimation, value: bubbleVisible)
        }
    }

    // 前卡：图片 = 圆角描边；文件 = 原样图标
    @ViewBuilder private var frontCard: some View {
        if front.isFile {
            fileIconView(height: frontSize.height)
                .offset(x: frontOffset.width, y: frontOffset.height)
        } else {
                ChatPhoto.preview(front.name, maxPixelSize: 320)
                    .resizable()
                    .scaledToFill()
                    .frame(width: frontSize.width, height: frontSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.miniMainCornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.miniMainCornerRadius).stroke(.white.opacity(0.55), lineWidth: 1))
                    .overlay { if front.isVideo { VideoPlayBadge().scaleEffect(0.72) } }
                    .offset(x: frontOffset.width, y: frontOffset.height)
        }
    }

    // 背卡：图片 = 同比例截断 + 压暗 + 描边；文件 = 高度同前卡、宽度等比、原样图标
    @ViewBuilder private func miniCard(_ item: AttachmentItem, scale: CGFloat, angle: Double, dxRatio: CGFloat, dyRatio: CGFloat) -> some View {
        if item.isFile {
            fileIconView(height: frontSize.height)
                .rotationEffect(.degrees(angle), anchor: .topLeading)
                .offset(x: frontSize.width * dxRatio, y: frontSize.height * dyRatio)
        } else {
                ChatPhoto.preview(item.name, maxPixelSize: 260)
                    .resizable()
                    .scaledToFill()
                    .frame(width: frontSize.width * scale, height: frontSize.height * scale)
                    .clipShape(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.miniBackCornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.miniBackCornerRadius).fill(Theme.imageBackDim.opacity(0.22)))
                    .overlay { if item.isVideo { VideoPlayBadge().scaleEffect(0.62) } }
                    .overlay(RoundedRectangle(cornerRadius: ImageMessagePreviewStyle.miniBackCornerRadius).stroke(Theme.imageBackStroke, lineWidth: 1))
                .rotationEffect(.degrees(angle), anchor: .topLeading)
                .offset(x: frontSize.width * dxRatio, y: frontSize.height * dyRatio)
        }
    }
}
