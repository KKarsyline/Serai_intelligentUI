import A2UICore
import A2UISwiftUI
import SwiftUI

// MARK: - Palette and environment

extension InlineCardPalette {
    /// The palette for a card's author style in the current environment (light/dark and app accent).
    static func make(_ appearance: InlineCardAppearance, environment: EnvironmentValues) -> InlineCardPalette {
        .derive(appearance, dark: environment.colorScheme == .dark,
                fallbackAccent: InlineRGB(Color.accentColor.resolve(in: environment)))
    }

    /// The fill a section or poster card draws: its own background over the surface, else the section tint.
    func cardFill(for style: InlineCardAppearance) -> InlineRGB {
        style.rgb("background") != nil ? node(style).surface : sectionFill
    }
}

extension EnvironmentValues {
    /// False at the card's top level, true inside section / plain / poster cards.
    @Entry var inlineCardInset = false
    /// Set by a tiles row so both tiles share height.
    @Entry var inlineTileStretch = false
    @Entry var inlineButtonLabelWeight: Font.Weight = .medium
    /// Primary and secondary labels may wrap to two lines; every other label stays on one line.
    @Entry var inlineButtonLabelWraps = false
    /// True inside an equal-width button row, where buttons fill the width they are given.
    @Entry var inlineButtonFill = false
}

// MARK: - Card

struct InlineCardContainer: View {
    let node: Node
    @EnvironmentObject private var runtime: CardRuntime
    @Environment(\.inlineCardPalette) private var palette
    @Environment(\.inlineCardAppearance) private var appearance
    @Environment(\.inlineTileStretch) private var stretch

    @ViewBuilder private var content: some View {
        if let child = node.child(for: "child") { ComponentNodeView(node: child) }
    }

    var body: some View {
        let style = appearance.node(node.id)
        let own = palette.node(style)
        Group {
            switch InlineCardLayoutPlan.CardRole(authored: node.string(for: "style")) ?? runtime.layout.cards[node.id] ?? .section {
            case .root:
                content
                    .environment(\.inlineCardPalette, own)
                    .foregroundStyle(own.ink.color)
                    .tint(own.accent.color)
            case .plain:
                content
                    .environment(\.inlineCardPalette, own)
                    .environment(\.inlineCardInset, true)
                    .environment(\.inlineTileStretch, false)
                    .foregroundStyle(own.ink.color)
                    .tint(own.accent.color)
            case .section:
                framed(fill: palette.cardFill(for: style), own: own, padding: 12, radius: InlineCardRadius.section)
            case .emphasis:
                let fill = style.rgb("background").map { $0.over(palette.surface) }
                    ?? (InlineCardPolish.enabled ? palette.sectionFill : palette.surface.mixed(with: own.accent, 0.12))
                framed(fill: fill, own: own, padding: 16, radius: InlineCardRadius.section)
            case .poster:
                framed(fill: palette.cardFill(for: style), own: own, padding: 16, radius: 14)
            }
        }
        .a2uiAccessibilityElement(for: node, children: .contain)
    }

    private func framed(fill: InlineRGB, own: InlineCardPalette, padding: CGFloat, radius: CGFloat) -> some View {
        let inner = own.on(surface: fill)
        return content
            .environment(\.inlineCardPalette, inner)
            .environment(\.inlineCardInset, true)
            .environment(\.inlineTileStretch, false)
            .foregroundStyle(inner.ink.color)
            .tint(inner.accent.color)
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: stretch ? .infinity : nil, alignment: stretch ? .topLeading : .leading)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill.color))
    }
}

// MARK: - Divider

struct InlineDividerView: View {
    let node: Node
    let original: AnyView
    @Environment(\.inlineCardPalette) private var palette
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if node.string(for: "axis") == "vertical" {
            original
        } else {
            Rectangle().fill(palette.hairline.color)
                .frame(maxWidth: .infinity)
                .frame(height: 1 / max(1, displayScale))
        }
    }
}

// MARK: - Column

private struct InlineGapKey: LayoutValueKey { static let defaultValue: CGFloat = 0 }

/// The arithmetic of `InlineColumnLayout`, kept free of SwiftUI types so it can be tested.
/// Whatever the children report, every frame and the returned size are finite.
enum InlineColumnMath {
    /// A child shorter than a fifth of a point is absent (a hairline divider is 1/scale tall, so the
    /// threshold stays below it): it adds no gap before or after itself.
    static let absentHeight: CGFloat = 0.2

