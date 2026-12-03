import AppKit
import ChiefComposition
import ChiefCore
import ChiefPluginAPI
import SwiftUI
@testable import ChiefUI

private final class NonKeyReportPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The real workspace and native Send button run entirely in the replay's profile.
@main @MainActor enum ReportFollowup {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await capture() }
            catch { print("Report follow-up failed:", error); exit(1) }
            app.terminate(nil)
        }
        app.run()
    }

    static func wait(_ failure: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(18)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw PluginContractError(failure) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    static func editor(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.isEditable, !text.isHiddenOrHasHiddenAncestor { return text }
        for child in view.subviews {
            if let field = editor(in: child) { return field }
        }
        return nil
    }

    static func capture() async throws {
        try prepareIsolatedNativeReplay()
        let args = CommandLine.arguments
        guard args.count == 6 || (args.count == 9 && args[5] == "report-switch"),
              let screen = NSScreen.screens.max(by: { $0.frame.maxX < $1.frame.maxX }) else {
            throw PluginContractError("Expected an isolated profile, Report, Thread and completed execution")
        }
        let profile = URL(fileURLWithPath: args[1])
        guard profile.lastPathComponent == "profile", profile.deletingLastPathComponent().lastPathComponent.hasPrefix("me2e-") else {
            throw PluginContractError("Expected a private e2e workspace")
        }
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let preferences = DesktopPreferences(directory: profile)
        try preferences.setOnboardingCompleted(true)
        let model = NativeWorkspaceModel(client: RuntimeClient(profile: try RuntimeProfile(dataDirectory: profile)),
            preferences: preferences, plugins: try NativePlugins.make())
        let host = NativeWorkspacePresentation(workspace: model)
        let panelType: NSPanel.Type = args[5].hasPrefix("identity") || args[5] == "list-return"
            ? NonKeyReportPanel.self : NSPanel.self
        let panel = panelType.init(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.orderOut(nil) }
        panel.ignoresMouseEvents = true
        if args[5] == "list-return" { panel.hidesOnDeactivate = false }
        // Keep two points on the display so WindowServer continues composing
        // the full-size independent window without bringing it to the foreground.
        panel.setFrameOrigin(CGPoint(x: screen.frame.maxX - 2, y: screen.visibleFrame.minY))
        panel.appearance = NSAppearance(named: .darkAqua)
        let view = NSHostingView(rootView: NativeWorkspaceView(model: model, presentation: host)
            .transformEnvironment(\._accessibilityReduceMotion) { if args[5].hasSuffix("-reduced") { $0 = true } }
            .transformEnvironment(\.accessibilityEnabled) { if args[5].hasPrefix("tag-return") { $0 = true } }
            .environment(\.scenePhase, .active).environment(\.colorScheme, .dark))
        panel.contentView = view
        panel.orderFrontRegardless()
        model.start()
        try await wait("Initial catalog did not mount") { model.hasInitialContent && host.scene.overviewVisible }
        let report = ApplicationThreadRef(threadID: JSONText(args[2]), typeID: "report.document")
        let source = ApplicationExecutionRef(thread: .init(threadID: JSONText(args[3]), typeID: "agent"), executionID: JSONText(args[4]))
        if args.count == 9 {
            let current = ApplicationExecutionRef(thread: source.thread, executionID: JSONText(args[6]))
            let neighbor = ApplicationExecutionRef(thread: .init(threadID: JSONText(args[7]), typeID: "agent"), executionID: JSONText(args[8]))
            try await recordSwitches(window: panel, host: host, report: report, previous: source, current: current, neighbor: neighbor)
            return
        }
        if args[5].hasPrefix("tag-return") || args[5].hasPrefix("identity") {
            if args[5].hasPrefix("tag-return") {
                try await recordTagReturn(window: panel, host: host, report: report, scenario: args[5])
            } else {
                try await recordIdentity(window: panel, host: host, report: report, source: source, scenario: args[5])
            }
            guard foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
                throw PluginContractError("Foreground application changed")
            }
            return
        }
        host.open(report)
        let cards = host.reportSidecards
        try await wait("Report sidecard was not admitted") { cards.active == .relatedExecutions }
        cards.selectExecution(source)
        try await wait("Right-column editor did not settle") {
            host.dockExecution == source && host.dockInputAvailable && host.scene.inputOpen && host.scene.capsuleFrame.midX > 800
        }
        try await Task.sleep(for: .milliseconds(600))
        if args[5] == "list-return" {
            guard let column = host.scene.executionDockPlacement.frame else {
                throw PluginContractError("Missing selected execution column")
            }
            let movie = try await DockMovieCapture(window: panel, folder: args[5], continuousSamples: true)
            try await Task.sleep(for: .milliseconds(250))
            let beforeBack = NSWorkspace.shared.frontmostApplication?.processIdentifier
            // Click the Back button in the top leading corner of the mounted execution.
            clickReplayWindow(panel, at: CGPoint(x: column.minX + 30, y: panel.frame.height - column.minY - 30))
            try await Task.sleep(for: .seconds(2))
            try await movie.finish()
            let shell = host.scene.capsuleFrame
            guard host.selected == report, cards.selectedExecution == nil, !host.scene.inputOpen,
                  shell.width == 168, shell.midX == panel.frame.width / 2 else {
                throw PluginContractError("Back ended with execution \(String(describing: cards.selectedExecution)), input \(host.scene.inputOpen), shell \(shell), source column \(column)")
            }
            let afterBack = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard let foreground, foreground != ProcessInfo.processInfo.processIdentifier,
                  foreground == beforeBack, foreground == afterBack else {
                throw PluginContractError("Report replay changed the foreground application during the visit")
            }
            let observation = ["windowWidthPt": panel.frame.width, "compactWidthPt": shell.width,
                               "centerXPt": shell.midX]
            try JSONEncoder().encode(observation).write(to: movie.directory.appendingPathComponent("observations.json"))
            return
        }
        guard let field = editor(in: view), panel.makeFirstResponder(field) else { throw PluginContractError("Missing native Report editor") }
        let prompt = "修复完成了吗"
        field.insertText(prompt, replacementRange: field.selectedRange())
        try await wait("Draft did not receive the prompt") { host.dockDraft.text == prompt }
        let movie = try await DockMovieCapture(window: panel, folder: "report-send")
        let start = CACurrentMediaTime()
        var events: [[String: Any]] = []
        func record(_ action: String) {
            let frame = host.scene.capsuleFrame
            events.append(["action": action, "seconds": CACurrentMediaTime() - start,
                "x": frame.midX, "top": frame.minY, "width": frame.width])
        }
        record("finished source")
        try await Task.sleep(for: .milliseconds(550))
        try await pressReplaySend(in: panel)
        record("native Send")
        try await wait("Missing accepted successor") { cards.selectedExecution != nil && cards.selectedExecution != source }
        record("receipt with catalog")
        try await wait("Successor input did not settle") {
            host.dockExecution == cards.selectedExecution && cards.executionReady && host.dockInputAvailable
        }
        record("destination reader and input ready")
        try await wait("Successor did not complete") { host.dockThread?.observation.latestExecution?.status == .completed }
        try await Task.sleep(for: .seconds(1))
        record("result settled")
        try await movie.finish()
        let sameForeground = foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier
        let observations: [String: Any] = ["foregroundUnchanged": sameForeground, "reportStayedOpen": host.selected == report,
            "points": [panel.frame.width, panel.frame.height], "backingScale": panel.backingScaleFactor, "events": events,
            "windowFrame": [panel.frame.minX, panel.frame.minY, panel.frame.width, panel.frame.height]]
        try JSONSerialization.data(withJSONObject: observations, options: [.prettyPrinted, .sortedKeys])
            .write(to: movie.directory.appendingPathComponent("observations.json"))
        guard sameForeground, host.selected == report else { throw PluginContractError("Foreground or Report changed during Send") }
    }
}
