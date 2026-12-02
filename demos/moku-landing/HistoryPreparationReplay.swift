import AppKit
import SwiftUI
import ChiefApplications
@testable import ChiefCore
import ChiefHarnessCodex
import ChiefPluginAPI
@testable import ChiefPluginUI
@testable import ChiefUI

private struct HistoryError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private extension RuntimeClient {
    func latestHandle() throws -> String {
        let ids = contentResources.filter { $0.value.threadID == "moku" &&
            $0.value.scope == .mokuConversation(before: nil) && $0.value.retentionID == nil }.keys
        guard ids.count == 1, let id = ids.first else { throw HistoryError("Expected one latest-page subscription") }
        return id
    }
}

@MainActor @Observable private final class Demand {
    var idle = false
    var limit = CGSize(width: 560, height: 550)
}

private struct HistoryHost: View {
    let demand: Demand
    let presentation: NativeWorkspacePresentation
    let source: NativeMokuSceneState.ConversationSource
    @State private var height: CGFloat = 0

    var body: some View {
        NativeMokuConversationReader(state: presentation.scene, presentation: presentation.moku,
            source: source, draft: presentation.dockDraft, limit: demand.limit, contentHeight: height,
            rowHeight: 44, scrollerStyle: .overlay, prepareWhileIdle: demand.idle,
            visible: presentation.scene.conversation?.presented == true)
            .onPreferenceChange(NativeMokuConversationHeightKey.self) { height = $0 }
    }
}

/// Exercise the production history seat on the main run loop without ordering a window on screen.
@main @MainActor private enum HistoryPreparationReplay {
    static func main() async {
        do { try await verify() }
        catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }

    private static func verify() async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = URL(filePath: FileManager.default.currentDirectoryPath)
        let client = RuntimeClient(profile: try RuntimeProfile(dataDirectory: directory))
        let workspace = NativeWorkspaceModel(client: client, preferences: DesktopPreferences(directory: directory),
            plugins: try .init(harnesses: [AnyHarnessPlugin(CodexHarnessPlugin())], sidecards: [], applications: NativeApplicationModules.make()))
        let record = try HarnessThread(id: "moku", harnessID: "codex", revision: 1, sessionState: .null,
            observation: .init(latestExecution: nil), cwd: "/fixture", settings: .object([:]), createdAt: 1, updatedAt: 2,
            title: "Chief", tags: [], moku: true, transcript: .array([])).json
        let snapshot: JSONValue = .object(["revision": .integer(1), "settingsRevision": .integer(0),
            "defaultCwd": .text("/fixture"), "settings": .object([:]), "threads": .array([record]),
            "executions": .array([]), "applicationThreads": .array([])])
        await workspace.installPrepared(snapshot, event: .snapshot(snapshot, authority: UUID()))
        guard let source = NativeMokuSceneState.ConversationSource(workspace) else { throw HistoryError("Missing Chief") }
        let presentation = NativeWorkspacePresentation(workspace: workspace)
        let scene = presentation.scene
        scene.setWindowVisible(true)
        let text = Array(repeating: "A line of Chief history.", count: 80).joined(separator: "\n")
        func page(_ text: String) -> JSONValue {
            .object(["messages": .array([.object(["id": .text("reply"), "role": .text("chief"),
                "createdAt": .integer(1786000000000), "text": .text(text)])])])
        }
        let initial = page(text)
        let corrected = page(text + "!")
        let scope = RuntimeContentScope.mokuConversation(before: nil)
        let store = RuntimeOfflineStore(storageDirectory: client.storageDirectory, hostID: nil)
        try store.saveContent(initial, thread: "moku", scope: scope)

