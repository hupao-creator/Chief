import AppKit
import QuartzCore
import SwiftUI

struct NativeMokuCharacterInput: Equatable {
    var expression: MokuExpression
    var focus: Double
    var running: Bool
    var capsuleSize: CGSize
    var cornerRadius: CGFloat
    var motion: Bool
    var dark: Bool
    var immediateOrbit = false

    func changesOnlyCompactExpression(from previous: Self?) -> Bool {
        guard let previous, previous.expression != expression, focus == 0, !running,
              [.idle, .curious, .happy].contains(previous.expression),
              [.idle, .curious, .happy].contains(expression) else { return false }
        var sameExpression = self
        sameExpression.expression = previous.expression
        return previous == sameExpression
    }
}

struct NativeMokuCharacterPose {
    var values: [String: Double]
    subscript(_ key: String) -> Double {
        get { values[key, default: 0] }
        set { values[key] = newValue }
    }
    func map(_ transform: (String) -> Double) -> Self {
        Self(values: Dictionary(uniqueKeysWithValues: values.keys.map { ($0, transform($0)) }))
    }
    func eye(_ side: String) -> MokuEye {
        MokuEye(x: self[side + "x"], y: self[side + "y"], w: max(1, self[side + "w"]),
                h: max(1, self[side + "h"]), radius: max(0, self[side + "r"]),
                rotation: self[side + "a"], opacity: 1)
    }
}

extension MokuEye {
    func tracking(_ gaze: MokuRunningFrame.Eyes) -> Self {
        var eye = self
        eye.x += gaze.x * 0.12 / NativeMokuCapsuleEyes.eyeScale
        eye.y = y * gaze.scaleY + gaze.y * 0.12 / NativeMokuCapsuleEyes.eyeScale
        eye.h *= gaze.scaleY
        return eye
    }
}

/// Face and orbit share a visible-time clock for retargeting their layer animations.
@MainActor final class NativeMokuCharacterMotion: NSObject {
    private(set) var input: NativeMokuCharacterInput?
    private var frameClock = 0.0
    private var clockStarted: CFTimeInterval?
    var clock: Double { time(at: CACurrentMediaTime()) }
    private func time(at media: CFTimeInterval) -> Double {
        frameClock + (clockStarted.map { max(0, media - $0) * 1000 } ?? 0)
    }
    var pose: NativeMokuCharacterPose { sample(at: clock) }
    private var from = NativeMokuCharacterPose(values: [:])
    private var velocity = NativeMokuCharacterPose(values: [:])
    private(set) var transitionAt = 0.0
    private var duration = 0.0
    private var orbitGeometry: NativeMokuRunningGeometry?
    private var orbitSize = CGSize.zero
    private var orbitRadius = 0.0
    private var orbitCycle: NativeMokuOrbitCycle?
    private var orbitStart = 0.0
    private var fadeAt = 0.0
    private var fadeFrom = 0.0
    private func visibility(at time: Double) -> Double {
        MokuRunningStory.clamp(fadeFrom + (input?.running == true ? 1 : -1) * (time - fadeAt) / 550)
    }
    var orbitDots: [MokuRunningFrame.Dot] {
        let now = clock
        return visibility(at: now) > 0 ? orbitGeometry?.sample(milliseconds: now - orbitStart).dots ?? [] : []
    }
    var orbitOpacity: Double { MokuRunningStory.smooth(visibility(at: clock)) }
    private var preciseExpression = false
    private struct SeatState: Equatable {
        let bounds: CGRect
        let active: Bool
    }
    private var faceState: SeatState?
    private var orbitState: SeatState?
    private weak var face: NativeMokuCharacterCanvas?
    private weak var decorations: NativeMokuCharacterCanvas?
    private var stationaryTarget: NativeMokuCharacterPose?
    private(set) var onboardingBlinkStart: Date?
    private var firstIdleBlink: Date?

    func blinkOpening(at date: Date) -> Double {
        guard faceState?.active == true else { return 1 }
        let window = NativeMokuCapsuleBlinkTiming.window(at: date, first: onboardingBlinkStart ?? firstIdleBlink)
        guard window.contains(date) else { return 1 }
        return NativeMokuCapsuleBlinkTiming.factor(progress: date.timeIntervalSince(window.lowerBound) / NativeMokuCapsuleBlinkTiming.duration)
    }

    var isTransitioning: Bool { clock < transitionAt + duration }
    private var visible: Bool {
        input?.motion == true
            && (face?.motionVisible == true || decorations?.motionVisible == true)
    }

    func attach(_ view: NativeMokuCharacterCanvas) {
        if view.seat == .face {
            face?.blinkLayers?.stop()
            face = view
            faceState = nil
        } else {
            decorations = view
            orbitState = nil
        }
        visibilityChanged()
    }
    func detach(_ view: NativeMokuCharacterCanvas) {
        if face === view { face = nil; faceState = nil }
        if decorations === view { decorations = nil; orbitState = nil }
        visibilityChanged()
    }

