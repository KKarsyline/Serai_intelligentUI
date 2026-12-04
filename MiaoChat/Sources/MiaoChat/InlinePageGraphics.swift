import A2UICore
import A2UISwiftUI
import BasicCatalogSwiftUI
import SwiftUI
#if canImport(Charts)
import Charts
#endif

@MainActor private extension Node {
    var inlinePageAlignment: Alignment {
        switch string(for: "align") {
        case "topLeading": .topLeading
        case "top": .top
        case "topTrailing": .topTrailing
        case "leading": .leading
        case "center", nil: .center
        case "trailing": .trailing
        case "bottomLeading": .bottomLeading
        case "bottom": .bottom
        case "bottomTrailing": .bottomTrailing
        default: .center
        }
    }

}
extension EnvironmentValues {
    @Entry var inlinePageImageFillsFrame = false
    @Entry var inlinePageHostInset = true
}

/// Sizes its only child to its own content, capped at the offered width, so a full-width container
/// (such as a Card) used as an overlay layer hugs its content instead of becoming a banner.
private struct InlinePageHugLayout: Layout {
    private func fitted(_ subview: LayoutSubview, _ proposal: ProposedViewSize) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified)
        var width = ideal.width.isFinite ? max(0, ideal.width) : 0
        if let offered = proposal.width, offered.isFinite { width = min(width, max(0, offered)) }
        let height = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        return CGSize(width: width, height: height.isFinite ? max(0, height) : 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        return fitted(subview, proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = fitted(subview, ProposedViewSize(width: bounds.width, height: nil))
        subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size))
    }
}

/// Series colours for pie, donut and single-hue charts, derived from the card's accent unless the
/// author listed their own. Pure and free of SwiftUI so it can be tested directly.
enum InlineChartColors {
    nonisolated static func series(count: Int, base: InlineRGB, authored: [InlineRGB], surface: InlineRGB) -> [InlineRGB] {
        guard count > 0 else { return [] }
        var result = authored.prefix(count).map { $0.over(surface) }
        let remaining = count - result.count
        guard remaining > 0 else { return result }
        let light = surface.luminance >= 0.5
        let lch = base.over(surface).oklch
        let start = light ? min(0.68, max(0.40, lch.l)) : min(0.85, max(0.62, lch.l))
        let end = light ? 0.90 : 0.42
        let chroma = min(lch.c, 0.16)
        // After authored colours the ramp skips its first step, which would repeat the base.
        let skip = result.isEmpty ? 0 : 1
        let steps = remaining + skip
        for i in skip..<steps {
            let t = steps > 1 ? Double(i) / Double(steps - 1) : 0
            result.append(InlineRGB(oklchL: start + (end - start) * t, c: chroma * (1 - 0.5 * t), h: lch.h))
        }
        return result
    }
}

/// Places one authored child over another using a nine-point anchor.
struct InlinePageOverlay: View {
    let node: Node

