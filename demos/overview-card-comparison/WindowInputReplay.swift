import AppKit
@testable import ChiefUI

/// The passive chip anchors only locate a point. AppKit chooses the actual event recipient.
@MainActor private func click(_ id: String, right: Bool, in window: NSWindow) throws {
    func locate(in view: NSView) -> CGPoint? {
        if let anchor = view as? OverviewDemoTagAnchor.Location, anchor.tagID == id, !anchor.isHiddenOrHasHiddenAncestor {
            let visible = anchor.bounds.intersection(anchor.visibleRect)
            if !visible.isEmpty {
                let point = anchor.convert(CGPoint(x: visible.midX, y: visible.midY), to: nil)
                if (point.x >= window.frame.width / 2) == right { return point }
            }
        }
        for child in view.subviews { if let point = locate(in: child) { return point } }
        return nil
    }
    guard let content = window.contentView, let point = locate(in: content) else {
        throw DemoError(detail: "Missing \(right ? "right" : "left") control \(id)")
    }
    func event(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                           pressure: type == .leftMouseDown ? 1 : 0)!
    }
    let up = event(.leftMouseUp)
    NSApp.postEvent(up, atStart: true)
    window.sendEvent(event(.leftMouseDown))
    if NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false) === up {
        _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
        window.sendEvent(up)
    }
}

@MainActor private func sendBracket(_ bracket: String, in window: NSWindow) throws {
    let flags: NSEvent.ModifierFlags = [.shift, .command]
    func key(_ type: NSEvent.EventType, _ code: UInt16, _ text: String = "") -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                         isARepeat: false, keyCode: code)!
    }
    guard let code = (0..<128).map(UInt16.init).first(where: {
        key(.keyDown, $0).characters(byApplyingModifiers: .command) == bracket
    }) else { throw DemoError(detail: "No Command-layer bracket key on this input source") }
    let text = key(.keyDown, code).characters(byApplyingModifiers: flags) ?? bracket
    NSApp.postEvent(key(.keyDown, code, text), atStart: false)
    NSApp.postEvent(key(.keyUp, code, text), atStart: false)
}

@MainActor func checkWindowInput(_ model: Comparison, window: NSWindow) async throws {
    let paid: Set<String> = ["wallet-brief", "wallet-return", "retry-payment"]
    let billed: Set<String> = ["usage-alert", "quota-copy", "weekly-window"]
    let billing = NativeOverviewFilter(tag: "Billing", scope: "/Demo/API Platform", count: 0).id
    let launch = NativeOverviewFilter(tag: "Launch Desk", scope: "/Demo/Launch Desk", count: 0, isDirectory: true).id
    func expect(_ stage: String, _ membership: (Set<String>) -> Bool) async throws {
        do {
            try await model.wait(stage) {
                model.before.settled && model.after.settled && model.before.ids == model.after.ids && membership(model.before.ids)
            }
        } catch {
            throw DemoError(detail: "Failed \(stage). Left \(model.before.ids.sorted()), right \(model.after.ids.sorted())")
        }
        print(stage, model.before.ids.sorted())
    }

    try await model.wait("Waiting for key window") { window.isKeyWindow }
    try await expect("Initial Checkout") { $0.count == 12 && $0.contains("checkout-brief") }
    try click(model.api, right: false, in: window)
    try await expect("Left directory click selected API Platform") { $0.count == 10 && $0.contains("export-brief") }
    try click(billing, right: true, in: window)
    try await expect("Right rail click selected Billing") { $0 == billed }
    try click(model.checkout, right: true, in: window)
    try await expect("Right directory click selected Checkout") { $0.count == 12 && $0.contains("checkout-brief") }
    try click(model.payments, right: false, in: window)
    try await expect("Left rail click selected Payments") { $0 == paid }
    try sendBracket("]", in: window)
    try await expect("Next space restored Billing") { $0 == billed }
    try sendBracket("[", in: window)
    try await expect("Previous space restored Payments") { $0 == paid }
    try click(model.checkout, right: false, in: window)
    try await expect("Current directory click restored all cards") { $0.count == 12 && $0.contains("checkout-brief") }
    try click("unread", right: true, in: window)
    try await expect("Right status click showed empty Unread") { $0.isEmpty }
    try await model.perform(.reset)
    try await expect("Preset recovered from Unread") { $0.count == 12 && $0.contains("checkout-brief") }

    let reversal = Task { try await model.perform(.reverse) }
    try await model.wait("Waiting for preset Payments selection") { model.selection.choice(in: model.checkout)?.id == model.payments }
    try click(launch, right: true, in: window)
    try await reversal.value
    try await expect("Manual Launch Desk click interrupted reversal") { $0.count == 10 && $0.contains("launch-brief") }
    try click(model.checkout, right: false, in: window)
    try click(model.api, right: true, in: window)
    try await expect("Alternating pane clicks kept the latest space") { $0 == billed }
}