    func configure(_ next: NativeMokuCharacterInput) {
        guard input != next else { return }
        let previous = input
        let now = clock
        let previousPose = previous == nil ? nil : sample(at: now)
        let previousVelocity = previousPose.map { before in
            let after = sample(at: now + 0.01)
            return before.map { (after[$0] - before[$0]) / 0.01 }
        }
        if previous?.running != next.running {
            fadeFrom = visibility(at: now)
            fadeAt = now
            if next.running && fadeFrom == 0 {
                orbitStart = now - (next.immediateOrbit ? MokuRunningStory.liftEnd * MokuRunningStory.beatMS : 0)
            }
            orbitState = nil
        }
        if next.running, orbitGeometry == nil || previous?.capsuleSize != next.capsuleSize
            || previous?.cornerRadius != next.cornerRadius || previous?.running != true {
            let geometry = NativeMokuRunningGeometry(size: next.capsuleSize, cornerRadius: next.cornerRadius)
            orbitGeometry = geometry
            if orbitSize != next.capsuleSize || orbitRadius != next.cornerRadius {
                orbitSize = next.capsuleSize
                orbitRadius = next.cornerRadius
                orbitCycle = nil
            }
            orbitState = nil
        }
        input = next
        stationaryTarget = nil
        let changed = previous.map { old in
            old.expression != next.expression || old.focus != next.focus || old.running != next.running
                || old.capsuleSize != next.capsuleSize
                || old.cornerRadius != next.cornerRadius
        } ?? true
        if changed {
            from = previousPose ?? target(at: now)
            velocity = previousVelocity ?? from.map { _ in 0 }
            transitionAt = now
            if let previous {
                if previous.running != next.running {
                    duration = 550
                } else if previous.focus != next.focus || previous.capsuleSize != next.capsuleSize {
                    duration = NativeMokuCapsuleLayout.overviewExpansionDuration * 1000
                } else {
                    duration = 420
                }
            } else {
                duration = 0
            }
        }
        if changed || previous?.dark != next.dark {
            faceState = nil
            preciseExpression = next.changesOnlyCompactExpression(from: previous)
        }
        visibilityChanged()
    }

    /// A common cubic can carry both eyes when their incoming velocity lies
    /// along the new path. A three-way interruption can turn each component
    /// differently and needs separately sampled paths.
    private func expressionSlope() -> Double? {
        let destination = target(at: transitionAt + duration)
        let keys = destination.values.keys
        guard let key = keys.max(by: { abs(destination[$0] - from[$0]) < abs(destination[$1] - from[$1]) }),
              abs(destination[key] - from[key]) > 0.000001 else { return nil }
        let slope = duration * velocity[key] / (destination[key] - from[key])
        return keys.allSatisfy { abs(duration * velocity[$0] - slope * (destination[$0] - from[$0])) < 0.000001 }
            ? slope : nil
    }

    private var canPlayOnboardingBlink: Bool {
        NSApp.isActive && input?.motion == true && face?.motionVisible == true
    }

    func scheduleOnboardingBlink(at start: Date) {
        guard firstIdleBlink == nil, canPlayOnboardingBlink else { return }
        faceState = nil
        onboardingBlinkStart = start
        firstIdleBlink = start.addingTimeInterval(NativeMokuCapsuleBlinkTiming.interval)
        visibilityChanged()
    }

    func cancelOnboardingBlink() {
        guard onboardingBlinkStart != nil else { return }
        onboardingBlinkStart = nil
        faceState = nil
        visibilityChanged()
    }

    func visibilityChanged() {
        let wall = Date.now
        let media = CACurrentMediaTime()
        let now = time(at: media)
        let active = visible
        if active != (clockStarted != nil) {
            frameClock = now
            clockStarted = active ? media : nil
        }
        if let start = onboardingBlinkStart,
           !canPlayOnboardingBlink || wall >= start.addingTimeInterval(NativeMokuCapsuleBlinkTiming.duration) {
            onboardingBlinkStart = nil
            faceState = nil
        }
        if let input {
            let visibility = visibility(at: now)
            let playingOrbit = input.running || visibility > 0
            if orbitCycle == nil, active, playingOrbit, let orbitGeometry {
                orbitCycle = NativeMokuOrbitCycle(geometry: orbitGeometry)
            }
            if let face {
                let state = SeatState(bounds: face.bounds, active: active && face.motionVisible && !face.bounds.isEmpty)
                if faceState != state {
                    faceState = state
                    let ink = (input.dark ? NSColor.white : NSColor.black).cgColor
                    let first = onboardingBlinkStart ?? firstIdleBlink
                    face.blinkLayers?.stopMotion()
                    if !state.active {
                        let pose = sample(at: now)
                        face.blinkLayers?.update(left: pose.eye("l"), right: pose.eye("r"), bounds: face.bounds,
                                                 ink: ink, active: false, first: first)
                    } else if preciseExpression, now < transitionAt + duration, let slope = expressionSlope(),
                              face.blinkLayers?.playExpression(in: face.bounds, ink: ink, firstBlink: first,
                                duration: duration / 1000, slope: slope, start: media + (transitionAt - now) / 1000,
                                pose: { sample(at: transitionAt + duration * $0) }) != nil {
                        // The common Hermite curve carries exact endpoint derivatives.
                    } else {
                        face.blinkLayers?.playMotion(in: face.bounds, ink: ink, firstBlink: first,
                            cycle: input.running ? orbitCycle : nil, phase: now - orbitStart,
                            media: media, wall: wall, duration: max(0, transitionAt + duration - now) / 1000,
                            pose: { sample(at: now + $0 * 1000) })
                    }
                }
            }
            if let decorations {
                let state = SeatState(bounds: decorations.bounds, active: active && decorations.motionVisible)
                if orbitState != state {
                    orbitState = state
                    let dots = playingOrbit ? orbitGeometry?.sample(milliseconds: now - orbitStart).dots ?? [] : []
                    decorations.orbitLayers?.update(center: CGPoint(x: state.bounds.midX, y: state.bounds.midY),
                        dots: dots, visibility: visibility, running: input.running,
                        cycle: state.active && playingOrbit ? orbitCycle : nil, phase: now - orbitStart, media: media)
                }
            }
        }
    }