    var body: some View {
        ZStack(alignment: node.inlinePageAlignment) {
            if let base = node.child(for: "base") { ComponentNodeView(node: base) }
            if let layer = node.child(for: "layer") {
                InlinePageHugLayout {
                    ComponentNodeView(node: layer)
                        .environment(\.inlinePageImageFillsFrame, false)
                }
                .padding(InlineCardSpace.s)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Native Swift Charts view. Rows are label/value pairs; a rows binding is resolved by Node.
struct InlinePageChart: View {
    struct Datum: Identifiable {
        let index: Int
        let label: String
        let value: Double
        var id: Int { index }
    }

    let node: Node
    @Environment(\.inlineCardPalette) private var palette
    @Environment(\.inlineCardAppearance) private var appearance
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.inlineCardTypeScale) private var typeScale

    private var kind: String { node.string(for: "kind") ?? "bar" }
    private var data: [Datum] {
        guard let rows = node.jsonValue(for: "data")?.arrayValue else { return [] }
        return rows.enumerated().compactMap { index, row in
            guard let fields = row.arrayValue, fields.count >= 2,
                  let label = fields[0].stringValue,
                  let value = fields[1].doubleValue, value.isFinite else { return nil }
            return Datum(index: index, label: label, value: value)
        }
    }

    @State private var chartWidth: CGFloat = 0
    /// Line height of the caption labels drawn above horizontal bars; grows with Dynamic Type.
    @ScaledMetric(relativeTo: .caption) private var captionLine: CGFloat = 16

    // Horizontal bars: label line, label-to-bar spacing, bar, and the gap before the next row's label.
    private var barRow: (label: CGFloat, spacing: CGFloat, bar: CGFloat, gap: CGFloat) {
        let extra: CGFloat = dynamicTypeSize.isAccessibilitySize ? 1.15 : 1
        return (max(captionLine, 16 * typeScale), 4, 16 * typeScale * extra, 16 * typeScale * extra)
    }

    var body: some View {
        #if canImport(Charts)
        let values = data
        let style = appearance.node(node.id)
        let own = palette.node(style)
        let authored = style.rgbList("colors")
        let accent = (authored.first ?? own.accent).color
        Group {
            if kind == "pie" || kind == "donut" {
                if values.contains(where: { $0.value < 0 }) || values.allSatisfy({ $0.value == 0 }) {
                    valueList(values)
                } else {
                    let labels = values.map(\.label).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                    // Extra slices continue from the author's own colours unless the node names its own accent.
                    let base = style.rgb("accent") != nil ? own.accent : (authored.first ?? own.accent)
                    let colors = InlineChartColors.series(count: labels.count, base: base, authored: authored, surface: palette.surface)
                    VStack(alignment: .leading, spacing: InlineCardSpace.m) {
                        Chart(values) { datum in
                            SectorMark(angle: .value("数值", datum.value), innerRadius: .ratio(kind == "donut" ? 0.58 : 0), angularInset: 1.5)
                                .cornerRadius(3)
                                .foregroundStyle(by: .value("项目", datum.label))
                                .accessibilityLabel(datum.label)
                                .accessibilityValue(datum.value.formatted())
                        }
                        .chartForegroundStyleScale(domain: labels, range: colors.map(\.color))
                        // Charts lays out its own legend with system font widths; the card font is wider, so a row could run past the card edge.
                        .chartLegend(.hidden)
                        .frame(height: dynamicTypeSize.isAccessibilitySize ? 236 : 176)
                        .accessibilityElement(children: .contain)
                        InlineFlowLayout(spacing: InlineCardSpace.xs) {
                            ForEach(Array(zip(labels, colors)), id: \.0) { label, color in
                                HStack(spacing: 6 * typeScale) {
                                    Circle().fill(color.color).frame(width: 8 * typeScale, height: 8 * typeScale)
                                    Text(label).font(.caption).foregroundStyle(palette.secondaryInk.color)
                                }
                                .padding(.trailing, InlineCardSpace.m)
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
            } else if ["line", "point", "scatter", "area", "column"].contains(kind) {
                Chart(values) { datum in
                    switch kind {
                    case "column":
                        BarMark(x: .value("序号", String(datum.index)), y: .value("数值", datum.value))
                            .accessibilityLabel(datum.label).accessibilityValue(datum.value.formatted())
                    case "area":
                        AreaMark(x: .value("序号", datum.index), y: .value("数值", datum.value))
                            .foregroundStyle(accent.opacity(0.32))
                            .accessibilityLabel(datum.label).accessibilityValue(datum.value.formatted())
                        LineMark(x: .value("序号", datum.index), y: .value("数值", datum.value))
                    default:
                        if kind == "line" {
                            LineMark(x: .value("序号", datum.index), y: .value("数值", datum.value))
                        }
                        PointMark(x: .value("序号", datum.index), y: .value("数值", datum.value))
                            .accessibilityLabel(datum.label).accessibilityValue(datum.value.formatted())
                    }
                }
                .foregroundStyle(accent)
                // Numeric index scales end exactly on the first and last point; pad so their labels are not dropped.
                .chartXScale(range: .plotDimension(startPadding: kind == "column" ? 0 : 14, endPadding: kind == "column" ? 0 : 14))
                .chartXAxis { labels(values) }
                .chartYAxis { AxisMarks(position: .leading) }
                .frame(height: dynamicTypeSize.isAccessibilitySize ? 220 : 160)
                .accessibilityElement(children: .contain)
            } else if kind == "bar" {
                let row = barRow
                let band = row.label + row.spacing + row.bar + row.gap
                let axisHeight = 28 * typeScale
                Chart {
                    RuleMark(x: .value("零", 0)).foregroundStyle(palette.hairline.color)
                    ForEach(values) { datum in
                        BarMark(x: .value("数值", datum.value), y: .value("序号", String(datum.index)), height: .fixed(row.bar))
                            .foregroundStyle(accent)
                            .annotation(position: .top, alignment: .leading, spacing: row.spacing,
                                        overflowResolution: .init(x: .disabled, y: .disabled)) {
                                Text(datum.label)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk.color)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: chartWidth > 0 ? chartWidth : nil, alignment: .leading)
                            }
                            .accessibilityLabel(datum.label)
                            .accessibilityValue(datum.value.formatted())
                    }
                }
                .chartYScale(domain: values.map { String($0.index) })
                .chartXAxis {
                    AxisMarks { axis in
                        AxisGridLine()
                        AxisTick()
                        // The end ticks sit on the plot edges; anchor their labels inward so iOS does not drop the last one.
                        AxisValueLabel(anchor: axis.index == 0 ? .topLeading : axis.index == axis.count - 1 ? .topTrailing : .top)
                    }
                }
                .chartYAxis(.hidden)
                .chartPlotStyle { $0.padding(.top, max(0, row.label + row.spacing - (band - row.bar) / 2)) }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
                .frame(height: max(100, CGFloat(values.count) * band + max(0, row.label + row.spacing - (band - row.bar) / 2) + axisHeight))
                .accessibilityElement(children: .contain)
            } else {
                valueList(values)
            }
        }
        // Axis labels, grid and legend follow the card surface, so an author's dark card in light mode stays legible.
        .environment(\.colorScheme, palette.surface.luminance < 0.5 ? .dark : .light)
        #else
        valueList(data)
        #endif
    }

    private func valueList(_ values: [Datum]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(values) { datum in
                HStack { Text(datum.label); Spacer(); Text(datum.value, format: .number) }
                    .accessibilityElement(children: .combine)
            }
        }
        .accessibilityElement(children: .contain)
    }

    #if canImport(Charts)
    private func labeledIndices(_ values: [Datum]) -> [Int] {
        let limit = dynamicTypeSize.isAccessibilitySize ? 3 : 7
        guard values.count > limit else { return values.map(\.index) }
        // Evenly spaced labels read better than forcing the last one in at an uneven gap.
        let step = (values.count + limit - 1) / limit
        return stride(from: 0, to: values.count, by: step).map { values[$0].index }
    }

    @AxisContentBuilder private func labels(_ values: [Datum]) -> some AxisContent {
        if kind == "column" {
            AxisMarks(values: labeledIndices(values).map(String.init)) { axis in
                if let key = axis.as(String.self), let index = Int(key), let datum = values.first(where: { $0.index == index }) {
                    // The first column sits half a band from the edge; automatic resolution cuts a wider label to "…".
                    // labeledIndices already spaces the labels, so they keep their full width.
                    AxisValueLabel(collisionResolution: .disabled) { Text(datum.label) }
                }
            }
        } else {
            AxisMarks(values: labeledIndices(values)) { axis in
                if let index = axis.as(Int.self), let datum = values.first(where: { $0.index == index }) {
                    // iOS otherwise starts a numeric-axis label at its tick, half a step to the right.
                    AxisValueLabel(anchor: .top) { Text(datum.label) }
                }
            }
        }
    }
    #endif
}

/// Ratio-aware native frame; child measurement and placement use the same offered width.
private struct InlinePageAspectLayout: Layout {
    let ratio: CGFloat?
    let pureMedia: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let proposed = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil }
        let width = proposed ?? max(0, child.sizeThatFits(.unspecified).width)
        let minimum = ratio.flatMap { (width / $0).isFinite ? width / $0 : nil }
        if pureMedia, let minimum { return CGSize(width: width, height: minimum) }
        let measured = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: max(measured.height, minimum ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

struct InlinePageFrame: View {
    let node: Node
    @EnvironmentObject private var runtime: CardRuntime

    @Environment(\.inlinePageHostInset) private var hostInset

    private var ratio: CGFloat? {
        if let number = node.double(for: "aspect"), number.isFinite, number > 0 { return CGFloat(number) }
        let raw = node.string(for: "aspect")
        guard let raw else { return nil }
        let pieces = raw.split(whereSeparator: { $0 == ":" || $0 == "/" })
        let value: Double?
        if pieces.count == 2, let w = Double(pieces[0]), let h = Double(pieces[1]), h != 0 { value = w / h }
        else { value = Double(raw) }
        guard let value, value.isFinite, value > 0 else { return nil }
        return CGFloat(value)
    }

    var body: some View {
        Group {
            if let child = node.child(for: "child") {
                InlinePageAspectLayout(ratio: ratio, pureMedia: ["Image", "Video"].contains(child.type)) {
                    ComponentNodeView(node: child)
                        .environment(\.inlinePageImageFillsFrame, (child.type == "Image" || child.type == "Overlay") && ratio != nil)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: node.inlinePageAlignment)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: node.inlinePageAlignment)
        .clipped()
        .padding(.horizontal, hostInset && runtime.layout.fullBleedFrames.contains(node.id) && node.string(for: "edge") == "full" ? -runtime.layout.pageBleedInset : 0)
        .padding(.top, hostInset && runtime.layout.topBleedFrame == node.id ? -runtime.layout.pageBleedInset : 0)
        .padding(.bottom, hostInset && runtime.layout.bottomBleedFrame == node.id ? -runtime.layout.pageBleedInset : 0)
        .accessibilityElement(children: .contain)
    }
}

/// SF Symbols are checked against the running OS. Older Material names retain
/// the mappings used by A2UI's BasicCatalogSwiftUI/A2UIIcon.
struct InlinePageIcon: View {
    let node: Node
    @Environment(\.inlineCardPalette) private var palette
    @Environment(\.inlineCardAppearance) private var appearance
    @ScaledMetric(relativeTo: .body) private var glyphSize: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var boxSize: CGFloat = 24

    private static let aliases: [String: String] = [
        "accountcircle": "person.crop.circle",
        "add": "plus",
        "arrowback": "arrow.backward",
        "arrowdown": "arrow.down",
        "arrowdownward": "arrow.down",
        "arrowforward": "arrow.forward",
        "arrowup": "arrow.up",
        "arrowupward": "arrow.up",
        "attachfile": "paperclip",
        "bluetooth": "antenna.radiowaves.left.and.right",
        "calendartoday": "calendar",
        "call": "phone",
        "camera": "camera",
        "check": "checkmark",
        "close": "xmark",
        "cloud": "cloud",
        "darkmode": "moon.fill",
        "database": "externaldrive",
        "delete": "trash",
        "directionsrun": "figure.run",
        "download": "arrow.down.to.line",
        "edit": "pencil",
        "error": "exclamationmark.circle",
        "event": "calendar.badge.clock",
        "fastforward": "forward.fill",
        "favorite": "heart.fill",
        "favoriteoff": "heart",
        "folder": "folder",
        "help": "questionmark.circle",
        "home": "house",
        "info": "info.circle",
        "lightmode": "sun.max.fill",
        "locationon": "mappin.and.ellipse",
        "lock": "lock",
        "lockopen": "lock.open",
        "mail": "envelope",
        "menu": "line.3.horizontal",
        "morehoriz": "ellipsis",
        "morevert": "ellipsis",
        "motionphotoson": "livephoto",
        "notifications": "bell",
        "notificationsoff": "bell.slash",
        "palette": "paintpalette",
        "pause": "pause.fill",
        "payment": "creditcard",
        "person": "person",
        "phone": "phone",
        "photo": "photo",
        "play": "play.fill",
        "print": "printer",
        "priorityhigh": "exclamationmark.triangle",
        "refresh": "arrow.clockwise",
        "rewind": "backward.fill",
        "search": "magnifyingglass",
        "send": "paperplane",
        "settings": "gearshape",
        "share": "square.and.arrow.up",
        "shoppingcart": "cart",
        "skipnext": "forward.end.fill",
        "skipprevious": "backward.end.fill",
        "star": "star.fill",
        "starhalf": "star.leadinghalf.filled",
        "staroff": "star",
        "stop": "stop.fill",
        "storage": "internaldrive",
        "sync": "arrow.triangle.2.circlepath",
        "trendingdown": "chart.line.downtrend.xyaxis",
        "trendingup": "chart.line.uptrend.xyaxis",
        "upload": "arrow.up.to.line",
        "visibility": "eye",
        "visibilityoff": "eye.slash",
        "volumedown": "speaker.wave.1",
        "volumemute": "speaker.slash",
        "volumeoff": "speaker.slash",
        "volumeup": "speaker.wave.3",
        "warning": "exclamationmark.triangle",
        "wifi": "wifi",
    ]

    static func symbolName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = trimmed.hasPrefix("sf:")
        let value = exact ? String(trimmed.dropFirst(3)) : trimmed
        let key = value.replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "").lowercased()
        let candidate = exact ? value : aliases[key] ?? value
        if exists(candidate) { return candidate }
        if !exact {
            let alternate = candidate.replacingOccurrences(of: "_", with: ".").replacingOccurrences(of: "-", with: ".")
            if alternate != candidate && exists(alternate) { return alternate }
        }
        return "questionmark.circle"
    }

    private static func exists(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        #if os(iOS)
        return UIImage(systemName: name) != nil
        #else
        return NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        #endif
    }

    var body: some View {
        let style = appearance.node(node.id)
        let own = palette.node(style)
        // InlineStyledContent already applies an authored text colour. A tint does not reach an SF Symbol,
        // so an accent on the icon's node is drawn as the glyph colour.
        if style.rgb("text") == nil, style.rgb("accent") != nil {
            glyph.foregroundStyle(own.accent.color)
        } else {
            glyph
        }
    }

    @ViewBuilder private var glyph: some View {
        let name = node.string(for: "name") ?? node.jsonValue(for: "name")?.stringValue
        if let name, !name.hasPrefix("{"), name.range(of: #"^[Mm]\s*[-+.0-9]"#, options: .regularExpression) == nil {
            Image(systemName: Self.symbolName(name))
                .font(.system(size: glyphSize))
                .frame(width: boxSize, height: boxSize)
                .accessibilityLabel(node.explicitAccessibilityAttributes?.label ?? name)
                .accessibilityIdentifier("a2ui-\(node.id)")
        } else {
            A2UIIcon(node: node)
        }
    }
}
