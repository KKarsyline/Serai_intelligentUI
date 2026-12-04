import SwiftUI
import XCTest
@testable import MiaoChat

final class InlineCardTokensTests: XCTestCase {
    private func hex(_ s: String) -> InlineRGB { InlineRGB(hex: s)! }

    private func style(_ fields: [String: String]) -> InlineCardAppearance {
        InlineCardAppearance(.object(fields.mapValues { .string($0) }))
    }

    private let accent = InlineRGB(hex: "647856")!

    func testTypeSnap() {
        let expected: [(CGFloat, CGFloat)] = [(13, 13), (17, 17), (18, 17), (21, 20), (36, 34), (9, 12), (60, 44), (14, 15), (12, 12), (44, 44)]
        for (input, output) in expected { XCTAssertEqual(InlineCardType.snap(input), output, "snap(\(input))") }
    }

    func testVariantSizesAndWeights() {
        XCTAssertEqual(InlineCardType.size(variant: "h1"), 26)
        XCTAssertEqual(InlineCardType.size(variant: "h2"), 20)
        XCTAssertEqual(InlineCardType.size(variant: "h3"), 17)
        XCTAssertEqual(InlineCardType.size(variant: "h4"), 15)
        XCTAssertEqual(InlineCardType.size(variant: "h5"), 13)
        XCTAssertEqual(InlineCardType.size(variant: "caption"), 13)
        XCTAssertEqual(InlineCardType.size(variant: nil), 15)
        XCTAssertEqual(InlineCardType.size(variant: "body"), 15)
        XCTAssertTrue(InlineCardType.isHeading(variant: "h3"))
        XCTAssertFalse(InlineCardType.isHeading(variant: "caption"))
        XCTAssertEqual(InlineCardType.weight(size: 15, heading: true), InlineCardPolish.enabled ? .bold : .semibold)
        XCTAssertEqual(InlineCardType.weight(size: 20, heading: false), InlineCardPolish.enabled ? .bold : .semibold)
        XCTAssertEqual(InlineCardType.titleDefault, InlineCardPolish.enabled ? 22 : 20)
        XCTAssertEqual(InlineCardType.weight(size: 17, heading: false), .regular)
    }

    func testRadiusBuckets() {
        let expected: [(CGFloat, CGFloat)] = [(0, 0), (3, 0), (4, 8), (9, 8), (10, 12), (13, 12), (14, 16), (23, 16), (24, 999), (100, 999)]
        for (input, output) in expected { XCTAssertEqual(InlineCardRadius.snap(input), output, "radius \(input)") }
    }

    func testHexParsingMatchesAppearance() {
        XCTAssertEqual(InlineRGB(hex: "#FFF"), InlineRGB(r: 1, g: 1, b: 1, a: 1))
        XCTAssertEqual(InlineRGB(hex: "000000")?.a, 1)
        XCTAssertEqual(InlineRGB(hex: "#FF000080")?.a ?? 0, 128.0 / 255, accuracy: 1e-9)
        XCTAssertNil(InlineRGB(hex: "#12"))
        XCTAssertNil(InlineRGB(hex: "#GGGGGG"))
        XCTAssertEqual(InlineCardAppearance(.object(["text": .string("#243F3C")])).rgb("text"), hex("243F3C"))
        XCTAssertNil(InlineCardAppearance(.object(["text": .string("nope")])).rgb("text"))
        XCTAssertNil(InlineCardAppearance().rgb("text"))
    }

    func testContrastAndMixing() {
        XCTAssertEqual(InlineRGB(white: 0).contrast(InlineRGB(white: 1)), 21, accuracy: 0.01)
        XCTAssertEqual(InlineRGB(white: 1).contrast(InlineRGB(white: 1)), 1, accuracy: 1e-9)
        let half = InlineRGB(r: 1, g: 0, b: 0, a: 0.5).over(InlineRGB(white: 1))
        XCTAssertEqual(half, InlineRGB(r: 1, g: 0.5, b: 0.5, a: 1))
        XCTAssertEqual(InlineRGB(white: 0).mixed(with: InlineRGB(white: 1), 0.25), InlineRGB(white: 0.25))
    }

