import AppKit
import SwiftUI
import ChiefPluginUI

private struct Preview: View {
    let reader: Reader
    var body: some View {
        ThreadConversation(threadId: "receipts", title: Execution.history.last!.title, icon: "🧾",
            rows: Execution.history.map { $0.row(reader: reader) }, readingTarget: reader.request)
            .nativeThreadReadingViewport()
            .nativeThreadExecutionPanel(label: "关闭 Thread") { NSApp.keyWindow?.close() }
            .environment(\.nativeThreadUsesLoadingSkeleton, false)
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .environment(\.nativeReadingInteractions, reader.controls)
            .environment(\.nativeReadingInteractionVisit, reader.visit)
    }
}

@MainActor private final class Delegate: NSObject, NSApplicationDelegate {
    var window: ReaderWindow!
    func applicationDidFinishLaunching(_ notification: Notification) {
        window = ReaderWindow(contentRect: CGRect(x: 0, y: 0, width: 838, height: 585),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "门店收据导出 · 玻璃页边标题预览"
        window.contentMinSize = CGSize(width: 480, height: 320)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = NSHostingView(rootView: Preview(reader: window.reader))
        window.center()
        if CommandLine.arguments.contains("--replay") {
            window.orderBack(nil)
            Task {
                await replay(in: window)
                await replayRelatedExecutions(in: window, singleSource: true)
                await replayRelatedExecutions(in: window)
                NSApp.terminate(nil)
            }
        } else {
            window.makeKeyAndOrderFront(nil); NSApp.activate()
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main private struct DemoApp {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        let replaying = CommandLine.arguments.contains("--replay")
        if replaying { try prepareIsolatedNativeReplay() }
        NativeTypography.registerFonts()
        app.setActivationPolicy(replaying ? .accessory : .regular)
        let menu = NSMenu()
        let item = NSMenuItem()
        item.submenu = NSMenu()
        item.submenu?.addItem(withTitle: "退出预览", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(item); app.mainMenu = menu
        let delegate = Delegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
