import AppKit
import SwiftUI
@testable import ChiefUI

@MainActor @Observable private final class IdentityControls {
    let scene = NativeMokuSceneState()
    var showsHarness = true
    var holdsMark = false
    var generation = UUID()
    var deliveredHold = false
    var admitted: UUID?
}

private struct IdentityVisit: View {
    let controls: IdentityControls

    var body: some View {
        let generation = controls.generation
        NativeMokuDockIdentity(state: controls.scene, harness: nil,
            showsHarness: controls.showsHarness, holdsMark: controls.holdsMark,
            entranceReady: true, generation: generation, animation: .default,
            onSettled: { controls.admitted = generation }) {
                Image(systemName: "eyes")
            }
            .onChange(of: controls.holdsMark) { _, held in controls.deliveredHold = held }
    }
}

@MainActor func identityHoldVisit() async throws {
    let controls = IdentityControls()
    let panel = try Panel(size: CGSize(width: 168, height: 64))
    defer { panel.close() }
    panel.mount(IdentityVisit(controls: controls))
    try await until("Initial Harness identity did not settle") {
        controls.scene.harnessSeat != nil && controls.admitted == controls.generation
    }
    guard let flip = panel.contentView?.descendants(NativeMokuFlipSeat.self).first,
          let front = flip.front.layer, let back = flip.back.layer else {
        throw ReplayFailure("Missing mounted identity planes")
    }
    func turning() -> Bool { front.animation(forKey: "chief.harness.flip") != nil }
    var events: [[String: Any]] = []
    func record(_ name: String) throws {
        events.append(["event": name, "time": CACurrentMediaTime(), "turning": turning(),
            "holdsMark": controls.deliveredHold, "ownsSeat": controls.scene.harnessSeat != nil,
            "admitted": controls.admitted == controls.generation, "frontTiltCosine": front.presentation()?.transform.m22 ?? 1,
            "frontOpacity": front.opacity,
            "backOpacity": back.opacity])
        try save(events, "identity-hold.json")
    }
    func holdReturningEyes() async throws {
        controls.showsHarness = false
        try await until("Return did not start turning the mounted identity", turning)
        controls.holdsMark = true
        try await until("Second hold did not reach the mounted identity") { controls.deliveredHold }
        try record("hold during return")
        try check(turning(), "Second hold missed the active turn")
    }
    try await holdReturningEyes()
    try await until("Eye turn did not finish") { !turning() && front.opacity == 0 && back.opacity == 1 }
    do {
        try await until("Settled eyes retained the Harness seat") { controls.scene.harnessSeat == nil }
    } catch {
        try record("settled eyes still own seat")
        throw error
    }
    try record("settled eyes released seat")

    func reopen() {
        controls.generation = UUID()
        controls.showsHarness = true
        controls.holdsMark = false
    }
    reopen()
    try await until("Harness did not regain the released seat") {
        controls.admitted == controls.generation && controls.scene.harnessSeat != nil
    }
    try await holdReturningEyes()
    // Reopen from a displayed intermediate angle, after SwiftUI has delivered
    // the hold and Core Animation has committed the returning turn.
    try await until("The returning identity never reached an intermediate angle") {
        guard turning(), let plane = front.presentation() else { return false }
        return abs(plane.transform.m22) < 0.85
    }
    try record("reopen during displayed turn")
    reopen()
    do {
        try await until("Reopened Harness lost its seat or its admission callback") {
            !turning() && front.opacity == 1 && controls.scene.harnessSeat != nil
                && controls.admitted == controls.generation
        }
    } catch {
        try record("reversal failed")
        throw error
    }
    try record("reversal admitted replacement")
}
