import SwiftUI

/// Source builds use Serai IntelligentUI’s card polish by default. Define SERAI_UNPOLISHED_CARDS
/// in the app target’s Swift compilation conditions to use the original appearance.
enum InlineCardPolish {
    #if SERAI_UNPOLISHED_CARDS
    static let enabled = false
    #else
    static let enabled = true
    #endif
}


/// An sRGB colour (gamma-encoded, 0...1) with the colour maths the card design system needs.
struct InlineRGB: Equatable, Sendable {
    var r, g, b, a: Double

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(white: Double, a: Double = 1) { self.init(r: white, g: white, b: white, a: a) }

    /// Accepts the same formats as `InlineCardAppearance.color(hex:)`: #RGB, #RRGGBB, #RRGGBBAA, '#' optional.
    init?(hex: String) {
        let chars = hex.hasPrefix("#") ? hex.dropFirst() : hex[...]
        guard [3, 6, 8].contains(chars.utf8.count),
              chars.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        let expanded = chars.count == 3 ? chars.flatMap { [$0, $0] }.map(String.init).joined() : String(chars)
        guard let rgba = UInt32(expanded.count == 6 ? expanded + "ff" : expanded, radix: 16) else { return nil }
        self.init(r: Double(rgba >> 24) / 255, g: Double((rgba >> 16) & 255) / 255,
                  b: Double((rgba >> 8) & 255) / 255, a: Double(rgba & 255) / 255)
    }