    static func arrange(sizes: [CGSize], gaps: [CGFloat], width: CGFloat?, alignment: HorizontalAlignment)
        -> (frames: [CGRect], size: CGSize) {
        let fixedWidth = width.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        // A non-finite width counts as "fills whatever is offered"; without an offer it is ignored.
        let widths = sizes.map { $0.width.isFinite && $0.width >= 0 ? $0.width : nil }
        let widest = widths.compactMap { $0 }.max() ?? 0
        let columnWidth = fixedWidth ?? widest
        var frames: [CGRect] = []
        var y: CGFloat = 0
        var pending: CGFloat = 0
        var placed = false
        var used: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            pending = max(pending, index < gaps.count && gaps[index].isFinite ? gaps[index] : 0)
            let height = size.height.isFinite ? size.height : 0
            if height < absentHeight {
                frames.append(CGRect(x: 0, y: y, width: 0, height: 0))
                continue
            }
            let w = min(widths[index] ?? columnWidth, fixedWidth ?? .greatestFiniteMagnitude)
            if placed { y += pending }
            pending = 0
            let x: CGFloat
            if alignment == .center { x = (columnWidth - w) / 2 }
            else if alignment == .trailing { x = columnWidth - w }
            else { x = 0 }
            frames.append(CGRect(x: x, y: y, width: w, height: height))
            y += height
            placed = true
            used = max(used, w)
        }
        return (frames, CGSize(width: fixedWidth == nil ? used : used, height: y))
    }
}

/// A vertical stack whose gaps come from each child's `InlineGapKey`.
struct InlineColumnLayout: Layout {
    struct Cache {
        var width: CGFloat?
        var alignment: HorizontalAlignment?
        var resolveBoxes = false
        var arranged: (frames: [CGRect], size: CGSize)?
    }
    var alignment: HorizontalAlignment = .leading
    /// An image box (a clear view with an aspect ratio) can measure far too short when its height is
    /// unspecified. With this set, a child is measured again with unlimited height and the result is
    /// used only if it is finite and taller.
    var resolveBoxes = false

    private func measure(_ subview: LayoutSubview, width: CGFloat?) -> CGSize {
        var size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        if resolveBoxes {
            let tall = subview.sizeThatFits(ProposedViewSize(width: width, height: .infinity))
            if tall.width.isFinite, tall.height.isFinite, tall.height > size.height { size = tall }
        }
        return size
    }

    private func plan(width: CGFloat?, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        InlineColumnMath.arrange(sizes: subviews.map { measure($0, width: width) },
                                 gaps: subviews.map { $0[InlineGapKey.self] }, width: width, alignment: alignment)
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        // Child identity, content and layout values can change while the count stays the same.
        // SwiftUI calls updateCache for those changes; discard every measurement then.
        cache.width = nil
        cache.alignment = nil
        cache.arranged = nil
    }

    private func arranged(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> (frames: [CGRect], size: CGSize) {
        if cache.alignment == alignment, cache.resolveBoxes == resolveBoxes, cache.width == width, let arranged = cache.arranged { return arranged }
        let result = plan(width: width, subviews: subviews)
        cache.width = width
        cache.alignment = alignment
        cache.resolveBoxes = resolveBoxes
        cache.arranged = result
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        arranged(width: proposal.width, subviews: subviews, cache: &cache).size
    }

    // Card columns align their own children. No authored horizontal guide escapes
    // this container; asking every descendant for one can repeat the entire layout.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout Cache) -> CGFloat? { nil }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let arranged = arranged(width: bounds.width, subviews: subviews, cache: &cache)
        for (subview, frame) in zip(subviews, arranged.frames) {
            // Place with the same proposal the child was measured with. A `ViewThatFits` inside a child
            // otherwise picks one alternative while measuring and another while placing.
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: resolveBoxes ? frame.height : nil))
        }
    }
}

private func inlineIsDivider(_ node: Node) -> Bool { node.type == "Divider" }

struct InlineColumnView: View {
    let node: Node
    let original: AnyView
    @EnvironmentObject private var runtime: CardRuntime
    @Environment(\.a2uiCatalogs) private var catalogs
    @Environment(\.a2uiDefaultCatalogID) private var defaultCatalogID
    @Environment(\.inlineCardInset) private var inset

