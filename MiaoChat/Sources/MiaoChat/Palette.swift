import SwiftUI

// 基础色按色族与 HEX 值命名。界面元素使用 Theme 定义的语义颜色。

enum Palette {

    // MARK: 中性灰 Gray
    static let gray343B43 = Color(hex: "343B43")
    static let gray3C434B = Color(hex: "3C434B")
    static let gray3F464E = Color(hex: "3F464E")
    static let gray4A5258 = Color(hex: "4A5258")
    static let gray46505B = Color(hex: "46505B")
    static let gray46525F = Color(hex: "46525F")
    static let gray596273 = Color(hex: "596273")
    static let gray59626B = Color(hex: "59626B")
    static let gray5A687A = Color(hex: "5A687A")
    static let gray6A7580 = Color(hex: "6A7580")
    static let gray6E7884 = Color(hex: "6E7884")
    static let gray6F7B88 = Color(hex: "6F7B88")
    static let gray707C86 = Color(hex: "707C86")
    static let gray748191 = Color(hex: "748191")
    static let gray79828C = Color(hex: "79828C")
    static let gray8A949E = Color(hex: "8A949E")
    static let gray8C97A1 = Color(hex: "8C97A1")
    static let gray98A1AA = Color(hex: "98A1AA")
    static let gray9AA3AC = Color(hex: "9AA3AC")
    static let grayA4ADB6 = Color(hex: "A4ADB6")
    static let grayAAB3BC = Color(hex: "AAB3BC")
    static let grayABB3BC = Color(hex: "ABB3BC")
    static let gray2C3239 = Color(hex: "2C3239")   // 收编自 SettingsTone.cardTitle
    static let gray3A4350 = Color(hex: "3A4350")   // 收编自 Dashboard.slate
    static let gray9A9AA2 = Color(hex: "9A9AA2")   // 收编自 Dashboard.muted
    static let grayAEAEB6 = Color(hex: "AEAEB6")   // 收编自 Dashboard.muted2
    static let grayC2C2CA = Color(hex: "C2C2CA")   // 收编自 Dashboard.muted3
    static let grayEFEFF2 = Color(hex: "EFEFF2")   // 收编自 Dashboard.hair / tagGrayBg
    static let grayC3CAD1 = Color(hex: "C3CAD1")   // 收编自 settings 侧栏版本号文字
    static let grayD3D7CE = Color(hex: "D3D7CE")   // 收编自 SettingsToggle 关闭态轨道
    static let grayB7BAC4 = Color(hex: "B7BAC4")   // 收编自 Dashboard 余额卡「总充值」文字
    static let gray84889B = Color(hex: "84889B")   // 收编自 Dashboard 最近请求标签/时间
    static let grayD5D7DF = Color(hex: "D5D7DF")   // 收编自 Dashboard 最近请求 model 文字
    static let gray4C555F = Color(hex: "4C555F")   // 收编自 ThinkChain timeline 正文
    static let grayA49E99 = Color(hex: "A49E99")   // 收编自 RawArchive 文件夹墨/签名灰（薄荷生巧灰）

    // MARK: 鼠尾草绿 Sage
    static let sage232622 = Color(hex: "232622")
    static let sage2A3026 = Color(hex: "2A3026")
    static let sage293326 = Color(hex: "293326")
    static let sage3A4532 = Color(hex: "3A4532")
    static let sage4A6038 = Color(hex: "4A6038")
    static let sage5E7549C4 = Color(hex: "5E7549C4")
    static let sage5F7547E6 = Color(hex: "5F7547E6")
    static let sage647856 = Color(hex: "647856")
    static let sage697B55 = Color(hex: "697B55")
    static let sage7E9270 = Color(hex: "7E9270")
    static let sage7A9461 = Color(hex: "7A9461")
    static let sage7D8774 = Color(hex: "7D8774")
    static let sage96A07B = Color(hex: "96A07B")
    static let sageA9C77A = Color(hex: "A9C77A")
    static let sageA8E0B8 = Color(hex: "A8E0B8")
    static let sage5B6B3E = Color(hex: "5B6B3E")   // 收编自 SettingsTone.cardShadow（绿阴影）
    static let sageA8B0A0 = Color(hex: "A8B0A0")   // 收编自 SettingsTone.fieldIcon（绿灰）
    static let sage8AA76A = Color(hex: "8AA76A")   // 收编自 Dashboard.blueLine（中绿数据线）
    static let sageC4D8A0 = Color(hex: "C4D8A0")   // 收编自 Dashboard.vanilla（亮绿高亮）
    static let sage505F32 = Color(hex: "505F32")   // 收编自 Dashboard.vanillaInk（亮绿底上的暗绿字）
    static let sage466B5B = Color(hex: "466B5B")   // 收编自 助手头像字（demo 内容色）

