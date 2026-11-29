import AppKit
import ScreenCaptureKit

struct ReplayError: Error, CustomStringConvertible { let description: String }

@MainActor func postWheel(in window: NSWindow, at point: CGPoint, dy: Int, phase: NSEvent.Phase,
                          momentum: Int64 = 0, dx: Int = 0) async throws {
    guard let cg = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 0, pressure: 0)?.cgEvent else { throw ReplayError(description: "Missing event") }
    cg.type = .scrollWheel
    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
    cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
    let cgPhase: CGScrollPhase? = switch phase {
    case .began: .began
    case .changed: .changed
    case .ended: .ended
    case .cancelled: .cancelled
    default: nil
    }
    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(cgPhase?.rawValue ?? 0))
    cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
    guard let event = NSEvent(cgEvent: cg), event.window === window, event.phase == phase,
          event.scrollingDeltaY == CGFloat(dy), event.momentumPhase.isEmpty == (momentum == 0)
    else { throw ReplayError(description: "Unexpected AppKit wheel packet for \(phase.rawValue), dy \(dy), momentum \(momentum)") }
    NSApp.postEvent(event, atStart: false)
    try await Task.sleep(for: .milliseconds(22))
}

@MainActor func captureWindow(_ window: NSWindow, to url: URL) async throws {
    guard let target = try await SCShareableContent.currentProcess.windows.first(where: {
        $0.windowID == CGWindowID(window.windowNumber)
    }) else { throw ReplayError(description: "Demo window unavailable for capture") }
    let config = SCStreamConfiguration()
    config.width = Int(window.frame.width * 2); config.height = Int(window.frame.height * 2)
    config.ignoreShadowsSingleWindow = true; config.showsCursor = false
    let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target),
                                                          configuration: config)
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
}

