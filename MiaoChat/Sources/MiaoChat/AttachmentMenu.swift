import SwiftUI

// Chat M6 图纸里的相机图标矢量 path（相机机身 + 镜头环 + 右上角加号），viewBox 24。
private let cameraBadgePlusPath = "M3 21q-0.825 0-1.412-0.587t-0.588-1.413v-12q0-0.825 0.588-1.412t1.412-0.588h3.15l1.25-1.35q0.275-0.3 0.663-0.475t0.812-0.175h4.125q0.425 0 0.713 0.288t0.287 0.712-0.288 0.713-0.712 0.287h-4.125l-1.825 2h-4.05v12h16v-8q0-0.425 0.288-0.712t0.712-0.288 0.713 0.288 0.287 0.712v8q0 0.825-0.587 1.413t-1.413 0.587z m16-16h-1q-0.425 0-0.712-0.288t-0.288-0.712 0.288-0.712 0.712-0.288h1v-1q0-0.425 0.288-0.712t0.712-0.288 0.713 0.288 0.287 0.712v1h1q0.425 0 0.713 0.288t0.287 0.712-0.288 0.713-0.712 0.287h-1v1q0 0.425-0.288 0.713t-0.712 0.287-0.712-0.288-0.288-0.712z m-8 12.5q1.875 0 3.188-1.312t1.312-3.188-1.312-3.187-3.188-1.313-3.187 1.313-1.313 3.187 1.313 3.188 3.187 1.312m0-2q-1.05 0-1.775-0.725t-0.725-1.775 0.725-1.775 1.775-0.725 1.775 0.725 0.725 1.775-0.725 1.775-1.775 0.725"

struct AttachmentMenuButton: View {
    @Binding var isOpen: Bool
    var onPickImages: () -> Void = {}
    var onPickCamera: () -> Void = {}
    var onPickFiles: () -> Void = {}
    var isDisabled = false
    var onDisabledTap: () -> Void = {}
    var downward = false   // 菜单弹出方向：默认向上（chat），首页用向下
    // 手机胶囊输入栏：平时只露回形针（没有圆底）；点开时冒出的玻璃球和胶囊左端半圆重合
    var bareIcon = false          // true：去掉平时的圆底
    var side: CGFloat = 36        // 按钮占位边长；胶囊里传输入框高度，让中心落在左端半圆圆心
    var blobDiameter: CGFloat = 50   // 点开后玻璃球直径；胶囊里传胶囊高度
    @State private var animationStart = Date()
    @State private var isGlassActive = false
    @State private var isMenuClockActive = false

    var body: some View {
        Group {
            if isMenuClockActive {
                #if os(iOS)
                TimelineView(.periodic(from: animationStart, by: 1.0 / 30.0)) { timeline in
                    menuFace(elapsed: max(0, timeline.date.timeIntervalSince(animationStart)))
                }
                #else
                TimelineView(.animation) { timeline in
                    menuFace(elapsed: max(0, timeline.date.timeIntervalSince(animationStart)))
                }
                #endif
            } else {
                menuFace(elapsed: isOpen ? 10 : 0)
            }
        }
    }