    func testOKLCHRoundTrip() {
        for value in ["243F3C", "376D63", "F8F4E9", "884D34", "5852A0"] {
            let color = hex(value)
            let lch = color.oklch
            let back = InlineRGB(oklchL: lch.l, c: lch.c, h: lch.h)
            XCTAssertEqual(back.r, color.r, accuracy: 0.003)
            XCTAssertEqual(back.g, color.g, accuracy: 0.003)
            XCTAssertEqual(back.b, color.b, accuracy: 0.003)
        }
        let wild = InlineRGB(oklchL: 0.5, c: 0.5, h: 140)
        for channel in [wild.r, wild.g, wild.b] { XCTAssertTrue((0...1).contains(channel)) }
        XCTAssertEqual(InlineRGB(oklchL: 1, c: 0.2, h: 30).contrast(InlineRGB(white: 1)), 1, accuracy: 0.01)
    }

    func testWindowsillPalette() {
        let author = style(["background": "#F8F4E9", "text": "#243F3C", "accent": "#376D63", "button": "#335E57", "buttonText": "#FFF9ED"])
        let palette = InlineCardPalette.derive(author, dark: false, fallbackAccent: accent, polished: true)
        // Surface is neutral white, never the author's tint.
        XCTAssertEqual(palette.surface, InlineRGB(white: 1))
        // Root text is the author's own colour; root button colours are ignored, so the button is an ink capsule.
        XCTAssertEqual(palette.ink, hex("243F3C"))
        XCTAssertEqual(palette.buttonFill, palette.ink)
        XCTAssertEqual(palette.buttonLabel, InlineRGB(white: 1))
        XCTAssertEqual(palette.accent, hex("376D63"))
        XCTAssertGreaterThanOrEqual(palette.ink.contrast(palette.surface), 4.5)
        XCTAssertGreaterThanOrEqual(palette.secondaryInk.contrast(palette.surface), 3.0)
        XCTAssertGreaterThanOrEqual(palette.accent.contrast(palette.surface), 3.0)
        XCTAssertGreaterThanOrEqual(palette.buttonLabel.contrast(palette.buttonFill), 4.5)
        // Secondary ink is derived from the author's ink, so it stays tinted rather than #6E6E73.
        XCTAssertNotEqual(palette.secondaryInk, hex("6E6E73"))
        XCTAssertEqual(palette.hairline, hex("E5E5EA"))
    }

    func testUnpolishedPaletteHonorsTheAuthorAndPropagatesToNestedSurfaces() {
        let author = style(["background": "#F8F4E9", "text": "#1D1D1F", "button": "#335E57",
                            "buttonText": "#FFF9ED", "border": "#AB8899", "accent": "#376D63"])
        let p = InlineCardPalette.derive(author, dark: false, fallbackAccent: accent, polished: false)
        XCTAssertEqual(p.surface, hex("F8F4E9"))
        XCTAssertEqual(p.buttonFill, hex("335E57"))
        XCTAssertEqual(p.buttonLabel, hex("FFF9ED"))
        XCTAssertEqual(p.hairline, hex("AB8899"))
        XCTAssertEqual(p.sectionFill, p.surface.mixed(with: p.ink, 0.05))
        XCTAssertEqual(p.chipFill, p.surface.mixed(with: p.ink, 0.08))
        let nested = p.node(style(["background": "#151515", "button": "#999999", "text": "#232325"]))
        XCTAssertEqual(nested.buttonFill, hex("999999"))
        XCTAssertEqual(nested.ink, hex("232325").adjusted(toContrast: 4.5, against: nested.surface))
        let light = nested.on(surface: InlineRGB(white: 1))
        XCTAssertEqual(light.valueInk(style(["value": "#EEEEEE"])),
                       hex("EEEEEE").adjusted(toContrast: 4.5, against: light.surface))
        for dark in [false, true] {
            let plain = InlineCardPalette.derive(InlineCardAppearance(), dark: dark, fallbackAccent: accent, polished: false)
            XCTAssertEqual(plain.surface, InlineRGB(white: dark ? 0.15 : 0.995))
            XCTAssertEqual(plain.buttonFill, accent)
            XCTAssertEqual(plain.hairline, plain.surface.mixed(with: plain.ink, 0.10))
        }
    }