    private var align: String { node.string(for: "align") ?? "stretch" }

    private var visibleChildren: [Node] {
        let hidden = runtime.layout.alwaysHidden
        var result: [Node] = []
        for child in node.renderedChildren(for: "children", in: catalogs, defaultCatalogID: defaultCatalogID)
        where !hidden.contains(child.id) {
            if inlineIsDivider(child), result.isEmpty || inlineIsDivider(result[result.count - 1]) { continue }
            result.append(child)
        }
        while let last = result.last, inlineIsDivider(last) { result.removeLast() }
        return result
    }

    private func gap(before index: Int, in children: [Node]) -> CGFloat {
        guard index > 0 else { return 0 }
        let a = children[index - 1], b = children[index]
        let plan = runtime.layout
        if a.id == plan.headingID { return 16 }
        if inlineIsDivider(a) { return InlineCardPolish.enabled ? 20 : 12 }
        if inlineIsDivider(b) { return 12 }
        if plan.tightAfter.contains(a.id) { return 8 }
        return inset ? 8 : (InlineCardPolish.enabled ? 16 : 12)
    }

    private var horizontal: HorizontalAlignment {
        switch align { case "end": .trailing; case "center": .center; default: .leading }
    }
    private var alignment: Alignment {
        switch align { case "end": .trailing; case "center": .center; default: .leading }
    }

    var body: some View {
        let justify = node.string(for: "justify") ?? "start"
        if ["center", "end", "spaceBetween", "spaceAround", "spaceEvenly"].contains(justify) {
            original
        } else {
            let children = visibleChildren
            InlineColumnLayout(alignment: horizontal) {
                ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                    ComponentNodeView(node: child)
                        .frame(maxWidth: align == "stretch" ? .infinity : nil, alignment: alignment)
                        .layoutValue(key: InlineGapKey.self, value: gap(before: index, in: children))
                }
            }
            .frame(maxWidth: align == "stretch" ? .infinity : nil, alignment: alignment)
            .a2uiAccessibilityElement(for: node, children: .contain)
        }
    }
}

// MARK: - Row

/// Wraps its children onto new lines when they do not fit; leading aligned.
struct InlineFlowLayout: Layout {
    var spacing: CGFloat = 6

    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = CGSize(width: ideal.width.isFinite ? ideal.width : 0, height: ideal.height.isFinite ? ideal.height : 0)
            if x > 0, x + size.width > width { x = 0; y += lineHeight + spacing; lineHeight = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + lineHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged = arrange(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, arranged.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Equal-width columns. Its ideal width is every column as wide as the widest child's ideal width,
/// so a `ViewThatFits` around it only picks it when every label fits on one line.
struct InlineEqualWidthLayout: Layout {
    var spacing: CGFloat = 8

    private func columnWidth(_ proposal: ProposedViewSize, _ subviews: Subviews) -> CGFloat {
        let count = CGFloat(subviews.count)
        guard count > 0 else { return 0 }
        let gaps = spacing * (count - 1)
        if let width = proposal.width, width.isFinite { return max(0, (width - gaps) / count) }
        return subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let each = columnWidth(proposal, subviews)
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: each, height: nil)).height }.max() ?? 0
        return CGSize(width: each * CGFloat(subviews.count) + spacing * CGFloat(subviews.count - 1), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let each = columnWidth(ProposedViewSize(width: bounds.width, height: nil), subviews)
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + CGFloat(index) * (each + spacing), y: bounds.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(width: each, height: bounds.height))
        }
    }
}

/// One leading and one trailing item, stacked when their ideal widths no longer fit.
/// Keep one instance of each interactive subtree across both arrangements.
struct InlineAdaptivePair: Layout {
    let baselineAligned: Bool
    let stackSpacing: CGFloat