    private func menuFace(elapsed: TimeInterval) -> some View {
        let menuElapsed = isGlassActive ? elapsed : 0

        return ZStack {
            if isGlassActive {
                AttachmentBackdropDim(isVisible: isOpen, onTap: { if isOpen { toggleMenu() } })
                    .zIndex(0)
                    .transition(.opacity)
            }

            attachmentMenu(elapsed: menuElapsed)
                .allowsHitTesting(isOpen)
                .zIndex(1)

            Button(action: handleBaseTap) {
                ZStack {
                    AttachmentBaseButton(isVisible: !isOpen, bare: bareIcon)

                    if isGlassActive {
                        EmergingAttachmentBlob(isOpen: isOpen, isGlassActive: isGlassActive, elapsed: menuElapsed,
                                               diameter: blobDiameter, popOut: bareIcon)
                            .frame(width: blobDiameter, height: blobDiameter)
                            .transition(.opacity.combined(with: .scale(scale: 0.62)))
                    }
                }
                .frame(width: side, height: side)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .zIndex(3)
            .accessibilityLabel(isOpen ? "关闭附件菜单" : "打开附件菜单")
        }
        .frame(width: side, height: side)
        .animation(.easeInOut(duration: 0.22), value: isOpen)
        .animation(.easeInOut(duration: 0.18), value: isGlassActive)
    }

    private func handleBaseTap() {
        if isDisabled {
            onDisabledTap()
            return
        }
        toggleMenu()
    }

    private func attachmentMenu(elapsed: TimeInterval) -> some View {
        // 手机端（Chat M6）：图片 / 相机 / 文件 三球；桌面保持 图片 / 文件 两球
        #if os(iOS)
        let imageOffsetY: CGFloat = downward ? 196 : -196
        let stackHeight: CGFloat = 228
        #else
        let imageOffsetY: CGFloat = downward ? 132 : -132
        let stackHeight: CGFloat = 164
        #endif
        return ZStack {
            AttachmentOrbButton(
                systemName: "photo",
                label: "图片",
                isOpen: isOpen,
                isGlassActive: isGlassActive,
                elapsed: elapsed,
                openOffsetY: imageOffsetY,
                delay: 0.215,
                action: {
                    onPickImages()   // 先开选图窗口（阻塞，选完返回）
                    toggleMenu()     // 选完再收起菜单（顺带正确复位玻璃态）
                }
            )

            #if os(iOS)
            // 相机球：夹在图片与文件中间，逐个弹出的 delay 居中
            AttachmentOrbButton(
                systemName: "camera",
                iconPath: cameraBadgePlusPath,
                label: "相机",
                isOpen: isOpen,
                isGlassActive: isGlassActive,
                elapsed: elapsed,
                openOffsetY: downward ? 132 : -132,
                delay: 0.13,
                action: {
                    onPickCamera()
                    toggleMenu()
                }
            )
            #endif

            AttachmentOrbButton(
                systemName: "doc",
                label: "文件",
                isOpen: isOpen,
                isGlassActive: isGlassActive,
                elapsed: elapsed,
                openOffsetY: downward ? 68 : -68,
                delay: 0.045,
                action: {
                    onPickFiles()
                    toggleMenu()
                }
            )
        }
        .frame(width: 72, height: stackHeight)
    }

    private func toggleMenu() {
        animationStart = Date()
        if isOpen {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.68)) {
                isOpen = false
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.56) {
                guard !isOpen else { return }
                isGlassActive = false
                isMenuClockActive = false
            }
        } else {
            isGlassActive = true
            isMenuClockActive = true
            withAnimation(.spring(response: 0.42, dampingFraction: 0.68)) {
                isOpen = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) {
                guard isOpen, isGlassActive else { return }
                isMenuClockActive = false
            }
        }
    }
}

private struct AttachmentBaseButton: View {
    let isVisible: Bool
    var bare = false   // 手机胶囊：只留回形针，不画圆底

    var body: some View {
        ZStack {
            if !bare {
                Circle()
                    .fill(.white.opacity(0.38))
                    .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 0.5))
            }

            Image(systemName: "paperclip")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.attachClipIcon.opacity(1))
        }
        .frame(width: 36, height: 36)
        .opacity(isVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.22), value: isVisible)
    }
}

private struct AttachmentBackdropDim: View {
    @Environment(\.appBackdropSize) private var appBackdropSize

    let isVisible: Bool
    var onTap: () -> Void = {}

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .named("appRoot"))

            Rectangle()
                .fill(Theme.attachBackdropDim.opacity(0.30))
                .frame(width: appBackdropSize.width, height: appBackdropSize.height)
                .contentShape(Rectangle())
                .onTapGesture { onTap() }
                .offset(x: -frame.minX, y: -frame.minY)
                .opacity(isVisible ? 1 : 0)
                .animation(.easeInOut(duration: 0.24), value: isVisible)
        }
        .allowsHitTesting(isVisible)
    }
}

