import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - ThemeRuntime · 可刷新主题层
//
// 切主题 = 改 ThemeRuntime.shared.kind → 根 View 订阅后重绘整树 → 各处取到新色。
// 只有「跟主题走」的色进槽；锁定色（中性 / 纯文字若锁 / 虹 / 删除红 / raw archive）仍直接引用 Palette。
// 磨砂质感全部保留，这里只管「颜色」。

enum ThemeKind: String, CaseIterable, Identifiable {
    case green      // 默认 · 鼠尾草绿
    case mintchoc   // 薄荷生巧
    case grey       // 格雷系 · 粉棕
    case oat        // 燕麦冷灰
    var id: String { rawValue }
    var label: String {
        switch self {
        case .green:    return "鼠尾草绿"
        case .mintchoc: return "薄荷生巧"
        case .grey:     return "草莓可可"
        case .oat:      return "燕麦冷灰"
        }
    }
}

// 一套主题 = 给每个语义槽填一个色
struct ThemeColors {
    // 文字
    let textPrimary: Color
    let textSecondary: Color
    let textTertiary: Color
    // 图标
    let iconDefault: Color
    // 强调
    let accentPrimary: Color
    let accentOnText: Color
    // 填充
    let bgPage: Color
    let bgSidebar: Color
    let fillField: Color
    let fillChip: Color
    // 气泡
    let bubbleUserBg: Color
    let bubbleUserText: Color
    let bubbleAssistantText: Color
    let avatarAssistantBg: Color
    let avatarAssistantText: Color
    // 线
    let lineCardBorder: Color
    let lineDivider: Color
    // 阴影
    let shadowCard: Color
    // 思考链 / chip / 输入栏图标（细分槽，按设计稿）
    let chipBg: Color          // [AI name]正文磨砂 + 思考 chip 同色底（绿走 white，见 Theme.chipBg）
    let thinkSparkle: Color    // 思考 ✦
    let thinkLabel: Color      // 「思考了 8 秒」文字
    let thinkChevron: Color    // 思考 chip 的 chevron
    let inputIcon: Color       // 输入栏图标（附件 / mic / 工具，跟 header 图标分开）
}