    func testLowContrastTextKeepsHue() {
        // Text on the opposite side of its surface keeps the author's hue; only lightness is adjusted.
        let author = style(["background": "#1E4A4C", "text": "#5E7273"])
        let palette = InlineCardPalette.derive(author, dark: false, fallbackAccent: accent, polished: true)
        XCTAssertEqual(palette.surface, hex("1C1C1E"))
        XCTAssertGreaterThanOrEqual(palette.ink.contrast(palette.surface), 4.5)
        let original = hex("5E7273").oklch.h, adjusted = palette.ink.oklch.h
        var difference = abs(original - adjusted)
        difference = min(difference, 360 - difference)
        XCTAssertLessThan(difference, 10)
        XCTAssertGreaterThanOrEqual(palette.secondaryInk.contrast(palette.surface), 3.0)
    }

    func testLightTextIsLiftedOnDarkSurface() {
        let author = style(["text": "#3A3A4A"])
        let palette = InlineCardPalette.derive(author, dark: true, fallbackAccent: accent, polished: true)
        XCTAssertEqual(palette.surface, hex("1C1C1E"))
        XCTAssertGreaterThanOrEqual(palette.ink.contrast(palette.surface), 4.5)
        // Dark-green author text on a dark surface must not flip the hairline or chip to the light-mode values.
        let green = InlineCardPalette.derive(style(["text": "#243F3C"]), dark: true, fallbackAccent: accent, polished: true)
        XCTAssertEqual(green.hairline, hex("38383A"))
        XCTAssertEqual(green.chipFill, hex("2C2C2E"))
    }

    func testNodeButtonColoursAreHonouredAndLabelStaysReadable() {
        let palette = InlineCardPalette.derive(InlineCardAppearance(), dark: false, fallbackAccent: accent, polished: true)
        let node = palette.node(style(["button": "#E8E0F0", "buttonText": "#FFFFFF"]))
        XCTAssertEqual(node.buttonFill, hex("E8E0F0"))
        XCTAssertGreaterThanOrEqual(node.buttonLabel.contrast(node.buttonFill), 4.5)
        XCTAssertLessThan(node.buttonLabel.luminance, 0.2)
    }

    func testNoAuthorColors() {
        let light = InlineCardPalette.derive(InlineCardAppearance(), dark: false, fallbackAccent: accent, polished: true)
        XCTAssertEqual(light.ink, hex("1D1D1F"))
        XCTAssertEqual(light.secondaryInk, hex("6E6E73"))
        XCTAssertEqual(light.surface, InlineRGB(white: 1))
        XCTAssertEqual(light.sectionFill, hex("F2F2F7"))
        XCTAssertEqual(light.buttonFill, hex("1D1D1F"))
        XCTAssertEqual(light.buttonLabel, InlineRGB(white: 1))
        XCTAssertEqual(light.chipFill, hex("EFEFF4"))
        XCTAssertEqual(light.hairline, hex("E5E5EA"))
        let dark = InlineCardPalette.derive(InlineCardAppearance(), dark: true, fallbackAccent: accent, polished: true)
        XCTAssertEqual(dark.ink, hex("F5F5F7"))
        XCTAssertEqual(dark.secondaryInk, hex("98989D"))
        XCTAssertEqual(dark.surface, hex("1C1C1E"))
        XCTAssertEqual(dark.sectionFill, hex("2C2C2E"))
        XCTAssertEqual(dark.buttonFill, hex("F5F5F7"))
        XCTAssertEqual(dark.hairline, hex("38383A"))
        for palette in [light, dark] {
            XCTAssertGreaterThanOrEqual(palette.secondaryInk.contrast(palette.surface), 3.0)
            XCTAssertGreaterThanOrEqual(palette.accent.contrast(palette.surface), 3.0)
            XCTAssertGreaterThanOrEqual(palette.buttonLabel.contrast(palette.buttonFill), 4.5)
        }
    }

