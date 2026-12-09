import AppKit
import ChiefHarnessCodex
import ChiefPluginUI
import QuartzCore
import SwiftUI

@MainActor @Observable final class DemoState {
    var origin = CACurrentMediaTime()
    var running = true {
        didSet { if running && !oldValue { origin = CACurrentMediaTime() } }
    }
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
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Agent Thread 标题扫光").font(.system(size: 21, weight: .semibold))
                    Text("扫光 \(SweepTiming.travel, specifier: "%.1f") 秒　·　停驻 \(SweepTiming.rest, specifier: "%.1f") 秒")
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
        .padding(32)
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
        let badge = ThreadCardProviderStatus(label: state.running ? "Codex · 运行中" : "Codex",
                                             emoji: "🎞️", emojiUsesLiquidGlass: true)
        return VStack(alignment: .leading, spacing: 10) {
            HarnessThreadCard(identity: identity, presentation: presentation, status: status,
                              providerStatus: AnyView(badge),
                              harnessLogo: AnyView(plugin.logo(size: 12)))
                .overviewAgentCardSurface()
                .clipShape(.rect(cornerRadius: NativeGeometry.overviewCardRadius))
                .frame(width: size.width, height: size.height)
                .overlay {
                    RoundedRectangle(cornerRadius: NativeGeometry.overviewCardRadius)
                        .strokeBorder(palette.line.swiftUI.opacity(0.68), lineWidth: 0.6)
                        .allowsHitTesting(false)
                    ZStack {
                        if state.running {
                            TitleReflection(title: title, size: size, origin: state.origin)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: 0.35), value: state.running)
                }
                .environment(\.threadCardProviderColor, plugin.themeColor ?? palette.provider.swiftUI)
            Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 4)
        }
    }
}

@MainActor private final class Delegate: NSObject, NSApplicationDelegate {
    private let state = DemoState()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let capturing = CommandLine.arguments.contains("--capture")
        let window: NSWindow
        if capturing {
            state.running = false
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.hidesOnDeactivate = false
            window = panel
        } else {
            window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        }
        window.title = "Chief · Agent Thread 标题扫光"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: Demo(state: state) { [weak window] dark in
            window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        })
        window.contentView = host
        window.setContentSize(host.fittingSize)
        self.window = window

        if capturing {
            // The compositor needs a sliver on a display to deliver live frames.
            guard let screen = NSScreen.screens.max(by: { $0.frame.maxX < $1.frame.maxX }) else {
                FileHandle.standardError.write(Data("录制需要可用的显示器。\n".utf8))
                exit(1)
            }
            window.setFrameOrigin(CGPoint(x: screen.frame.maxX - 2, y: screen.frame.midY - window.frame.height / 2))
            window.ignoresMouseEvents = true
            window.orderBack(nil)
            Task {
                do {
                    try await recordPreview(window: window, state: state)
                    NSApp.terminate(nil)
                } catch {
                    FileHandle.standardError.write(Data("录制失败：\(error)\n".utf8))
                    exit(1)
                }
            }
        } else {
            window.center()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(nil)
            NSApp.activate()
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
        app.setActivationPolicy(CommandLine.arguments.contains("--capture") ? .accessory : .regular)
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
