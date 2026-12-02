import AppKit
import ChiefComposition
import ChiefPluginUI
import Observation
import SwiftUI
@testable import ChiefUI

@MainActor final class Lane {
    let controls = NativeOverviewChromeInteractions()
    let canvas = NativeOverviewCanvasState()
    var ids: Set<String> { Set(canvas.presentedPlacements.map(\.id)) }
    var settled: Bool { !canvas.isLayingOut && canvas.layoutError == nil && ids == canvas.mountedCardIDs }
}

enum SceneChoice: String, CaseIterable {
    case filter = "筛选 Payments"
    case folder = "切换目录"
    case stall = "暂停 130 ms"
    case reverse = "快速反向"
    case reset = "全部卡片"
}

struct DemoError: LocalizedError {
    let detail: String
    var errorDescription: String? { detail }
}

@MainActor @Observable final class Comparison {
    let before = Lane()
    let after = Lane()
    var message = ""
    private var preset: Task<Void, Error>?
    var busy: Bool { preset != nil }
    private var sendingPreset = false
    @ObservationIgnored lazy var selection = DemoOverviewSelection { [weak self] in
        guard let self, !self.sendingPreset else { return }
        self.preset?.cancel()
        if !self.message.isEmpty { self.message = "" }
    }
    private var starts = 0
    @ObservationIgnored private var observation: NSObjectProtocol?

    init() {
        observation = NotificationCenter.default.addObserver(forName: .init("OverviewDemoMotionStart"), object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.starts += 1 }
        }
    }

    let checkout = NativeOverviewFilter(tag: "Checkout", scope: "/Demo/Checkout", count: 0, isDirectory: true).id
    let api = NativeOverviewFilter(tag: "API Platform", scope: "/Demo/API Platform", count: 0, isDirectory: true).id
    let payments = NativeOverviewFilter(tag: "Payments", scope: "/Demo/Checkout", count: 0).id

    func wait(_ description: String, _ predicate: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while !predicate() {
            if ProcessInfo.processInfo.systemUptime >= deadline { throw DemoError(detail: description) }
            try await Task.sleep(for: .milliseconds(10))
        }
        try Task.checkCancellation()
    }

    private func select(_ group: NativeOverviewControlGroup, _ id: String) throws {
        try Task.checkCancellation()
        sendingPreset = true
        defer { sendingPreset = false }
        try before.controls.activate(group, id: id)
    }

    private func settle(_ count: Int) async throws {
        try await wait("两侧的卡片尚未就绪。") {
            before.settled && after.settled && before.ids == after.ids && before.ids.count == count
        }
    }

    private func wholeDirectory(_ id: String) throws {
        if selection.directoryID != id { try select(.directory, id) }
        if selection.choice(in: id) != nil { try select(.directory, id) }
    }

    private func checkoutBoard() async throws {
        try await wait("正在挂载筛选控件。") {
            selection.directoryID != nil && before.controls.mountedIDs(in: .directory).contains(checkout)
                && after.controls.mountedIDs(in: .directory).contains(checkout)
        }
        try wholeDirectory(checkout)
        try await settle(12)
    }

    private func stall() { Thread.sleep(forTimeInterval: 0.130) }

    func perform(_ choice: SceneChoice) async throws {
        guard !busy else { return }
        message = ""
        let task = Task { try await runPreset(choice) }
        preset = task
        defer { preset = nil }
        do { try await task.value } catch is CancellationError {}
    }

    private func runPreset(_ choice: SceneChoice) async throws {
        try await checkoutBoard()
        if choice == .reset { return }
        if choice == .reverse {
            try select(.semantic, payments)
            try await settle(3)
            try await Task.sleep(for: .milliseconds(280))
        }
        let previous = starts
        if choice == .folder { try wholeDirectory(api) }
        else if choice == .reverse { try select(.directory, checkout) }
        else { try select(.semantic, payments) }
        try await wait("两侧转场尚未开始。") { starts >= previous + 2 }
        if choice == .stall {
            try await Task.sleep(for: .milliseconds(105))
            stall()
        } else if choice == .reverse {
            try await Task.sleep(for: .milliseconds(170))
            try select(.semantic, payments)
            try await wait("两侧反向转场尚未开始。") { starts >= previous + 4 }
        }
        try await settle(choice == .folder ? 10 : 3)
    }
}

private struct Preview: View {
    let comparison: Comparison
    private func pane(_ label: String, driver: String, lane: Lane, timeline: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label).font(.title3.weight(.semibold))
                Text(driver).foregroundStyle(.secondary)
            }
            DemoWorkspace(controls: lane.controls, canvas: lane.canvas, selection: comparison.selection)
                .environment(\.overviewDemoTimeline, timeline)
                .preferredColorScheme(.light)
                .background(.ultraThinMaterial)
                .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ForEach(SceneChoice.allCases, id: \.rawValue) { choice in
                    Button(choice.rawValue) {
                        Task { @MainActor in
                            do { try await comparison.perform(choice) }
                            catch { comparison.message = error.localizedDescription }
                        }
                    }.disabled(comparison.busy)
                }
                if !comparison.message.isEmpty { Text(comparison.message).foregroundStyle(.secondary) }
            }
            HStack(spacing: 16) {
                pane("迁移前", driver: "SwiftUI TimelineView", lane: comparison.before, timeline: true)
                pane("迁移后", driver: "Core Animation", lane: comparison.after, timeline: false)
            }
            Text("点击任一侧顶部的目录或左栏标签，两侧同步切换。⇧⌘[ 和 ⇧⌘] 可切换相邻目录。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(minWidth: 980, minHeight: 540)
        .background { NativeOverviewTagSpaceKeys(step: comparison.selection.stepDirectory(forward:)) }
    }
}

@MainActor private final class Delegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    let model = Comparison()
    func applicationDidFinishLaunching(_ notification: Notification) {
        NativeTypography.registerFonts()
        let test = CommandLine.arguments.contains("--self-check")
        let display = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1550, height: 820)
        let size = CGSize(width: min(1792,display.width-32),height: min(870,display.height-70))
        let frame = NSRect(x:display.midX-size.width/2,y:display.midY-size.height/2,width:size.width,height:size.height)
        let win = NSWindow(contentRect:frame,styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
        win.title = "Chief · Overview 转场对照"
        win.appearance = NSAppearance(named:.aqua)
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView:Preview(comparison:model).environment(\.measureOverviewDemoControls, test))
        window = win
        if test {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            Task { @MainActor in
                do {
                    try await checkWindowInput(model, window: win)
                    for choice in [SceneChoice.filter,.folder,.stall,.reverse,.reset] {
                        try await model.perform(choice)
                        print(choice.rawValue, model.before.ids.count, model.after.ids.count)
                    }
                    print("Mounted controls and both canvases settled for all five actions.")
                    exit(0)
                } catch { print(error.localizedDescription); exit(1) }
            }
        } else {
            let main = NSMenu()
            let item = NSMenuItem()
            main.addItem(item)
            let menu = NSMenu()
            menu.addItem(withTitle:"关闭窗口", action:#selector(NSWindow.performClose(_:)), keyEquivalent:"w")
            menu.addItem(withTitle:"退出对照演示", action:#selector(NSApplication.terminate(_:)), keyEquivalent:"q")
            item.submenu = menu
            NSApp.mainMenu = main
            NSApp.activate(ignoringOtherApps:true)
            win.makeKeyAndOrderFront(nil)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main private struct OverviewMotionDemo {
    @MainActor static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(CommandLine.arguments.contains("--self-check") ? .accessory : .regular)
        let delegate=Delegate()
        app.delegate=delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
