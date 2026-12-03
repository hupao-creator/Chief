import AppKit
import CoreMedia
import OSLog
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import Vision
@testable import ChiefUI

private struct HoverFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

@MainActor private final class HoverWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private struct SelectableReplayRail: View {
    let filters: [NativeOverviewFilter]
    let cap: CGFloat
    let interactions: NativeOverviewChromeInteractions
    let didSelect: (String) -> Void
    @State private var selectedID: String?

    var body: some View {
        NativeOverviewTagRail(choices: filters.map(NativeOverviewRailChoice.tag), selectedID: selectedID,
            maximumWidth: cap, strings: .init(), onSelect: { choice in
                selectedID = choice.id
                didSelect(choice.id)
            }, onClearUnread: { _ in },
            interactions: interactions)
    }
}

private struct HoverFrame {
    let time: Double
    let pixels: Data
}

// Preserve every complete compositor frame. Decoding and PNG export happen after
// capture so writing a failure receipt cannot interrupt the hover that caused it.
private final class HoverStream: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "chief.replay.rail-hover")
    let roi: CGRect
    private(set) var frames: [HoverFrame] = []
    private var statuses: [Int: Int] = [:]
    private var lastBuffer = CGSize.zero
    var diagnostics: String { "statuses=\(statuses), buffer=\(lastBuffer), crop=\(roi), complete=\(frames.count)" }

    init(roi: CGRect) { self.roi = roi }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let buffer = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int else { return }
        statuses[status, default: 0] += 1
        lastBuffer = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        guard status == SCFrameStatus.complete.rawValue, let stamp = info[.displayTime] as? NSNumber else { return }
        let x = Int(roi.minX), y = Int(roi.minY), w = Int(roi.width), h = Int(roi.height)
        guard x >= 0, y >= 0, x + w <= CVPixelBufferGetWidth(buffer), y + h <= CVPixelBufferGetHeight(buffer) else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { return }
        let pitch = CVPixelBufferGetBytesPerRow(buffer)
        var bytes = Data(count: w * h * 4)
        bytes.withUnsafeMutableBytes { destination in
            for row in 0..<h {
                memcpy(destination.baseAddress! + row * w * 4, address + (y + row) * pitch + x * 4, w * 4)
            }
        }
        var units = mach_timebase_info_data_t()
        mach_timebase_info(&units)
        let time = stamp.doubleValue * Double(units.numer) / Double(units.denom) / 1e9
        frames.append(HoverFrame(time: time, pixels: bytes))
    }
}

private struct RowInk {
    let redX: Double
    let glassRight: Double
    let lowerGlassRight: Double
}

// Read the badge in its own upper strip and the native glass at its midline.
// The distant gray backdrop is sampled on each scanline of the same frame.
private func rowInk(_ frame: HoverFrame, roi: CGRect, centerY: CGFloat, leading: CGFloat,
                    cap: CGFloat, scale: CGFloat) throws -> RowInk {
    let w = Int(roi.width)
    let center = Int(centerY * scale - roi.minY)
    let from = max(0, Int(leading * scale - roi.minX))
    let through = min(w - 4, Int((leading + cap + 7) * scale - roi.minX))
    let result: RowInk? = frame.pixels.withUnsafeBytes { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        var redMin = w, redMax = -1
        // The exposed crown contains only badge ink, even when the selected emoji tints
        // the entire glass red. Its horizontal midpoint tracks the badge center.
        let aboveGlass = Int((OverviewTagMetrics.railDiameter / 2 + 1) * scale)
        for y in (center - Int(28.6 * scale))...(center - aboveGlass) {
            for x in from...through {
                let i = 4 * (y * w + x)
                let b = Int(bytes[i]), g = Int(bytes[i + 1]), r = Int(bytes[i + 2])
                if r > 140 && r - g > 65 && r - b > 50 {
                    redMin = min(redMin, x)
                    redMax = max(redMax, x)
                }
            }
        }
        // Read the midline and a second chord through the lower half of the
        // actual capsule. Both edges must travel with the upper unread badge,
        // including on selected glass tinted by a neutral or colorful emoji.
        func edge(at midline: Int) -> Int? {
            var rightmost = -1
            for y in (midline - 2)...(midline + 2) {
                let bg = 4 * (y * w + w - 2)
                for x in from...through {
                    let i = 4 * (y * w + x)
                    let contrast = max(abs(Int(bytes[i]) - Int(bytes[bg])),
                                       abs(Int(bytes[i + 1]) - Int(bytes[bg + 1])),
                                       abs(Int(bytes[i + 2]) - Int(bytes[bg + 2])))
                    if contrast >= 16 { rightmost = max(rightmost, x) }
                }
            }
            return rightmost >= 0 ? rightmost : nil
        }
        guard redMin <= redMax, let middle = edge(at: center),
              let lower = edge(at: center + Int(10 * scale)) else { return nil }
        func point(_ x: Int) -> Double { (Double(x) + roi.minX) / scale }
        return RowInk(redX: (point(redMin) + point(redMax)) / 2, glassRight: point(middle),
                      lowerGlassRight: point(lower))
    }
    guard let result else { throw HoverFailure("Missing badge or glass pixels at row y=\(centerY)") }
    return result
}

