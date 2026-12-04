import AppKit
import Observation
import SwiftUI
import WebKit

public enum NativeVimPage: Hashable {
    case inactive, overview, members, thread, report, source

    var numbers: NativeNumberLayer? {
        switch self {
        case .overview: .overview
        case .members: .members
        case .report, .source: .sources
        default: nil
        }
    }
}
public enum NativeNumberLayer: Hashable { case overview, members, sources }
public enum NativeVimScroll: String { case up, down, halfUp, halfDown, start, end }
public enum NativeVimCommand {
    case top(Int), filter(Int), pan(Int), history(Int), scroll(NativeVimScroll), compose, leaveEditor, back
}

/// The Report's isolated HTML document can accept reading commands when its
/// first responder is the page. Embedded editors and other WebViews own their keys.
@MainActor public protocol NativeVimWebInput: AnyObject {
    var acceptsVimReading: Bool { get }
}

@MainActor @Observable
public final class NativeVimNavigation {
    public private(set) var numbers: NativeNumberLayer?
    fileprivate(set) var help = false
    private var labels: [NativeNumberKey: String] = [:]
    @ObservationIgnored private var selection: [String: (NativeNumberKey, NativeVimRegion)] = [:]
    @ObservationIgnored private let regions = NSHashTable<NativeVimRegion>.weakObjects()
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var gatherScheduled = false
    @ObservationIgnored private var digits = ""
    @ObservationIgnored private var gPressed: ContinuousClock.Instant?
    @ObservationIgnored private var commandHeld = false
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var currentPage: () -> NativeVimPage = { .inactive }
    @ObservationIgnored var shell: (NativeVimCommand) -> Bool = { _ in false }
    public init() {}

    func register(_ region: NativeVimRegion) {
        regions.add(region)
        if numbers != nil && selection.isEmpty { scheduleGather() }
    }
    func label(for key: NativeNumberKey) -> String? { labels[key] }

