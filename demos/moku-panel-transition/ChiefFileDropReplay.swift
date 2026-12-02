import AppKit
import ChiefCore
import ChiefPluginUI
import SwiftUI
@testable import ChiefUI

/// Use a real WindowServer drag with Finder's file-URL pasteboard format.
@MainActor private final class FileDragSource: NSView, NSDraggingSource {
    var urls: [URL] = []
    var started = false
    var result: (operation: NSDragOperation, location: NSPoint)?

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        ("Drag file" as NSString).draw(at: CGPoint(x: 11, y: 12),
                                      withAttributes: [.foregroundColor: NSColor.labelColor])
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard !started else { return }
        started = true
        let items = urls.map { url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let point = convert(event.locationInWindow, from: nil)
            item.setDraggingFrame(NSRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24),
                                  contents: NSImage(systemSymbolName: "doc", accessibilityDescription: nil))
            return item
        }
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        result = (operation, screenPoint)
    }
}

private struct FileDropReplayFailure: Error, CustomStringConvertible {
    let description: String
}

@MainActor func replayChiefFileDrops() async throws {
    func require(_ condition: Bool, _ failure: String) throws {
        guard condition else { throw FileDropReplayFailure(description: failure) }
    }
    func wait(_ failure: String, seconds: Int = 4, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(condition(), failure)
    }
    let useOperator = CommandLine.arguments.contains("--manual-file-drops")
    if !useOperator {
        try require(CGPreflightPostEventAccess(), "System pointer permission is required for file drag replay")
    }
    guard let screen = NSScreen.screens.first else { throw FileDropReplayFailure(description: "No desktop display") }

    let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    let files = ["folded.txt", "open.txt", "existing.txt"].map { workspace.appendingPathComponent($0) }
    for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
    let folder = workspace.appendingPathComponent("Dropped folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    var staged: [URL] = []
    let draft = NativeComposerDraft(services: .init(stageFiles: { selection, _ in
        try selection.map { item in
            guard case .file(let url) = item.source, files.contains(url) else {
                throw FileDropReplayFailure(description: "Unexpected staging source: \(item.name)")
            }
            staged.append(url)
            return .init(id: JSONText(UUID().uuidString), path: JSONText(url.path), name: JSONText(item.name),
                         mimeType: JSONText(item.mimeType), size: item.size, kind: .file)
        }
    }, discardAttachments: { _ in }))
    let scene = NativeMokuSceneState()
    scene.setComposerContext(draft, opensInput: false, autofocus: false)
    let width: CGFloat = 720, height: CGFloat = 460
    let panel = NSPanel(contentRect: NSRect(x: screen.visibleFrame.midX - width / 2, y: screen.visibleFrame.midY - height / 2,
                                          width: width, height: height),
                        styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.title = "Chief File Drop Replay"
    panel.isReleasedWhenClosed = false
    panel.level = .floating
    let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    let host = NSHostingView(rootView: NativeMokuScene(state: scene) { Color.gray } dock: {
        NativeMokuDock(state: scene, draft: draft, cwd: "", disabled: scene.disabled,
                       onSend: { _ in }, onCancel: {})
    } settings: { Color.black }
        .environment(\.scenePhase, .active).environment(\.locale, Locale(identifier: "en")))
    host.frame = root.bounds
    root.addSubview(host)
    let source = FileDragSource(frame: NSRect(x: 32, y: height - 72, width: 72, height: 40))
    root.addSubview(source)
    panel.contentView = root
    panel.makeKeyAndOrderFront(nil)
    defer { panel.close() }
    try await wait("Folded Overview did not mount") { scene.windowVisible && scene.capsuleFrame.width == 168 }
    try await Task.sleep(for: .milliseconds(500))

    func quartz(_ point: NSPoint) -> CGPoint {
        let screenPoint = panel.convertPoint(toScreen: point)
        return CGPoint(x: screenPoint.x, y: screen.frame.maxY - screenPoint.y)
    }
    func ownsPointerTarget(_ point: CGPoint) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let top = windows.first { window in
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return rect.contains(point)
        }
        return top?[kCGWindowNumber as String] as? Int == panel.windowNumber
    }
    func send(_ type: CGEventType, at point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }
    func drag(_ urls: [URL], to point: CGPoint, label: String, expected: NSDragOperation) async throws {
        source.urls = urls
        source.started = false
        source.result = nil
        if useOperator {
            for _ in 0..<3 {
                print("Drag from the source to \(label) (window point \(point)).")
                try await wait("\(label): no completed pointer drag", seconds: 120) { source.result != nil }
                if let result = source.result {
                    let landed = panel.convertPoint(fromScreen: result.location)
                    if hypot(landed.x - point.x, landed.y - point.y) <= 12 { break }
                    print("Drag ended at \(landed); retry the destination.")
                }
                source.started = false
                source.result = nil
            }
        } else {
            let start = quartz(CGPoint(x: source.frame.midX, y: source.frame.midY))
            let target = quartz(point)
            try require(ownsPointerTarget(start) && ownsPointerTarget(target), "Replay window must own the drag endpoints")
            send(.mouseMoved, at: start)
            send(.leftMouseDown, at: start)
            var released = false
            defer { if !released { send(.leftMouseUp, at: start) } }
            try await Task.sleep(for: .milliseconds(100))
            send(.leftMouseDragged, at: CGPoint(x: start.x + 16, y: start.y))
            try await wait("\(label): source could not start an AppKit drag") { source.started }
            send(.leftMouseDragged, at: target)
            try await Task.sleep(for: .milliseconds(300))
            send(.leftMouseUp, at: target)
            released = true
            try await wait("\(label): drag did not finish") { source.result != nil }
        }
        guard let result = source.result else { throw FileDropReplayFailure(description: "Missing drag result") }
        let landed = panel.convertPoint(fromScreen: result.location)
        try require(hypot(landed.x - point.x, landed.y - point.y) <= 12,
                    "\(label): expected window point \(point), released at \(landed)")
        try require(result.operation == expected,
                    "\(label): expected operation \(expected.rawValue), got \(result.operation.rawValue) at \(landed)")
        print("File drag \(label): operation=\(result.operation.rawValue), window point=\(landed)")
    }
    func stagedNames() -> [String] {
        draft.attachments.compactMap { attachment in
            guard case .ready = attachment.status else { return nil }
            return attachment.name.string
        }
    }

    let frame = scene.capsuleFrame
    let bar = CGPoint(x: frame.midX, y: height - frame.midY)
    let beside = CGPoint(x: bar.x + 140, y: bar.y)
    try await drag([files[0]], to: beside, label: "beside folded Bar", expected: [])
    try require(!scene.inputOpen && staged.isEmpty, "A drop beside the Bar changed the draft")

    try await drag([files[0]], to: bar, label: "folded Bar", expected: .copy)
    try await wait("Dropping on the folded Bar did not open, focus and stage") {
        scene.inputOpen && panel.firstResponder is NSTextView && staged == [files[0]]
            && !draft.importing && stagedNames() == [files[0].lastPathComponent]
    }
    guard let editor = panel.firstResponder as? NSTextView, let scroll = editor.enclosingScrollView else {
        throw FileDropReplayFailure(description: "The open editor has no native viewport")
    }
    try await Task.sleep(for: .milliseconds(500))
    let editorFrame = scroll.convert(scroll.bounds, to: nil)
    // The fixture's source shares the window with the target. Treat its
    // initiating press as owned so it behaves like a drag started in Finder.
    scene.dockHitRects.append(CGRect(x: source.frame.minX, y: height - source.frame.maxY,
                                      width: source.frame.width, height: source.frame.height))
    try await drag([files[1]], to: CGPoint(x: editorFrame.midX, y: editorFrame.midY), label: "open input", expected: .copy)
    try await wait("The open editor did not stage the file") {
        staged == Array(files.prefix(2)) && !draft.importing && draft.text.isEmpty
            && stagedNames() == files.prefix(2).map(\.lastPathComponent)
    }

    scene.setInputOpen(false)
    try await Task.sleep(for: .milliseconds(550))
    try await drag([files[2], folder], to: bar, label: "folded draft with attachments", expected: .copy)
    try await wait("The mixed drop did not extend the existing draft") {
        scene.inputOpen && staged == files && !draft.importing && stagedNames() == files.map(\.lastPathComponent)
            && draft.directories.map(\.path) == [JSONText(folder.path)]
    }

    if useOperator { try await Task.sleep(for: .seconds(5)) }
    scene.setInputOpen(false)
    scene.disabled = true
    try await Task.sleep(for: .milliseconds(550))
    try await drag([files[0]], to: bar, label: "disabled Bar", expected: [])
    try require(!scene.inputOpen && staged == files, "The disabled Bar changed the draft")
    scene.disabled = false

    scene.openSettings()
    try await Task.sleep(for: .milliseconds(700))
    try await drag([files[0]], to: bar, label: "Settings cover", expected: [])
    try require(!scene.inputOpen && staged == files, "The Settings cover changed the draft")
    scene.closeSettings()
    try await wait("Settings did not close") { !scene.settingsOpen }
    scene.readingPanelVisible = true
    scene.overviewVisible = false
    try await Task.sleep(for: .milliseconds(550))
    try await drag([files[0]], to: bar, label: "reader cover", expected: [])
    try require(!scene.inputOpen && staged == files, "The reader cover changed the draft")
    print("Passed Chief system file drags, draft preservation, staged files and folder reference, and focus.")
}
