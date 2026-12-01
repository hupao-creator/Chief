import AppKit
import ChiefComposition
import ChiefCore
import ChiefPluginAPI
@testable import ChiefPluginUI
import SwiftUI
@testable import ChiefUI

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

@MainActor private func until(_ condition: @autoclosure () -> String, _ ready: () -> Bool) async throws {
    let end = ContinuousClock.now.advanced(by: .seconds(20))
    while !ready() {
        if ContinuousClock.now >= end { throw Failure(condition()) }
        try await Task.sleep(for: .milliseconds(25))
    }
}

@MainActor private func walkControls(in root: Any, _ visit: (any NSAccessibilityProtocol) -> Bool) -> (any NSAccessibilityProtocol)? {
    var seen = Set<ObjectIdentifier>()
    func walk(_ object: Any) -> (any NSAccessibilityProtocol)? {
        guard seen.insert(ObjectIdentifier(object as AnyObject)).inserted else { return nil }
        if let node = object as? any NSAccessibilityProtocol {
            if visit(node) { return node }
            for child in node.accessibilityChildren() ?? [] {
                if let found = walk(child) { return found }
            }
        }
        // The Dock travels inside its own NSHostingView behind a native container.
        if let view = object as? NSView {
            for child in view.subviews {
                if let found = walk(child) { return found }
            }
        }
        return nil
    }
    return walk(root)
}

@MainActor func control(_ id: String, in root: Any) -> (any NSAccessibilityProtocol)? {
    walkControls(in: root) { node in
        node.accessibilityRole() == .button &&
            [node.accessibilityIdentifier(), node.accessibilityLabel(), node.accessibilityTitle()].contains(id)
    }
}

@MainActor func describeControls(in root: Any) -> [String] {
    var rows: [String] = []
    _ = walkControls(in: root) { node in
        rows.append([node.accessibilityRole()?.rawValue, node.accessibilityIdentifier(), node.accessibilityLabel(),
                     node.accessibilityTitle()].compactMap { $0 }.joined(separator: " | "))
        return false
    }
    return rows
}

private struct MountedDock: View {
    let host: NativeWorkspacePresentation
    var body: some View {
        let moku = host.moku
        NativeMokuScene(state: host.scene) { Color.clear } dock: {
            NativeMokuDock(state: host.scene, draft: host.dockDraft, cwd: "/fixture", mode: moku.dockMode,
                running: moku.running, interaction: moku.interaction, interactionIsQuestion: moku.interactionIsQuestion,
                presentation: moku, onSend: { _ in }, onCancel: {})
        } settings: { EmptyView() }
    }
}

/// Exercise the Go collector with real staged bytes and only on-disk draft owners.
@MainActor private func checkCollector(_ client: RuntimeClient, profile: URL, workspace: URL) async throws {
    let file = workspace.appendingPathComponent("attachment.txt")
    try Data("owned by two drafts".utf8).write(to: file)
    let record = try await client.uploadAttachment(file: file, name: file.lastPathComponent)
    guard case let .string(id) = record["id"], case let .string(path) = record["path"] else {
        throw Failure("Missing staged attachment identity")
    }
    let chip = NativeComposerAttachment(attachment: .init(id: id, path: path, name: "attachment.txt",
        mimeType: "text/plain", size: 19, kind: .file))
    let contents = NativeComposerDraftPersistence.Contents(textValue: "draft", textEditID: UUID(), directories: [], attachments: [chip])
    var owners: [(NativeComposerDraftPersistence, String)] = []
    for scope: JSONText in ["owner-a", "owner-b"] {
        let owner = NativeComposerDraftPersistence(storageDirectory: profile, scope: scope)
        let revision = try owner.save(contents, pending: nil, expectedRevision: nil, revision: UUID().uuidString)
        owners.append((owner, revision))
    }
    func collect() async throws { _ = try await client.invoke("attachment:discard", args: [.array([.string(id)])]) }
    try await collect()
    guard FileManager.default.fileExists(atPath: path.string) else { throw Failure("Collector removed a saved file") }
    for (index, pair) in owners.enumerated() {
        try pair.0.save(.empty, pending: nil, expectedRevision: pair.1, revision: UUID().uuidString)
        try await collect()
        guard FileManager.default.fileExists(atPath: path.string) == (index == 0) else {
            throw Failure("Collector released the file at the wrong ownership transition")
        }
    }
    print("Passed real Runtime collection with two persisted draft owners.")
}

