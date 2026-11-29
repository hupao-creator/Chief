import AppKit
import ChiefPluginUI
import ChiefUI
import SwiftUI

@MainActor private final class Delegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let host = NSHostingView(rootView: Comparison())
        host.frame = NSRect(origin: .zero, size: NSSize(width: 1160, height: 780))
        host.autoresizingMask = [.width, .height]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: 1160, height: 780)),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Button optical balance"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        NSApp.activate()
        if CommandLine.arguments.contains("--capture") {
            Task {
                do {
                    try await capture(window)
                    NSApp.terminate(nil)
                } catch {
                    FileHandle.standardError.write(Data("Capture failed: \(error)\n".utf8))
                    exit(1)
                }
            }
        }
    }

    private func capture(_ window: NSWindow) async throws {
        try await Task.sleep(for: .milliseconds(900))
        window.displayIfNeeded()
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("evidence", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("optical-balance.png")
        let image = try screenshot(window)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
    }

    /// The window content is captured from its own view, so the study does not
    /// need Screen Recording permission and the glass composites as drawn.
    private func screenshot(_ window: NSWindow) throws -> CGImage {
        guard let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CocoaError(.fileReadUnknown)
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let image = rep.cgImage else { throw CocoaError(.fileWriteUnknown) }
        return image
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main @MainActor private enum OpticalBalanceDemo {
    static func main() throws {
        if CommandLine.arguments.contains("--capture") {
            try prepareIsolatedNativeReplay()
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NativeTypography.registerFonts()
        let menu = NSMenu()
        let item = NSMenuItem()
        item.submenu = NSMenu()
        item.submenu?.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(item)
        app.mainMenu = menu
        let delegate = Delegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
