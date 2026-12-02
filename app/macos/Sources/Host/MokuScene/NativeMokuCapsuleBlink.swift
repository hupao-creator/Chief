import AppKit
import QuartzCore
import SwiftUI

struct NativeMokuBlinkingEyes: NSViewRepresentable {
    var expression: MokuExpression
    var focus: Double
    @Environment(\.scenePhase) private var scenePhase

    func makeNSView(context: Context) -> ComposerEyes { ComposerEyes() }
    func updateNSView(_ view: ComposerEyes, context: Context) {
        let pose = NativeMokuCapsuleEyes.resolved(expression: expression, focus: focus)
        view.configure(left: pose.left, right: pose.right,
                       color: Color.primary.resolve(in: context.environment).cgColor, active: scenePhase == .active)
    }
    static func dismantleNSView(_ view: ComposerEyes, coordinator: ()) { view.eyes.stop() }

    final class ComposerEyes: NSView {
        fileprivate let eyes = NativeMokuBlinkLayers()
        private var pose: (MokuEye, MokuEye)?
        private var ink: CGColor = .black
        private var active = false
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            if let layer { eyes.install(in: layer) }
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        func configure(left: MokuEye, right: MokuEye, color: CGColor, active: Bool) {
            pose = (left, right); ink = color; self.active = active
            synchronize()
        }
        override func layout() { super.layout(); synchronize() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); synchronize() }
        private func synchronize() {
            guard let pose else { return }
            eyes.update(left: pose.0, right: pose.1, bounds: bounds, ink: ink, active: active && window != nil, first: nil)
        }
    }
}

enum NativeMokuCapsuleBlinkTiming {
    static let interval = 4.2
    static let duration = 0.32

    static func window(at date: Date, first: Date? = nil) -> Range<Date> {
        let origin = first ?? Date(timeIntervalSinceReferenceDate: 0)
        let cycle = floor(date.timeIntervalSince(origin) / interval)
        var start = origin.addingTimeInterval((first == nil ? cycle : max(0, cycle)) * interval)
        if date >= start.addingTimeInterval(duration) { start.addTimeInterval(interval) }
        return start..<start.addingTimeInterval(duration)
    }

    static func factor(progress: Double) -> Double { 1 - sin(progress * .pi) * 0.91 }
}

/// Each eye keeps its own centre and tilt. Rebuild the original rounded outline at
/// each lid height so that a closed eye retains its end caps.
@MainActor final class NativeMokuBlinkLayers {
    private let left = Eye()
    private let right = Eye()

    private var orbitBlinks: NativeMokuOrbitBlinks?

    func install(in layer: CALayer) {
        layer.addSublayer(left.layer)
        layer.addSublayer(right.layer)
    }
    func stop() {
        stopMotion()
        left.stop()
        right.stop()
    }

    func stopMotion() {
        orbitBlinks?.stop()
        orbitBlinks = nil
        for eye in [left, right] {
            eye.layer.removeAnimation(forKey: "moku.orbit.gaze")
            eye.layer.removeAnimation(forKey: "moku.expression")
        }
    }