    /// Replay can advance an unmounted character by exact visible-time deltas.
    func advanceFrame(milliseconds dt: Double) {
        precondition(clockStarted == nil)
        frameClock += dt
        faceState = nil
        orbitState = nil
        visibilityChanged()
    }

    private func sample(at time: Double) -> NativeMokuCharacterPose {
        let target = target(at: time)
        guard duration > 0, time < transitionAt + duration else { return target }
        let p = max(0, min(1, (time - transitionAt) / duration))
        let blend = p * p * (3 - 2 * p)
        let tangent = p * p * p - 2 * p * p + p
        return target.map { from[$0] + (target[$0] - from[$0]) * blend + velocity[$0] * duration * tangent }
    }

    private func target(at time: Double) -> NativeMokuCharacterPose {
        guard let input else { return .init(values: [:]) }
        let running = input.running
        if !running, let stationaryTarget { return stationaryTarget }
        var gaze = MokuRunningFrame.Eyes()
        if running {
            gaze = orbitGeometry?.sample(milliseconds: time - orbitStart).eyes ?? .init()
        }
        let eyes = NativeMokuCapsuleEyes.resolved(expression: running ? .idle : input.expression, focus: running ? 0 : input.focus)
        var result = NativeMokuCharacterPose(values: [:])
        for (side, eye) in [("l", eyes.left), ("r", eyes.right)] {
            let tracked = eye.tracking(gaze)
            result[side + "x"] = tracked.x; result[side + "y"] = tracked.y
            result[side + "w"] = eye.w; result[side + "h"] = tracked.h
            result[side + "r"] = eye.radius; result[side + "a"] = eye.rotation
        }
        if !running { stationaryTarget = result }
        return result
    }

}

enum NativeMokuCharacterSeat { case face, decorations }

struct NativeMokuCharacterSurface: NSViewRepresentable {
    let controller: NativeMokuCharacterMotion
    let input: NativeMokuCharacterInput
    let seat: NativeMokuCharacterSeat
    func makeNSView(context: Context) -> NativeMokuCharacterCanvas {
        NativeMokuCharacterCanvas(controller: controller, seat: seat)
    }
    func updateNSView(_ view: NativeMokuCharacterCanvas, context: Context) { controller.configure(input) }
    static func dismantleNSView(_ view: NativeMokuCharacterCanvas, coordinator: ()) { view.detach() }
}

/// Passive seats keep their own native ink at the two existing SwiftUI z-orders.
@MainActor final class NativeMokuCharacterCanvas: NSView {
    let controller: NativeMokuCharacterMotion
    let seat: NativeMokuCharacterSeat
    let orbitLayers: NativeMokuOrbitLayers?
    fileprivate let blinkLayers: NativeMokuBlinkLayers?
    private var observers: [NSObjectProtocol] = []
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    var motionVisible: Bool {
        !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty && window?.isMiniaturized == false
            && window?.occlusionState.contains(.visible) == true
    }
    init(controller: NativeMokuCharacterMotion, seat: NativeMokuCharacterSeat) {
        self.controller = controller; self.seat = seat
        orbitLayers = seat == .decorations ? NativeMokuOrbitLayers() : nil
        blinkLayers = seat == .face ? NativeMokuBlinkLayers() : nil
        super.init(frame: .zero)
        wantsLayer = true; clipsToBounds = false; layer?.masksToBounds = false
        if let layer {
            blinkLayers?.install(in: layer)
            if let orbitLayers { layer.addSublayer(orbitLayers.root) }
        }
        setAccessibilityElement(false)
        controller.attach(self)
    }
    required init?(coder: NSCoder) { nil }
    isolated deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func detach() { blinkLayers?.stop(); controller.detach(self) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if let window {
            if seat == .face {
                observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                    object: NSApp, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.controller.cancelOnboardingBlink() }
                })
            }
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.controller.visibilityChanged() }
                })
            }
        }
        controller.visibilityChanged()
    }
    override func viewDidHide() { super.viewDidHide(); controller.visibilityChanged() }
    override func viewDidUnhide() { super.viewDidUnhide(); controller.visibilityChanged() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); controller.visibilityChanged() }
}