    // MARK: 绿白 Mist
    static let mistCBD6BB = Color(hex: "CBD6BB")
    static let mistCBD8C4 = Color(hex: "CBD8C4")
    static let mistD8E6C8 = Color(hex: "D8E6C8")
    static let mistE3E7DC = Color(hex: "E3E7DC")
    static let mistE8F2DC = Color(hex: "E8F2DC")
    static let mistE5EDDC = Color(hex: "E5EDDC")
    static let mistEEF3E6 = Color(hex: "EEF3E6")
    static let mistF4F7EE = Color(hex: "F4F7EE")
    static let mistE7EEDD = Color(hex: "E7EEDD")   // 收编自 SettingsTone.cardLine
    static let mistEEF2E8 = Color(hex: "EEF2E8")   // 收编自 SettingsTone.divider
    static let mistD7E3C5 = Color(hex: "D7E3C5")   // 收编自 Dashboard.powder（淡绿小方块）
    static let mistCBD9C2 = Color(hex: "CBD9C2")   // 收编自 助手头像底/缩略图（demo 内容色）
    static let mistEDF0E6 = Color(hex: "EDF0E6")   // 收编自 ThinkChain 思考链底
    static let mistDDEBD6 = Color(hex: "DDEBD6")   // 收编自 RawArchive 原文档文件夹（亮绿薄荷）
    static let mistC1E6E4 = Color(hex: "C1E6E4")   // 收编自 RawArchiveB 原文档文件夹（薄荷生巧 mint）

    // MARK: 蓝 Blue
    static let blue6E8FD8 = Color(hex: "6E8FD8")
    static let blue9BB8F0 = Color(hex: "9BB8F0")
    static let blueBFD5FF = Color(hex: "BFD5FF")
    static let blueCFE4FF = Color(hex: "CFE4FF")
    static let blueEAF4FF = Color(hex: "EAF4FF")

    // MARK: 奶油黄 Cream
    static let creamF0DDA0 = Color(hex: "F0DDA0")
    static let creamFFE7B5 = Color(hex: "FFE7B5")
    static let creamFFF1C6 = Color(hex: "FFF1C6")
    static let creamFFF4D8 = Color(hex: "FFF4D8")
    static let creamEADFA0 = Color(hex: "EADFA0")   // 收编自 Visual 背景缩略图（demo 内容色）

    // MARK: 粉红 Rose
    static let roseC2524A = Color(hex: "C2524A")
    static let roseF0A0A8 = Color(hex: "F0A0A8")
    static let roseF3D7F0 = Color(hex: "F3D7F0")
    static let roseFFDDE3 = Color(hex: "FFDDE3")   // 收编自 用户头像底（demo 内容色）
    static let rose5E4441 = Color(hex: "5E4441")   // 收编自 用户头像字（demo 内容色，暗红褐）
    static let rose705854 = Color(hex: "705854")   // 收编自 RawArchiveB 原文档墨色（薄荷生巧褐）

    // MARK: 近白 Paper
    static let paperF4F6F8 = Color(hex: "F4F6F8")
    static let paperF8FAF7 = Color(hex: "F8FAF7")
    static let paperFBFCF8 = Color(hex: "FBFCF8")   // 收编自 SettingsTone.pageBg

    // MARK: 近黑 Ink
    static let ink1A1A1E = Color(hex: "1A1A1E")

    // MARK: 半透明白 White (含 alpha)
    static let whiteFFFFFF40 = Color(hex: "FFFFFF40")
}