    init(_ resolved: Color.Resolved) {
        self.init(r: Double(resolved.red), g: Double(resolved.green), b: Double(resolved.blue), a: Double(resolved.opacity))
    }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }

    // MARK: Contrast

    private static func linear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func encode(_ c: Double) -> Double {
        c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    /// WCAG 2.x relative luminance.
    var luminance: Double {
        0.2126 * Self.linear(r) + 0.7152 * Self.linear(g) + 0.0722 * Self.linear(b)
    }

    /// WCAG contrast ratio. Both colours are treated as opaque.
    func contrast(_ other: InlineRGB) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    // MARK: Mixing

    /// Alpha-composites this colour over `base`; the result is opaque.
    func over(_ base: InlineRGB) -> InlineRGB {
        let alpha = min(1, max(0, a))
        return InlineRGB(r: r * alpha + base.r * (1 - alpha), g: g * alpha + base.g * (1 - alpha),
                         b: b * alpha + base.b * (1 - alpha))
    }

    /// Component-wise lerp towards `other` (t = 0 is self, t = 1 is other); the result is opaque.
    func mixed(with other: InlineRGB, _ t: Double) -> InlineRGB {
        InlineRGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
    }

    // MARK: OKLCH

    private var oklab: (l: Double, a: Double, b: Double) {
        let lr = Self.linear(r), lg = Self.linear(g), lb = Self.linear(b)
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    /// Lightness 0...1, chroma, hue in degrees 0..<360.
    var oklch: (l: Double, c: Double, h: Double) {
        let lab = oklab
        let chroma = (lab.a * lab.a + lab.b * lab.b).squareRoot()
        var hue = atan2(lab.b, lab.a) * 180 / .pi
        if hue < 0 { hue += 360 }
        return (lab.l, chroma, hue)
    }

    /// Linear-light sRGB for an OKLCH colour (may lie outside 0...1).
    private static func linearRGB(l: Double, c: Double, h: Double) -> (Double, Double, Double) {
        let a = c * cos(h * .pi / 180), b = c * sin(h * .pi / 180)
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let l3 = l_ * l_ * l_, m3 = m_ * m_ * m_, s3 = s_ * s_ * s_
        return (4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
                -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
                -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3)
    }

    /// Builds an opaque sRGB colour; if it lies outside the gamut the chroma is reduced until it fits.
    init(oklchL l: Double, c: Double, h: Double) {
        let lightness = min(1, max(0, l))
        let eps = 1e-6
        func inGamut(_ rgb: (Double, Double, Double)) -> Bool {
            [rgb.0, rgb.1, rgb.2].allSatisfy { $0 >= -eps && $0 <= 1 + eps }
        }
        var chroma = max(0, c)
        if !inGamut(Self.linearRGB(l: lightness, c: chroma, h: h)) {
            var low = 0.0, high = chroma
            for _ in 0..<24 {
                let mid = (low + high) / 2
                if inGamut(Self.linearRGB(l: lightness, c: mid, h: h)) { low = mid } else { high = mid }
            }
            chroma = low
        }
        let rgb = Self.linearRGB(l: lightness, c: chroma, h: h)
        func clamp(_ v: Double) -> Double { Self.encode(min(1, max(0, v))) }
        self.init(r: clamp(rgb.0), g: clamp(rgb.1), b: clamp(rgb.2))
    }

    /// Returns self when it already reaches `target` against `bg`; otherwise keeps hue (and as much
    /// chroma as the gamut allows) and moves OKLCH lightness towards whichever of black or white
    /// contrasts more with `bg`.
    func adjusted(toContrast target: Double, against bg: InlineRGB) -> InlineRGB {
        if contrast(bg) >= target { return self }
        let black = InlineRGB(white: 0), white = InlineRGB(white: 1)
        let towardsBlack = black.contrast(bg) >= white.contrast(bg)
        let lch = oklch
        let direction = towardsBlack ? -0.01 : 0.01
        var lightness = lch.l
        while true {
            lightness += direction
            if lightness <= 0 || lightness >= 1 { break }
            let candidate = InlineRGB(oklchL: lightness, c: lch.c, h: lch.h)
            if candidate.contrast(bg) >= target { return candidate }
        }
        return towardsBlack ? black : white
    }
}

extension InlineRGB {
    /// Clamps OKLCH lightness into `lightness` and chroma to at most `maxChroma`, keeping the hue.
    func clampedOKLCH(lightness: ClosedRange<Double>, maxChroma: Double) -> InlineRGB {
        let lch = oklch
        return InlineRGB(oklchL: min(lightness.upperBound, max(lightness.lowerBound, lch.l)),
                         c: min(maxChroma, lch.c), h: lch.h)
    }
}

/// The fixed type scale for inline cards, in points.
public enum InlineCardType {
    static let steps: [CGFloat] = [12, 13, 15, 17, 20, 26, 34, 44]

    /// Nearest step by ratio; an exact tie goes to the larger step.
    static func snap(_ points: CGFloat) -> CGFloat {
        guard points > steps[0] else { return steps[0] }
        guard points < steps[steps.count - 1] else { return steps[steps.count - 1] }
        var best = steps[0], bestDistance = CGFloat.infinity
        for step in steps {
            let distance = abs(log(points / step))
            if distance < bestDistance || distance == bestDistance { best = step; bestDistance = distance }
        }
        return best
    }

    static func size(variant: String?) -> CGFloat {
        switch variant {
        case "h1": 26
        case "h2": 20
        case "h3": 17
        case "h4": 15
        case "h5": 13
        case "caption": 13
        default: 15
        }
    }

    static func isHeading(variant: String?) -> Bool {
        guard let variant else { return false }
        return ["h1", "h2", "h3", "h4", "h5"].contains(variant)
    }

    static let headingWeight: Font.Weight = InlineCardPolish.enabled ? .bold : .semibold

    static func weight(size: CGFloat, heading: Bool) -> Font.Weight {
        heading || size >= 20 ? headingWeight : .regular
    }

    /// Set this to the host app's body font name to use its typeface throughout card text.
    @MainActor public static var bodyFontName: String? = nil

    /// Callers have already applied the card's Dynamic Type scale.
    @MainActor static func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let bodyFontName {
            return .custom(bodyFontName, fixedSize: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }

    static let titleRange: ClosedRange<CGFloat> = 17...26
    static let titleDefault: CGFloat = InlineCardPolish.enabled ? 22 : 20
    static let valueDefault: CGFloat = 20
}

enum InlineCardSpace {
    static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24
}

enum InlineCardRadius {
    static let host: CGFloat = 22, section: CGFloat = 14, image: CGFloat = 12

    static func snap(_ r: CGFloat) -> CGFloat {
        switch r {
        case ..<4: 0
        case ..<10: 8
        case ..<14: 12
        case ..<24: 16
        default: 999
        }
    }
}

/// Every colour a card needs, resolved from the author's optional style values so text, accents
/// and button labels stay legible whatever the model picked. The model's JSON is never changed.
struct InlineCardPalette: Equatable, Sendable {
    var surface, ink, secondaryInk, accent, sectionFill, chipFill, buttonFill, buttonLabel, hairline: InlineRGB

    private struct Inputs: Equatable, Sendable {
        var text, accent, button, buttonText, border: InlineRGB?
        var fallbackAccent: InlineRGB
        let polished: Bool
        /// The fill of group, section and emphasis cards that have no background of their own.
        var tint: InlineRGB?
    }
    private var inputs: Inputs

    private static let lightInk = InlineRGB(hex: "1D1D1F")!
    private static let darkInk = InlineRGB(hex: "F5F5F7")!
    private static let white = InlineRGB(white: 1)

    private static let darkSurface = InlineRGB(hex: "1C1C1E")!

    /// Text that sits on the same side as its surface (light on light, dark on dark) is mirrored in OKLCH
    /// lightness into a readable band instead of being nudged; text already on the opposite side keeps the
    /// author's colour with the minimal contrast adjustment. Hue is kept and chroma is capped.
    static func polarized(_ colour: InlineRGB, on surface: InlineRGB, contrast target: Double) -> InlineRGB {
        let base = colour.over(surface)
        let onDark = surface.luminance < 0.5
        let lch = base.oklch
        let sameSide = onDark ? lch.l < 0.5 : lch.l >= 0.5
        guard sameSide else { return base.adjusted(toContrast: target, against: surface) }
        let mirrored = 1 - lch.l
        let l = onDark ? min(0.96, max(0.86, mirrored)) : min(0.32, max(0.18, mirrored))
        return InlineRGB(oklchL: l, c: min(lch.c, 0.06), h: lch.h).adjusted(toContrast: target, against: surface)
    }

    static func derive(_ style: InlineCardAppearance, dark: Bool, fallbackAccent: InlineRGB,
                       polished: Bool = InlineCardPolish.enabled) -> InlineCardPalette {
        let paper = InlineRGB(white: dark ? 0.15 : (polished ? 1 : 0.995))
        let root = style.rgb("background").map { $0.over(paper) }
        var inputs = Inputs(text: style.rgb("text"), accent: style.rgb("accent"),
                            button: polished ? nil : style.rgb("button"),
                            buttonText: polished ? nil : style.rgb("buttonText"),
                            border: polished ? nil : style.rgb("border"),
                            fallbackAccent: fallbackAccent, polished: polished)
        guard polished else { return resolve(surface: root ?? paper, inputs: inputs) }
        let useDark = dark || (root.map { $0.oklch.l < 0.5 } ?? false)
        inputs.tint = root.map { useDark ? $0.clampedOKLCH(lightness: 0...0.28, maxChroma: 0.03)
                                         : $0.clampedOKLCH(lightness: 0.95...1, maxChroma: 0.04) }
            ?? InlineRGB(hex: useDark ? "2C2C2E" : "F2F2F7")!
        return resolve(surface: useDark ? darkSurface : white, inputs: inputs)
    }

    var secondaryButtonInk: InlineRGB {
        guard inputs.button != nil else { return ink }
        return buttonFill.adjusted(toContrast: 4.5, against: surface.mixed(with: buttonFill, 0.12))
    }

    func on(surface: InlineRGB) -> InlineCardPalette {
        Self.resolve(surface: surface, inputs: inputs)
    }

    func node(_ style: InlineCardAppearance) -> InlineCardPalette {
        var next = inputs
        if let v = style.rgb("text") { next.text = v }
        if let v = style.rgb("accent") { next.accent = v }
        if let v = style.rgb("button") { next.button = v }
        if let v = style.rgb("buttonText") { next.buttonText = v }
        if let v = style.rgb("border") { next.border = v }
        let nextSurface = style.rgb("background").map { $0.over(surface) } ?? surface
        return Self.resolve(surface: nextSurface, inputs: next)
    }

    /// The node's "value" colour, lifted to 4.5:1 against the surface; falls back to the ink.
    func valueInk(_ style: InlineCardAppearance) -> InlineRGB {
        style.rgb("value").map { Self.readable($0, on: surface, contrast: 4.5, polished: inputs.polished) } ?? ink
    }

    private static func readable(_ colour: InlineRGB, on surface: InlineRGB,
                                 contrast: Double, polished: Bool) -> InlineRGB {
        polished ? polarized(colour, on: surface, contrast: contrast)
                 : colour.over(surface).adjusted(toContrast: contrast, against: surface)
    }

    private static func resolve(surface: InlineRGB, inputs: Inputs) -> InlineCardPalette {
        let neutral = lightInk.contrast(surface) >= darkInk.contrast(surface) ? lightInk : darkInk
        let ink = inputs.text.map { Self.readable($0, on: surface, contrast: 4.5, polished: inputs.polished) } ?? neutral

        var amount = 0.38
        var secondary = ink.mixed(with: surface, amount)
        while secondary.contrast(surface) < 3.0 && amount > 0 {
            amount = max(0, amount - 0.04)
            secondary = ink.mixed(with: surface, amount)
        }
        if inputs.polished && inputs.text == nil {
            let fixed = InlineRGB(hex: ink == lightInk ? "6E6E73" : "98989D")!
            if fixed.contrast(surface) >= 3.0 { secondary = fixed }
        }

        // The accent keeps the author's colour unless it fails 3:1; then the same polarity rule applies.
        let accentSource = (inputs.accent ?? inputs.fallbackAccent).over(surface)
        let accent = accentSource.contrast(surface) >= 3.0 ? accentSource : readable(accentSource, on: surface, contrast: 3.0, polished: inputs.polished)
        // Buttons are ink capsules unless a node sets its own button colour.
        let buttonFill = inputs.button?.over(surface) ?? (inputs.polished ? ink : accentSource)

        let buttonLabel: InlineRGB
        if let author = inputs.buttonText?.over(buttonFill), author.contrast(buttonFill) >= 4.5 {
            buttonLabel = author
        } else if white.contrast(buttonFill) >= 4.5 {
            buttonLabel = white
        } else {
            buttonLabel = white.contrast(buttonFill) >= lightInk.contrast(buttonFill) ? white : lightInk
        }

        // A group inside a group of the same tint would vanish; step it slightly instead.
        let sectionFill = inputs.tint.map { tint in
            let same = abs(tint.r - surface.r) + abs(tint.g - surface.g) + abs(tint.b - surface.b) < 0.02
            return same ? surface.mixed(with: ink, 0.04) : tint
        } ?? surface.mixed(with: ink, 0.05)
        let light = surface.luminance >= 0.5
        let chipFill = inputs.polished ? InlineRGB(hex: light ? "EFEFF4" : "2C2C2E")! : surface.mixed(with: ink, 0.08)
        let hairline = inputs.border.map { $0.over(surface) } ?? (inputs.polished
            ? InlineRGB(hex: light ? "E5E5EA" : "38383A")! : surface.mixed(with: ink, 0.10))

        return InlineCardPalette(
            surface: surface, ink: ink, secondaryInk: secondary, accent: accent,
            sectionFill: sectionFill, chipFill: chipFill,
            buttonFill: buttonFill, buttonLabel: buttonLabel,
            hairline: hairline,
            inputs: inputs)
    }
}

extension EnvironmentValues {
    @Entry var inlineCardPalette: InlineCardPalette =
        .derive(InlineCardAppearance(), dark: false, fallbackAccent: InlineRGB(hex: "647856")!)
}
