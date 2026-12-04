import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

enum MessageActionRole {
    case user
    case assistant
    case imageOnly

    var actions: [MessageActionKind] {
        switch self {
        case .user:
            return [.edit, .copy]
        case .assistant:
            return [.roll, .voice, .copy, .react]
        case .imageOnly:
            return [.edit]
        }
    }

    var visibleActionOffsetY: CGFloat {
        23
    }

    var hiddenActionOffsetY: CGFloat {
        18
    }
}

enum MessageActionKind {
    case edit
    case copy
    case roll
    case voice
    case react   // [user name]给[AI name]的消息贴表情：笑脸加号

    var path: String {
        switch self {
        case .edit:
            return "M12 3h-7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7m-2.625-9.375a1 1 0 0 1 3 3l-9.013 9.014a2 2 0 0 1-0.853 0.505l-2.873 0.84a0.5 0.5 0 0 1-0.62-0.62l0.84-2.873a2 2 0 0 1 0.506-0.852z"
        case .copy:
            return "M20 2h-10c-1.1 0-2 0.9-2 2v10c0 1.1 0.9 2 2 2h10c1.1 0 2-0.9 2-2v-10c0-1.1-0.9-2-2-2m0 12h-10v-10h10z m-6 6h-10v-10h2v-2h-2c-1.1 0-2 0.9-2 2v10c0 1.1 0.9 2 2 2h10c1.1 0 2-0.9 2-2v-2h-2z"
        case .roll:
            return "M12.793 2.293a1 1 0 0 1 1.414 0l3 3a1 1 0 0 1 0 1.414l-3 3a1 1 0 0 1-1.414-1.414l1.293-1.293h-1.586c-3.548 0-6.5 2.952-6.5 6.5s2.952 6.5 6.5 6.5 6.5-2.952 6.5-6.5a1 1 0 1 1 2 0c0 4.652-3.848 8.5-8.5 8.5s-8.5-3.848-8.5-8.5 3.848-8.5 8.5-8.5h1.586l-1.293-1.293a1 1 0 0 1 0-1.414"
        case .react:
            return "M22 11v1a10 10 0 1 1-9-10M8 14s1.5 2 4 2s4-2 4-2M9 9h0.01M15 9h0.01M16 5h6M19 2v6"
        case .voice:
            return "M2 14.959v-5.919c0-0.574 0.448-1.04 1-1.04h3.586a0.98 0.98 0 0 0 0.707-0.305l3-3.388c0.63-0.656 1.707-0.191 1.707 0.736v13.914c0 0.934-1.09 1.395-1.716 0.726l-2.99-3.369a0.98 0.98 0 0 0-0.716-0.314h-3.578c-0.552 0-1-0.466-1-1.041m14-6.459c1.333 1.778 1.333 5.222 0 7m3-10.5c3.988 3.808 4.012 10.217 0 14"
        }
    }

    var isStroke: Bool {
        self == .edit || self == .voice || self == .react
    }

    var fallbackSymbol: String {
        switch self {
        case .edit: return "pencil"
        case .copy: return "doc.on.doc.fill"
        case .roll: return "arrow.triangle.2.circlepath"
        case .voice: return "speaker.wave.2"
        case .react: return "face.smiling"
        }
    }
}

enum MessageVoiceActionState: Equatable {
    case idle
    case loading
    case playing

    var isActive: Bool {
        self == .loading || self == .playing
    }
}

// 浮现功能条上的单个 icon 按钮：按下时轻微缩一下，点中瞬间「亮一下」（变亮 + 背后柔光 + 微弹）再淡回。
private struct ActionIconButton: View {
    let action: MessageActionKind
    let color: Color
    var voiceState: MessageVoiceActionState = .idle
    let onTap: () -> Void
    @State private var flash = false
    @State private var loadingRotation: Double = 0

    private var isVoiceLoading: Bool { action == .voice && voiceState == .loading }
    private var isVoicePlaying: Bool { action == .voice && voiceState == .playing }
    private var hasGlow: Bool { flash || isVoicePlaying }
    private var iconScale: CGFloat {
        if flash { return 1.2 }
        return 1
    }