    private func frames(_ proposedWidth: CGFloat?, _ children: Subviews) -> (CGSize, [CGRect]) {
        guard children.count == 2 else { return (.zero, []) }
        let first = children[0].dimensions(in: .unspecified)
        let second = children[1].dimensions(in: .unspecified)
        let required = first.width + 24 + second.width
        let width = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil } ?? required
        if required <= width {
            let a = baselineAligned ? first[VerticalAlignment.firstTextBaseline] : first.height / 2
            let b = baselineAligned ? second[VerticalAlignment.firstTextBaseline] : second.height / 2
            let top = max(a, b)
            let height = top + max(first.height - a, second.height - b)
            return (CGSize(width: width, height: height), [
                CGRect(x: 0, y: top - a, width: first.width, height: first.height),
                CGRect(x: width - second.width, y: top - b, width: second.width, height: second.height)
            ])
        }
        let proposal = ProposedViewSize(width: width, height: nil)
        let a = children[0].sizeThatFits(proposal), b = children[1].sizeThatFits(proposal)
        return (CGSize(width: width, height: a.height + stackSpacing + b.height), [
            CGRect(origin: .zero, size: CGSize(width: width, height: a.height)),
            CGRect(x: 0, y: a.height + stackSpacing, width: width, height: b.height)
        ])
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(proposal.width, subviews).0
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (child, frame) in zip(subviews, frames(bounds.width, subviews).1) {
            child.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                        anchor: .topLeading, proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }
}

private struct InlineMediaImageKey: LayoutValueKey { static let defaultValue = false }

/// An image beside its text when the text keeps at least 120pt, otherwise the image above the text.
/// The choice is made here, from the width alone, and the layout always fills the width it is offered:
/// a parent that places a narrower child offers it its own measured width, which would flip the choice.
struct InlineMediaRowLayout: Layout {
    var spacing: CGFloat = 12

    private func finite(_ size: CGSize) -> CGSize {
        CGSize(width: size.width.isFinite ? max(0, size.width) : 0, height: size.height.isFinite ? max(0, size.height) : 0)
    }

    private func arrange(width proposed: CGFloat?, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        let width = proposed.flatMap { $0.isFinite ? $0 : nil }
        let indices = Array(subviews.indices)
        let others = indices.filter { !subviews[$0][InlineMediaImageKey.self] }
        // An image box only reports its real height when it is offered room.
        var boxes: [Int: CGSize] = [:]
        for index in indices where subviews[index][InlineMediaImageKey.self] {
            boxes[index] = finite(subviews[index].sizeThatFits(ProposedViewSize(width: width, height: CGFloat.infinity)))
        }
        let imageWidth = boxes.values.map(\.width).reduce(0, +)
        let count = CGFloat(others.count)
        let gaps = spacing * CGFloat(max(0, indices.count - 1))
        let horizontal = !others.isEmpty && !boxes.isEmpty
            && (width.map { $0 - imageWidth - gaps >= 120 * count } ?? true)
        var frames = [CGRect](repeating: .zero, count: subviews.count)
        if horizontal {
            let share = width.map { ($0 - imageWidth - gaps) / count }
            var sizes: [Int: CGSize] = boxes
            for index in others {
                sizes[index] = finite(subviews[index].sizeThatFits(ProposedViewSize(width: share, height: nil)))
            }
            let height = sizes.values.map(\.height).max() ?? 0
            var x: CGFloat = 0
            for index in indices {
                let size = sizes[index] ?? .zero
                frames[index] = CGRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
                x += size.width + spacing
            }
            return (frames, CGSize(width: width ?? max(0, x - spacing), height: height))
        }
        var y: CGFloat = 0
        var widest: CGFloat = 0
        for index in indices {
            var size = boxes[index] ?? finite(subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)))
            if let width { size.width = min(size.width, width) }
            guard size.height >= 0.2 else { frames[index] = CGRect(x: 0, y: y, width: 0, height: 0); continue }
            frames[index] = CGRect(x: 0, y: y, width: size.width, height: size.height)
            y += size.height + spacing
            widest = max(widest, size.width)
        }
        return (frames, CGSize(width: width ?? widest, height: max(0, y - spacing)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged = arrange(width: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            let frame = arranged.frames[index]
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width,
                                                     height: subview[InlineMediaImageKey.self] ? frame.height : nil))
        }
    }
}

struct InlineRowView: View {
    let node: Node
    let original: AnyView
    @EnvironmentObject private var runtime: CardRuntime
    @Environment(\.a2uiCatalogs) private var catalogs
    @Environment(\.a2uiDefaultCatalogID) private var defaultCatalogID

