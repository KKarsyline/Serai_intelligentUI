import SwiftUI
#if os(iOS)
import UIKit
#endif

struct SendButton: View {
    var onSend: () -> Bool = { false }
    var onCancel: () -> Void = {}
    var hopThenHandoff = false        // 首页：只弹跳（箭头保持），弹完再触发 onSend(跳转)，不转圈
    var isLoading = false             // 聊天：由真实回复流控制，done/error 前一直转
    var isDisabled = false
    @State private var isSending = false
    @State private var showArrow = true
    @State private var hopScale = CGSize(width: 1, height: 1)
    @State private var offsetY: CGFloat = 0
    @State private var animationStart = Date()
    @State private var sendTask: Task<Void, Never>?

    private let size: CGFloat = 42
    private var isBusy: Bool { isSending }

    var body: some View {
        Button(action: startSending) {
            Group {
                if isSending {
                    #if os(iOS)
                    TimelineView(.periodic(from: animationStart, by: 1.0 / 30.0)) { timeline in
                        buttonFace(elapsed: max(0, timeline.date.timeIntervalSince(animationStart)))
                    }
                    #else
                    TimelineView(.animation) { timeline in
                        buttonFace(elapsed: max(0, timeline.date.timeIntervalSince(animationStart)))
                    }
                    #endif
                } else {
                    buttonFace(elapsed: 0)
                }
            }
        }
        .buttonStyle(SendButtonPressStyle(
            givesDisabledFeedback: isDisabled && !isLoading
        ))
        .accessibilityLabel((isSending || isLoading) ? "停止生成" : "发送")
        .accessibilityValue(isDisabled ? "当前没有可发送内容，或附件仍在上传" : "")
        #if os(iOS)
        .background(SendButtonKeyboardRegionInstaller())
        #endif
        .onAppear {
            if isLoading { beginExternalLoading() }
        }
        .onChange(of: isLoading) { _, loading in
            if loading {
                beginExternalLoading()
            } else {
                finishLoading()
            }
        }
        .onDisappear {
            sendTask?.cancel()
        }
    }

    private func buttonFace(elapsed: TimeInterval) -> some View {
        let phase = isSending ? elapsed.truncatingRemainder(dividingBy: 1.3) / 1.3 : 0
        let wave = sin(phase * .pi * 2)
        let smallWave = sin(phase * .pi * 4)
        let pulseX = isSending ? 1 + 0.026 * wave + 0.006 * smallWave : 1
        let pulseY = isSending ? 1 - 0.023 * wave - 0.005 * smallWave : 1

        return ZStack {
            // Apple-native glass surface, shared with the accepted taskbar/attachment orbs.
            // Keep it non-interactive so our own disabled press scale and send hop remain authoritative.
            Circle()
                .fill(.white.opacity(0.12))
                .frame(width: size, height: size)
                .background(Circle().fill(.ultraThinMaterial).opacity(0.1))
                .glassEffect(.clear, in: Circle())

            SendRimFlow(elapsed: elapsed)
                .frame(width: size, height: size)
                .opacity(isSending ? 1 : 0)
                .animation(.easeInOut(duration: 0.25), value: isSending)

            Image(systemName: "arrow.up")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(isDisabled ? Color.gray.opacity(0.46) : Theme.sendArrow.opacity(0.70))
                .symbolRenderingMode(.monochrome)
                .opacity(showArrow ? 1 : 0)
                .scaleEffect(showArrow ? 1 : 0.36)
                .offset(y: showArrow ? 0 : -11)

            SpinnerArc(elapsed: elapsed)
                .opacity(showArrow ? 0 : 1)
                .scaleEffect(showArrow ? 0.42 : 1)
                .frame(width: 24, height: 24, alignment: .center)
        }
        .frame(width: size, height: size)
        .scaleEffect(
            x: hopScale.width * pulseX,
            y: hopScale.height * pulseY,
            anchor: .center
        )
        .offset(y: offsetY)
        .shadow(
            color: Theme.sendArrow.opacity(isSending ? 0.26 : 0.0),
            radius: isSending ? 9 : 0,
            x: 0,
            y: isSending ? 2 : 0
        )
        .shadow(
            color: Theme.sendArrow.opacity(isSending ? 0.12 : 0.0),
            radius: isSending ? 18 : 0,
            x: 0,
            y: isSending ? 5 : 0
        )
        .animation(.easeOut(duration: 0.20), value: showArrow)
    }

    private func startSending() {
        #if os(iOS)
        // The window monitor leaves this press alone so keyboard layout cannot
        // move the button before touch-up. Dismiss after its normal action.
        defer {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
            )
        }
        #endif
        if isLoading {
            onCancel()
            return
        }
        guard !isDisabled else { return }
        guard !isBusy else { return }

