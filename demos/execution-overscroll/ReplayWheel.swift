import AppKit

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
