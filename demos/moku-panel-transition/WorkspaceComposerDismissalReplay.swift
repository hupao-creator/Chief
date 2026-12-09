import AppKit
import ChiefComposition
import ChiefCore
import ChiefPluginAPI
import SwiftUI
@testable import ChiefPluginUI
@testable import ChiefUI

@MainActor private final class WorkspaceComposerReplayPanel: ComposerReplayPanel {
    // Admit local events to the Vim monitor without taking the desktop's key window.
    var routesVimBack = false
    override var isKeyWindow: Bool { routesVimBack }
}

@MainActor func replayWorkspaceComposerDismissal(in storage: URL, pasteError: String) async throws {
    let directory = storage.appendingPathComponent("workspace-keys-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let preferences = DesktopPreferences(directory: directory)
    try preferences.setOnboardingCompleted(true)
    let client = RuntimeClient(profile: try RuntimeProfile(dataDirectory: directory))
    let model = NativeWorkspaceModel(client: client, preferences: preferences, plugins: try NativePlugins.make())
    let authority = UUID()
    func installCards(_ hasCard: Bool) async throws {
        let revision = hasCard ? 2 : 1
        let threads = try (hasCard ? ["moku", "first-card"] : ["moku"]).map { id in
            try HarnessThread(id: JSONText(id), harnessID: "codex", revision: revision, sessionState: .null,
                observation: .init(latestExecution: nil), cwd: "/fixture", settings: .object([:]),
                createdAt: 1, updatedAt: 2, title: JSONText(id), tags: ["Work"], moku: id == "moku" ? true : nil,
                transcript: id == "moku" ? .array([]) : nil, directoryTag: "Fixture", directoryScope: "/fixture").json
        }
        let snapshot: JSONValue = .object(["revision": .integer(revision), "settingsRevision": .integer(0),
            "defaultCwd": .text("/fixture"), "settings": .object([:]), "threads": .array(threads),
            "executions": .array([]), "applicationThreads": .array([])])
        await model.installPrepared(snapshot, event: .snapshot(snapshot, authority: authority))
    }
    let fixtureFile = directory.appendingPathComponent("attachment.txt")
    try Data("fixture".utf8).write(to: fixtureFile)
    let attachment = NativeComposerAttachment(id: "fixture-chip", name: "attachment.txt",
        status: .ready(.init(id: JSONText(UUID().uuidString.lowercased()), path: JSONText(fixtureFile.path),
                             name: "attachment.txt", mimeType: "text/plain", size: 7, kind: .file)))
    let persistence = NativeComposerDraftPersistence(storageDirectory: client.storageDirectory, scope: "moku")
    try persistence.save(.init(textValue: "Workspace draft", textEditID: UUID(), directories: [], attachments: [attachment]),
        pending: nil, expectedRevision: nil, revision: UUID().uuidString)

    try await installCards(false)
    let presentation = NativeWorkspacePresentation(workspace: model)
    let scene = presentation.scene
    let root = NSHostingView(rootView: NativeWorkspaceView(model: model, presentation: presentation)
        .environment(\.scenePhase, .active))
    let panel = WorkspaceComposerReplayPanel(contentRect: NSRect(x: 0, y: 0, width: 1024, height: 620),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.ignoresMouseEvents = true
    guard let edge = NSScreen.screens.map({ $0.frame.maxX }).max() else { throw PluginContractError("Missing replay display") }
    panel.setFrameOrigin(.init(x: edge + 40, y: 80))
    panel.contentView = root
    guard NSScreen.screens.allSatisfy({ !$0.frame.intersects(panel.frame) }) else {
        throw PluginContractError("Workspace replay must stay offscreen")
    }
    panel.orderBack(nil)
    defer { panel.close() }

    func wait(_ failure: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw PluginContractError(failure) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    func textView(in view: NSView) -> ComposerTextView? {
        if let editor = view as? ComposerTextView, editor.isEditable { return editor }
        return view.subviews.lazy.compactMap { textView(in: $0) }.first
    }
    func focusEditor() async throws -> ComposerTextView {
        try await wait("No editable workspace composer") { scene.inputOpen && textView(in: root) != nil }
        guard let editor = textView(in: root), panel.makeFirstResponder(editor), panel.firstResponder === editor else {
            throw PluginContractError("Could not focus the workspace composer")
        }
        return editor
    }
    func key(_ characters: String, code: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }
    func issuePasteWarning() async throws {
        // The isolated workspace has no live attachment service. The draft
        // rejects oversized clipboard bytes locally before staging any file.
        let image = NativeComposerFile(data: Data(count: NativeComposerDraft.maximumClipboardBytes + 1),
                                       name: "pasted.png", mimeType: "image/png")
        await presentation.dockDraft.importFiles([image])
        guard presentation.dockDraft.error == pasteError else {
            throw PluginContractError("Workspace paste did not produce the size warning")
        }
    }
    func reopenAfterFold(_ action: String, text: String, warning: String?) async throws -> ComposerTextView {
        try await wait("\(action) did not finish folding") { !scene.inputOpen && !scene.inputLeaving }
        scene.toggleInput()
        let editor = try await focusEditor()
        let draft = presentation.dockDraft
        guard editor.string == text, draft.text == text, draft.attachments == [attachment], draft.error == warning else {
            throw PluginContractError("\(action) changed the draft or left an unexpected warning: \(draft.error ?? "nil")")
        }
        return editor
    }

    try await wait("Empty catalog did not open Landing") { presentation.moku.landing && scene.inputOpen }
    _ = try await focusEditor()
    try await issuePasteWarning()
    try await installCards(true)
    try await wait("First card did not leave Landing") { !presentation.moku.landing }
    _ = try await reopenAfterFold("Automatic Landing fold", text: "Workspace draft", warning: pasteError)
    panel.sendEvent(key("\u{1B}", code: 53))
    _ = try await reopenAfterFold("Default Escape", text: "Workspace draft", warning: nil)
    print("Passed workspace Landing and default Escape: the automatic fold retained the warning and Esc cleared it.")

    var general = preferences.general
    general.vimNavigationEnabled = true
    preferences.setGeneral(general) { error in print("Workspace replay preference error:", error) }
    try await Task.sleep(for: .milliseconds(550))
    let vimEditor = try await focusEditor()
    vimEditor.setSelectedRange(NSRange(location: vimEditor.string.utf16.count, length: 0))
    panel.sendEvent(key("\r", code: 36))
    let vimText = "Workspace draft\n"
    guard vimEditor.string == vimText && scene.inputOpen else {
        throw PluginContractError("The mounted Vim editor did not insert a newline on Return")
    }
    try await issuePasteWarning()
    panel.sendEvent(key("\u{1B}", code: 53))
    let afterVim = try await reopenAfterFold("Vim editor Escape", text: vimText, warning: nil)
    print("Passed workspace Vim editor Escape: warning cleared and text and attachment retained.")

    try await issuePasteWarning()
    guard panel.makeFirstResponder(nil), panel.firstResponder !== afterVim else {
        throw PluginContractError("Could not move focus out of the Vim editor")
    }
    panel.routesVimBack = true
    NSApp.postEvent(key("\u{1B}", code: 53), atStart: false)
    let afterBack = try await reopenAfterFold("Vim Back", text: vimText, warning: nil)
    panel.routesVimBack = false
    print("Passed workspace Vim Back: warning cleared and text and attachment retained.")

    // Advance the durable revision from the other writer before editing again.
    guard let saved = try persistence.load() else { throw PluginContractError("Missing saved workspace draft") }
    let winningText = "Newer saved revision"
    try persistence.saveEditor(text: winningText, textEditID: UUID(), expectedRevision: saved.revision,
                               revision: UUID().uuidString)
    afterBack.setSelectedRange(NSRange(location: vimText.utf16.count, length: 0))
    afterBack.insertText("!", replacementRange: afterBack.selectedRange())
    guard let saveError = presentation.dockDraft.error, saveError.hasPrefix("草稿未能保存到设备：") else {
        throw PluginContractError("Could not reproduce a device save conflict in the Vim editor")
    }
    panel.sendEvent(key("\u{1B}", code: 53))
    _ = try await reopenAfterFold("Vim Escape after save conflict", text: vimText + "!", warning: saveError)
    guard try persistence.loadText()?.textValue.string == winningText else {
        throw PluginContractError("Vim Escape replaced the winning saved revision")
    }
    print("Passed workspace Vim Escape after a save conflict: warning and unsaved edit retained.")
}
