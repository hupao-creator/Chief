import AppKit
import ChiefCore
@testable import ChiefPluginUI
import SwiftUI
@testable import ChiefUI

@MainActor private final class EditingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor func replayEditorHistory(in workspace: URL) async throws {
    let store = NativeComposerDraftPersistence(storageDirectory: workspace.appendingPathComponent("editor-history"), scope: "chief")
    let draft = NativeComposerDraft(services: .init(stageFiles: { _, _ in [] }, discardAttachments: { _ in }),
                                    persistence: store, destination: .chief)
    let scene = NativeMokuSceneState()
    scene.setComposerContext(draft, opensInput: true, keepsInputOpen: true, autofocus: false)
    var receipt: CheckedContinuation<Void, any Error>?
    let panel = EditingPanel(contentRect: NSRect(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 20, y: 100,
                                            width: 720, height: 420), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    let root = NSHostingView(rootView: NativeMokuScene(state: scene) { Color.clear } dock: {
        NativeMokuDock(state: scene, draft: draft, cwd: "/fixture",
            onSend: { _ in try await withCheckedThrowingContinuation { receipt = $0 } }, onCancel: {})
    } settings: { EmptyView() }.environment(\.scenePhase, .active))
    panel.contentView = root
    panel.makeKeyAndOrderFront(nil)
    defer { panel.close() }
    func editor() -> NSTextView? { descendant(root) { (input: NSTextView) in input.isEditable } }
    try await awaitState("Undo replay editor did not mount") { scene.inputInteractionReady && editor() != nil }
    let input = editor()!
    panel.makeFirstResponder(input)
    try await awaitState("Undo replay did not acquire the key window and native responder") { panel.isKeyWindow && panel.firstResponder === input }
    func check(_ value: Bool, _ label: String) throws {
        guard value else { throw NSError(domain: "ComposerEditing", code: 1, userInfo: [NSLocalizedDescriptionKey: label]) }
    }
    var states: [[String: Any]] = []
    func checkpoint(_ label: String, _ text: String, disk: String? = nil) throws {
        let snapshot = try store.load()
        let body = snapshot?.contents.text ?? ""
        try check(input.string == text && draft.text == (disk ?? text) && body == draft.text && panel.firstResponder === input,
                  "\(label): native \(input.string), model \(draft.text), saved \(body), selection \(input.selectedRange())")
        states.append(["case": label, "text": text, "persisted": body, "selected": NSStringFromRange(input.selectedRange()),
                       "marked": NSStringFromRange(input.markedRange()), "textEditID": snapshot?.contents.textEditID.uuidString ?? "",
                       "canUndo": input.undoManager?.canUndo == true, "canRedo": input.undoManager?.canRedo == true])
        try JSONSerialization.data(withJSONObject: states, options: [.prettyPrinted, .sortedKeys])
            .write(to: workspace.appendingPathComponent("editor-history.json"), options: .atomic)
    }
    func edit(_ text: String) { input.insertText(text, replacementRange: input.selectedRange()) }
    func action(_ name: String, expecting text: String) async throws {
        let selector = Selector((name + ":"))
        let target = NSApp.target(forAction: selector, to: nil, from: panel)
        try check(NSApp.sendAction(selector, to: nil, from: panel), "Could not dispatch " + name)
        try await awaitState("The responder could not \(name) to \(text). Target \(String(describing: target)), typed \(input.string), undo \(input.undoManager?.canUndo == true), redo \(input.undoManager?.canRedo == true)") {
            input.string == text && draft.text == text
        }
    }
    let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
    edit("ORIGINAL")
    try checkpoint("typed", "ORIGINAL")
    input.setSelectedRange(.init(location: 2, length: 3))
    let originalEdit = try store.load()?.contents.textEditID
    try await Task.sleep(for: .milliseconds(35))
    try check(input.selectedRange() == .init(location: 2, length: 3) && originalEdit == (try store.load()?.contents.textEditID),
              "A selection or layout change edited the saved body")
    try await action("undo", expecting: "")
    try checkpoint("ordinary undo", "")
    try await action("redo", expecting: "ORIGINAL")
    try checkpoint("ordinary redo", "ORIGINAL")
    input.keyDown(with: enter)
    try await awaitState("Return did not open the pending send") { receipt != nil }
    receipt?.resume()
    receipt = nil
    try await awaitState("Accepted draft did not settle") { !draft.submitting && input.string.isEmpty }
    try check(input.undoManager?.canUndo == false && input.undoManager?.canRedo == false, "Sent body retained its undo actions")
    _ = NSApp.sendAction(Selector(("undo:")), to: nil, from: panel)
    try checkpoint("accepted send, empty undo", "")
    edit("NEXT🙂")
    try await action("undo", expecting: "")
    try checkpoint("successor undo", "")
    try await action("redo", expecting: "NEXT🙂")
    try checkpoint("successor redo", "NEXT🙂")

    input.keyDown(with: enter)
    try await awaitState("Second Return did not start the rejected send") { receipt != nil }
    let missing = NSRange(location: NSNotFound, length: 0)
    for marked in ["n", "ni", "ni'hao"] {
        input.setMarkedText(marked, selectedRange: .init(location: marked.utf16.count, length: 0), replacementRange: missing)
        try check(input.hasMarkedText() && input.markedRange() == .init(location: 0, length: marked.utf16.count), "Lost the native marked range")
        try checkpoint("mark " + marked, marked)
    }
    let markedRange = input.markedRange(), selection = input.selectedRange()
    receipt?.resume(throwing: NSError(domain: "Isolated rejected send", code: 1))
    receipt = nil
    try await awaitState("Rejection did not restore the durable prefix") { !draft.submitting }
    try checkpoint("rejection during composition", "ni'hao", disk: "NEXT🙂\n\nni'hao")
    try check(input.hasMarkedText() && input.markedRange() == markedRange && input.selectedRange() == selection, "Receipt mutated marked text")
    input.insertText("你好", replacementRange: missing)
    let merged = "NEXT🙂\n\n你好"
    try await awaitState("Committed candidate did not receive its recovered prefix") { input.string == merged && !input.hasMarkedText() }
    try check(input.selectedRange() == .init(location: merged.utf16.count, length: 0), "Recovered UTF-16 caret is misplaced")
    try checkpoint("committed candidate", merged)
    try await action("undo", expecting: "NEXT🙂")
    try checkpoint("undo recovered successor", "NEXT🙂")
    try await action("redo", expecting: merged)
    try checkpoint("redo recovered successor", merged)
    // A second live writer can update chips or replace the same UTF-16 body.
    // Their distinct edit identities determine which native history survives.
    for replaceBody in [false, true] {
        input.keyDown(with: enter)
        try await awaitState("Peer case did not start a send") { receipt != nil }
        edit("same text")
        guard let localID = try store.load()?.contents.textEditID else { throw NSError(domain: "Missing local body revision", code: 1) }
        let peer = NativeComposerDraft(services: .init(stageFiles: { _, _ in [] }, discardAttachments: { _ in }),
                                       persistence: store, destination: .chief)
        let folder = NativeComposerDirectory(name: "Folder", path: "/fixture/folder")
        if replaceBody { peer.inputText = "same text" } else { try check(peer.insertDirectory(folder), "Peer could not add its chip") }
        guard let peerID = try store.load()?.contents.textEditID else { throw NSError(domain: "Missing peer body revision", code: 1) }
        try check((localID != peerID) == replaceBody, "Peer edit recorded the wrong body identity")
        receipt?.resume()
        receipt = nil
        try await awaitState("Peer edit did not settle") { !draft.submitting }
        try checkpoint(replaceBody ? "peer body" : "peer chip", "same text")
        try check(input.undoManager?.canUndo == !replaceBody, "Peer edit kept the wrong undo range")
        if !replaceBody {
            try await action("undo", expecting: "")
            try checkpoint("chip survives native undo", "")
            try check(draft.directories.contains(folder), "Native Undo removed a peer directory")
            try await action("redo", expecting: "same text")
            try checkpoint("chip survives native redo", "same text")
        }
    }
    print("Passed mounted native typing, selection, undo, redo, accepted and rejected sends, marked text and draft reopening.")
}
