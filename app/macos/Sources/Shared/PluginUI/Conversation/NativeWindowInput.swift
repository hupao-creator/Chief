import AppKit

public extension NSWindow {
    /// In native full screen AppKit moves our titlebar controls into a separate
    /// key-capable child. That window carries workspace chrome, even when visible.
    var hasInputOwningChild: Bool {
        let titlebar = styleMask.contains(.fullScreen) ? standardWindowButton(.closeButton)?.window : nil
        return (childWindows ?? []).contains { $0 !== titlebar && $0.isVisible && $0.canBecomeKey }
    }
}
