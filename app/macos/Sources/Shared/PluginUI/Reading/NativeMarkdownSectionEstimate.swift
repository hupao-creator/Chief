import SwiftUI

/// Each deferred section visits its source once per document revision and font size.
/// A resize reflows the saved line widths without creating attributed strings or native views.
@MainActor final class MarkdownSectionEstimateCache {
    private var revision: UUID?
    private var fontSize: CGFloat?
    private var estimate = SectionEstimate()
    private var measured: (width: CGFloat, height: CGFloat)?

    func height(of content: MarkdownContent, revision: UUID, width: CGFloat) -> CGFloat {
        if self.revision != revision || fontSize != content.options.fontSize {
            self.revision = revision
            fontSize = content.options.fontSize
            estimate = SectionEstimate()
            estimate.append(content.blocks, inset: 0, font: content.options.fontSize, compact: content.compact,
                            preceding: content.precedingBlock, final: content.isFinal)
            measured = nil
        }
        if measured?.width == width, let measured { return measured.height }
        let height = estimate.height(at: width)
        measured = (width, height)
        return height
    }
}

@MainActor private struct SectionEstimate {
    private struct Row {
        let cells: [[CGFloat]]
        let columns: Int?
        let inset: CGFloat
        let lineHeight: CGFloat

        func height(at width: CGFloat) -> CGFloat {
            let available = max(1, width - inset)
            let cellWidth = columns.map { max(60, available / CGFloat($0)) - 22 } ?? available
            var tallest: CGFloat = 1
            for cell in cells {
                let lines = cell.reduce(CGFloat.zero) { $0 + max(1, ceil($1 / cellWidth)) }
                tallest = max(tallest, lines)
            }
            return tallest * lineHeight
        }
    }

    private var fixedHeight: CGFloat = 0
    private var rows: [Row] = []

    func height(at width: CGFloat) -> CGFloat {
        rows.reduce(fixedHeight) { $0 + $1.height(at: width) }
    }

    mutating func append(_ blocks: [MarkdownBlock], inset: CGFloat, font: CGFloat, compact: Bool = false,
                         preceding: MarkdownBlock? = nil, final: Bool = true) {
        typealias Metrics = NativeStreamingPageMetrics
        var previous = preceding
        for (index, block) in blocks.enumerated() {
            fixedHeight += Metrics.headingTopPadding(for: block, previous: previous, compact: compact, fontSize: font)
            if index + 1 < blocks.count || !final {
                fixedHeight += Metrics.bottomMargin(block, fontSize: font, compact: compact)
            }
            previous = block
            switch block {
            case .paragraph(let spans):
                rows.append(Row(cells: [Self.lineWidths(spans, font: font)], columns: nil, inset: inset,
                                lineHeight: Metrics.bodyLineHeight(font)))
            case let .heading(level, spans):
                let size = Metrics.headingSize(level, fontSize: font)
                rows.append(Row(cells: [Self.lineWidths(spans, font: size)], columns: nil, inset: inset,
                                lineHeight: Metrics.headingLineHeight(level, size: size)))
            case .quote(let children):
                fixedHeight += 6
                append(children, inset: inset + 18, font: font)
            case .list(let items):
                let markerLength = items.reduce(0) { max($0, $1.marker.count) }
                let slot = max(23, ceil(CGFloat(markerLength) * font * 0.56) + 6)
                for (index, item) in items.enumerated() {
                    if index > 0 { fixedHeight += items.first?.tight == false ? 14 : 5 }
                    if item.blocks.isEmpty { fixedHeight += Metrics.bodyLineHeight(font) }
                    append(item.blocks, inset: inset + slot, font: font, compact: item.tight)
                }
            case .code(_, let source):
                // The native fence removes its single terminal newline before measuring.
                let breaks = source.utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
                let lines = max(1, breaks + (source.utf8.last == 10 ? 0 : 1))
                fixedHeight += CGFloat(lines) * NativeMarkdownTypography.fenceLineHeight + 32
            case .table(let body, _):
                let columns = body.reduce(0) { max($0, $1.count) }
                guard columns > 0 else { continue }
                for row in body {
                    rows.append(Row(cells: row.map { Self.lineWidths($0, font: 12) }, columns: columns,
                                    inset: inset, lineHeight: Metrics.bodyLineHeight(12)))
                    fixedHeight += 16
                }
            case .rule: fixedHeight += 13
            case .footnote(_, _, let children):
                append(children, inset: inset + 23, font: font, compact: true)
            }
        }
    }

    /// Approximate advances in points for each explicit line. Latin text averages
    /// roughly half an em; CJK and emoji generally occupy a full em.
    private static func lineWidths(_ spans: [MarkdownSpan], font: CGFloat) -> [CGFloat] {
        var lines: [CGFloat] = []
        var width: CGFloat = 0
        for span in spans {
            let size = span.superscript ? font * 0.72 : span.code ? font * 0.88 : font
            if span.code { width += MarkdownCodePaddingCell.horizontalWidth }
            for scalar in span.text.unicodeScalars {
                switch scalar.value {
                case 10: lines.append(width); width = 0
                case 9: width += size * 2
                case 32: width += size * 0.3
                case 0x300...0x36F, 0x200D, 0xFE00...0xFE0F: break
                case 0x2E80...0xA4CF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF01...0xFF60,
                     0x1F000...0x1FAFF, 0x20000...0x3FFFF: width += size
                default: width += size * (span.code ? 0.60 : 0.53)
                }
            }
            if span.code { width += MarkdownCodePaddingCell.horizontalWidth }
        }
        lines.append(width)
        return lines
    }
}
