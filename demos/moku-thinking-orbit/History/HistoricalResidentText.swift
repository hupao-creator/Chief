// Restored from b478a1f0e; Electron design provenance and adaptations: ../README.md.
import Foundation

public enum HistoricalResidentStreamStyle: String, Sendable {
    case glide
    case soft
}

struct HistoricalResidentGlyph: Sendable {
    let value: String
    let position: Double
    let opacity: Double
}

/// Source-position FIFO shared by the resident's circular and straight text.
/// Compare source prefixes by UTF-16 code unit, matching JavaScript string offsets.
struct HistoricalResidentText: Sendable {
    private struct Glyph: Sendable {
        var value: String
        let born: Double
    }

    private var input = ""
    private var segment: String?
    private var mode: HistoricalResidentStreamStyle = .glide
    private var pending = [String]()
    private var glyphs = [Glyph]()
    private var boundaries = [0.0]
    private var latestCount = 0
    private var trailingSpace = false
    private var offset = 0.0
    private var width = 0.0
    private var target = 0.0
    private var length = 0.0

    init() {}

    mutating func update(
        content: HistoricalReasoningContent,
        mode: HistoricalResidentStreamStyle,
        length: Double,
        now: Double,
        measure: (String) -> Double
    ) {
        let nextInput = content.sourceText
        let sameSegment = segment.map { $0.utf16.elementsEqual(content.segmentKey.utf16) } ?? false
        if sameSegment && nextInput.utf16.elementsEqual(input.utf16)
            && mode == self.mode && length == self.length {
            return
        }

        let end = input.utf16.count
        let reset = !sameSegment || !nextInput.utf16.starts(with: input.utf16)
        let latest = content.text.map(String.init)
        latestCount = latest.count
        self.length = length
        target = (length + min(length, latest.reduce(0) { $0 + measure($1) + 1.3 })) / 2
        self.mode = mode

        if reset {
            pending = []
            glyphs = []
            width = 0
            offset = 0
            trailingSpace = false
            append(nextInput)
            feed(now: now, measure: measure, limit: max(1, latest.count))
            offset = max(width, (length + width) / 2)
            feed(now: now, measure: measure)
        } else {
            append((nextInput as NSString).substring(from: end))
            feed(now: now, measure: measure)
        }

        input = nextInput
        segment = content.segmentKey
    }

    mutating func advance(dt: Double, now: Double, measure: (String) -> Double) {
        let obsolete = max(0, min(glyphs.count, glyphs.count + pending.count - latestCount))
        let destination = obsolete > 0 ? min(target, width - boundaries[1]) : target
        let distance = destination - offset
        let direction = distance == 0 ? 0.0 : (distance > 0 ? 1.0 : -1.0)
        offset += direction * min(abs(distance) * (1 - exp(-dt / 72)), 120 * dt / 1000)
        if abs(destination - offset) < 0.02 {
            offset = destination
        }
        var exited = 0
        while exited < obsolete && offset - width + boundaries[exited + 1] <= 0 {
            exited += 1
        }
        if exited > 0 {
            glyphs.removeFirst(exited)
            measureGlyphs(measure)
        }
        if !pending.isEmpty {
            feed(now: now, measure: measure)
        }
    }

    func visible(now: Double) -> [HistoricalResidentGlyph] {
        glyphs.enumerated().compactMap { index, glyph in
            let center = offset - width + (boundaries[index] + boundaries[index + 1]) / 2
            guard center >= 0 && center <= length else { return nil }
            let age = max(0, min(1, (now - glyph.born) / 360))
            let fade = min(1, center / 22, (length - center) / 22)
            return HistoricalResidentGlyph(
                value: glyph.value,
                position: length != 0 ? center / length : 0.5,
                opacity: fade * age * age * (3 - 2 * age)
            )
        }
    }

    func span() -> Double {
        min(length, width) / 90 * 180 / Double.pi
    }

    private mutating func measureGlyphs(_ measure: (String) -> Double) {
        boundaries = [0]
        boundaries.reserveCapacity(glyphs.count + 1)
        for glyph in glyphs {
            boundaries.append(boundaries[boundaries.count - 1] + measure(glyph.value) + 1.3)
        }
        width = boundaries[boundaries.count - 1]
    }

    private mutating func feed(now: Double, measure: (String) -> Double, limit: Int = 112) {
        let before = width
        let count = min(pending.count, max(0, limit - glyphs.count))
        let born = mode == .soft ? now : -Double.infinity
        glyphs.append(contentsOf: pending.prefix(count).map { Glyph(value: $0, born: born) })
        pending.removeFirst(count)
        measureGlyphs(measure)
        offset += width - before
    }

    private mutating func append(_ delta: String) {
        let normalized = Self.normalizedWhitespace((trailingSpace ? " " : "") + delta)
        trailingSpace = normalized.unicodeScalars.last.map(Self.isWhitespace) ?? false
        let addition = Self.trimWhitespace(normalized, fromStart: false)
        guard !addition.isEmpty else { return }
        if let previous = pending.popLast() {
            pending.append(contentsOf: (previous + addition).map(String.init))
        } else if !glyphs.isEmpty {
            let index = glyphs.count - 1
            let joined = (glyphs[index].value + addition).map(String.init)
            glyphs[index].value = joined[0]
            pending.append(contentsOf: joined.dropFirst())
        } else {
            pending.append(contentsOf: Self.trimWhitespace(addition, fromStart: true).map(String.init))
        }
    }

    /// ECMAScript's whitespace set differs from Foundation's whitespace classes.
    private static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0009...0x000D, 0x0020, 0x00A0, 0x1680, 0x2000...0x200A,
             0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            true
        default:
            false
        }
    }

    private static func normalizedWhitespace(_ value: String) -> String {
        var result = String.UnicodeScalarView()
        var wasWhitespace = false
        for scalar in value.unicodeScalars {
            if isWhitespace(scalar) {
                if !wasWhitespace {
                    result.append(" ")
                }
                wasWhitespace = true
            } else {
                result.append(scalar)
                wasWhitespace = false
            }
        }
        return String(result)
    }

    private static func trimWhitespace(_ value: String, fromStart: Bool) -> String {
        if fromStart {
            return String(String.UnicodeScalarView(value.unicodeScalars.drop(while: isWhitespace)))
        }
        var scalars = value.unicodeScalars
        while let last = scalars.last, isWhitespace(last) {
            scalars.removeLast()
        }
        return String(scalars)
    }
}
