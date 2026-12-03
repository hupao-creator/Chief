import AppKit
import QuartzCore
import SwiftUI

enum SettingsMapPart { case body, target, confirmation, arriving, departing }
enum SettingsMapClip {
    case handoff(NativeMokuSettingsAnimationState.Handoff, SettingsMapPart)
    case feedback(NativeMokuSettingsAnimationState.Feedback, SettingsMapPart)
    case idle(Double)

    var start: Double {
        switch self {
        case let .handoff(value, _): value.startedAt
        case let .feedback(value, _): value.startedAt
        case let .idle(value): value
        }
    }
    var duration: Double {
        switch self {
        case .handoff: NativeMokuSettingsMotion.durationMilliseconds
        case let .feedback(value, _): NativeMokuSettingsMotion.feedbackDurationMilliseconds(enabled: value.request.enabled)
        case .idle: 76_000
        }
    }
    func frame(at t: Double) -> (NativeMokuSettingsMotion.Transform, CGFloat) {
        typealias Motion = NativeMokuSettingsMotion
        switch self {
        case .idle:
            return (Motion.idle(elapsedMilliseconds: t), 1)
        case let .handoff(handoff, .body):
            let value = Motion.handoff(elapsedMilliseconds: t, direction: handoff.direction)
            var pose = value.receipt
            pose.x *= Motion.coordinatorScale
            pose.y = (pose.y + value.approachY) * Motion.coordinatorScale
            return (pose, 1)
        case let .handoff(_, part):
            let engine = Motion.engine(elapsedMilliseconds: t)
            let mark = part == .arriving ? engine.arriving : engine.departing
            return (.init(scaleX: mark.scale, scaleY: mark.scale), mark.opacity)
        case let .feedback(clip, part):
            let value = Motion.feedback(enabled: clip.request.enabled, gazeX: clip.request.gazeX, elapsedMilliseconds: t)
            switch part {
            case .target: return (value.target, value.targetOpacity)
            case .confirmation: return (.init(scaleX: value.engine.scale, scaleY: value.engine.scale), value.engine.opacity)
            default:
                var pose = value.body
                pose.x *= Motion.coordinatorScale
                pose.y *= Motion.coordinatorScale
                return (pose, 1)
            }
        }
    }
}


private final class SettingsMapPlane: NSView { override var isFlipped: Bool { true } }