@MainActor func replayRailHover(in original: NSWindow, evidence: URL) async throws {
    let log = Logger(subsystem: "dev.chief.rail-layout-replay", category: "replay")
    log.notice("rail-layout begin")
    defer { log.notice("rail-layout end") }
    let size = CGSize(width: 512, height: 330)
    let window = HoverWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                             backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.hasShadow = false
    window.collectionBehavior.insert(.moveToActiveSpace)
    window.acceptsMouseMovedEvents = true
    window.setFrameOrigin(CGPoint(x: original.frame.midX - size.width / 2, y: original.frame.midY - size.height / 2))
    let originalCursor = CGEvent(source: nil)?.location
    defer {
        window.close()
        original.makeKeyAndOrderFront(nil)
        if let originalCursor { CGWarpMouseCursorPosition(originalCursor) }
    }
    let cap: CGFloat = 189.2
    let labels = ["界面问题", "代码审查", "需要截断的很长的界面设计评审与代码审查"]
    let icons = ["🎨", "🔍", "🧰"], counts = [5, 2, 1]
    let children = labels.indices.map { index in
        var filter = NativeOverviewFilter(tag: labels[index], emoji: icons[index], scope: "/hover", count: 6)
        filter.unreadCount = counts[index]
        return filter
    }
    var measured = [String: CGRect]()
    let interactions = NativeOverviewChromeInteractions()
    var selections = [String]()
    let rail = SelectableReplayRail(filters: children, cap: cap, interactions: interactions) { selections.append($0) }
    let controls = rail.padding(.leading, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlayPreferenceValue(OverviewTagBounds.self) { anchors in
            GeometryReader { proxy in
                Color.clear.onChange(of: anchors.mapValues { proxy[$0] }, initial: true) { _, value in measured = value }
            }.allowsHitTesting(false)
        }
    var canvasClicks = 0
    let root = ZStack {
        Color(white: 0.45).onTapGesture { canvasClicks += 1 }
        OverviewChromeTravel(edge: .leading, interactive: true, travel: nil, content: controls)
    }.environment(\.colorScheme, .light)
        .environment(\._accessibilityReduceMotion, false)
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    window.contentView = host
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    func move(to point: CGPoint) throws {
        let p = CGPoint(x: point.x, y: size.height - point.y)
        guard let screen = NSScreen.screens.first, let event = NSEvent.mouseEvent(with: .mouseMoved,
            location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        else { throw HoverFailure("Cannot create motion") }
        let s = window.convertPoint(toScreen: p)
        guard CGWarpMouseCursorPosition(CGPoint(x: s.x, y: screen.frame.maxY - s.y)) == .success
        else { throw HoverFailure("Could not position the pointer") }
        window.sendEvent(event)
    }
    let away = CGPoint(x: size.width - 15, y: 20)
    try move(to: away)
    try await Task.sleep(for: .milliseconds(400))
    let initial = try children.map { child in
        guard let frame = measured[child.id], abs(frame.width - 46.2) <= 1 else { throw HoverFailure("Missing compact \(child.tag): \(measured)") }
        return frame
    }
    let scale: CGFloat = 2
    guard let target = try await SCShareableContent.currentProcess.windows.first(where: { $0.windowID == window.windowNumber })
    else { throw HoverFailure("Missing replay window") }
    let cfg = SCStreamConfiguration()
    cfg.width = Int(size.width * scale); cfg.height = Int(size.height * scale)
    cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
    cfg.pixelFormat = kCVPixelFormatType_32BGRA
    cfg.showsCursor = false; cfg.ignoreShadowsSingleWindow = true; cfg.ignoreGlobalClipSingleWindow = true
    cfg.queueDepth = 8
    let roi = CGRect(x: (initial[0].minX - 4) * scale, y: (initial[0].minY - 8) * scale,
                     width: (cap + 24) * scale, height: (initial.last!.maxY - initial[0].minY + 16) * scale).integral
    let capture = HoverStream(roi: roi)
    let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target), configuration: cfg, delegate: nil)
    try stream.addStreamOutput(capture, type: .screen, sampleHandlerQueue: capture.queue)
    try await stream.startCapture()
    window.display()
    var events = [(name: String, time: Double)](), widths = [CGFloat]()
    var holds = [String: ClosedRange<Double>]()
    var inputFailures = [String]()
    var closingClick = [String: Any]()
    do {
        let deadline = ContinuousClock.now + .seconds(4)
        while capture.queue.sync(execute: { capture.frames.isEmpty }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        guard capture.queue.sync(execute: { !capture.frames.isEmpty }) else {
            let state = capture.queue.sync { capture.diagnostics }
            throw HoverFailure("Missing initial WindowServer frame: \(state); visible=\(window.isVisible), occlusion=\(window.occlusionState), active=\(NSApp.isActive)")
        }
        try await Task.sleep(for: .milliseconds(250))
        for (name, index, dwell) in [("review", 1, 700), ("ui", 0, 700), ("long", 2, 700),
                                     ("reverse-review", 1, 75), ("reverse-ui", 0, 75), ("reverse-away", -1, 700)] {
            events.append((name, CACurrentMediaTime()))
            if index < 0 {
                try move(to: away)
            } else {
                let x = name == "review" ? initial[index].maxX + 8 : initial[index].midX
                try move(to: CGPoint(x: x, y: initial[index].midY))
            }
            try await Task.sleep(for: .milliseconds(dwell))
            if dwell == 700 && index >= 0 { widths.append(measured[children[index].id]?.width ?? 0) }
        }
        // ScreenCaptureKit delivers on its own queue. Only frames strictly inside these
        // main-thread holds can establish that the submitted glass still travels.
        for (name, point) in [("busy-open", CGPoint(x: initial[2].midX, y: initial[2].midY)), ("busy-close", away)] {
            events.append((name, CACurrentMediaTime()))
            try move(to: point)
            try await Task.sleep(for: .milliseconds(45))
            CATransaction.flush()
            let start = CACurrentMediaTime()
            usleep(230_000)
            holds[name] = start...CACurrentMediaTime()
            try await Task.sleep(for: .milliseconds(500))
        }
        // Select successive mounted controls with the pointer still over the canvas. Each change
        // simultaneously retints, opens the incoming glass and closes the outgoing one.
        for index in [0, 1, 2] {
            events.append(("select-" + String(index), CACurrentMediaTime()))
            try interactions.activate(.semantic, id: children[index].id)
            try await Task.sleep(for: .milliseconds(700))
        }
        let closeStart = CACurrentMediaTime()
        events.append(("press-collapse", closeStart))
        try interactions.activate(.semantic, id: children[1].id)
        let row = initial[2], inside = row.maxX + 12
        var movingEdge: (HoverFrame, RowInk)?
        while CACurrentMediaTime() - closeStart < 0.35 {
            if let sample = capture.queue.sync(execute: { capture.frames.last }), sample.time > closeStart,
               let ink = try? rowInk(sample, roi: roi, centerY: row.midY, leading: row.minX, cap: cap, scale: scale),
               ink.lowerGlassRight > inside + 12 && ink.lowerGlassRight < row.minX + cap - 6 {
                movingEdge = (sample, ink)
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        if let (sample, ink) = movingEdge {
            func click(at x: CGFloat) throws {
                let point = CGPoint(x: x, y: size.height - row.midY)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
                    else { throw HoverFailure("Could not create a click") }
                    window.sendEvent(event)
                }
            }
            let count = selections.count, previousCanvasClicks = canvasClicks
            try click(at: ink.glassRight + 10)
            if selections.count != count { inputFailures.append("An outside click activated the closing capsule") }
            try click(at: inside)
            try await Task.sleep(for: .milliseconds(40))
            closingClick = ["frameTime": sample.time, "glassRight": ink.glassRight, "insideX": inside,
                "outsideX": ink.glassRight + 10, "compactRight": row.maxX, "canvasClicks": canvasClicks - previousCanvasClicks,
                "activated": Array(selections.dropFirst(count))]
            if canvasClicks != previousCanvasClicks + 1 { inputFailures.append("The outside click missed the canvas") }
            if selections.last != children[2].id || selections.count != count + 1 {
                inputFailures.append("The visible part beyond the compact endpoint missed its click")
            }
        } else {
            inputFailures.append("Missing intermediate compositor geometry for the closing-edge click")
        }
        try await Task.sleep(for: .milliseconds(550))
        events.append(("hover-select", CACurrentMediaTime()))
        try move(to: CGPoint(x: initial[0].midX, y: initial[0].midY))
        try await Task.sleep(for: .milliseconds(65))
        try interactions.activate(.semantic, id: children[0].id)
        try await Task.sleep(for: .milliseconds(650))
        try await stream.stopCapture()
    } catch {
        try? await stream.stopCapture()
        throw error
    }
    let frames = capture.queue.sync { capture.frames }
    guard frames.count > 5 else { throw HoverFailure("Too few complete WindowServer frames: \(frames.count)") }
    try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
    var samples = [[String: Any]](), failures = inputFailures, initialInk = [RowInk]()
    var intermediate = [Set<Int>](repeating: [], count: 3), maxDrift = [Double](repeating: 0, count: 3)
    var trackingPhase = "", lastLeadingRowEdge: Double?
    var monotoneReversal = [String: Double]()
    var openingSamples = [String: [(time: Double, edge: Double)]]()
    var selectionEdges = [String: [Double]]()
    var heldEdges = [String: [Double]]()
    var settledTitles = [String: CGImage]()
    let openingRow = ["review": 1, "ui": 0, "long": 2]
    let w = Int(roi.width), h = Int(roi.height)
    let framesDirectory = evidence.appendingPathComponent("rail-hover-frames", isDirectory: true)
    try FileManager.default.createDirectory(at: framesDirectory, withIntermediateDirectories: true)
    for (number, frame) in frames.enumerated() {
        let url = framesDirectory.appendingPathComponent(String(format: "%03d.png", number))
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
        guard let provider = CGDataProvider(data: frame.pixels as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw HoverFailure("Could not preserve frame \(number)")
        }
        try png.write(to: url)
        let phase = events.last { $0.time <= frame.time }?.name ?? "compact"
        if let row = openingRow[phase], row < 2 {
            let title = CGRect(x: (initial[row].maxX - 1) * scale - roi.minX, y: (initial[row].midY - 15) * scale - roi.minY,
                width: (cap - initial[row].width) * scale, height: 30 * scale)
            settledTitles[phase] = image.cropping(to: title.integral)
        }
        if trackingPhase != phase {
            trackingPhase = phase
            lastLeadingRowEdge = nil
        }
        var rows = [[String: Any]]()
        for i in labels.indices {
            do {
                let ink = try rowInk(frame, roi: roi, centerY: initial[i].midY,
                                     leading: initial[i].minX, cap: cap, scale: scale)
                if phase.hasPrefix("select-") {
                    selectionEdges[phase + "-row-" + String(i), default: []].append(ink.lowerGlassRight)
                }
                if i == 2, holds[phase]?.contains(frame.time) == true {
                    heldEdges[phase, default: []].append(ink.glassRight)
                }
                if openingRow[phase] == i {
                    openingSamples[phase, default: []].append((frame.time, ink.glassRight))
                    if let previous = lastLeadingRowEdge {
                        monotoneReversal[phase] = max(monotoneReversal[phase] ?? 0, previous - ink.glassRight)
                    }
                    lastLeadingRowEdge = ink.glassRight
                }
                if number == 0 { initialInk.append(ink) }
                if initialInk.count > i {
                    let start = initialInk[i], delta = ink.glassRight - start.glassRight
                    let drift = max(abs((ink.redX - start.redX) - delta),
                                    abs((ink.lowerGlassRight - start.lowerGlassRight) - delta))
                    maxDrift[i] = max(maxDrift[i], drift)
                    if delta > 4 && delta < (i == 2 ? Double(cap) : 95) - 48 { intermediate[i].insert(Int(delta.rounded())) }
                }
                rows.append(["tag": labels[i], "redCenter": ink.redX, "glassRight": ink.glassRight,
                             "lowerGlassRight": ink.lowerGlassRight])
            } catch { failures.append("Frame \(number): \(error)") }
        }
        samples.append(["frame": number, "time": frame.time, "phase": phase, "rows": rows])
    }
    for i in labels.indices {
        if maxDrift[i] > 3 { failures.append("\(labels[i]): corner drift \(maxDrift[i]) pt") }
        if intermediate[i].count < 2 { failures.append("\(labels[i]): missing intermediate widths") }
    }
    for (phase, reversal) in monotoneReversal where reversal > 2 {
        failures.append("Uninterrupted opening reversed during \(phase) by \(reversal) pt")
    }
    // Chinese glyphs resolve through the system's CJK fallback. Allow two points
    // for font metric and backing-pixel rounding in the mounted SwiftUI title.
    let font = NSFont.systemFont(ofSize: OverviewTagMetrics.chipFont, weight: .semibold)
    let fittedByRow = labels.map {
        min(cap, 46.2 + ceil(($0 as NSString).size(withAttributes: [.font: font]).width) + 13.2)
    }
    let fitted = [fittedByRow[1], fittedByRow[0], fittedByRow[2]]
    if widths.count != 3 || zip(widths, fitted).contains(where: { abs($0 - $1) > 2 }) {
        failures.append("Unexpected fitted widths (review, ui, long): \(widths)")
    }
    // Use the first and last *observed* moving frames of each uninterrupted
    // opening. This is a lower bound, independent of startup latency and refresh
    // rate. At least one opening should span substantially more than the old 150ms.
    var observedMotion = [String: Double]()
    for (phase, row) in openingRow where row < initialInk.count {
        guard let timeline = openingSamples[phase], let settled = timeline.last else { continue }
        let moving = timeline.filter { $0.edge > initialInk[row].glassRight + 0.5 && $0.edge < settled.edge - 0.5 }
        if let first = moving.first, let last = moving.last { observedMotion[phase] = last.time - first.time }
    }
    if (observedMotion.values.max() ?? 0) < 0.20 {
        failures.append("No opening has 200ms of observed intermediate motion: \(observedMotion)")
    }
    for index in labels.indices {
        for row in max(0, index - 1)...index {
            let key = "select-\(index)-row-\(row)"
            let edges = selectionEdges[key] ?? []
            let compact = initialInk.indices.contains(row) ? initialInk[row].lowerGlassRight : 0
            let expanded = compact + fittedByRow[row] - initial[row].width
            let intermediate = edges.filter { $0 > compact + 4 && $0 < expanded - 4 }
            let direction = row == index ? 1.0 : -1.0
            let travel = ((intermediate.last ?? 0) - (intermediate.first ?? 0)) * direction
            if Set(intermediate).count < 3 || travel < 8 {
                failures.append("Glass switched size without tracking the selection during \(key): \(edges)")
            }
        }
    }
    var recognizedTitles = [String: String]()
    for (phase, expected) in [("review", labels[1]), ("ui", labels[0])] {
        if let image = settledTitles[phase] {
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans"]
            try VNImageRequestHandler(cgImage: image).perform([request])
            recognizedTitles[phase] = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined()
        }
        if recognizedTitles[phase]?.contains(expected) != true {
            failures.append("Incomplete settled title for \(phase): \(recognizedTitles[phase] ?? "missing")")
        }
    }
    for (phase, sign) in [("busy-open", 1.0), ("busy-close", -1.0)] {
        let edges = heldEdges[phase] ?? []
        let travel = ((edges.last ?? 0) - (edges.first ?? 0)) * sign
        if Set(edges).count < 3 || travel < 8 { failures.append("Missing compositor travel during \(phase): \(edges)") }
    }
    let receipt: [String: Any] = ["observedIntermediateSeconds": observedMotion,"frames": samples, "fittedWidths": widths, "maximumDriftPoints": maxDrift,
        "recognizedTitles": recognizedTitles, "mainThreadHolds": holds.mapValues { [$0.lowerBound, $0.upperBound] }, "heldGlassEdges": heldEdges,
        "selectionGlassEdges": selectionEdges, "closingClick": closingClick, "expectedFittedWidths": fitted, "openingReversals": monotoneReversal,
        "events": events.map { ["name": $0.name, "time": $0.time] as [String: Any] }, "failures": failures,
        "status": failures.isEmpty ? "passed" : "failed", "scale": scale, "crop": NSStringFromRect(roi)]
    try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
        .write(to: evidence.appendingPathComponent("rail-hover.json"))
    guard failures.isEmpty else { throw HoverFailure(failures.joined(separator: "\n")) }
}
