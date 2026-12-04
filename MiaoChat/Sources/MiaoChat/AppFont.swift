import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

enum AppFont {
    static func noto(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom("Noto Sans SC", size: size).weight(weight)
    }

    static func notoLight(_ size: CGFloat) -> Font {
        .custom("Noto Sans SC", size: size).weight(.light)
    }

    static func arOne(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom("AR One Sans", size: size).weight(weight)
    }

    static func arOneRegular(_ size: CGFloat) -> Font {
        .custom("AR One Sans", size: size).weight(.regular)
    }

    static func arOneLight(_ size: CGFloat) -> Font {
        .custom("AR One Sans", size: size).weight(.light)
    }

    static func abel(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom("Abel", size: size).weight(weight)
    }

    static func garamond(_ size: CGFloat) -> Font {
        .custom("EB Garamond", size: size)
    }

    // 新对话落地页问候语：打包的静态 SemiBold（字重已是 600，不再叠 .weight）
    static func adventPro(_ size: CGFloat) -> Font {
        .custom("Advent Pro SemiBold", size: size)
    }
}

enum CallSubtitleFontKind: String, CaseIterable, Identifiable {
    case sans
    case serif
    case longCang
    case shangShangQian
    case oldSong

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sans: "黑体"
        case .serif: "轻宋体"
        case .longCang: "龙藏手写"
        case .shangShangQian: "上上签"
        case .oldSong: "京华老宋"
        }
    }

    func font(size: CGFloat) -> Font {
        switch self {
        case .sans: .custom("Noto Sans SC", size: size)
        case .serif: .custom("NotoSerifSC-Light", size: size)
        case .longCang: .custom("LongCang-Regular", size: size)
        case .shangShangQian: .custom("PingFangShangShangQian", size: size)
        case .oldSong: .custom("_KingHwa_OldSong", size: size)   // 京華老宋体，iOS 工程 Resources 里打包
        }
    }
}

@Observable
final class CallPresentationPreferences {
    nonisolated(unsafe) static let shared = CallPresentationPreferences()
    // v2：默认字幕为京华老宋；保留已有选择。Visual 字体选择卡已于 2026-10-05 移除。
    private static let subtitleFontKey = "callSubtitleFont.v2"

    var subtitleFont: CallSubtitleFontKind = .oldSong {
        didSet {
            UserDefaults.standard.set(subtitleFont.rawValue, forKey: Self.subtitleFontKey)
        }
    }

    private init() {
        if let raw = UserDefaults.standard.string(forKey: Self.subtitleFontKey),
           let saved = CallSubtitleFontKind(rawValue: raw) {
            subtitleFont = saved
        }
    }
}