    private func scheduleGather() {
        guard !gatherScheduled else { return }
        gatherScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            gatherScheduled = false
            guard let layer = numbers, selection.isEmpty, let window, window.isKeyWindow else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            let entries = regions.allObjects.compactMap { region -> (NativeNumberKey, NativeVimRegion, CGRect)? in
                guard let key = region.key, key.layer == layer, let frame = region.visibleFrame(in: window),
                      region.available() else { return nil }
                return (key, region, frame)
            }.sorted { a, b in
                let ay = a.2.maxY.rounded(), by = b.2.maxY.rounded()
                return ay == by ? a.2.minX < b.2.minX : ay > by
            }
            var seen = Set<NativeNumberKey>()
            let unique = entries.filter { seen.insert($0.0).inserted }
            let width = String(unique.count).count
            var next = [NativeNumberKey: String]()
            for (index, entry) in unique.enumerated() {
                let label = String(format: "%0*d", width, index + 1)
                next[entry.0] = label
                selection[label] = (entry.0, entry.1)
            }
            if !next.isEmpty { labels = next }
        }
    }
    func cancel() {
        pending?.cancel(); pending = nil
        numbers = nil; digits = ""; selection.removeAll(); labels.removeAll()
        gPressed = nil
    }
    public func leaveComposer(in window: NSWindow?) {
        window?.makeFirstResponder(nil)
        _ = shell(.leaveEditor)
    }

    func deactivate() { cancel(); commandHeld = false; help = false }

    func choose(_ key: NativeNumberKey) {
        guard let window, currentPage().numbers == key.layer, let label = labels[key],
              let (_, region) = selection[label], region.key == key, region.available(),
              region.visibleFrame(in: window) != nil else { cancel(); return }
        let action = region.open
        cancel()
        action()
    }
    private func eligible(_ window: NSWindow) -> Bool {
        guard window.isKeyWindow, NSApp.modalWindow == nil, window.attachedSheet == nil,
              !window.hasInputOwningChild,
              currentPage() != .inactive else { return false }
        if let text = window.firstResponder as? NSTextView, text.isEditable { return false }
        if let client = window.firstResponder as? NSTextInputClient, client.hasMarkedText() { return false }
        var view = window.firstResponder as? NSView
        var web = false
        while let node = view {
            if node is WKWebView { web = true }
            if let report = node as? NativeVimWebInput { return report.acceptsVimReading }
            view = node.superview
        }
        return !web
    }

    func handle(_ event: NSEvent) -> Bool {
        guard let window, window.isKeyWindow, event.window === window || event.window == nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.type == .flagsChanged {
            if modifiers == [.command], !commandHeld, event.keyCode == 54 || event.keyCode == 55 {
                commandHeld = true
                guard !help, eligible(window), let layer = currentPage().numbers else { return false }
                pending = Task { [weak self, weak window] in
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                    guard let self, let window, eligible(window), currentPage().numbers == layer else { return }
                    numbers = layer
                    scheduleGather()
                }
            } else if modifiers != [.command] {
                if !modifiers.contains(.command) { commandHeld = false }
                cancel()
            }
            return false
        }
        pending?.cancel(); pending = nil
        guard event.type == .keyDown, eligible(window) else { cancel(); return false }
        if help {
            if event.keyCode == 53 || event.characters == "?" { help = false; return true }
            return false
        }
        if numbers != nil {
            if event.keyCode == 53 { cancel(); return true }
            if !selection.isEmpty, modifiers == [.command], let typed = event.charactersIgnoringModifiers, typed.utf8.count == 1,
               let digit = typed.utf8.first, (48...57).contains(digit) {
                guard !event.isARepeat else { return true }
                digits += typed
                if let (key, _) = selection[digits] { choose(key) }
                else if !selection.keys.contains(where: { $0.hasPrefix(digits) }) { cancel() }
                return true
            }
            cancel()
        }
        guard modifiers.isSubset(of: [.shift]) else { gPressed = nil; return false }
        let page = currentPage()
        let text = event.characters ?? ""
        let previousG = gPressed
        gPressed = nil
        if text == "?" { help = true; return true }
        let command: NativeVimCommand
        if event.keyCode == 53 { command = .back }
        else if text == "i" { command = .compose }
        else if page == .overview {
            switch (event.keyCode, text) {
            case (_, "h") where modifiers.isEmpty: command = .top(-1)
            case (_, "l") where modifiers.isEmpty: command = .top(1)
            case (_, "k") where modifiers.isEmpty: command = .filter(-1)
            case (_, "j") where modifiers.isEmpty: command = .filter(1)
            case (123, _) where modifiers.isEmpty: command = .pan(-1)
            case (124, _) where modifiers.isEmpty: command = .pan(1)
            default: return false
            }
        } else {
            guard [.thread, .report, .source].contains(page) else { return false }
            switch text {
            case "J": command = .history(1)
            case "K": command = .history(-1)
            case "j": command = .scroll(.down)
            case "k": command = .scroll(.up)
            case "d": command = .scroll(.halfDown)
            case "u": command = .scroll(.halfUp)
            case "G": command = .scroll(.end)
            case "g":
                guard !event.isARepeat else { return true }
                guard let previousG, previousG.duration(to: .now) < .seconds(1) else { gPressed = .now; return true }
                command = .scroll(.start)
            default: return false
            }
        }
        for region in regions.allObjects where region.page == page && region.visibleFrame(in: window) != nil {
            if region.perform(command) { return true }
        }
        return shell(command)
    }
}

public extension EnvironmentValues {
    @Entry var nativeVimNavigation: NativeVimNavigation? = nil
    @Entry var nativeCardNumber: String? = nil
}

