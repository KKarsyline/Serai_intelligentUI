import A2UICore
import OrderedJSON
import SwiftUI

/// A table follows its actual row data as local bindings update.
struct InlineCardTable: View {
    let node: Node
    @Environment(\.inlineCardPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.inlineCardTypeScale) private var typeScale

    private var headers: [String] {
        node.array(for: "header")?.compactMap { $0 as? String }
            ?? node.jsonValue(for: "header")?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    struct Row: Identifiable {
        let id: Int
        let cells: [String]
    }

    static func rows(in node: Node) -> [Row] {
        guard let values = node.jsonValue(for: "rows")?.arrayValue else { return [] }
        return values.enumerated().compactMap { index, pair in
            guard let fields = pair.arrayValue else { return nil }
            let cells = fields.map { field -> String in
                switch field {
                case .string(let value): value
                case .integer(let value): String(value)
                case .number(let value): String(value)
                case .boolean(let value): String(value)
                case .null: ""
                default: field.description
                }
            }
            return Row(id: index, cells: cells)
        }
    }

    var body: some View {
        let rows = Self.rows(in: node)
        return Group {
            if (headers.isEmpty || headers.count == 2) && rows.allSatisfy({ $0.cells.count == 2 }) {
                pairs(rows)
            } else {
                matrix(rows)
            }
        }
        .font(InlineCardType.font(15 * typeScale))
        .foregroundStyle(palette.ink.color)
        .accessibilityElement(children: .contain)
    }

    // Keep the label/value layout for tables made entirely of pairs.
    @ViewBuilder
    private func pairs(_ rows: [Row]) -> some View {
        if !InlineCardPolish.enabled || dynamicTypeSize.isAccessibilitySize {
            table(rows, stacked: dynamicTypeSize.isAccessibilitySize)
        } else {
            ViewThatFits(in: .horizontal) {
                table(rows, stacked: false)
                table(rows, stacked: true)
            }
        }
    }

    // A single scroll view keeps headers and body columns aligned while panning.
    private func matrix(_ rows: [Row]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 14 * typeScale, verticalSpacing: 9 * typeScale) {
                if !headers.isEmpty {
                    GridRow {
                        ForEach(headers.indices, id: \.self) { index in
                            Text(headers[index])
                                .font(InlineCardType.font(13 * typeScale, weight: .semibold))
                                .foregroundStyle(palette.secondaryInk.color)
                        }
                    }
                    Rectangle().fill(palette.hairline.color).frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)
                }
                ForEach(rows) { row in
                    GridRow(alignment: .firstTextBaseline) {
                        ForEach(row.cells.indices, id: \.self) { index in
                            Text(row.cells[index])
                                .frame(maxWidth: 260 * typeScale, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(Text(headers.indices.contains(index)
                                    ? "\(headers[index])，\(row.cells[index])" : row.cells[index]))
                        }
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func table(_ rows: [Row], stacked: Bool) -> some View {
        VStack(spacing: 0) {
            if headers.count == 2 {
                headerRow
                Rectangle().fill(palette.hairline.color).frame(height: 1)
            }
            ForEach(rows) { row in
                Group {
                    if stacked {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.cells[0]).font(InlineCardType.font((InlineCardPolish.enabled ? 13 : 15) * typeScale)).foregroundStyle(palette.secondaryInk.color)
                            Text(row.cells[1]).foregroundStyle(palette.ink.color).multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    } else if !InlineCardPolish.enabled {
                        wrappedPair(row)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(row.cells[0]).foregroundStyle(palette.secondaryInk.color)
                                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 12)
                            Text(row.cells[1]).foregroundStyle(palette.ink.color)
                                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .accessibilityElement(children: .combine)
                .padding(.vertical, 9 * typeScale)
                if row.id != rows.last?.id {
                    Rectangle().fill(palette.hairline.color).frame(height: 1)
                }
            }
        }
    }

    private func wrappedPair(_ row: Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(row.cells[0])
                .foregroundStyle(palette.secondaryInk.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(row.cells[1])
                .foregroundStyle(palette.ink.color)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(headers[0]).frame(maxWidth: .infinity, alignment: .leading)
            Text(headers[1]).multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(InlineCardType.font(13 * typeScale, weight: .semibold))
        .foregroundStyle(palette.secondaryInk.color)
        .padding(.vertical, 8 * typeScale)
        .accessibilityElement(children: .combine)
    }
}
