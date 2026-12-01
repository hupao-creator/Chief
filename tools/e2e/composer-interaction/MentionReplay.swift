import AppKit
import ChiefCore
import ChiefPluginUI
import SwiftUI
@testable import ChiefUI

@MainActor func descendant<T: NSView>(_ view: NSView, matching: (T) -> Bool) -> T? {
    if let node = view as? T, matching(node) { return node }
    for child in view.subviews {
        if let node = descendant(child, matching: matching) { return node }
    }
    return nil
}

@MainActor func awaitState(_ message: @autoclosure () -> String, _ ready: () -> Bool) async throws {
    let end = ContinuousClock.now.advanced(by: .seconds(8))
    while !ready(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
    guard ready() else { throw NSError(domain: "MountedComposer", code: 1, userInfo: [NSLocalizedDescriptionKey: message()]) }
}

@MainActor func replayAgentCompletion(in workspace: URL, services: NativeWorkspaceServices) async throws {
    let scene = NativeMokuSceneState()
    let profile = workspace.appendingPathComponent("agent-composer")
    let persistence = NativeComposerDraftPersistence(storageDirectory: profile, scope: "mention-replay")
    let draft = NativeComposerDraft(services: .init(stageFiles: { _, _ in [] }, discardAttachments: { _ in }), persistence: persistence)
    scene.setComposerContext(draft, opensInput: true, keepsInputOpen: true, autofocus: false)
    let history = workspace.appendingPathComponent("home/.claude/projects/completion/selected.jsonl")
    let candidates = ["first", "fresh"].map {
        NativeComposerDirectory(name: "Work", path: JSONText(workspace.appendingPathComponent($0 + "/Work").path))
    }
    var visits = 0
    var catalog: [String] = []
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 420),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.ignoresMouseEvents = true
    panel.setFrameOrigin(CGPoint(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 20, y: 100))
    let root = NSHostingView(rootView: NativeMokuScene(state: scene) { Color.clear } dock: {
        NativeMokuDock(state: scene, draft: draft, cwd: "/fixture", threadID: "agent",
            loadMentionDirectories: {
                visits += 1
                let directories = try await services.knownDirectories()
                catalog = directories.map { $0.path.string }
                return directories
            },
            onSend: { _ in }, onCancel: {})
    } settings: { EmptyView() }.environment(\.scenePhase, .active))
    panel.contentView = root
    panel.orderBack(nil)
    defer { panel.close() }
    func editor() -> NSTextView? { descendant(root) { (input: NSTextView) in input.isEditable } }
    func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "AgentCompletion", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    try await awaitState("Agent editor did not mount") { editor() != nil && scene.inputInteractionReady }
    let input = editor()!
    try require(panel.makeFirstResponder(input), "Agent editor did not acquire focus")
    input.insertText("🙂 before  after", replacementRange: NSRange(location: 0, length: 0))
    try await Task.sleep(for: .milliseconds(160))
    try require(visits == 0, "Opening or typing an ordinary follow-up requested the catalog")
    let selection = NSRange(location: 3, length: 3)
    input.setSelectedRange(selection)
    func rowsApart() -> Bool? {
        guard let button = descendant(root, matching: { (button: NSButton) in button.identifier?.rawValue == "moku-send" }) else { return nil }
        let text = input.convert(input.visibleRect, to: nil), action = button.convert(button.bounds, to: nil)
        return text.midY - action.midY > 18
    }
    panel.setContentSize(NSSize(width: 244, height: 420))
    try await awaitState("A genuinely narrow Dock did not put its editor above Send") { rowsApart() == true }
    panel.setContentSize(NSSize(width: 720, height: 420))
    try await awaitState("The wide Dock did not restore its input row") { rowsApart() == false }
    try require(editor() === input && panel.firstResponder === input && input.selectedRange() == selection && visits == 0,
                "Width changes replaced the focused editor, selection or ordinary input policy")
    print("Passed genuine 244 pt compact and 720 pt ordinary Dock rows with the same focused editor and selection.")
    let prefix = "🙂 before "
    let caret = prefix.utf16.count
    var observations: [[String: Any]] = []
    for (index, candidate) in candidates.enumerated() {
        try JSONSerialization.data(withJSONObject: ["cwd": candidate.path.string]).write(to: history, options: .atomic)
        input.setSelectedRange(NSRange(location: caret, length: 0))
        let start = DispatchTime.now().uptimeNanoseconds
        input.insertText("@", replacementRange: input.selectedRange())
        let label = candidate.name.string + ", " + candidate.path.string
        try await awaitState("Active @ did not load the requested catalog") {
            visits == index + 1 && catalog.contains(candidate.path.string) && scene.dockMentionHitRect?.isEmpty == false
        }
        let displayed = try await mountedButton(label)
        guard let frame = displayed["frame"], !NSRectFromString(frame).isEmpty else {
            throw NSError(domain: "Candidate has no displayed accessibility frame", code: 1)
        }
        observations.append(["visit": index + 1, "loaderCalls": visits, "candidate": candidate.path.string, "accessibilityFrame": frame,
                             "elapsedMilliseconds": Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000])
        input.insertText("Work", replacementRange: input.selectedRange())
        try await Task.sleep(for: .milliseconds(130))
        let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
        input.keyDown(with: tab)
        try await awaitState("Tab did not select the matching directory") { draft.directories.contains(candidate) }
        try await awaitState("Query replacement moved the caret") { input.selectedRange() == NSRange(location: caret, length: 0) }
        try require(visits == index + 1 && draft.text == prefix + " after", "Query refinement reloaded or changed adjacent text")
        try require(try persistence.loadText()?.textValue.string == draft.text, "The editor published partial mention text")
    }
    // A selected range inside an @ token suppresses a new completion.
    panel.makeFirstResponder(nil)
    draft.text = prefix + "@Wo after"
    try await awaitState("Blurred editor did not install the selection fixture") { input.string == draft.text }
    input.setSelectedRange(.init(location: caret + 1, length: 2))
    panel.makeFirstResponder(input)
    try await Task.sleep(for: .milliseconds(160))
    try require(visits == 2 && input.selectedRange().length == 2, "Nonempty selection opened completion or lost selection")
    try JSONSerialization.data(withJSONObject: observations, options: [.sortedKeys, .prettyPrinted])
        .write(to: workspace.appendingPathComponent("completion.json"))
    print("Passed mounted ordinary Agent typing, lazy fresh catalog, Tab, UTF-16 caret and nonempty selection.")
}