    /// The open contours use the same coordinate system as the resident blink.
    /// Only submit this track between blinks, so two animations never draw the
    /// lid at the same time. The repeating blink stays on its original phase.
    func playExpression(in bounds: CGRect, ink: CGColor, firstBlink: Date?, duration: TimeInterval,
                        slope: Double, start: CFTimeInterval, pose: (Double) -> NativeMokuCharacterPose) -> CFTimeInterval? {
        let now = Date.now
        let nextBlink = NativeMokuCapsuleBlinkTiming.window(at: now, first: firstBlink).lowerBound
        guard nextBlink.timeIntervalSince(now) > duration else { return nil }
        // The stationary endpoint has zero velocity. An interrupted reversal
        // first travels to its turning point. Give CA each monotone part of
        // the Hermite curve, including its two endpoint derivatives.
        let turn = -slope / (6 - 3 * slope)
        // Rounded rectangles approach the circular endpoint through different
        // contours. Keep the actual intermediate paths on this common curve.
        var times = (0...84).map { Double($0) / 84 }
        if turn > 0, turn < 1, !times.contains(where: { abs($0 - turn) < 0.000001 }) {
            times.append(turn)
            times.sort()
        }
        func progress(_ t: Double) -> Double { t * t * (3 - 2 * t) + slope * t * (1 - t) * (1 - t) }
        func derivative(_ t: Double) -> Double { (1 - t) * ((6 - 3 * slope) * t + slope) }
        var curves = [CAMediaTimingFunction]()
        for (a, b) in zip(times, times.dropFirst()) {
            let distance = progress(b) - progress(a)
            guard distance != 0 else { return nil }
            let scale = (b - a) / (3 * distance)
            curves.append(CAMediaTimingFunction(controlPoints: 1 / 3, Float(derivative(a) * scale),
                                                2 / 3, Float(1 - derivative(b) * scale)))
        }
        let poses = times.map(pose), final = poses[poses.count - 1]
        let leftTrack = left.expression(poses.map { $0.eye("l") }, times: times, curves: curves, in: bounds, duration: duration)
        let rightTrack = right.expression(poses.map { $0.eye("r") }, times: times, curves: curves, in: bounds, duration: duration)
        guard nextBlink.timeIntervalSinceNow > duration else { return nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        update(left: final.eye("l"), right: final.eye("r"), bounds: bounds, ink: ink, active: true, first: firstBlink)
        for (eye, track) in [(left, leftTrack), (right, rightTrack)] {
            track.beginTime = eye.layer.convertTime(start, from: nil)
            eye.layer.add(track, forKey: "moku.expression")
        }
        return start
    }

    /// Both eyes use the same media anchor as the dots. The finite handoff
    /// goes on last so its incoming pose and velocity own the eyes until it ends.
    func playMotion(in bounds: CGRect, ink: CGColor, firstBlink: Date?, cycle: NativeMokuOrbitCycle?,
                    phase: Double, media: CFTimeInterval, wall: Date, duration: TimeInterval,
                    pose: (Double) -> NativeMokuCharacterPose) {
        let final = pose(duration)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        update(left: final.eye("l"), right: final.eye("r"), bounds: bounds, ink: ink,
               active: cycle == nil, first: firstBlink)
        if let cycle {
            let base = NativeMokuCapsuleEyes.resolved(expression: .idle, focus: 0)
            let period = NativeMokuOrbitCycle.milliseconds / 1000
            let start = media - phase / 1000
            for (eye, model) in [(left, base.left), (right, base.right)] {
                let track = eye.expression(cycle.frames.map { model.tracking($0.eyes) },
                                           in: bounds, duration: period)
                track.repeatCount = .infinity
                track.beginTime = eye.layer.convertTime(start, from: nil)
                eye.layer.add(track, forKey: "moku.orbit.gaze")
            }
            let nextBlink = NativeMokuCapsuleBlinkTiming.window(at: wall, first: firstBlink).lowerBound
            orbitBlinks = NativeMokuOrbitBlinks(layers: [left.layer, right.layer], eyes: [base.left, base.right],
                scales: cycle.frames.map { $0.eyes.scaleY }, orbitStart: start,
                nextBlink: media + nextBlink.timeIntervalSince(wall), handoffEnd: media + duration)
        }
        guard duration > 0 else { return }
        let count = max(1, Int(ceil(duration * 200)))
        let offsets = (0...count).map { duration * Double($0) / Double(count) }
        let frames = offsets.map(pose)
        let blinks = offsets.map { time -> Double in
            let date = wall.addingTimeInterval(time)
            let timing = NativeMokuCapsuleBlinkTiming.self
            let window = timing.window(at: date, first: firstBlink)
            return window.contains(date) ? timing.factor(progress: date.timeIntervalSince(window.lowerBound) / timing.duration) : 1
        }
        for (eye, side) in [(left, "l"), (right, "r")] {
            let track = eye.expression(frames.map { $0.eye(side) }, blinks: blinks, in: bounds, duration: duration)
            track.beginTime = eye.layer.convertTime(media, from: nil)
            eye.layer.add(track, forKey: "moku.expression")
        }
    }

    func update(left poseL: MokuEye, right poseR: MokuEye, bounds: CGRect, ink: CGColor, active: Bool, first: Date?) {
        let now = Date.now
        let start = NativeMokuCapsuleBlinkTiming.window(at: now, first: first).lowerBound
        let beginTime = CACurrentMediaTime() + start.timeIntervalSince(now)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        left.update(poseL, bounds: bounds, ink: ink, active: active, first: first, beginTime: beginTime)
        right.update(poseR, bounds: bounds, ink: ink, active: active, first: first, beginTime: beginTime)
        CATransaction.commit()
    }

    private final class Eye {
        let layer = CAShapeLayer()
        private var lastPose: MokuEye?
        private var scheduled = false
        private var first: Date?
        private let key = "moku.blink"
        func expression(_ poses: [MokuEye], times: [Double]? = nil, curves: [CAMediaTimingFunction]? = nil, blinks: [Double]? = nil,
                        in bounds: CGRect, duration: TimeInterval) -> CAAnimationGroup {
            func track(_ property: String, _ values: [Any]) -> CAKeyframeAnimation {
                let animation = CAKeyframeAnimation(keyPath: property)
                animation.values = values
                animation.keyTimes = times?.map { NSNumber(value: $0) }
                animation.timingFunctions = curves
                animation.duration = duration
                return animation
            }
            let scale = NativeMokuCapsuleEyes.eyeScale
            let group = CAAnimationGroup()
            group.animations = [
                track("position", poses.map { CGPoint(x: bounds.midX + $0.x * scale, y: bounds.midY + $0.y * scale) }),
                track("transform.rotation.z", poses.map { $0.rotation * .pi / 180 }),
                track("path", poses.indices.map { NativeMokuCapsuleEyes.contour(poses[$0], blink: blinks?[$0] ?? 1).cgPath })
            ]
            group.duration = duration
            return group
        }
        func stop() {
            if scheduled { layer.removeAnimation(forKey: key); scheduled = false }
        }
        func update(_ pose: MokuEye, bounds: CGRect, ink: CGColor, active: Bool, first: Date?, beginTime: Double) {
            let scale = NativeMokuCapsuleEyes.eyeScale
            // A centred local coordinate system keeps rotation independent of the lid.
            let size = CGSize(width: ceil(pose.w * scale) + 2, height: ceil(pose.h * scale) + 2)
            layer.bounds = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
            layer.position = CGPoint(x: bounds.midX + pose.x * scale, y: bounds.midY + pose.y * scale)
            layer.setAffineTransform(CGAffineTransform(rotationAngle: pose.rotation * .pi / 180))
            layer.fillColor = ink
            let geometryChanged = lastPose?.w != pose.w || lastPose?.h != pose.h || lastPose?.radius != pose.radius
            lastPose = pose
            if geometryChanged { layer.path = NativeMokuCapsuleEyes.contour(pose, blink: 1).cgPath }
            guard active else { stop(); return }
            guard geometryChanged || !scheduled || self.first != first else { return }
            self.first = first
            scheduled = true
            let timing = NativeMokuCapsuleBlinkTiming.self
            // 8ms segments across the original sine. The second half retraces
            // the same paths. The model's open eye fills the rest of the cycle.
            let half = 20
            let closing = (0...half).map { step in
                NativeMokuCapsuleEyes.contour(pose, blink: timing.factor(progress: Double(step) / Double(2 * half))).cgPath
            }
            let animation = CAKeyframeAnimation(keyPath: "path")
            animation.values = closing + closing.dropLast().reversed()
            animation.duration = timing.duration
            let cycle = CAAnimationGroup()
            cycle.animations = [animation]
            cycle.duration = timing.interval
            cycle.repeatCount = .infinity
            cycle.beginTime = layer.convertTime(beginTime, from: nil)
            layer.add(cycle, forKey: key)
        }
    }
}