extension ThemeColors {
    // 默认 · 鼠尾草绿（沿用现有 Palette 色号）
    static let green = ThemeColors(
        textPrimary:     Palette.gray343B43,
        textSecondary:   Palette.gray98A1AA,
        textTertiary:    Palette.grayA4ADB6,
        iconDefault:     Palette.gray8A949E,
        accentPrimary:   Palette.sage7A9461,
        accentOnText:    Palette.paperF4F6F8,
        bgPage:          Color(hex: "FFFFFF"),
        bgSidebar:       Color(hex: "FFFFFF"),
        fillField:       Palette.mistF4F7EE,
        fillChip:        Palette.mistEEF3E6,
        bubbleUserBg:   Palette.sage5F7547E6,
        bubbleUserText: Palette.mistF4F7EE,
        bubbleAssistantText: Palette.gray3C434B,
        avatarAssistantBg:   Palette.sage647856,
        avatarAssistantText: Palette.paperF4F6F8,
        lineCardBorder:  Palette.mistE5EDDC,
        lineDivider:     Palette.mistEEF2E8,
        shadowCard:      Palette.gray596273,
        chipBg:          Color.white,
        thinkSparkle:    Palette.gray8A949E,
        thinkLabel:      Palette.gray6E7884,
        thinkChevron:    Palette.gray8A949E,
        inputIcon:       Palette.gray8A949E
    )
    // 薄荷生巧（Chat-MintChoc.pen 设计稿）
    static let mintchoc = ThemeColors(
        textPrimary:     Color(hex: "4A3F3C"),
        textSecondary:   Color(hex: "A6BFBD"),
        textTertiary:    Color(hex: "BDB5B1"),
        iconDefault:     Color(hex: "6FA6A1"),
        accentPrimary:   Color(hex: "705854"),
        accentOnText:    Color(hex: "F4EFEB"),
        bgPage:          Color(hex: "FFFFFF"),
        bgSidebar:       Color(hex: "F4FAFA"),
        fillField:       Color(hex: "F6F4F3"),
        fillChip:        Color(hex: "F3F1EF"),
        bubbleUserBg:   Color(hex: "C1E6E4"),
        bubbleUserText: Color(hex: "4A3F3C"),
        bubbleAssistantText: Color(hex: "4C4744"),
        avatarAssistantBg:   Color(hex: "C1E6E4"),
        avatarAssistantText: Color(hex: "3F7B78"),
        lineCardBorder:  Color(hex: "F0EDEB"),
        lineDivider:     Color(hex: "ECE7E5"),
        shadowCard:      Color(hex: "705854"),
        chipBg:          Color(hex: "F3F1EF"),
        thinkSparkle:    Color(hex: "A49E99"),
        thinkLabel:      Color(hex: "94908C"),
        thinkChevron:    Color(hex: "AFC4C2"),
        inputIcon:       Color(hex: "AEA6A2")
    )
    // 格雷系 · 粉棕（Chat-Grey.pen 设计稿）
    static let grey = ThemeColors(
        textPrimary:     Color(hex: "30292B"),
        textSecondary:   Color(hex: "B0A5A8"),
        textTertiary:    Color(hex: "BCB1B3"),
        iconDefault:     Color(hex: "8C7E82"),
        accentPrimary:   Color(hex: "CF98A4"),
        accentOnText:    Color(hex: "FFFFFF"),
        bgPage:          Color(hex: "FFFFFF"),
        bgSidebar:       Color(hex: "FAF7F8"),
        fillField:       Color(hex: "F7F2F3"),
        fillChip:        Color(hex: "F2ECEE"),
        bubbleUserBg:   Color(hex: "ECAFC2"),   // 草莓可可·[user name]气泡（10-05 定版，与 Theme.userBubbleFill 同步）
        bubbleUserText: Color(hex: "FFFFFF"),
        bubbleAssistantText: Color(hex: "3D3537"),
        avatarAssistantBg:   Color(hex: "E5B1BA"),
        avatarAssistantText: Color(hex: "7A3D49"),
        lineCardBorder:  Color(hex: "ECE5E7"),
        lineDivider:     Color(hex: "ECE5E7"),
        shadowCard:      Color(hex: "30292B"),
        chipBg:          Color(hex: "F2ECEE"),
        thinkSparkle:    Color(hex: "CF98A4"),
        thinkLabel:      Color(hex: "8C7E82"),
        thinkChevron:    Color(hex: "B0A5A8"),
        inputIcon:       Color(hex: "A99C9F")
    )
    // 燕麦冷灰（1.pen「Chat T2 燕麦暖灰·冷」设计稿）：中性槽沿用绿、带绿的槽换米灰 / 暖灰棕
    static let oat = ThemeColors(
        textPrimary:     Palette.gray343B43,
        textSecondary:   Palette.gray98A1AA,
        textTertiary:    Palette.grayA4ADB6,
        iconDefault:     Palette.gray8A949E,
        accentPrimary:   Color(hex: "6B655F"),
        accentOnText:    Palette.paperF4F6F8,
        bgPage:          Color(hex: "FFFFFF"),
        bgSidebar:       Color(hex: "FFFFFF"),
        fillField:       Color(hex: "EFEDEA"),
        fillChip:        Color(hex: "EFEDEA"),
        bubbleUserBg:   Color(hex: "6B655FE6"),
        bubbleUserText: Color(hex: "F5F3EF"),   // 10-05 去绿味
        bubbleAssistantText: Palette.gray3C434B,
        avatarAssistantBg:   Color(hex: "65605A"),
        avatarAssistantText: Palette.paperF4F6F8,
        lineCardBorder:  Color(hex: "E5E2DC"),
        lineDivider:     Color(hex: "ECE9E4"),
        shadowCard:      Palette.gray596273,
        chipBg:          Color(hex: "EEECE8"),
        thinkSparkle:    Palette.gray8A949E,
        thinkLabel:      Palette.gray6E7884,
        thinkChevron:    Palette.gray8A949E,
        inputIcon:       Palette.gray8A949E
    )

    static func of(_ kind: ThemeKind) -> ThemeColors {
        switch kind {
        case .green:    return .green
        case .mintchoc: return .mintchoc
        case .grey:     return .grey
        case .oat:      return .oat
        }
    }
}

@Observable
final class ThemeRuntime {
    nonisolated(unsafe) static let shared = ThemeRuntime()
    private static let storeKey = "selectedTheme"
    var kind: ThemeKind = .green {   // 默认鼠尾草绿（原版）；用户的选择写进 UserDefaults、下次启动读回
        didSet {
            UserDefaults.standard.set(kind.rawValue, forKey: Self.storeKey)
            applyAppIcon()   // 切主题 → Dock 图标跟着换那一版（macOS）
        }
    }
    var c: ThemeColors { ThemeColors.of(kind) }
    private init() {
        // 读上次保存的主题；从没选过（首次启动）则保持默认绿
        if let raw = UserDefaults.standard.string(forKey: Self.storeKey),
           let saved = ThemeKind(rawValue: raw) {
            kind = saved
        }
    }

    /// 按当前主题把 Dock 图标换成对应那版（macOS 运行时；启动时 + 切主题时都调）
    func applyAppIcon() {
        #if canImport(AppKit)
        guard let url = Bundle.module.url(forResource: "appicon-\(kind.rawValue)", withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return }
        NSApplication.shared.applicationIconImage = img
        #elseif canImport(UIKit)
        guard UIApplication.shared.supportsAlternateIcons else { return }
        // 默认主题绿 = 主图标(nil)；其余主题 = 对应备用图标
        let target: String? = (kind == .green) ? nil : "icon-\(kind.rawValue)"
        if UIApplication.shared.alternateIconName != target {
            UIApplication.shared.setAlternateIconName(target)
        }
        #endif
    }
}