    var body: some View {
        Button {
            onTap()
            triggerFlash()
        } label: {
            Group {
                if isVoiceLoading {
                    VoiceLoadingRing(color: color)
                        .rotationEffect(.degrees(loadingRotation))
                        .onAppear {
                            loadingRotation = 0
                            withAnimation(.linear(duration: 0.82).repeatForever(autoreverses: false)) {
                                loadingRotation = 360
                            }
                        }
                        .onDisappear {
                            loadingRotation = 0
                        }
                } else {
                    PencilPathIcon(action: action, color: color)
                }
            }
                .scaleEffect(iconScale)
                .brightness(flash ? 0.26 : 0)
                .background(
                    Circle()
                        .fill(.white.opacity(hasGlow ? 0.16 : 0))
                        .blur(radius: 2.2)
                        .padding(-3)
                )
        }
        .buttonStyle(ActionIconPressStyle())
        .animation(.easeOut(duration: 0.16), value: voiceState)
    }

    private func triggerFlash() {
        guard !isVoicePlaying else { return }
        withAnimation(.easeOut(duration: 0.08)) { flash = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            withAnimation(.easeOut(duration: 0.42)) { flash = false }
        }
    }
}

// 按住时轻微收缩，给即时的按压反馈。
private struct ActionIconPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct VoiceLoadingRing: View {
    let color: Color

    var body: some View {
        Circle()
            .trim(from: 0.16, to: 0.88)
            .stroke(color, style: StrokeStyle(lineWidth: 1.45, lineCap: .round))
            .frame(width: 15, height: 15)
    }
}

private struct PencilPathIcon: View {
    let action: MessageActionKind
    let color: Color

