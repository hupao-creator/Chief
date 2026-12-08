import AppKit
import ChiefPluginUI
import ScreenCaptureKit
import SwiftUI
@testable import ChiefApplications

private struct RimPreview: View {
    let fixture: ReportFixture
    let dark: Bool

    var body: some View {
        let size = NativeGeometry.overviewCard
        VStack(alignment: .leading, spacing: 14) {
            Text(dark ? "深色 · 纯黑 35% Clear" : "浅色 · 暖灰白 28% Clear")
                .font(NativeTypography.inter(size: 12, weight: 560))
                .foregroundStyle(.secondary)
            NativeReportCard(props: fixture.props, openThread: {})
                .overviewCardSurface()
                .frame(width: size.width, height: size.height * 2 + NativeGeometry.overviewCardGap)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: dark
            ? [NativePalette.color(0x45494b).swiftUI, NativePalette.color(0x282b2c).swiftUI]
            : [NativePalette.color(0xe0e2e2).swiftUI, NativePalette.color(0xc7cbcd).swiftUI],
            startPoint: .topLeading, endPoint: .bottomTrailing))
        .environment(\.scenePhase, .active)
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}

@MainActor private final class Delegate: NSObject, NSApplicationDelegate {
    let fixture: ReportFixture
    private var window: NSWindow?

    init(fixture: ReportFixture) { self.fixture = fixture }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 816, height: 522),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        self.window = window
        window.title = "Super Thread · 封面包边与时间对比度"
        window.contentMinSize = .init(width: 720, height: 480)
        window.isReleasedWhenClosed = false
        let panes = NSStackView()
        panes.orientation = .horizontal
        panes.spacing = 0
        panes.distribution = .fillEqually
        panes.alignment = .height
        for dark in [false, true] {
            let host = NSHostingView(rootView: RimPreview(fixture: fixture, dark: dark))
            host.sizingOptions = []
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            panes.addArrangedSubview(host)
        }
        window.contentView = panes
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        NSApp.activate()
        if let index = CommandLine.arguments.firstIndex(of: "--snapshot"),
           let path = CommandLine.arguments.dropFirst(index + 1).first {
            // Keep this window at full size while Stage Manager switches the active app.
            let behavior = window.collectionBehavior
            window.collectionBehavior = [.canJoinAllApplications]
            window.level = .floating
            Task {
                defer { window.level = .normal; window.collectionBehavior = behavior }
                do {
                    try await Task.sleep(for: .seconds(7)) // Allow the authored cover timeline to settle.
                    try await capture(window, to: URL(fileURLWithPath: path))
                } catch { NSLog("Preview snapshot failed: %@", String(describing: error)) }
            }
        }
    }

    private func capture(_ window: NSWindow, to url: URL) async throws {
        let available = try await SCShareableContent.currentProcess
        guard let target = available.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * window.backingScaleFactor)
        config.height = Int(window.frame.height * window.backingScaleFactor)
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.showsCursor = false
        config.colorSpaceName = CGColorSpace.sRGB
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: url, options: .atomic)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main private struct App {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NativeTypography.registerFonts()
        let fixture = try ReportFixture(ReportSample.samples[0], now: Date(), setArchived: { _ in })
        let delegate = Delegate(fixture: fixture)
        app.delegate = delegate
        let menu = NSMenu(), item = NSMenuItem(), submenu = NSMenu()
        submenu.addItem(withTitle: "退出预览", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = submenu
        menu.addItem(item)
        app.mainMenu = menu
        withExtendedLifetime(delegate) { app.run() }
    }
}