    func testAccentIsUntouchedWhenItAlreadyContrasts() {
        let light = InlineCardPalette.derive(style(["accent": "#C2185B"]), dark: false, fallbackAccent: accent, polished: true)
        XCTAssertEqual(light.accent, hex("C2185B"))
        let dark = InlineCardPalette.derive(style(["accent": "#FF7AA8"]), dark: true, fallbackAccent: accent, polished: true)
        XCTAssertEqual(dark.accent, hex("FF7AA8"))
    }

    func testRootBackgroundOnlyTintsGroupFills() {
        let light = InlineCardPalette.derive(style(["background": "#F8F4E9"]), dark: false, fallbackAccent: accent, polished: true)
        XCTAssertEqual(light.surface, InlineRGB(white: 1))
        let lch = light.sectionFill.oklch
        XCTAssertGreaterThanOrEqual(lch.l, 0.949)
        XCTAssertLessThanOrEqual(lch.c, 0.041)
        // A saturated, mid-tone background is clamped to a pale tint.
        let strong = InlineCardPalette.derive(style(["background": "#2E7D32"]), dark: false, fallbackAccent: accent, polished: true)
        XCTAssertGreaterThanOrEqual(strong.sectionFill.oklch.l, 0.949)
        XCTAssertLessThanOrEqual(strong.sectionFill.oklch.c, 0.041)
        let dark = InlineCardPalette.derive(style(["background": "#F8F4E9"]), dark: true, fallbackAccent: accent, polished: true)
        XCTAssertEqual(dark.surface, hex("1C1C1E"))
        XCTAssertLessThanOrEqual(dark.sectionFill.oklch.l, 0.281)
        XCTAssertLessThanOrEqual(dark.sectionFill.oklch.c, 0.031)
    }

    func testRootBorderIsIgnoredButNodeBorderIsHonoured() {
        let palette = InlineCardPalette.derive(style(["border": "#FF0000"]), dark: false, fallbackAccent: accent, polished: true)
        XCTAssertEqual(palette.hairline, hex("E5E5EA"))
        XCTAssertEqual(palette.node(style(["border": "#00AA00"])).hairline, hex("00AA00"))
    }

    func testNodeOverrideReResolvesAgainstNestedSurface() {
        let root = style(["background": "#F7F5FF", "text": "#25234A", "accent": "#5852A0"])
        let palette = InlineCardPalette.derive(root, dark: false, fallbackAccent: accent, polished: true)
        let nested = palette.node(InlineCardAppearance(.object(["background": .string("#EAE6FF")])))
        XCTAssertEqual(nested.surface, hex("EAE6FF"))
        XCTAssertEqual(nested.ink.contrast(nested.surface) >= 4.5, true)
        XCTAssertEqual(nested.ink, hex("25234A"))
        let dark = palette.node(InlineCardAppearance(.object(["background": .string("#101020"), "text": .string("#202030")])))
        XCTAssertGreaterThanOrEqual(dark.ink.contrast(dark.surface), 4.5)
        XCTAssertGreaterThanOrEqual(dark.secondaryInk.contrast(dark.surface), 3.0)
        let moved = palette.on(surface: hex("101020"))
        XCTAssertGreaterThanOrEqual(moved.ink.contrast(moved.surface), 4.5)
    }

    func testValueInk() {
        let palette = InlineCardPalette.derive(style(["background": "#FFFFFF"]), dark: false, fallbackAccent: accent, polished: true)
        XCTAssertEqual(palette.valueInk(InlineCardAppearance()), palette.ink)
        let pale = palette.valueInk(style(["value": "#CCCCCC"]))
        XCTAssertGreaterThanOrEqual(pale.contrast(palette.surface), 4.5)
    }

    private func hueDistance(_ a: InlineRGB, _ b: InlineRGB) -> Double {
        let d = abs(a.oklch.h - b.oklch.h)
        return min(d, 360 - d)
    }