    var body: some View {
        #if canImport(AppKit)
        if let image = svgImage {
            Image(nsImage: image)
                .resizable()
                .frame(width: 15, height: 15)
        } else {
            fallback
        }
        #else
        // iOS：用 SVGPath 渲染和桌面同一条矢量 path（描边的描边、填充的填充），不退化成 SF Symbol
        Group {
            if action.isStroke {
                SVGPath(d: action.path)
                    .stroke(color, style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
            } else {
                SVGPath(d: action.path).fill(color)
            }
        }
        .frame(width: 15, height: 15)
        #endif
    }

    private var fallback: some View {
        Image(systemName: action.fallbackSymbol)
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(color)
            .frame(width: 15, height: 15)
    }

    #if canImport(AppKit)
    private var svgImage: NSImage? {
        let hex = color.hexRGB ?? "AAB3BC"
        let paint = "#\(hex)"
        let pathAttributes: String
        if action.isStroke {
            pathAttributes = "fill=\"none\" stroke=\"\(paint)\" stroke-width=\"1.25\" stroke-linecap=\"round\" stroke-linejoin=\"round\""
        } else {
            pathAttributes = "fill=\"\(paint)\""
        }
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24">
          <path d="\(action.path)" \(pathAttributes)/>
        </svg>
        """
        guard let data = svg.data(using: .utf8) else { return nil }
        return NSImage(data: data)
    }
    #endif
}

// ccp: claude-p 对话的上下文线性只进不退——edit/roll/分支切换整组隐藏。
// ChatPane / ChatMobileView 顶层注入一次，所有气泡的功能条自动跟随。
enum HistoryEditScope { case all, none }

private struct AllowsBranchSwitchKey: EnvironmentKey { static let defaultValue = false }
private struct HistoryEditScopeKey: EnvironmentKey { static let defaultValue: HistoryEditScope = .all }

extension EnvironmentValues {
    var allowsBranchSwitch: Bool {
        get { self[AllowsBranchSwitchKey.self] }
        set { self[AllowsBranchSwitchKey.self] = newValue }
    }
    var historyEditScope: HistoryEditScope {
        get { self[HistoryEditScopeKey.self] }
        set { self[HistoryEditScopeKey.self] = newValue }
    }
}

private struct MessageActionBarModifier: ViewModifier {
    let role: MessageActionRole
    let alignment: HorizontalAlignment
    let copyText: String?
    // 单独微调功能条相对锚点的位置（默认不动）。叠图消息用它把 edit 从“盒子右下”挪到“前景卡片右下”。
    let extraOffset: CGSize
    // step1-20260703:占位模式 —— 功能条占真实布局行,不再悬到宿主 bounds
    // 外 23pt(悬浮模式的条子谁排在下面谁的 z 序就盖住它)。增量验证中。
    let reserveSpace: Bool
    let attachments: [AttachmentItem]
    let branchInfo: MessageBranchInfo?
    let branchSwitchDisabled: Bool
    let pinned: Bool
    let voiceState: MessageVoiceActionState
    let onEdit: (String, [AttachmentItem]) -> Void
    let onSwitchBranch: (String) -> Void
    let onRoll: () -> Void
    let onVoice: () -> Void
    // 非 nil 才显示笑脸加号；挑好的 emoji 交回宿主。
    let onReact: ((String) -> Void)?
    // false = 惰性：不画功能条、不占位、不挂悬停/长按手势，布局与没挂这个修饰符一致。
    // 只改 overlay / 追加视图的有无与手势开关，content 的结构位置不变，
    // 所以同一个 content 在 true/false 之间切换（流式分段「末段→非末段」）不会重建。
    let isEnabled: Bool
    @Environment(\.allowsBranchSwitch) private var allowsBranchSwitch
    @Environment(\.historyEditScope) private var historyEditScope
    @State private var reactionPickerActive = false
    @State private var isContentHovering = false
    @State private var isBarHovering = false
    @State private var showBar = false
    @State private var hideWorkItem: DispatchWorkItem?
    @State private var shakeTrigger = 0   // 手机长按浮现时，气泡轻颤一下
    private let iconColor = Theme.msgActionIcon
    private let hideDelay: TimeInterval = 5

    private var overlayAlignment: Alignment {
        alignment == .trailing ? .bottomTrailing : .bottomLeading
    }

    // 挑表情期间功能条不自动隐藏。
    private var isVisible: Bool { showBar || pinned || reactionPickerActive }

    // 鼠标在气泡或功能条上时立刻显示；移开后不马上隐藏，延迟 hideDelay 秒，
    // 中途又移回来就取消那次隐藏。
    private func refreshVisibility() {
        let hovering = isContentHovering || isBarHovering
        if hovering || pinned {
            hideWorkItem?.cancel()
            hideWorkItem = nil
            withAnimation(.easeOut(duration: 0.14)) { showBar = true }
        } else {
            hideWorkItem?.cancel()
            let item = DispatchWorkItem {
                withAnimation(.easeOut(duration: 0.3)) { showBar = false }
            }
            hideWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + hideDelay, execute: item)
        }
    }

    func body(content: Content) -> some View {
        Group {
            if reserveSpace {
                // 占位模式:条子是布局里的真实一行,显隐只动透明度,
                // 点击命中由布局保证,不可能被兄弟视图盖住。
                VStack(alignment: alignment == .trailing ? .trailing : .leading, spacing: 4) {
                    hoverable(content)
                    if isEnabled {
                        actionBar
                            .padding(.leading, alignment == .leading ? 8 : 0)
                            .padding(.trailing, alignment == .trailing ? 6 : 0)
                            .frame(height: 20)
                            .opacity(isVisible ? 1 : 0)
                            .offset(x: extraOffset.width, y: extraOffset.height)
                            .allowsHitTesting(isVisible)
                            .onHover { hovering in
                                isBarHovering = hovering
                                refreshVisibility()
                            }
                            .onChange(of: pinned) { _, isPinned in
                                hideWorkItem?.cancel()
                                hideWorkItem = nil
                                withAnimation(.easeOut(duration: 0.14)) { showBar = isPinned || isContentHovering || isBarHovering }
                            }
                    }
                }
            } else {
                // 悬浮模式(既有行为):overlay 悬在宿主下缘外 23pt。
                hoverable(content)
                    .overlay(alignment: overlayAlignment) {
                        if isEnabled {
                            actionBar
                                .padding(.top, 2)
                                .padding(.leading, alignment == .leading ? 8 : 0)
                                .padding(.trailing, alignment == .trailing ? 6 : 0)
                                .opacity(isVisible ? 1 : 0)
                                .offset(
                                    x: extraOffset.width,
                                    y: (isVisible ? role.visibleActionOffsetY : role.hiddenActionOffsetY) + extraOffset.height
                                )
                                .allowsHitTesting(isVisible)
                                .onHover { hovering in
                                    isBarHovering = hovering
                                    refreshVisibility()
                                }
                                .onChange(of: pinned) { _, isPinned in
                                    hideWorkItem?.cancel()
                                    hideWorkItem = nil
                                    withAnimation(.easeOut(duration: 0.14)) { showBar = isPinned || isContentHovering || isBarHovering }
                                }
                        }
                    }
            }
        }
    }

    private func hoverable(_ content: Content) -> some View {
        content
            #if canImport(AppKit)
            .onHover { hovering in
                guard isEnabled else { return }
                isContentHovering = hovering
                refreshVisibility()
            }
            #else
            // 手机:长按气泡浮现操作栏(桌面是悬停),之后延迟自动隐藏。
            // simultaneousGesture 而非 onLongPressGesture——后者独占触摸、吞按钮点击。
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                    guard isEnabled else { return }
                    showBarFromLongPress()
                },
                including: isEnabled ? .all : .subviews   // 惰性时这条手势整条停用，子视图手势照常
            )
            // 浮现瞬间气泡轻颤一下(小幅左右抖)
            .keyframeAnimator(initialValue: 0.0, trigger: shakeTrigger) { view, angle in
                view.rotationEffect(.degrees(angle))
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(-1.2, duration: 0.05)
                    CubicKeyframe(1.2, duration: 0.06)
                    CubicKeyframe(-0.6, duration: 0.05)
                    CubicKeyframe(0, duration: 0.05)
                }
            }
            #endif
    }

    // ccp: 引擎不支持回退时抽掉 edit / roll，copy / voice 照常
    private var visibleActions: [MessageActionKind] {
        let actions = onReact == nil ? role.actions.filter { $0 != .react } : role.actions
        switch historyEditScope {
        case .all: return actions
        case .none: return actions.filter { $0 != .edit && $0 != .roll }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 14) {
            if alignment == .trailing {
                branchSwitcher
            }
            ForEach(Array(visibleActions.enumerated()), id: \.offset) { index, action in
                ActionIconButton(
                    action: action,
                    color: iconColor,
                    voiceState: action == .voice ? voiceState : .idle
                ) {
                    switch action {
                    case .copy:
                        if let copyText { copyToClipboard(copyText) }
                    case .edit:
                        onEdit(copyText ?? "", attachments)
                    case .roll:
                        onRoll()
                    case .voice:
                        onVoice()
                    case .react:
                        reactionPickerActive.toggle()
                    }
                }
                // 笑脸：原生小弹窗，系统按上下剩余空间自动决定弹在按钮上方还是下方。
                .popover(
                    isPresented: action == .react ? $reactionPickerActive : .constant(false),
                    arrowEdge: .bottom
                ) {
                    ReactionEmojiPicker { emoji in
                        reactionPickerActive = false
                        onReact?(emoji)
                    }
                    .presentationCompactAdaptation(.popover)
                }
                .opacity(actionOpacity(for: index))
            }
            if alignment == .leading {
                branchSwitcher
            }
        }
    }

    @ViewBuilder
    private var branchSwitcher: some View {
        if let branchInfo, allowsBranchSwitch {
            MessageBranchSwitcher(
                info: branchInfo,
                isDisabled: branchSwitchDisabled,
                onSwitch: onSwitchBranch
            )
            .opacity(isVisible ? 1 : 0)
        }
    }

    private func actionOpacity(for index: Int) -> Double {
        isVisible ? 1 : 0
    }

    // 手机长按：浮现操作栏，并安排延迟自动隐藏（再次长按会重置计时）
    private func showBarFromLongPress() {
        hideWorkItem?.cancel()
        shakeTrigger += 1   // 触发气泡轻颤
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()   // 手机柔和轻震一下（真机生效，模拟器无马达不震）
        #endif
        withAnimation(.easeOut(duration: 0.14)) { showBar = true }
        let item = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.3)) { showBar = false }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + hideDelay, execute: item)
    }
}

extension View {
    func messageActions(
        role: MessageActionRole,
        alignment: HorizontalAlignment,
        copyText: String? = nil,
        attachments: [AttachmentItem] = [],
        extraOffset: CGSize = .zero,
        reserveSpace: Bool = false,
        branchInfo: MessageBranchInfo? = nil,
        branchSwitchDisabled: Bool = false,
        pinned: Bool = false,
        voiceState: MessageVoiceActionState = .idle,
        onEdit: @escaping (String, [AttachmentItem]) -> Void = { _, _ in },
        onSwitchBranch: @escaping (String) -> Void = { _ in },
        onRoll: @escaping () -> Void = {},
        onVoice: @escaping () -> Void = {},
        onReact: ((String) -> Void)? = nil,
        isEnabled: Bool = true
    ) -> some View {
        modifier(MessageActionBarModifier(role: role, alignment: alignment, copyText: copyText, extraOffset: extraOffset, reserveSpace: reserveSpace, attachments: attachments, branchInfo: branchInfo, branchSwitchDisabled: branchSwitchDisabled, pinned: pinned, voiceState: voiceState, onEdit: onEdit, onSwitchBranch: onSwitchBranch, onRoll: onRoll, onVoice: onVoice, onReact: onReact, isEnabled: isEnabled))
    }
}

private func copyToClipboard(_ text: String) {
    #if canImport(AppKit)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #elseif canImport(UIKit)
    UIPasteboard.general.string = text
    #endif
}