/// 附件菜单球：复用任务栏球的系统玻璃材质，保留附件图标与既有交互。
/// 对外别名 `LiquidGlassOrb`（见 LiquidGlassKit.swift）。
struct GlassOrb: View {
    let iconName: String
    let iconSize: CGFloat
    let diameter: CGFloat
    let isActive: Bool
    var iconPath: String? = nil   // 非空时用图纸矢量 path 画图标（替代 SF Symbol）

    // 保留旧初始化签名，避免扩大这次材质替换的调用面；系统玻璃不再读取这些自绘参数。
    var dispersion: CGFloat = 0.7
    var strength: CGFloat = 18
    var frostOpacity: Double = 0.4
    var veilOpacity: Double = 0.22
    var arcAngle: Double = 165
    var sampleOffsetY: CGFloat = 0

    var body: some View {
        Group {
            if isActive {
                ZStack {
                    Circle().fill(.white.opacity(0.12))

                    if let iconPath {
                        SVGPath(d: iconPath)
                            .fill(Theme.glassOrbIcon.opacity(0.88), style: FillStyle(eoFill: true))
                            .frame(width: iconSize + 3, height: iconSize + 3)
                    } else {
                        Image(systemName: iconName)
                            .font(.system(size: iconSize, weight: .medium))
                            .foregroundStyle(Theme.glassOrbIcon.opacity(0.88))
                    }
                }
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(.ultraThinMaterial).opacity(0.1))
                .glassEffect(.clear, in: Circle())
                .shadow(color: Theme.dashboardCardShadow.opacity(0.15), radius: 8, x: 0, y: 5)
            } else {
                Color.clear.frame(width: diameter, height: diameter)
            }
        }
    }
}

private struct AttachmentOrbButton: View {
    let systemName: String
    var iconPath: String? = nil
    let label: String
    let isOpen: Bool
    let isGlassActive: Bool
    let elapsed: TimeInterval
    let openOffsetY: CGFloat
    let delay: Double
    var action: () -> Void = {}
    @State private var popTrigger = 0

    var body: some View {
        let localElapsed = max(0, elapsed - delay)
        let wobble = isOpen ? exp(-localElapsed * 2.6) * sin(localElapsed * 22) : 0

        Button(action: {
            popTrigger += 1
            // 先让 pop 弹起来再触发动作（选图窗口会阻塞主线程，延迟一下好让动画先跑）
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { action() }
        }) {
            GlassOrb(
                iconName: systemName,
                iconSize: 21,
                diameter: 52,
                isActive: isGlassActive,
                iconPath: iconPath
            )
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyframeAnimator(initialValue: 1.0, trigger: popTrigger) { view, scale in
            view.scaleEffect(scale)
        } keyframes: { _ in
            KeyframeTrack {
                SpringKeyframe(1.16, duration: 0.13, spring: .snappy)
                SpringKeyframe(1.0, duration: 0.34, spring: .bouncy)
            }
        }
        .accessibilityLabel(label)
        .opacity(isOpen ? 1 : 0)
        .scaleEffect(isOpen ? 1 + 0.075 * wobble : 0.16)
        .offset(y: isOpen ? openOffsetY + 2.4 * wobble : 0)
        .animation(
            .spring(response: 0.48, dampingFraction: isOpen ? 0.50 : 1.0).delay(delay),
            value: isOpen
        )
    }
}

private struct EmergingAttachmentBlob: View {
    let isOpen: Bool
    let isGlassActive: Bool
    let elapsed: TimeInterval
    var diameter: CGFloat = 50
    var popOut = false   // 手机胶囊：从左端半圆里弹性冒出来

    var body: some View {
        // 展开态 paperclip 与上方附件球使用同一套任务栏原生玻璃。
        GlassOrb(
            iconName: "paperclip",
            iconSize: 16,
            diameter: diameter,
            isActive: isGlassActive
        )
        .opacity(isOpen ? 1 : 0)
        .scaleEffect(isOpen ? 1 : (popOut ? 0.72 : 0.62))
        .animation(popOut ? .spring(response: 0.36, dampingFraction: 0.62) : .easeInOut(duration: 0.22), value: isOpen)
    }
}
