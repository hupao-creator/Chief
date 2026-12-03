// Restored from b478a1f0e; Electron design provenance and adaptations: ../README.md.
import AppKit

/// One logical clock owns the resident face, reading stream, and decorations.
@MainActor struct HistoricalResidentAnimation {
    private var transition = HistoricalResidentTransition()
    private var textStream = HistoricalResidentText()
    private var content = HistoricalResidentContent()
    private var clock = 0.0
    private var lastWall: Double
    private var nextBlink = 3400.0
    private var blinkAt = -Double.infinity
    private var reasoning: HistoricalReasoningContent?
    private var displayedPose: HistoricalResidentPose
    private var blinkFactor = 1.0

    init(now: Double) {
        lastWall = now
        displayedPose = transition.sample(time: 0)
    }

    mutating func update(role: HistoricalResidentRole, reasoning: HistoricalReasoningContent,
                         now: Double, active: Bool) {
        if !active { lastWall = now }
        if self.reasoning == nil {
            transition.settle(role: role, time: clock)
        } else if role != transition.role {
            transition.redirect(role: role, time: clock)
        }
        self.reasoning = reasoning
    }

    mutating func advance(now: Double, active: Bool) {
        let role = transition.role
        let quiet = transition.progress(time: clock) == 1 && (role == .idle || role == .tool)
        let dt = active ? max(0, min(quiet ? 4200 : 64, now - lastWall)) : 0
        lastWall = now; clock += dt
        if role == .reasoning, let reasoning {
            textStream.update(content: reasoning, mode: .glide,
                              length: HistoricalResidentContent.arcSpan * .pi / 180 * 90, now: clock, measure: HistoricalResidentPainter.measure)
            textStream.advance(dt: dt, now: clock, measure: HistoricalResidentPainter.measure)
            content.glyphs = textStream.visible(now: clock)
            transition.setReading(span: textStream.span(), enabled: reasoning.gaze, time: clock)
        } else if role == .tool { content.toolName = "read_file" }
        if clock >= nextBlink {
            blinkAt = clock; nextBlink = clock + (role == .reasoning ? 2200 : 4200)
        }
        displayedPose = transition.sample(time: clock)
        let progress = (clock - blinkAt) / 320
        blinkFactor = progress < 0 || progress > 1 ? 1 : 1 - sin(progress * .pi) * 0.91
        if displayedPose["arcAlpha"] < 0.001 && role != .reasoning {
            content.glyphs = []; textStream = HistoricalResidentText()
        }
        if displayedPose["toolAlpha"] < 0.001 && role != .tool { content.toolName = "" }
    }

    /// Paint in the original 640 × 640, downward-positive coordinate system.
    func paint(in context: CGContext) {
        HistoricalResidentPainter.paint(in: context, pose: displayedPose, content: content, blink: blinkFactor)
    }
}