        let demand = Demand()
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 560, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: HistoryHost(demand: demand, presentation: presentation, source: source))
        window.contentView = host
        @MainActor func until(_ condition: String, _ check: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while !check() {
                guard ContinuousClock.now < deadline else { throw HistoryError(condition) }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(4))
            }
        }
        @MainActor func transcript(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentView.documentRect.height > 1000 { return scroll }
            for child in view.subviews {
                if let scroll = transcript(in: child) { return scroll }
            }
            return nil
        }

        demand.idle = true
        try await until("Latest page did not fit") { scene.idleConversationLayout != nil }
        var results: [String: Bool] = [:]
        @MainActor func checkStable(_ name: String, update: @MainActor (String) async -> Void) async throws {
            guard let layout = scene.idleConversationLayout, let scroll = transcript(in: host) else {
                throw HistoryError("Missing fitted history before \(name)")
            }
            let handle = try await client.latestHandle()
            await update(handle)
            let deadline = ContinuousClock.now + .milliseconds(700)
            var stable = true
            repeat {
                host.needsLayout = true
                host.layoutSubtreeIfNeeded()
                stable = stable && scene.idleConversationLayout == layout
                try await Task.sleep(for: .milliseconds(25))
            } while ContinuousClock.now < deadline
            let current = try await client.latestHandle()
            let sameScroll = transcript(in: host) === scroll
            results[name] = stable && current == handle && sameScroll
        }
        try await checkStable("unrelatedEventAndLayout") { _ in
            await client.emit(.threadContent(subscriptionId: "another-reader", state: .loading))
        }
        try await checkStable("identicalPage") { handle in
            await client.emit(.threadContent(subscriptionId: handle, state: .ready(initial)))
        }
        try await checkStable("identicalDraft") { _ in
            let currentDraft = presentation.dockDraft.text
            presentation.dockDraft.text = currentDraft
        }

        let current = try await client.latestHandle()
        guard let beforeEdit = scene.idleConversationLayout else { throw HistoryError("Missing fit before edit") }
        try store.saveContent(corrected, thread: "moku", scope: scope)
        await client.emit(.threadContent(subscriptionId: current, state: .ready(corrected)))
        try await until("Same-ID edit did not recommit") {
            scene.idleConversationLayout.map { $0.reader == beforeEdit.reader && $0.commit != beforeEdit.commit } == true
        }
        results["sameIDEditKeptSubscription"] = try await client.latestHandle() == current

        guard let pending = scene.idleConversationLayout, let pendingScroll = transcript(in: host) else { throw HistoryError("Missing corrected reader") }
        await client.emit(.threadContent(subscriptionId: current, state: .loading))
        try await until("Loading retained a commit") { scene.idleConversationLayout == nil }
        scene.openConversation(source: source)
        results["pendingPressKeptReader"] = scene.conversation?.readerID == pending.reader && scene.conversation?.presented == false
        await client.emit(.threadContent(subscriptionId: current, state: .ready(corrected)))
        try await until("Pending visit never opened") { scene.conversation?.presented == true }
        results["pendingPressKeptSubscription"] = try await client.latestHandle() == current
        results["sameScrollerAtBottom"] = transcript(in: host) === pendingScroll &&
            abs(pendingScroll.contentView.documentRect.maxY - pendingScroll.contentView.bounds.maxY) <= 1

        scene.closeConversation()
        try await until("Retiring visit did not settle") { scene.mountedConversation == nil && scene.idleConversationLayout != nil }
        guard let old = scene.idleConversationLayout else { throw HistoryError("Missing compact reader") }
        presentation.dockDraft.text = "One\nTwo\nThree"
        demand.limit = CGSize(width: 440, height: 360)
        try await until("Changed draft/viewport retained old fit") { scene.idleConversationLayout == nil }
        scene.openConversation(source: source)
        let early = scene.conversation
        results["earlyPressAdmitted"] = early != nil && early?.readerID != old.reader
        try await until("Early visit never committed") { scene.conversation?.presented == true }
        results["earlyVisitKept"] = scene.conversation?.id == early?.id && scene.conversation?.layoutCommit != old.commit
        try await until("Resized page did not settle at the end") {
            guard let scroller = transcript(in: host) else { return false }
            return abs(scroller.contentView.bounds.height - 360) <= 1 &&
                abs(scroller.contentView.documentRect.maxY - scroller.contentView.bounds.maxY) <= 1
        }
        scene.closeConversation()
        try await until("Resized reader did not prepare its next visit") {
            scene.mountedConversation == nil && scene.idleConversationLayout != nil
        }
        guard let prepared = scene.idleConversationLayout else { throw HistoryError("Missing prepared visit") }
        let preparedHandle = try await client.latestHandle()
        scene.openConversation(source: source)
        try await until("Prepared visit did not open") { scene.conversation?.presented == true }
        let openedHandle = try await client.latestHandle()
        results["readyPressKeptCommit"] = scene.conversation?.layoutCommit == prepared.commit &&
            scene.conversation?.readerID == prepared.reader && openedHandle == preparedHandle
        results["windowStayedHidden"] = !window.isVisible && !window.isKeyWindow
        let data = try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(data)
        if results.values.contains(false) { exit(1) }
    }
}