@MainActor func replayMountedTextLimits() async throws {
    let line = String(repeating: "a", count: 99) + "\n"
    let oversized = String(repeating: line, count: 10_000) + "x"
    for destination: NativeComposerSubmissionPolicy.Destination in [.agent, .chief] {
        let draft = NativeComposerDraft(services: .init(stageFiles: { _, _ in [] }, discardAttachments: { _ in }),
                                        destination: destination)
        let scene = NativeMokuSceneState()
        // Keep the editor on screen so both actions exercise the same mounted view.
        scene.setComposerContext(draft, opensInput: true, keepsInputOpen: true, autofocus: false)
        var sent: [String] = []
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 420),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.setFrameOrigin(CGPoint(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 20, y: 100))
        let root = NSHostingView(rootView: NativeMokuScene(state: scene) { Color.clear } dock: {
            NativeMokuDock(state: scene, draft: draft, cwd: "/fixture", threadID: destination == .agent ? "agent" : nil,
                           onSend: { sent.append($0.text) }, onCancel: {})
        } settings: { EmptyView() }.environment(\.scenePhase, .active))
        panel.contentView = root
        panel.orderBack(nil)
        defer { panel.close() }
        func sendButton() -> NSButton? { descendant(root) { (button: NSButton) in button.identifier?.rawValue == "moku-send" } }
        func editor() -> NSTextView? { descendant(root) { (input: NSTextView) in input.isEditable } }
        try await awaitState("Text limit editor did not mount") { editor() != nil && scene.inputInteractionReady }
        let input = editor()!
        panel.makeFirstResponder(input)
        let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36)!
        draft.inputText = oversized
        try await awaitState("Oversized draft did not disable Send") { input.string == oversized && sendButton()?.isEnabled == false }
        input.keyDown(with: enter)
        sendButton()?.performClick(nil)
        try await Task.sleep(for: .milliseconds(70))
        guard sent.isEmpty, draft.text == oversized else { throw NSError(domain: "Oversized draft dispatched or changed", code: 1) }
        for correction in ["button", "return"] {
            draft.inputText = correction
            try await awaitState("Corrected draft did not enable Send") { sendButton()?.isEnabled == true && input.string == correction }
            if correction == "button" { sendButton()?.performClick(nil) }
            else { input.keyDown(with: enter) }
            try await awaitState("Corrected draft did not dispatch via " + correction) { sent.last == correction && !draft.submitting }
        }
        guard sent == ["button", "return"] else { throw NSError(domain: "Unexpected corrected dispatch count", code: 1) }
    }
    print("Passed mounted Agent and Chief Send and Return at 1,000,001 UTF-16 units and after correction.")
}
