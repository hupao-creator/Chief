import AppKit
import ApplicationServices
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import ScreenCaptureKit
import SwiftUI
@testable import ChiefUI

@MainActor @Observable final class RouteState {
    let scene = NativeMokuSceneState()
    let draft = NativeComposerDraft(services: .init(stageFiles: { _, _ in [] }, discardAttachments: { _ in }))
    let settings = NativeSettingsModel(settings: .object([:]), revision: 0,
        save: { value, revision in .saved(settings: value, revision: revision + 1) },
        loadInstallations: { .object([:]) })
    var replyKey: JSONText?
    var running = false
    init() {
        scene.setComposerContext(draft, opensInput: false, autofocus: false)
    }
}

struct RoutePanel: View {
    let model: RouteState
    var body: some View {
        NativeMokuScene(state: model.scene) { Color(white: 0.9) } dock: {
            NativeMokuDock(state: model.scene, draft: model.draft, cwd: "/fixture",
                mode: model.running ? .running : .idle, running: model.running,
                replyKey: model.replyKey,
                onSend: { _ in }, onCancel: {})
        } settings: {
            if model.scene.settingsOpen {
                NativeSettingsPage(model: model.settings, locale: .english, harnesses: [],
                    harnessSettings: { _ in AnyView(EmptyView()) }, onClose: { _ in model.scene.closeSettings() })
            }
        }
    }
}

@MainActor func routesVisit(reduced: Bool, offscreen: Bool = false) async throws {
    let model = RouteState(), scene = model.scene, draft = model.draft
    let panel = try Panel(size: .init(width: 820, height: 640), offscreen: offscreen)
    defer { panel.close() }
    panel.mount(RoutePanel(model: model).environment(\._accessibilityReduceMotion, reduced))
    let root = panel.contentView!
    var events = [[String: Any]]()
    func record(_ name: String, _ detail: [String: Any] = [:]) throws {
        let eyes = root.descendants(NativeMokuCharacterCanvas.self).filter { $0.controller === scene.dockCharacter }
            .flatMap { $0.layer?.sublayers?.compactMap { $0 as? CAShapeLayer } ?? [] }
        var row: [String: Any] = ["event": name, "time": CACurrentMediaTime(), "size": NSStringFromRect(scene.capsuleFrame),
            "hosts": root.descendants(MokuHorizontalTravelView.self).count, "draft": draft.text,
            "expression": String(describing: scene.dockCharacter?.input?.expression),
            "eyeTracks": eyes.filter { $0.animation(forKey: "moku.expression") != nil }.count,
            "editorFocused": panel.firstResponder is NSTextView]
        row.merge(detail) { _, new in new }
        events.append(row)
        try save(events, "routes.json")
    }
    try await until("Dock mounted") { scene.dockCharacter?.input?.expression == .idle }
    let filter = offscreen ? nil : try await panel.filter()
    func capture(_ name: String) async throws {
        if let filter {
            try await savePNG(SCScreenshotManager.captureImage(contentFilter: filter, configuration: panel.configuration()), name + ".png")
        } else {
            try panel.saveOffscreenImage(name)
        }
    }
    try await pause(470)
    try await betweenBlinks()
    model.replyKey = "unread"
    try await until("Unread face") { scene.dockCharacter?.input?.expression == .happy }
    try record("unread")
    try await pause(95)
    scene.toggleInput()
    try await until("Reply acknowledged") { scene.readReplies.contains("unread") }
    scene.toggleInput()
    try await until("Read face") { scene.dockCharacter?.input?.expression == .idle }
    try record("read")

    try await until("Input finished folding") { !scene.inputOpen && !scene.inputLeaving }
    let opener = try await button("moku-open-input", press: true)
    try check(opener.count == 1 && opener[0]["press"] == "0", "Open Chief input: " + String(describing: opener))
    // Deliver the first character once, before polling the responder.
    func key(_ text: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text.lowercased(),
            isARepeat: false, keyCode: code)!)
    }
    key("Z", code: 6)
    try await until("First key after opening input") { draft.text == "Z" && panel.firstResponder is NSTextView }
    let editor = panel.firstResponder as! NSTextView
    key("\r", code: 36, modifiers: .command)
    try await until("Command-Return inserts a newline in the open input") { scene.inputOpen && draft.text == "Z\n" }
    editor.insertText("🌲字", replacementRange: editor.selectedRange())
    editor.setSelectedRange(NSRange(location: 2, length: 2))
    try record("first-key-selection", ["selection": NSStringFromRange(editor.selectedRange())])

    key("\u{1B}", code: 53)
    try await until("Escape folded the input and preserved the draft") { !scene.inputOpen && draft.text == "Z\n🌲字" }
    try await pause(70)
    scene.toggleInput(focusOnOpening: true)
    try await until("Same editor on reversal") { panel.firstResponder === editor }
    try check(editor.selectedRange() == NSRange(location: 2, length: 2), "Reopening UTF-16 selection")
    editor.setMarkedText("pin", selectedRange: .init(location: 3, length: 0), replacementRange: editor.selectedRange())
    try check(editor.hasMarkedText(), "Native marked text")
    editor.insertText("拼", replacementRange: .init(location: NSNotFound, length: 0))
    try await until("Native commit after reversal") { !editor.hasMarkedText() && draft.text == "Z\n拼字" }
    try record("reopen-marked-commit")
    scene.overviewVisible = false
    try await pause(85)
    try record("withdrawing", ["hitRects": scene.dockHitRects.count])
    scene.overviewVisible = true
    try await pause(750)
    try check(root.descendants(MokuHorizontalTravelView.self).count == 1 && scene.dockContentVisible, "Reversed host count")
    try record("route-reversed")
    scene.overviewVisible = false
    try await until("Host retired") { root.descendants(MokuHorizontalTravelView.self).isEmpty }
    try record("route-away")
    scene.overviewVisible = true
    try await until("Host returned") { root.descendants(MokuHorizontalTravelView.self).count == 1 && !scene.dockHitRects.isEmpty }
    try check(draft.text == "Z\n拼字", "Route draft")
    try record("route-return")

    scene.receiveTalk(.init(id: "bar-talk", text: "Ready for review"))
    try await until("Talk presented") { scene.talkPresentation.presented }
    let deadline = scene.talkPresentation.deadline
    scene.openSettings()
    try await pause(150)
    scene.closeSettings()
    try await pause(65)
    scene.openSettings()
    try await until("Settings settled after reversal") { scene.settingsExpanded && !scene.settingsTransitioning }
    try check(try await button("settings-close").count == 1, "Settings close control after reversal")
    try await capture("settings-after-reversal")
    _ = try await button("settings-close", press: true)
    try await until("Settings closed") { !scene.settingsOpen }
    try check(draft.text == "Z\n拼字" && (scene.talkPresentation.deadline == deadline || scene.talkPresentation.message == nil),
              "Cover changed draft or extended Talk")
    try record("talk-settings-return")

}