        // 首页：只弹跳（箭头全程可见），弹完再触发跳转；转圈交给聊天页落地后的发送键
        if hopThenHandoff {
            sendTask?.cancel()
            sendTask = Task { @MainActor in
                isSending = true
                await hop()
                _ = onSend()
                isSending = false
            }
            return
        }

        // 普通发送：弹跳 + 转圈；圈圈由外部 isLoading 维持到回复结束。
        guard onSend() else { return }
        sendTask?.cancel()
        sendTask = Task { @MainActor in
            isSending = true
            animationStart = Date()

            withAnimation(.easeOut(duration: 0.20)) {
                showArrow = false
            }

            await hop()
        }
    }

    // 外部触发（聊天页落地 / 真实流式生成）：不弹跳，直接进入加载圈。
    private func beginExternalLoading() {
        guard !isSending else { return }
        isSending = true
        animationStart = Date()
        withAnimation(.easeOut(duration: 0.20)) {
            showArrow = false
        }
    }

    private func finishLoading() {
        sendTask?.cancel()
        isSending = false
        withAnimation(.spring(response: 0.42, dampingFraction: 0.58)) {
            hopScale = CGSize(width: 1, height: 1)
            offsetY = 0
            showArrow = true
        }
    }

    @MainActor
    private func hop() async {
        withAnimation(.easeOut(duration: 0.10)) {
            hopScale = CGSize(width: 1.075, height: 0.925)
            offsetY = 1.5
        }

        try? await Task.sleep(nanoseconds: 100_000_000)
        guard !Task.isCancelled else { return }

        withAnimation(.spring(response: 0.24, dampingFraction: 0.58)) {
            hopScale = CGSize(width: 0.955, height: 1.055)
            offsetY = -8.5
        }

        try? await Task.sleep(nanoseconds: 190_000_000)
        guard !Task.isCancelled else { return }

        withAnimation(.spring(response: 0.20, dampingFraction: 0.62)) {
            hopScale = CGSize(width: 1.035, height: 0.97)
            offsetY = 2
        }

        try? await Task.sleep(nanoseconds: 150_000_000)
        guard !Task.isCancelled else { return }

        withAnimation(.spring(response: 0.26, dampingFraction: 0.70)) {
            hopScale = CGSize(width: 1, height: 1)
            offsetY = 0
        }
    }
}

#if os(iOS)
/// Native bounds let the window monitor exempt only the send button at touch-down.
final class SendButtonKeyboardRegion: UIView {
    static let regions = NSHashTable<SendButtonKeyboardRegion>.weakObjects()

    static func contains(_ point: CGPoint, in window: UIWindow) -> Bool {
        regions.allObjects.contains { region in
            region.window === window && !region.isHidden
                && region.bounds.contains(region.convert(point, from: window))
        }
    }
}

private struct SendButtonKeyboardRegionInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> SendButtonKeyboardRegion {
        let view = SendButtonKeyboardRegion()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        SendButtonKeyboardRegion.regions.add(view)
        return view
    }

    func updateUIView(_ uiView: SendButtonKeyboardRegion, context: Context) {}
}
#endif

private struct SendButtonPressStyle: ButtonStyle {
    let givesDisabledFeedback: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(givesDisabledFeedback && configuration.isPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

/// 沿边缘旋转的淡彩虹流光（发送中显示）
private struct SendRimFlow: View {
    let elapsed: TimeInterval

    // 蓝红黄绿四色，柔和过渡，首尾同色无缝循环
    private let spectrum: [Color] = [
        Theme.sendRimBlue,  // 蓝
        Theme.sendRimRed,  // 红
        Theme.sendRimYellow,  // 黄
        Theme.sendRimGreen,  // 绿
        Theme.sendRimBlue   // 回到蓝
    ]

    var body: some View {
        let rotation = (elapsed.truncatingRemainder(dividingBy: 4.0) / 4.0) * 360
        let grad = AngularGradient(colors: spectrum, center: .center)

        // 极细的一条柔和彩线，像描边
        Circle()
            .strokeBorder(grad, lineWidth: 0.4)
            .rotationEffect(.degrees(rotation))
            .allowsHitTesting(false)
    }
}

struct SpinnerArc: View {
    let elapsed: TimeInterval

    var body: some View {
        let rotationPhase = elapsed.truncatingRemainder(dividingBy: 1.0)
        let arcPhase = elapsed.truncatingRemainder(dividingBy: 0.72) / 0.72
        let sweep = 86 + 64 * (sin(arcPhase * .pi * 2) + 1) / 2
        let rotation = -92 + rotationPhase * 360

        Canvas { context, size in
            let lineWidth: CGFloat = 2.15
            let radius = min(size.width, size.height) / 2 - lineWidth - 1
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            var arc = Path()

            arc.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(rotation),
                endAngle: .degrees(rotation + sweep),
                clockwise: false
            )

            context.stroke(
                arc,
                with: .color(Theme.sendArrow.opacity(0.70)),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
            )
        }
        .frame(width: 24, height: 24, alignment: .center)
    }
}
