import AppKit
import Combine
import SwiftUI

struct MarkdownTableView: View {
    let rows: [[[MarkdownSpan]]]
    let alignments: [MarkdownAlignment]
    let options: MarkdownViewOptions
    @Environment(\.nativeReadingPageCapacity) private var pageCapacity
    @State private var measurements = MarkdownTableMeasurementCache()
    @State private var availableWidth: CGFloat = NativeGeometry.readingWidth
    @State private var scrollerStyle = NSScroller.preferredScrollerStyle

    private static let rowsPerSection = 12

    var body: some View {
        let metrics = measurements.metrics(for: rows)
        let widths = metrics.widths(available: availableWidth)
        NativeScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                if pageCapacity != nil, rows.count > 2 * Self.rowsPerSection {
                    let sections = (rows.count + Self.rowsPerSection - 1) / Self.rowsPerSection
                    ForEach(0..<sections, id: \.self) { section in
                        let start = section * Self.rowsPerSection
                        let range = start..<min(start + Self.rowsPerSection, rows.count)
                        if start == 0 {
                            tableRows(range, widths: widths)
                        } else {
                            MarkdownTableSection(containsAnchor: metrics.anchorRows.intersects(integersIn: range),
                                                 estimatedHeight: { metrics.height(of: range, widths: widths) }) {
                                tableRows(range, widths: widths)
                            }
                        }
                    }
                } else {
                    tableRows(rows.indices, widths: widths)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            // AppKit subtracts the persistent horizontal scroller from the
            // measured content height. Keep the last row above that gutter.
            .padding(.bottom, scrollerStyle == .legacy
                ? NSScroller.scrollerWidth(for: .mini, scrollerStyle: scrollerStyle) : 0)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            scrollerStyle = NSScroller.preferredScrollerStyle
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { availableWidth = width }
        }
    }

    private func tableRows(_ range: Range<Int>, widths: [CGFloat]) -> some View {
        ForEach(range, id: \.self) { rowIndex in
            let row = rows[rowIndex]
            HStack(spacing: 0) {
                ForEach(widths.indices, id: \.self) { column in
                    MarkdownInlineView(spans: column < row.count ? row[column] : [], fontSize: 12,
                                       weight: rowIndex == 0 ? 500 : 400,
                                       alignment: column < alignments.count ? alignments[column] : .left,
                                       options: options)
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .frame(width: widths[column], alignment: .topLeading)
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                        .overlay(Rectangle().strokeBorder(NativePlatformPalette.thread.line.swiftUI, lineWidth: 0.5))
                }
            }
            .background {
                if rowIndex == 0 { Rectangle().fill(NativePlatformPalette.thread.surface.swiftUI) }
            }
        }
    }
}

private struct MarkdownTableSection<Rows: View>: View {
    let containsAnchor: Bool
    let estimatedHeight: () -> CGFloat
    @ViewBuilder let rows: () -> Rows
    @State private var admitted = false

    var body: some View {
        if admitted || containsAnchor {
            rows().onAppear {
                // Replacing a cell can remove its footnote reference. Keep the
                // mounted section and its other cells' selections for the visit.
                if !admitted { admitted = true }
            }
        } else {
            Color.clear.frame(height: estimatedHeight())
                .accessibilityHidden(true)
                .onGeometryChange(for: Bool.self) { geometry in
                    // The table owns horizontal overflow. Only the containing
                    // timeline's vertical bounds decide when a row gets text views.
                    guard let viewport = geometry.bounds(of: .scrollView(axis: .vertical)) else { return true }
                    guard viewport.height > 0 else { return false }
                    return viewport.maxY + viewport.height >= 0
                        && viewport.minY - viewport.height <= geometry.size.height
                } action: { nearby in
                    if nearby { admitted = true }
                }
        }
    }
}

@MainActor
private final class MarkdownTableMeasurementCache {
    private var current: (source: [[[MarkdownSpan]]], metrics: MarkdownTableMetrics)?

    func metrics(for rows: [[[MarkdownSpan]]]) -> MarkdownTableMetrics {
        // Parsed rows share array storage across width proposals. Span equality
        // preserves the exact source bytes when a table is replaced in place.
        if let current, current.source == rows { return current.metrics }
        let result = MarkdownTableMetrics(rows: rows)
        current = (rows, result)
        return result
    }
}

@MainActor
private struct MarkdownTableMetrics {
    let natural: [CGFloat]
    let minimum: [CGFloat]
    let cellWidths: [[CGFloat]]
    let anchorRows: IndexSet

    init(rows: [[[MarkdownSpan]]]) {
        let count = rows.map(\.count).max() ?? 0
        var natural = Array(repeating: CGFloat(23), count: count)
        var minimum = natural
        var anchors = IndexSet()
        let characterWidths = NativeLineWidthCache()
        cellWidths = rows.enumerated().map { rowIndex, row in
            row.enumerated().map { column, spans in
                let cell = NativeMarkdownCellMetrics.measure(spans, weight: rowIndex == 0 ? 500 : 400,
                                                             characterWidths: characterWidths)
                natural[column] = max(natural[column], cell.natural)
                minimum[column] = max(minimum[column], cell.minimum)
                if spans.contains(where: { $0.anchor != nil }) { anchors.insert(rowIndex) }
                return cell.natural
            }
        }
        self.natural = natural
        self.minimum = minimum
        anchorRows = anchors
    }

    func widths(available: CGFloat) -> [CGFloat] {
        let full = natural.reduce(0, +), floor = minimum.reduce(0, +)
        guard full > available else { return natural }
        guard available > floor else { return minimum }
        let ratio = (available - floor) / max(1, full - floor)
        return zip(natural, minimum).map { natural, minimum in minimum + (natural - minimum) * ratio }
    }

    func height(of rows: Range<Int>, widths: [CGFloat]) -> CGFloat {
        // Offscreen rows reserve a wrap estimate from their cached natural
        // widths. Native text, including images, determines each admitted row.
        rows.reduce(CGFloat.zero) { total, row in
            var lines: CGFloat = 1
            for (column, cell) in cellWidths[row].enumerated() {
                lines = max(lines, ceil((cell - 23) / max(1, widths[column] - 22)))
            }
            return total + lines * NativeStreamingPageMetrics.bodyLineHeight(12) + 16
        }
    }
}
