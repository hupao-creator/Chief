import AppKit
import ChiefPluginAPI
@testable import ChiefPluginUI

/// AppKit finishes its launch-time window restoration before the recorder
/// orders its panel. Ordering a window during that pass can foreground its app.
@MainActor final class ReadingReplayForeground: NSObject, NSApplicationDelegate {
    private let capture: @MainActor (ReadingReplayForeground) async throws -> Void
    private let initialOwner: NSRunningApplication?
    private let initialPolicy: NSApplication.ActivationPolicy
    private let initiallyActive: Bool
    private var launchedPolicy: NSApplication.ActivationPolicy?
    private var becameActive = false

    static func run(_ capture: @escaping @MainActor (ReadingReplayForeground) async throws -> Void) {
        let app = NSApplication.shared
        let recorder = ReadingReplayForeground(app: app, capture: capture)
        app.delegate = recorder
        withExtendedLifetime(recorder) { app.run() }
    }

    private init(app: NSApplication, capture: @escaping @MainActor (ReadingReplayForeground) async throws -> Void) {
        self.capture = capture
        initialOwner = NSWorkspace.shared.frontmostApplication
        initialPolicy = app.activationPolicy()
        initiallyActive = app.isActive
        super.init()
    }

    var unchanged: Bool {
        let owner = initialOwner?.processIdentifier
        return owner != nil && owner != ProcessInfo.processInfo.processIdentifier
            && initialPolicy == .accessory && launchedPolicy == .accessory && !initiallyActive && !becameActive
            && owner == NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    func applicationDidBecomeActive(_ notification: Notification) { becameActive = true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        launchedPolicy = NSApp.activationPolicy()
        Task { @MainActor in
            var status: Int32 = 0
            do { try await capture(self) }
            catch { print("Reading replay failed:", error); status = 1 }
            do { try writeReceipt() }
            catch { print("Could not save foreground receipt:", error); status = 1 }
            if status != 0 { exit(status) }
            NSApp.terminate(nil)
        }
    }

    private func writeReceipt() throws {
        let finalOwner = NSWorkspace.shared.frontmostApplication
        let receipt: [String: Any] = [
            "replayPID": ProcessInfo.processInfo.processIdentifier,
            "initialPID": initialOwner?.processIdentifier as Any, "initialBundle": initialOwner?.bundleIdentifier as Any,
            "finalPID": finalOwner?.processIdentifier as Any, "finalBundle": finalOwner?.bundleIdentifier as Any,
            "initialPolicy": initialPolicy.rawValue, "didFinishLaunchingPolicy": launchedPolicy?.rawValue as Any,
            "activeAtStart": initiallyActive, "didBecomeActive": becameActive, "foregroundUnchanged": unchanged,
        ]
        let directory = Bundle.main.bundleURL.deletingLastPathComponent()
        try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("foreground.json"), options: .atomic)
    }
}

@MainActor func pressReadingPanelClose(in window: NSWindow, identifier: String) throws {
    func anchor(_ view: NSView) -> NSView? {
        if view.identifier?.rawValue == identifier { return view }
        return view.subviews.lazy.compactMap(anchor).first
    }
    guard let root = window.contentView, let panel = anchor(root) else { throw PluginContractError("Missing panel frame \(identifier)") }
    let bounds = panel.convert(panel.bounds, to: nil)
    let inset = NativeReadingPanelCloseButton.edgeInset + NativeReadingPanelCloseButton.diameter / 2
    let point = NSPoint(x: bounds.minX + inset, y: bounds.maxY - inset)
    clickReplayWindow(window, at: point)
}

@MainActor func clickReplayWindow(_ window: NSWindow, at point: NSPoint) {
    func mouse(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    let up = mouse(.leftMouseUp)
    NSApp.postEvent(up, atStart: true)
    window.sendEvent(mouse(.leftMouseDown))
    if NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false) === up {
        _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
        window.sendEvent(up)
    }
}
