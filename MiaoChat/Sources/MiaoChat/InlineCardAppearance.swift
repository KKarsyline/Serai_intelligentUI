import SwiftUI

/// Optional presentation values in the card's ordinary A2UI data model.
struct InlineCardAppearance: Equatable {
    private let values: [String: JSONValue]

    init(_ value: JSONValue? = nil) {
        if case .object(let fields) = value { values = fields }
        else { values = [:] }
    }

    func node(_ id: String) -> InlineCardAppearance {
        guard case .object(let nodes) = values["nodes"] else { return .init() }
        return .init(nodes[id])
    }

    func color(_ field: String) -> Color? {
        guard case .string(let hex) = values[field] else { return nil }
        return Self.color(hex: hex)
    }

    func rgb(_ field: String) -> InlineRGB? {
        guard case .string(let hex) = values[field] else { return nil }
        return InlineRGB(hex: hex)
    }

    /// A list of hex strings; invalid entries are skipped. A single hex string counts as a one-element list.
    func rgbList(_ field: String) -> [InlineRGB] {
        switch values[field] {
        case .string(let hex): return InlineRGB(hex: hex).map { [$0] } ?? []
        case .array(let items):
            return items.compactMap { if case .string(let hex) = $0 { InlineRGB(hex: hex) } else { nil } }
        default: return []
        }
    }

    static func color(hex: String) -> Color? {
        let chars = hex.hasPrefix("#") ? hex.dropFirst() : hex[...]
        guard [3, 6, 8].contains(chars.utf8.count),
              chars.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        let expanded = chars.count == 3 ? chars.flatMap { [$0, $0] }.map(String.init).joined() : String(chars)
        guard let rgba = UInt32(expanded.count == 6 ? expanded + "ff" : expanded, radix: 16) else { return nil }
        return Color(.sRGB, red: Double(rgba >> 24) / 255, green: Double((rgba >> 16) & 255) / 255,
                     blue: Double((rgba >> 8) & 255) / 255, opacity: Double(rgba & 255) / 255)
    }

    static func hex(_ color: Color, in environment: EnvironmentValues) -> String {
        let resolved = color.resolve(in: environment)
        let values = [resolved.red, resolved.green, resolved.blue, resolved.opacity].map {
            UInt8((min(1, max(0, $0)) * 255).rounded())
        }
        let count = values[3] == 255 ? 3 : 4
        return "#" + values.prefix(count).map { String(format: "%02X", $0) }.joined()
    }

    private func points(_ key: String) -> CGFloat? {
        guard case .number(let value) = values[key], value.isFinite, value > 0 else { return nil }
        return CGFloat(min(256, max(1, value)))
    }

    var usesMenu: Bool { values["presentation"] == .string("menu") }

    var fontSize: CGFloat? { points("fontSize") }
    var valueFontSize: CGFloat? { points("valueFontSize") }

    func dimension(_ key: String) -> CGFloat? {
        guard case .number(let number) = values[key], number.isFinite else { return nil }
        if key == "radius" { return CGFloat(min(256, max(0, number))) }
        guard number > 0 else { return nil }
        return CGFloat(min(1024, max(1, number)))
    }
}

extension EnvironmentValues {
    @Entry var inlineCardTypeScale: CGFloat = 1
    @Entry var inlineButtonLabelSize: CGFloat? = nil
    @Entry var inlineCardAppearance = InlineCardAppearance()
}