private struct VimWindowMonitor: NSViewRepresentable {
    let navigation: NativeVimNavigation
    let page: () -> NativeVimPage
    let perform: (NativeVimCommand) -> Bool
    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) {
        navigation.currentPage = page; navigation.shell = perform
        view.navigation = navigation; navigation.window = view.window
    }
    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.detach() }
    final class Monitor: NSView {
        weak var navigation: NativeVimNavigation?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            navigation?.window = window
            NotificationCenter.default.addObserver(self, selector: #selector(resigned),
                name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .scrollWheel]) { [weak self, weak window] event in
                let handled = MainActor.assumeIsolated {
                    guard let self, let window, let navigation = self.navigation, window === self.window,
                          window.isKeyWindow, event.window == nil || event.window === window else { return false }
                    if event.type == .leftMouseDown {
                        if navigation.numbers == nil { navigation.cancel() }
                        return false
                    }
                    if event.type == .scrollWheel { navigation.cancel(); return false }
                    return navigation.handle(event)
                }
                return handled ? nil : event
            }
        }
        @objc private func resigned() { navigation?.deactivate() }
        func detach() {
            navigation?.deactivate()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            NotificationCenter.default.removeObserver(self)
        }
    }
}

public extension View {
    func nativeVimWorkspace(enabled: Bool, route: @autoclosure @escaping () -> AnyHashable, page: @escaping () -> NativeVimPage,
                            perform: @escaping (NativeVimCommand) -> Bool) -> some View {
        modifier(NativeVimWorkspace(enabled: enabled, route: route, page: page, perform: perform))
    }
}

private struct NativeVimWorkspace: ViewModifier {
    let enabled: Bool
    let route: () -> AnyHashable
    let page: () -> NativeVimPage
    let perform: (NativeVimCommand) -> Bool
    @State private var navigation = NativeVimNavigation()
    @Environment(\.locale) private var locale
    func body(content: Content) -> some View {
        content.environment(\.nativeVimNavigation, enabled ? navigation : nil)
            .background {
                if enabled {
                    // Observe the page in the keyboard monitor. A workspace-level read also
                    // rebuilds nested pointer hosts when the reader admits a new route.
                    VimWindowMonitor(navigation: navigation, page: page, perform: perform)
                        .onChange(of: route()) { _, _ in navigation.deactivate() }
                }
            }
            .overlay {
                if enabled && navigation.help {
                    let zh = locale.language.languageCode?.identifier == "zh"
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(zh ? "键盘导航" : "Keyboard navigation").font(.headline)
                            Spacer()
                            Button { navigation.help = false } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).accessibilityLabel(zh ? "关闭" : "Close")
                        }
                        switch page() {
                        case .overview:
                            Text(zh ? "长按 ⌘，按编号打开卡片" : "Hold ⌘ and type a card number")
                            Text(zh ? "h / l　切换顶部空间\nk / j　切换左栏筛选\n← / →　滚动画布" : "h / l   Previous / next space\nk / j   Previous / next filter\n← / →   Scroll the canvas")
                        case .members:
                            Text(zh ? "长按 ⌘，按编号打开成员报告" : "Hold ⌘ and type a report number")
                        case .source, .report, .thread:
                            if page() != .thread { Text(zh ? "长按 ⌘，按编号打开关联会话" : "Hold ⌘ and type a source conversation number") }
                            if page() != .report { Text(zh ? "K / J　上一轮 / 下一轮" : "K / J   Older / newer turn") }
                            Text(zh ? "j / k　向下 / 向上\nd / u　下 / 上半页\ngg / G　开头 / 末尾" : "j / k   Scroll down / up\nd / u   Half page down / up\ngg / G   Beginning / end")
                        case .inactive: EmptyView()
                        }
                        Text(zh ? "Esc　返回" : "Esc   Back")
                        if [.overview, .thread, .source].contains(page()) {
                            Text(zh ? "i　输入      ⌘↩　发送" : "i   Compose      ⌘↩   Send")
                        }
                    }
                    .fixedSize().padding(22)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .shadow(radius: 8)
                }
            }
    }
}
