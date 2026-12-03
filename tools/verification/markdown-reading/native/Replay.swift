import AppKit
import CryptoKit
import Foundation

@main @MainActor struct MarkdownReadingReplay {
    static func table(rows: Int, run: Int, note: Bool = false) -> String {
        var lines = ["| File | Status | Area | Owner |", "| --- | --- | --- | --- |"]
        for row in 1...rows {
            let ref = note && row == 70 ? " [^details]" : ""
            lines.append("| File \(run)-\(row)\(ref) | Ready \(row) | Area \(row) | Owner \(row) |")
        }
        if note { lines += ["", "[^details]: Resolution for the cited file."] }
        return lines.joined(separator: "\n")
    }

    static func digest(_ source: String) -> String {
        SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func main() throws {
        try prepareIsolatedNativeReplay()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let reader = Reader()
        defer { reader.window.orderOut(nil) }
        let destination = URL(fileURLWithPath: CommandLine.arguments[1])
        var samples: [[String: Any]] = []
        var checks: [String: Bool] = [:]
        var observations: [String: Any] = [:]
        func save() throws {
            let record: [String: Any] = ["samples": samples, "checks": checks, "observations": observations]
            try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
                .write(to: destination, options: .atomic)
        }

        for (index, rows) in [2, 24, 96, 96, 24, 24, 96].enumerated() {
            reader.clear()
            let run = index + 1, source = table(rows: rows, run: index + 1)
            let start = ProcessInfo.processInfo.systemUptime
            reader.mount(source)
            let first = "File \(run)-1", last = "File \(run)-\(rows)"
            let identifiable = reader.wait { reader.visible(reader.text(first)) && reader.visible(reader.text("File")) }
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            // Record the same visible-content endpoint for eager and deferred readers.
            samples.append(["rows": rows, "columns": 4, "warmup": index == 0, "sourceSHA256": digest(source),
                            "sourceBytes": source.utf8.count, "firstVisibleMs": ms, "firstVisible": identifiable,
                            "textViews": reader.texts.count, "tailMountedAtEntry": reader.text(last) != nil])
            checks["firstVisible\(index)"] = identifiable
            try save()
        }

        if let first = reader.text("File 7-1"), let outer = reader.viewports(of: first).last {
            first.setSelectedRange(NSRange(location: 0, length: 4))
            checks["tableEndVisible"] = reader.visit(outer, value: "File 7-96", atEnd: true)
            checks["tableEndLastColumnVisible"] = reader.visible(reader.text("Owner 96"))
            checks["tableStartOnReversal"] = reader.visit(outer, value: "File 7-1", atEnd: false)
            checks["tableSelectionSurvives"] = reader.text("File 7-1") === first && first.selectedRange() == NSRange(location: 0, length: 4)
        } else { checks["tableViewport"] = false }

        // Wide table with a real wrapped first cell. Resize the same mounted reader.
        reader.clear()
        let marker = "Wrap this status message across the changing width"
        let fields = [marker] + (2...12).map { "Column\($0)" }
        let header = (1...12).map { "H\($0)" }.joined(separator: " | ")
        let rule = Array(repeating: "---", count: 12).joined(separator: " | ")
        reader.mount("| \(header) |\n| \(rule) |\n| \(fields.joined(separator: " | ")) |")
        if reader.wait({ reader.visible(reader.text(marker)) }), let cell = reader.text(marker),
           let horizontal = reader.viewports(of: cell).first {
            let wideHeight = cell.frame.height
            reader.window.setContentSize(CGSize(width: 310, height: 560))
            checks["narrowReflow"] = reader.wait { cell.frame.height > wideHeight && horizontal.contentView.documentRect.width > horizontal.contentSize.width + 1 }
            observations["wrappedHeightAt640"] = wideHeight
            observations["wrappedHeightAt310"] = cell.frame.height
            observations["narrowHorizontalRange"] = horizontal.contentView.documentRect.width - horizontal.contentSize.width
            reader.scroll(horizontal, x: horizontal.contentView.documentRect.width)
            checks["horizontalLastColumn"] = reader.wait { horizontal.contentView.bounds.minX > 0 && reader.visible(reader.text("Column12")) }
            reader.scroll(horizontal, x: 0)
            checks["horizontalReturn"] = reader.wait { reader.visible(cell) && horizontal.contentView.bounds.minX < 1 }
        } else { checks["wideTableMounted"] = false }
        try save()

        // A backlink in the final footnote must locate an initially distant table cell.
        reader.clear()
        reader.mount(table(rows: 96, run: 8, note: true))
        if reader.wait({ reader.visible(reader.text("File 8-1")) }),
           let reference = reader.texts.first(where: { $0.string.hasPrefix("File 8-70 ") }),
           let note = reader.texts.first(where: { $0.string.contains("Resolution for the cited file.") }),
           let outer = reader.viewports(of: note).last {
            checks["noteVisibleAtEnd"] = reader.visit(outer, value: note.string, atEnd: true)
            observations["tableBeforeBacklinkY"] = outer.contentView.bounds.minY
            checks["tableBacklink"] = reader.clickFootnote(in: note, returning: true) && reader.wait { reader.visible(reference) }
            observations["tableAfterBacklinkY"] = outer.contentView.bounds.minY
            checks["tableNoteDestination"] = reader.clickFootnote(in: reference, returning: false) && reader.wait { reader.visible(note) }
            observations["tableAfterFootnoteY"] = outer.contentView.bounds.minY
        } else {
            checks["tableFootnoteMounted"] = false
            observations["noteMountDetails"] = reader.texts.map(\.string).filter { $0.contains("8-70") || $0.contains("Resolution") }
        }
        try save()

        reader.clear()
        let sections = (1...84).map { row in row == 42 ? "```swift\n" + String(repeating: "let x = 1\n", count: 40) + "```" : "Section \(row) — 已完成" }
        reader.mount(sections.joined(separator: "\n\n"))
        let start = "Section 1 — 已完成", end = "Section 84 — 已完成"
        if reader.wait({ reader.visible(reader.text(start)) }), let first = reader.text(start),
           let outer = reader.viewports(of: first).last {
            observations["sectionTextViewsAtEntry"] = reader.texts.count
            checks["sectionTailDeferred"] = reader.text(end) == nil
            first.setSelectedRange(NSRange(location: 0, length: 7))
            checks["sectionEnd"] = reader.visit(outer, value: end, atEnd: true)
            checks["sectionReversal"] = reader.visit(outer, value: start, atEnd: false)
            checks["sectionSelectionSurvives"] = reader.text(start) === first && first.selectedRange().length == 7
            reader.window.setContentSize(CGSize(width: 350, height: 560))
            checks["sectionNarrowEnd"] = reader.visit(outer, value: end, atEnd: true)
        } else { checks["sectionViewport"] = false }
        try save()
    }
}
