import AppKit

/// Use the mounted action seat so the replay exercises draft capture, including
/// the admission and marked-text checks shared with a pointer press.
@MainActor @discardableResult
func pressReplaySend(in window: NSWindow) async throws -> NSButton {
    func find(in view: NSView) -> NSButton? {
        guard !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let button = view as? NSButton, button.identifier?.rawValue == "moku-send", button.isEnabled {
            return button
        }
        for child in view.subviews {
            if let button = find(in: child) { return button }
        }
        return nil
    }
    let deadline = ContinuousClock.now + .seconds(5)
    repeat {
        if let root = window.contentView, let button = find(in: root) {
            button.performClick(nil)
            return button
        }
        try await Task.sleep(for: .milliseconds(10))
    } while .now < deadline
    throw NSError(domain: "ChiefReplay", code: 1, userInfo: [NSLocalizedDescriptionKey: "The active window has no enabled Send button"])
}
