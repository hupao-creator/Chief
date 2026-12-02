import AppKit
import ChiefCore
import ChiefPluginAPI
@testable import ChiefUI

@MainActor func noticeExitVisit() async throws {
    let model = RouteState()
    let scene = model.scene
    let panel = try Panel(size: CGSize(width: 720, height: 360))
    defer { panel.close() }
    panel.mount(RoutePanel(model: model))
    try await until("Dock mounted") { scene.dockCharacter != nil }
    guard let dispatch = NativeMokuDispatch(operation: .object([
        "name": .text("create_thread"), "completedAt": .integer(1),
        "arguments": .object(["target": .object(["codex": .object(["model": .text("Fixture")])])]),
        "result": .object(["ok": .bool(true), "threadId": .text("child")])
    ]), executionIsActive: false) else { throw ReplayFailure("Missing started dispatch") }
    let talk = "The first line of the reply\nThe second line stays here\nThe third line stays here\nThe last line of the reply"
    func message(_ id: String, started: Bool, singleLine: Bool = false) -> NativeMokuTalkMessage {
        let text = started ? dispatch.sentence(chinese: false) : singleLine ? "The last line of the reply" : talk
        return .init(id: JSONText(id), text: text, dispatch: started ? dispatch : nil)
    }
    func record(_ name: String, started: Bool, singleLine: Bool = false,
                action: () async throws -> Void) async throws {
        scene.setInputOpen(false)
        scene.receiveTalk(message(name, started: started, singleLine: singleLine))
        try await until("Presented " + name) { scene.talkPresentation.presented }
        try await pause(800)
        if name == "dispatch-expire", let deadline = scene.talkPresentation.deadline {
            try await Task.sleep(until: deadline - .seconds(2), clock: .continuous)
        }
        let movie = try await DockMovieCapture(window: panel, folder: name, continuousSamples: true, framesPerSecond: 120)
        try await pause(240)
        try await action()
        try await pause(900)
        try await movie.finish()
        try FileManager.default.moveItem(at: movie.directory.appendingPathComponent("window.mp4"),
                                         to: evidence.appendingPathComponent(name + ".mp4"))
    }
    func clickOutside() throws {
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: 30, y: 30), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1) else { throw ReplayFailure("Missing outside press") }
            NSApp.postEvent(event, atStart: false)
        }
    }
    try await record("talk-dismiss", started: false) {
        try clickOutside()
        try await until("Outside press consumed Talk") { scene.talkPresentation.message == nil }
    }
    model.running = true
    try await record("dispatch-expire", started: true) {
        try await until("Dispatch expired") { scene.talkPresentation.message == nil }
    }
    model.running = false
    for name in ["talk-compose", "short-talk-compose", "dispatch-compose"] {
        try await record(name, started: name == "dispatch-compose", singleLine: name == "short-talk-compose") {
            scene.beginComposing()
            try await until("Notice gave way to input") { scene.inputOpen && scene.talkPresentation.message == nil }
        }
    }
    try await record("talk-dispatch", started: false) {
        scene.receiveTalk(message("replacement", started: true))
    }
    try await record("dispatch-redirect", started: true) {
        try clickOutside()
        try await until("Started returning") { scene.talkPresentation.message == nil }
        try await pause(100)
        scene.beginComposing()
    }
    try await record("talk-permission", started: false) {
        model.request = .init(id: "permit", kind: .permission, title: "Allow this action?",
            actions: [.init(id: "allow", intent: .allow, label: "Allow")], questions: [])
        try await until("Permission above the Bar") { scene.dockInteractionVisible && scene.dockHitRects.count >= 2 }
    }
    model.request = nil
    try await until("Permission released") { !scene.dockInteractionVisible }
    try await record("dispatch-settings-redirect", started: true) {
        try clickOutside()
        try await until("Dismissed before opening Settings") { scene.talkPresentation.message == nil }
        try await pause(100)
        scene.openSettings()
        try await until("Redirected to Settings") { scene.settingsExpanded && !scene.settingsTransitioning }
    }
    scene.closeSettings()
    try await until("Closed Settings") { !scene.settingsOpen }
    try await record("dispatch-settings", started: true) {
        scene.openSettings()
        try await until("Expanded Settings") { scene.settingsExpanded && !scene.settingsTransitioning }
    }
}
