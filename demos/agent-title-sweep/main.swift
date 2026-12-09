import AppKit
import ChiefHarnessCodex
import ChiefPluginUI
import SwiftUI

@MainActor @Observable final class DemoState {
    var running = true
    var dark = true
}

private struct Demo: View {
    @Bindable var state: DemoState
    let setAppearance: (Bool) -> Void

    private let plugin = CodexHarnessPlugin()
    private let palette = NativePalette.overview
    private let presentation: ThreadCardPresentation = {
        let cell = ThreadCardSize(cols: 1, rows: 1)
        let projection = ThreadCardProjection.standard(identity: .init(usage: .init(parts: [
            .init(suffix: "tokens", id: "tokens", value: "12.8K", numericValue: 12_800)
        ])), extensions: [])
        return .init(projection: projection, composition: .slots(size: cell, identitySize: cell, slots: [],
                     key: "title-sweep"), size: cell, key: "title-sweep")
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Agent Thread 标题扫光").font(.system(size: 21, weight: .semibold))
                    Text("标题、徽章和卡边每 2.8 秒扫过一轮")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 24)
                Toggle("运行中", isOn: $state.running).toggleStyle(.switch)
                Toggle("深色", isOn: $state.dark).toggleStyle(.switch)
            }
            HStack(alignment: .top, spacing: NativeGeometry.overviewCardGap) {
                sample("常规标题", title: "整理 Agent Thread 发布说明",
                       excerpt: "整理交互入口和动效细节，准备发布说明。")
                sample("长标题 · 单行截断", title: "整理 Agent Thread 的发布说明，并核对所有状态与跨窗口导航行为",
                       excerpt: "核对长标题在卡片右上角徽章前截断时的字形与扫光。")
            }
        }
        .padding(28)
        .fixedSize()
        .background(palette.canvas.swiftUI)
        .environment(\.scenePhase, .active)
        .onChange(of: state.dark) { _, dark in setAppearance(dark) }
    }

    private func sample(_ caption: String, title: String, excerpt: String) -> some View {
        let size = NativeGeometry.overviewCard
        let identity = ThreadCardIdentityView(title: title,
            harness: .init(label: "Codex", logoSource: plugin.logoSource),
            model: "gpt-6.2-sol", effort: "High", runtime: .init(startedAt: 0, endedAt: 84_000),
            excerpt: excerpt)
        let status: ThreadCardStatusProjection = state.running
            ? .init(kind: .running, label: "运行中") : .init(kind: .idle, label: "空闲")
        return VStack(alignment: .leading, spacing: 8) {
            DemoAgentCard(identity: identity, presentation: presentation, status: status, emoji: "🎞️")
                .frame(width: size.width, height: size.height)
                .overlay(alignment: .topLeading) {
                    if state.running {
                        TitleReflection(title: title, cardWidth: size.width,
                                        tint: plugin.themeColor ?? palette.provider.swiftUI)
                    }
                }
            Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 4)
        }
    }
}

@MainActor private final class Delegate: NSObject, NSApplicationDelegate {
    private let state = DemoState()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: .zero,
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Chief · Agent Thread 标题扫光"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: Demo(state: state) { [weak window] dark in
            window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        })
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        NSApp.activate()

        if CommandLine.arguments.contains("--capture") {
            Task {
                do {
                    try await recordPreview(window: window, state: state)
                    NSApp.terminate(nil)
                } catch {
                    FileHandle.standardError.write(Data("录制失败：\(error)\n".utf8))
                    exit(1)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main private struct TitleSweepDemo {
    @MainActor static func main() throws {
        if CommandLine.arguments.contains("--capture") {
            try prepareIsolatedNativeReplay()
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NativeTypography.registerFonts()
        let menu = NSMenu()
        let item = NSMenuItem()
        item.submenu = NSMenu()
        item.submenu?.addItem(withTitle: "退出标题扫光预览", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(item)
        app.mainMenu = menu
        let delegate = Delegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
