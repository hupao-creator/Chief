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

/// Query the mounted controls from the existing replay helper, outside SwiftUI's main-actor layout.
@MainActor func mountedButton(_ id: String) async throws -> [String: String] {
    let deadline = ContinuousClock.now.advanced(by: .seconds(8))
    var last: [[String: String]] = []
    repeat {
        last = try await button(id)
        if let match = last.first(where: { $0["id"] == id && $0["role"] == "AXButton" }) { return match }
        if let error = last.first?["error"] { throw Failure(error) }
        try await Task.sleep(for: .milliseconds(10))
    } while ContinuousClock.now < deadline
    throw Failure("Could not find mounted button " + id + ", AX " + String(describing: last))
}

@MainActor private func pressMounted(_ id: String) async throws {
    let result = try await button(id, press: true)
    guard result.count == 1, result[0]["role"] == "AXButton", result[0]["enabled"] == "true", result[0]["press"] == "0" else {
        throw Failure("Could not press " + id + ", AX " + String(describing: result))
    }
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
    let attachment = NativeComposerStoredAttachment(id: id, path: path, name: "attachment.txt",
        mimeType: "text/plain", size: 19, kind: .file)
    let chip = NativeComposerAttachment(id: attachment.id, name: attachment.name, status: .ready(attachment))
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
    do { try await replayAgentInput(in: workspace) }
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
        try await until("The Dock did not show the active interaction") { host.scene.dockInteractionVisible }
        let displayed = try await mountedButton(identifier)
        guard let request = host.moku.intervention, request.harnessID == "claude",
              request.isQuestion == (scenario != "permission") else { throw Failure("Wrong intervention owner or kind") }
        if scenario == "url" {
            let submit = try await button("moku-interaction-action-submit")
            guard request.request.questions.isEmpty && submit.isEmpty else { throw Failure("Unsupported fieldless Submit") }
        } else if scenario == "question" {
            guard !request.request.questions.isEmpty && displayed["enabled"] == "false" else {
                throw Failure("Required answer was initially submittable")
            }
            try await pressMounted("First option")
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            while try await mountedButton(identifier)["enabled"] != "true" {
                guard ContinuousClock.now < deadline else { throw Failure("Selected answer did not enable Submit") }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await pressMounted(identifier)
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
        if try serveReplayButtonQuery() { return }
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