    private var allChildren: [Node] {
        node.renderedChildren(for: "children", in: catalogs, defaultCatalogID: defaultCatalogID)
    }

    var body: some View {
        let hidden = runtime.layout.alwaysHidden
        let all = allChildren
        let children = all.filter { !hidden.contains($0.id) }
        let role = runtime.layout.rows[node.id] ?? .plain
        Group {
            if children.isEmpty && !all.isEmpty {
                EmptyView()
            } else {
                switch role {
                case .plain:
                    if children.count == all.count { original } else { plainRow(children) }
                case .choice:
                    InlineFlowLayout(spacing: 6) { ForEach(children, id: \.id) { ComponentNodeView(node: $0) } }
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .buttons:
                    buttonsRow(children)
                case .tiles:
                    tilesRow(children)
                case .media:
                    mediaRow(children)
                }
            }
        }
        .a2uiAccessibilityElement(for: node, children: .contain)
    }

    private func plainRow(_ children: [Node]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(children, id: \.id) { child in
                let weighted = child.double(for: "weight") != nil || child.int(for: "weight") != nil
                ComponentNodeView(node: child).frame(maxWidth: weighted ? .infinity : nil)
            }
        }
    }

    private func buttonsRow(_ children: [Node]) -> some View {
        Group {
            if node.string(for: "justify") == "spaceBetween", children.count == 2 {
                InlineAdaptivePair(baselineAligned: false, stackSpacing: 8) {
                    ForEach(children, id: \.id) { ComponentNodeView(node: $0) }
                }
                .environment(\.inlineButtonFill, true)
            } else if node.string(for: "justify") == "spaceBetween" {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                            ComponentNodeView(node: child)
                            if index == 0 && children.count > 1 { Spacer(minLength: 8) }
                        }
                    }
                    VStack(spacing: 8) {
                        ForEach(children, id: \.id) { ComponentNodeView(node: $0).frame(maxWidth: .infinity) }
                    }
                    .environment(\.inlineButtonFill, true)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    InlineEqualWidthLayout(spacing: 8) { ForEach(children, id: \.id) { ComponentNodeView(node: $0) } }
                    VStack(spacing: 8) {
                        ForEach(children, id: \.id) { ComponentNodeView(node: $0).frame(maxWidth: .infinity) }
                    }
                }
                .environment(\.inlineButtonFill, true)
            }
        }
    }

    private func tilesRow(_ children: [Node]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(children, id: \.id) { ComponentNodeView(node: $0).frame(maxWidth: .infinity) }
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                ForEach(children, id: \.id) { ComponentNodeView(node: $0).frame(maxWidth: .infinity) }
            }
        }
        .environment(\.inlineTileStretch, true)
    }

    private func mediaRow(_ children: [Node]) -> some View {
        InlineMediaRowLayout(spacing: 12) {
            ForEach(children, id: \.id) { child in
                ComponentNodeView(node: child).layoutValue(key: InlineMediaImageKey.self, value: child.type == "Image")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Line-based Markdown

/// A tiny line classifier for the common block Markdown models write in a card: bullets, numbered
/// items, heading lines and plain paragraph lines. Anything else is left to the upstream renderer.
enum InlineMarkdownLine: Equatable {
    case blank
    case bullet(String)
    case number(String, String)
    case heading(Int, String)
    case paragraph(String)

    /// Nil when the text is a single line or contains a construct this renderer does not handle
    /// (code fences, tables, block quotes).
    static func classify(_ raw: String) -> [InlineMarkdownLine]? {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.count > 1 else { return nil }
        var result: [InlineMarkdownLine] = []
        for line in lines {
            if line.isEmpty { result.append(.blank); continue }
            if line.hasPrefix("```") || line.hasPrefix("|") || line.hasPrefix(">") { return nil }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                result.append(.bullet(String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))); continue
            }
            let level = line.prefix { $0 == "#" }.count
            if (1...5).contains(level), line.dropFirst(level).first == " " {
                result.append(.heading(level, line.dropFirst(level).trimmingCharacters(in: .whitespaces))); continue
            }
            if let match = line.range(of: #"^\d{1,3}[.)] "#, options: .regularExpression) {
                let marker = String(line[match]).trimmingCharacters(in: .whitespaces)
                result.append(.number(marker, String(line[match.upperBound...]).trimmingCharacters(in: .whitespaces))); continue
            }
            result.append(.paragraph(line))
        }
        return result
    }

    /// True when at least one line is a list item or heading, so the plain text path would show markers.
    var isBlock: Bool {
        switch self {
        case .bullet, .number, .heading: true
        default: false
        }
    }
}


/// Bounded preview widths keep text wrapping in a horizontal rail. A poster
/// with an export action needs every item's media mounted before capture.
struct InlineHorizontalList: View {
    let node: Node
    @EnvironmentObject private var runtime: CardRuntime
    @Environment(\.inlineExporting) private var exporting

    private var visible: Double? { node.double(for: "visible") ?? node.jsonValue(for: "visible")?.doubleValue }
    private var fitVisible: Bool { node.string(for: "visible") == "fit" }
    private var snaps: Bool { node.bool(for: "snap") == true }

    var body: some View {
        let children = node.children(for: "children")
        if exporting {
            if let count = validVisible, count >= Double(children.count) {
                exportedRail(children, visible: count)
            } else if fitVisible {
                ViewThatFits(in: .horizontal) {
                    naturalRail(children)
                    verticalItems(children)
                }
            } else {
                // Keep the established export projection when `visible` is absent.
                verticalItems(children)
            }
        } else {
            screenRail(children)
        }
    }

    private var validVisible: Double? {
        guard let visible, visible.isFinite, visible >= 1 else { return nil }
        return visible
    }

    private func screenRail(_ children: [Node]) -> some View {
        ScrollView(.horizontal) {
            railContent(children, visible: validVisible, natural: fitVisible)
                .scrollTargetLayout()
        }
        .scrollIndicators(validVisible != nil || fitVisible ? .automatic : .hidden)
        .modifier(InlineListSnapModifier(enabled: snaps))
        .a2uiAccessibilityElement(for: node, children: .contain)
    }

    private func exportedRail(_ children: [Node], visible: Double) -> some View {
        InlinePageRailLayout(visible: visible, spacing: InlineCardSpace.m) {
            ForEach(children) { ComponentNodeView(node: $0) }
        }
    }

    private func naturalRail(_ children: [Node]) -> some View {
        HStack(alignment: .top, spacing: InlineCardSpace.m) {
            ForEach(children) { child in
                ComponentNodeView(node: child).fixedSize(horizontal: true, vertical: false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func verticalItems(_ children: [Node]) -> some View {
        VStack(alignment: .leading, spacing: InlineCardSpace.m) {
            ForEach(children) { ComponentNodeView(node: $0) }
        }
    }

    private func railContent(_ children: [Node], visible: Double?, natural: Bool) -> some View {
        Group {
            if runtime.hasExportButtons {
                HStack(alignment: .top, spacing: InlineCardSpace.m) { railItems(children, visible: visible, natural: natural) }
            } else {
                LazyHStack(alignment: .top, spacing: InlineCardSpace.m) { railItems(children, visible: visible, natural: natural) }
            }
        }
    }

    private func railItems(_ children: [Node], visible: Double?, natural: Bool) -> some View {
            ForEach(children) { child in
                let item = ComponentNodeView(node: child)
                if natural {
                    item.fixedSize(horizontal: true, vertical: false)
                } else {
                    item.containerRelativeFrame(.horizontal, alignment: .leading) { length, _ in
                        if let visible { return InlinePageRailLayout.itemWidth(length, visible, InlineCardSpace.m) }
                        return min(length * 0.86, 320)
                    }
                }
            }
    }
}

private struct InlineListSnapModifier: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.scrollTargetBehavior(.viewAligned) }
        else { content }
    }
}

private struct InlinePageRailLayout: Layout {
    let visible: Double
    let spacing: CGFloat

    static func itemWidth(_ width: CGFloat, _ count: Double, _ spacing: CGFloat) -> CGFloat {
        max(1, (width - spacing * (ceil(count) - 1)) / count)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320
        let item = ProposedViewSize(width: Self.itemWidth(width, visible, spacing), height: nil)
        return CGSize(width: width, height: subviews.map { $0.sizeThatFits(item).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = Self.itemWidth(bounds.width, visible, spacing)
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + CGFloat(index) * (width + spacing), y: bounds.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(width: width, height: nil))
        }
    }
}