    func testDarkDesignedCardStaysDarkInLightMode() {
        // birthday
        let author = style(["background": "#25253E", "text": "#FFF2DF", "accent": "#FFE0A5"])
        let palette = InlineCardPalette.derive(author, dark: false, fallbackAccent: accent, polished: true)
        XCTAssertEqual(palette.surface, hex("1C1C1E"))
        XCTAssertGreaterThanOrEqual(palette.ink.contrast(palette.surface), 4.5)
        XCTAssertLessThan(hueDistance(palette.ink, hex("FFF2DF")), 10)
        XCTAssertGreaterThan(palette.ink.oklch.l, 0.9)
        XCTAssertEqual(palette.hairline, hex("38383A"))
        XCTAssertEqual(palette.chipFill, hex("2C2C2E"))
        XCTAssertLessThanOrEqual(palette.sectionFill.oklch.l, 0.281)
        XCTAssertEqual(palette.buttonFill, palette.ink)
        XCTAssertGreaterThanOrEqual(palette.buttonLabel.contrast(palette.buttonFill), 4.5)
        // A node title colour on the dark surface is honoured.
        let title = palette.node(style(["text": "#FFE0A5"]))
        XCTAssertLessThan(hueDistance(title.ink, hex("FFE0A5")), 10)
        XCTAssertGreaterThanOrEqual(title.ink.contrast(title.surface), 4.5)
    }

    func testTidepoolLikeDarkCardKeepsItsText() {
        let author = style(["background": "#1F4A4C", "text": "#EAF2EF", "accent": "#8FC7BF", "button": "#2E6664", "buttonText": "#F4FBF8"])
        let palette = InlineCardPalette.derive(author, dark: false, fallbackAccent: accent, polished: true)
        XCTAssertEqual(palette.surface, hex("1C1C1E"))
        XCTAssertEqual(palette.ink, hex("EAF2EF"))
        XCTAssertEqual(palette.accent, hex("8FC7BF"))
        XCTAssertEqual(palette.buttonFill, palette.ink)
    }

    func testDarkTextOnDarkSurfaceIsMirroredLight() {
        // astra: dark green text in dark mode
        let palette = InlineCardPalette.derive(style(["background": "#F6F5F0", "text": "#243F3C"]), dark: true, fallbackAccent: accent, polished: true)
        XCTAssertEqual(palette.surface, hex("1C1C1E"))
        XCTAssertGreaterThanOrEqual(palette.ink.oklch.l, 0.859)
        XCTAssertLessThanOrEqual(palette.ink.oklch.l, 0.961)
        XCTAssertLessThan(hueDistance(palette.ink, hex("243F3C")), 15)
        XCTAssertLessThanOrEqual(palette.ink.oklch.c, 0.0601)
        XCTAssertGreaterThanOrEqual(palette.ink.contrast(palette.surface), 4.5)
        XCTAssertGreaterThanOrEqual(palette.secondaryInk.contrast(palette.surface), 3.0)
    }

    func testLightTextOnLightSurfaceIsMirroredDark() {
        let palette = InlineCardPalette.derive(style(["text": "#EDE6D0"]), dark: false, fallbackAccent: accent, polished: true)
        XCTAssertEqual(palette.surface, InlineRGB(white: 1))
        XCTAssertLessThanOrEqual(palette.ink.oklch.l, 0.321)
        XCTAssertGreaterThanOrEqual(palette.ink.contrast(palette.surface), 4.5)
        let value = palette.valueInk(style(["value": "#FFE0A5"]))
        XCTAssertLessThanOrEqual(value.oklch.l, 0.321)
        XCTAssertGreaterThanOrEqual(value.contrast(palette.surface), 4.5)
    }

    func testLightCardInLightModeIsUnchangedByPolarity() {
        let palette = InlineCardPalette.derive(style(["background": "#F8F4E9", "text": "#243F3C", "accent": "#376D63"]), dark: false, fallbackAccent: accent, polished: true)
        XCTAssertEqual(palette.surface, InlineRGB(white: 1))
        XCTAssertEqual(palette.ink, hex("243F3C"))
        XCTAssertEqual(palette.accent, hex("376D63"))
        XCTAssertEqual(palette.hairline, hex("E5E5EA"))
    }
}