@MainActor func replay(in window: ReaderWindow) async {
    let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("evidence")
    var observations: [[String: Any]] = []
    func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw ReplayError(description: message) }
    }
    func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    func viewport(_ index: Int) throws -> NSScrollView {
        guard let scroll = window.reader.markers.allObjects.first(where: {
            $0.active && $0.id == Execution.history[index].id && $0.window === window
        })?.enclosingScrollView else {
            throw ReplayError(description: "No active mounted timeline for row \(index + 1)")
        }
        return scroll
    }
    func record(_ scenario: String, _ index: Int) throws {
        let scroll = try viewport(index)
        let clip = scroll.contentView
        let edges = Reader.limits(of: clip)
        observations.append(["scenario": scenario, "row": index + 1, "title": Execution.history[index].title,
                             "offset": clip.bounds.minY, "top": edges.lowerBound, "bottom": edges.upperBound,
                             "pull": window.reader.pull?.distance ?? 0, "armed": window.reader.pull?.armed ?? false])
    }
    func wheel(_ dy: Int, _ phase: NSEvent.Phase, momentum: Int64 = 0, dx: Int = 0) async throws {
        let point = CGPoint(x: window.contentLayoutRect.midX, y: window.contentLayoutRect.midY)
        try await postWheel(in: window, at: point, dy: dy, phase: phase, momentum: momentum, dx: dx)
    }
    func moveToEdge(_ index: Int, top: Bool, release: Bool = true) async throws {
        let clip = try viewport(index).contentView
        let edges = Reader.limits(of: clip)
        let target = top ? edges.lowerBound : edges.upperBound
        try await wheel(0, .began)
        for _ in 0..<120 {
            let difference = target - clip.bounds.minY
            if abs(difference) < 1 { break }
            let dy = Int(min(45, max(1, abs(difference).rounded())))
            try await wheel(difference > 0 ? -dy : dy, .changed)
        }
        try require(abs(clip.bounds.minY - target) < 1 && window.reader.pull == nil,
                    "Ordinary scrolling must reach the edge without a pull (\(clip.bounds.minY), expected \(target))")
        if release { try await wheel(0, .ended) }
    }
    func shot(_ name: String) async throws {
        try await captureWindow(window, to: output.appendingPathComponent(name + ".png"))
    }
    func drag(_ dy: Int, release: NSEvent.Phase = .ended) async throws {
        try await wheel(0, .began)
        for _ in 0..<4 { try await wheel(dy, .changed) }
        try await wheel(0, release)
        try await pause(650)
    }
    func arrival(_ index: Int) throws {
        let clip = try viewport(index).contentView
        try require(abs(clip.bounds.minY - Reader.limits(of: clip).lowerBound) < 2, "Destination must land at its heading")
        try record("arrived at heading", index)
    }
    func turnFromTable() async throws {
        try await moveToEdge(3, top: false)
        let timeline = try viewport(3)
        // The only nested viewport in this reply is its final Markdown table.
        // Start a fresh contact on a cell, as an actual AppKit hit test sees it.
        let clip = timeline.contentView
        let point = clip.convert(CGPoint(x: clip.bounds.midX - 200, y: clip.bounds.maxY - 65), to: nil)
        guard let content = window.contentView,
              let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point),
              let table = (hit as? NSScrollView) ?? hit.enclosingScrollView,
              table !== timeline, table.isDescendant(of: timeline) else {
            throw ReplayError(description: "Expected wheel input to hit the nested Markdown table")
        }
        func tableWheel(_ dy: Int, _ phase: NSEvent.Phase, dx: Int = 0) async throws {
            try await postWheel(in: window, at: point, dy: dy, phase: phase, dx: dx)
        }
        try await tableWheel(0, .began)
        try await tableWheel(-12, .changed, dx: -60)
        try require(window.reader.pull == nil, "A horizontal table swipe started a page turn")
        try await tableWheel(0, .ended)
        let bottom = Reader.limits(of: clip).upperBound
        // AppKit may still be settling elastic travel after the previous contact.
        for _ in 0..<40 {
            if abs(clip.bounds.minY - bottom) < 0.5 { break }
            try await pause(25)
        }
        try require(abs(clip.bounds.minY - bottom) < 0.5, "The table gesture did not settle at the bottom")
        try await tableWheel(0, .began)
        try await tableWheel(36, .changed)
        try await tableWheel(0, .ended)
        let remaining = bottom - clip.bounds.minY
        try require(remaining > 1 && window.reader.pull == nil, "Table blocked ordinary vertical scrolling")
        try await tableWheel(0, .began)
        try await tableWheel(-Int(remaining.rounded()), .changed)
        try require(abs(clip.bounds.minY - bottom) < 1 && window.reader.pull == nil,
                    "The event reaching the bottom over the table must scroll the document")
        try record("table contact reached the bottom", 3)
        try await tableWheel(-60, .changed)
        try require(window.reader.pull?.index == 4 && window.reader.pull?.distance == 60,
                    "Bottom pull over table did not preview next run (offset \(clip.bounds.minY), bottom \(bottom))")
        try record("table contact previewed next run at 60 points", 3)
        try await tableWheel(-84, .changed)
        try require(window.reader.pull?.armed == true, "Table pull did not arm at 144 points")
        try record("bottom pull beginning inside the Markdown table", 3)
        try await shot("table-next")
        try await tableWheel(0, .ended)
        try await pause(650)
        try arrival(4)
    }
    do {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await pause(1400)
        try arrival(2)
        try await shot("reading")
        let restingClip = try viewport(2).contentView
        let originalOffset = restingClip.bounds.minY
        try await wheel(0, .began)
        for _ in 0..<4 { try await wheel(36, .changed) }
        try require(window.reader.pull?.armed == true && abs(restingClip.bounds.minY - originalOffset) < 1,
                    "The top preview must arm over the stationary document")
        try await shot("top-overlay")
        try await wheel(0, .cancelled)
        try await pause(450)
        try require(window.reader.pull == nil, "Cancelled overlay remained mounted")
        try await moveToEdge(2, top: false)
        try record("ordinary scroll to bottom", 2)
        try await wheel(-54, [], momentum: 1)
        try await wheel(-48, [], momentum: 2)
        try await wheel(0, [], momentum: 3)
        try await pause(500)
        try require(window.reader.pull == nil, "Momentum exposed a pull")
        try record("momentum alone", 2)
        try await drag(-24)
        try record("96-point release stays on page", 2)
        try await drag(-40, release: .cancelled)
        try record("system cancel after threshold", 2)

        try await wheel(0, .began)
        for _ in 0..<4 { try await wheel(-36, .changed) }
        try require(window.reader.pull?.armed == true, "Expected bottom to arm")
        try await wheel(5, .changed)
        try require(window.reader.pull?.armed == true, "Minor reverse jitter disarmed the hint")
        try await wheel(28, .changed)
        try require(window.reader.pull?.armed == false, "Reversing must disarm")
        try await wheel(0, .ended)
        try await pause(500)
        try record("reverse and release", 2)

        // Reversing can scroll back into the text. Reach the bottom again
        // before measuring a fresh, exact outward distance.
        try await moveToEdge(2, top: false, release: false)
        try await wheel(-60, .changed)
        try require(window.reader.pull?.index == 3 && window.reader.pull?.armed == false, "Wrong next target")
        try await shot("next")
        try record("title partially visible after 60 points", 2)
        try await wheel(-83, .changed)
        try require(window.reader.pull?.armed == false, "143 points must still be a preview")
        try await wheel(-1, .changed)
        try require(window.reader.pull?.armed == true, "Next never armed")
        try record("release to open at 144 points", 2)
        try await shot("release")
        try await wheel(0, .ended)
        try await wheel(-80, [], momentum: 1)
        try await wheel(-80, [], momentum: 2)
        try await wheel(0, [], momentum: 3)
        try await pause(650)
        try arrival(3)
        try await shot("destination")
        try await moveToEdge(3, top: false, release: false)
        for _ in 0..<4 { try await wheel(-36, .changed) }
        try require(window.reader.pull?.armed == true, "Continued direct scroll must arm at the edge")
        try record("continued the same gesture beyond the bottom", 3)
        try await wheel(0, .ended)
        try await pause(650)
        try arrival(4)
        let shortClip = try viewport(4).contentView
        let shortLimits = Reader.limits(of: shortClip)
        try require(shortLimits.upperBound - shortLimits.lowerBound < 1, "Expected a short execution")
        func endpoint(_ index: Int, delta: Int) async throws {
            try await wheel(0, .began)
            for _ in 0..<5 {
                try await wheel(delta, .changed)
                try require(window.reader.pull == nil, "Endpoint exposed an unavailable neighbor")
            }
            try record("outward pull at endpoint", index)
            try await wheel(0, .ended)
            try await pause(600)
            try record("released endpoint", index)
        }
        try await endpoint(4, delta: -38)
        try await wheel(0, .began)
        for _ in 0..<4 { try await wheel(36, .changed) }
        try require(window.reader.pull?.index == 3 && window.reader.pull?.armed == true, "Wrong previous target")
        try await shot("previous")
        try await wheel(0, .ended)
        try await pause(650)
        try arrival(3)
        for index in (0...2).reversed() {
            try await drag(36)
            try arrival(index)
        }
        try await endpoint(0, delta: 38)
        // The recording starts on this short first execution. Exercise small
        // high-frequency deltas, including sideways drift while fingers stay down.
        try await wheel(0, .began)
        for _ in 0..<9 {
            try await wheel(-6, .changed, dx: 16)
        }
        try require(window.reader.pull == nil, "Horizontal swipe accumulated vertical navigation")
        try await wheel(0, .ended)
        try await pause(400)
        try await wheel(0, .began)
        for _ in 0..<22 {
            try await wheel(-7, .changed, dx: 1)
            try await wheel(0, .changed, dx: 3)
        }
        try require(window.reader.pull?.armed == true && window.reader.pull?.index == 1,
                    "Short first execution lost progress during a continuous diagonal pull")
        try record("short first page, continuous pull with sideways drift", 0)
        try await shot("short-next")
        try await wheel(0, .ended, momentum: 1)
        try await wheel(-42, [], momentum: 2)
        try await wheel(0, [], momentum: 3)
        try await pause(650)
        try arrival(1)
        for index in 1...3 {
            if index != 1 {
                try await moveToEdge(index - 1, top: false)
                try await drag(-36)
            }
            let clip = try viewport(index).contentView
            let edges = Reader.limits(of: clip)
            try require(edges.upperBound - edges.lowerBound > 150, "Expected a long execution")
            try record("scrollable execution", index)
        }
        try await turnFromTable()

        // Preview the same long title from either side at the minimum window width.
        window.setContentSize(CGSize(width: 480, height: 585))
        window.contentView?.layoutSubtreeIfNeeded()
        try await wheel(0, .began)
        try await wheel(144, .changed)
        try require(window.reader.pull?.armed == true && window.reader.pull?.index == 3, "Missing narrow top preview")
        try await shot("narrow-top")
        try await wheel(0, .ended)
        try await pause(650)
        try arrival(3)
        try await drag(36)
        try arrival(2)
        try await moveToEdge(2, top: false, release: false)
        try await wheel(-144, .changed)
        try require(window.reader.pull?.armed == true && window.reader.pull?.index == 3, "Missing narrow bottom preview")
        try await shot("narrow-bottom")
        try await wheel(0, .ended)
        try await pause(650)
        try arrival(3)
        try JSONSerialization.data(withJSONObject: observations, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("replay.json"))
    } catch {
        let message = "\(error)\n\(observations)\n"
        try? message.write(to: output.appendingPathComponent("failure.txt"), atomically: true, encoding: .utf8)
    }
}