/// Decorative animation sits inside the native button. Keyboard focus, pointer
/// hit testing and the Settings control lease stay with the original SwiftUI seat.
struct NativeSettingsMapArt<Content: View>: NSViewRepresentable {
    var clip: SettingsMapClip? = nil
    var travel: NativeMokuSettingsAnimationState.DispatchMove? = nil
    var centerX: CGFloat? = nil
    var scale: CGFloat = 1
    var alpha: CGFloat = 1
    var changeDuration: Double = 0
    var horizontalScaleOnly = false
    var delay: Double = 0
    var pivotY: CGFloat = 0.5
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }
    func updateNSView(_ view: Surface, context: Context) {
        view.host.rootView = AnyView(content.environment(\.self, context.environment))
        view.update(clip: clip, travel: travel, centerX: centerX, scale: scale, alpha: alpha, duration: changeDuration,
                    delay: delay, pivotY: pivotY, horizontalScaleOnly: horizontalScaleOnly)
    }

    final class Surface: NSView {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        private let travelSeat = SettingsMapPlane()
        private let selection = SettingsMapPlane()
        private let effect = SettingsMapPlane()
        private var clipStart: Double?
        private var travelStart: Double?
        private var previousX: CGFloat?
        private var previousAlpha: CGFloat?
        private var previousScale: CGFloat?
        private var horizontalScaleOnly = false
        private var pivotY: CGFloat = 0.5
        private var activeClip: SettingsMapClip?
        private var clipSize: CGSize = .zero
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            clipsToBounds = false
            host.sizingOptions = []; host.safeAreaRegions = []
            for view in [travelSeat, selection, effect, host] {
                view.wantsLayer = true
                view.clipsToBounds = false
                view.setAccessibilityElement(false)
            }
            addSubview(travelSeat); travelSeat.addSubview(selection); selection.addSubview(effect); effect.addSubview(host)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            travelSeat.frame = bounds
            for view in [selection, effect, host] { view.frame = CGRect(origin: .zero, size: bounds.size) }
            if let seat = selection.layer, let scale = previousScale {
                seat.sublayerTransform = transform(in: seat, pivotY: 0.5, pose: .init(
                    scaleX: scale, scaleY: horizontalScaleOnly ? 1 : scale))
            }
            if clipSize != bounds.size, let actor = effect.layer {
                applyClip(activeClip, to: actor)
            }
            CATransaction.commit()
        }

        func update(clip: SettingsMapClip?, travel: NativeMokuSettingsAnimationState.DispatchMove?, centerX: CGFloat?, scale: CGFloat,
                    alpha: CGFloat, duration: Double, delay: Double, pivotY: CGFloat, horizontalScaleOnly: Bool) {
            guard let seat = selection.layer, let actor = effect.layer, let travelLayer = travelSeat.layer else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            self.pivotY = pivotY
            self.horizontalScaleOnly = horizontalScaleOnly
            let oldAlpha = previousAlpha, oldScale = previousScale
            previousAlpha = alpha; previousScale = scale
            if oldAlpha != alpha {
                let from = seat.presentation()?.opacity ?? seat.opacity
                selection.alphaValue = alpha
                change(layer: seat, key: "opacity", from: from, to: alpha, old: oldAlpha, duration: duration, delay: delay)
            }
            if oldScale != scale {
                let from = seat.presentation()?.sublayerTransform ?? seat.sublayerTransform
                let target = transform(in: seat, pivotY: 0.5, pose: .init(scaleX: scale, scaleY: horizontalScaleOnly ? 1 : scale))
                seat.sublayerTransform = target
                change(layer: seat, key: "sublayerTransform", from: NSValue(caTransform3D: from),
                       to: NSValue(caTransform3D: target), old: oldScale, duration: duration, delay: delay)
            }
            if let x = centerX, x != previousX {
                if let old = previousX {
                    let correction = travelLayer.presentation()?.sublayerTransform.m41 ?? 0
                    let glide = CABasicAnimation(keyPath: "sublayerTransform.translation.x")
                    glide.fromValue = old + correction - x; glide.toValue = 0
                    glide.duration = 0.48
                    glide.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
                    travelLayer.add(glide, forKey: "dispatch.roster")
                }
                previousX = x
            }
            let move = travel?.moving == true ? travel : nil
            if move?.startedAt != travelStart {
                travelStart = move?.startedAt
                travelLayer.removeAnimation(forKey: "dispatch.travel")
                if let move, NativeMokuSettingsAnimationState.now - move.startedAt < 720 {
                    let x = CABasicAnimation(keyPath: "sublayerTransform.translation.x")
                    x.fromValue = move.from.x - move.to.x; x.toValue = 0
                    x.duration = 0.72
                    x.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
                    x.beginTime = localStart(move.startedAt, for: travelLayer)
                    travelLayer.add(x, forKey: "dispatch.travel")
                }
            }
            guard clipStart != clip?.start || clipSize != bounds.size else { return }
            clipStart = clip?.start
            activeClip = clip
            applyClip(clip, to: actor)
        }

        private func applyClip(_ clip: SettingsMapClip?, to actor: CALayer) {
            clipSize = bounds.size
            actor.removeAnimation(forKey: "dispatch.pose")
            guard let clip else { effect.alphaValue = 1; actor.sublayerTransform = CATransform3DIdentity; return }
            let times: [Double]
            let repeated: Bool
            if case .idle = clip {
                times = NativeMokuSettingsMotion.idleFrames.map { $0.0 }
                repeated = true
            } else {
                let samples = Int(ceil(clip.duration * 0.06))
                times = (0...samples).map { Double($0) * clip.duration / Double(samples) }
                repeated = false
            }
            let frames = times.map { t -> (CATransform3D, CGFloat) in
                let (sample, alpha) = clip.frame(at: t)
                var pose = sample
                if repeated {
                    pose.x *= NativeMokuSettingsMotion.coordinatorScale
                    pose.y *= NativeMokuSettingsMotion.coordinatorScale
                }
                return (transform(in: actor, pivotY: pivotY, pose: pose), alpha)
            }
            guard let final = frames.last else { return }
            actor.sublayerTransform = final.0
            effect.alphaValue = final.1
            let pose = CAKeyframeAnimation(keyPath: "sublayerTransform")
            let opacity = CAKeyframeAnimation(keyPath: "opacity")
            pose.values = frames.map { NSValue(caTransform3D: $0.0) }
            opacity.values = frames.map { $0.1 }
            for track in [pose, opacity] {
                track.duration = clip.duration / 1000
                track.keyTimes = times.map { NSNumber(value: $0 / clip.duration) }
                if repeated {
                    track.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: times.count - 1)
                }
            }
            let group = CAAnimationGroup()
            group.animations = [pose, opacity]
            group.duration = clip.duration / 1000
            group.beginTime = localStart(clip.start, for: actor)
            if repeated { group.repeatCount = .infinity }
            actor.add(group, forKey: "dispatch.pose")
        }

        // AppKit resets backing-layer geometry during layout and SwiftUI host updates.
        // Animate the artwork's child coordinate space; each native seat keeps its
        // unmodified anchor, frame and hit target throughout a selection change.
        private func transform(in layer: CALayer, pivotY: CGFloat,
                               pose: NativeMokuSettingsMotion.Transform) -> CATransform3D {
            let x = layer.bounds.width * (0.5 - layer.anchorPoint.x)
            let y = layer.bounds.height * (pivotY - layer.anchorPoint.y)
            let transform = CGAffineTransform(translationX: x + pose.x, y: y + pose.y)
                .rotated(by: pose.rotationDegrees * .pi / 180)
                .scaledBy(x: pose.scaleX, y: pose.scaleY)
                .translatedBy(x: -x, y: -y)
            return CATransform3DMakeAffineTransform(transform)
        }

        private func localStart(_ milliseconds: Double, for layer: CALayer) -> CFTimeInterval {
            layer.convertTime(CACurrentMediaTime(), from: nil) - max(0, NativeMokuSettingsAnimationState.now - milliseconds) / 1000
        }

        private func change(layer: CALayer, key: String, from: Any, to: Any, old: CGFloat?, duration: Double, delay: Double) {
            layer.removeAnimation(forKey: key)
            guard old != nil, duration > 0 else { return }
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from; animation.toValue = to
            animation.duration = duration
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
            animation.fillMode = .backwards
            layer.add(animation, forKey: key)
        }
    }
}