@MainActor private func visit() async throws {
    let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    try await replayComposerDurability(in: workspace)
    try await replayComposerTextLimits(in: workspace)
    try await replayMountedTextLimits()
    var editingFailures: [String] = []
    do { try await replayEditorHistory(in: workspace) }
    catch { editingFailures.append(String(describing: error)); print(error) }
    let profile = try RuntimeProfile(dataDirectory: workspace.appendingPathComponent("profile"))
    guard try profile.readConnection() != nil else { throw Failure("Missing isolated Runtime") }
    let client = RuntimeClient(profile: profile)
    let model = NativeWorkspaceModel(client: client, preferences: DesktopPreferences(directory: profile.dataDirectory),
                                    plugins: try NativePlugins.make())
    let host = NativeWorkspacePresentation(workspace: model)
    model.start()
    host.start()
    try await client.start()
    try await until("Workspace did not install the service catalog") { model.runtimeAvailable && model.state != nil }
    do { try await replayAgentCompletion(in: workspace, services: model.services) }
    catch { editingFailures.append(String(describing: error)); print(error) }
    try await checkCollector(client, profile: profile.dataDirectory, workspace: workspace)
    guard let screen = NSScreen.screens.max(by: { $0.frame.maxX < $1.frame.maxX }) else { throw Failure("Missing screen") }
    let panel = NSPanel(contentRect: NSRect(x: screen.frame.maxX + 12, y: 0, width: 820, height: 640),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.ignoresMouseEvents = true
    let root = NSHostingView(rootView: MountedDock(host: host).environment(\.locale, Locale(identifier: "en")).environment(\.scenePhase, .active))
    panel.contentView = root
    panel.orderFrontRegardless()
    defer { panel.orderOut(nil); panel.close() }
    var reports: [[String: String]] = []
    for (scenario, action) in [("url", "deny"), ("url", "cancel"), ("question", "submit"), ("permission", "allow")] {
        let trigger = "Composer replay " + scenario + " " + action
        _ = try await client.invoke("moku:submit", args: [.object(["input": .object(["parts": .array([
            .object(["kind": .text("text"), "text": .text(trigger)])])])])])
        let identifier = "moku-interaction-action-" + action
        try await until("No mounted \(scenario) for \(action). Execution \(String(describing: model.catalog.moku?.observation.latestExecution?.status)), intervention \(String(describing: host.moku.intervention?.request.id)), AX \(describeControls(in: root))") {
            host.scene.dockInteractionVisible && control(identifier, in: root) != nil
        }
        guard let request = host.moku.intervention, request.harnessID == "claude",
              request.isQuestion == (scenario != "permission") else { throw Failure("Wrong intervention owner or kind") }
        if scenario == "url" {
            guard request.request.questions.isEmpty, control("moku-interaction-action-submit", in: root) == nil else {
                throw Failure("Fieldless question exposed an unsupported desktop operation")
            }
        } else if scenario == "question" {
            guard !request.request.questions.isEmpty, control(identifier, in: root)?.isAccessibilityEnabled() == false,
                  control("First option", in: root)?.accessibilityPerformPress() == true else {
                throw Failure("Normal question lost its required answer or option")
            }
            try await until("Selected answer did not enable Submit") { control(identifier, in: root)?.isAccessibilityEnabled() == true }
        }
        guard let button = control(identifier, in: root), button.isAccessibilityEnabled(), button.accessibilityPerformPress() else {
            throw Failure("Could not press the mounted " + action + " button")
        }
        try await until("Response did not release the same execution") {
            let latest = model.catalog.moku?.observation.latestExecution
            return latest?.executionID == request.executionID && latest?.status == .completed && host.moku.intervention == nil
        }
        reports.append(["thread": request.threadID.string, "execution": request.executionID.string,
                        "interaction": request.request.id.string, "action": action, "kind": scenario, "status": "completed"])
    }
    try JSONSerialization.data(withJSONObject: reports, options: [.sortedKeys, .prettyPrinted])
        .write(to: workspace.appendingPathComponent("responses.json"))
    await client.close()
    if !editingFailures.isEmpty { throw Failure(editingFailures.joined(separator: "\n")) }
}

@main @MainActor private struct Replay {
    static func main() throws {
        try prepareIsolatedNativeReplay()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await visit(); exit(0) }
            catch { print(error); exit(1) }
        }
        app.run()
    }
}
