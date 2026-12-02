import AppKit
import QuartzCore

/// Sample the authored lap once for both seats. The original phase is retained
/// when a new execution takes over a still-visible orbit.
struct NativeMokuOrbitCycle {
    static let milliseconds = MokuRunningStory.cycleBeats * MokuRunningStory.beatMS
    let frames: [MokuRunningFrame]

    init(geometry: NativeMokuRunningGeometry) {
        let count = Int(ceil(Self.milliseconds * 0.12))
        frames = (0...count).map { geometry.sample(milliseconds: Self.milliseconds * Double($0) / Double(count)) }
    }
}

@MainActor final class NativeMokuOrbitLayers {
    let root = CALayer()
    private let dots = (0..<3).map { _ in CAShapeLayer() }

    init() {
        for dot in dots {
            dot.bounds = CGRect(x: -2.5, y: -2.5, width: 5, height: 5)
            dot.path = CGPath(ellipseIn: CGRect(x: -2.5, y: -2.5, width: 5, height: 5), transform: nil)
            root.addSublayer(dot)
        }
        root.opacity = 0
    }

    func update(center: CGPoint, dots snapshot: [MokuRunningFrame.Dot], visibility: Double,
                running: Bool, cycle: NativeMokuOrbitCycle?, phase: Double, media: CFTimeInterval) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        root.position = center
        root.removeAnimation(forKey: "moku.orbit.fade")
        let end = running ? 1.0 : 0.0
        root.opacity = Float(MokuRunningStory.smooth(cycle == nil ? visibility : end))
        let fadeDuration = abs(end - visibility) * 0.55
        if cycle != nil, fadeDuration > 0 {
            // Restart from the current point on the authored smoothstep, including reversals.
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            let steps = max(1, Int(ceil(fadeDuration * 120)))
            fade.values = (0...steps).map {
                MokuRunningStory.smooth(visibility + (end - visibility) * Double($0) / Double(steps))
            }
            fade.duration = fadeDuration
            fade.beginTime = root.convertTime(media, from: nil)
            root.add(fade, forKey: "moku.orbit.fade")
        }
        for (index, dot) in dots.enumerated() {
            dot.removeAnimation(forKey: "moku.orbit")
            if snapshot.indices.contains(index) {
                let value = snapshot[index]
                dot.position = CGPoint(x: value.x, y: value.y)
                dot.fillColor = value.color.cgColor
                dot.opacity = Float(value.opacity)
            }
            guard let cycle else { continue }
            let samples = cycle.frames.map { $0.dots[index] }
            let group = CAAnimationGroup()
            group.duration = NativeMokuOrbitCycle.milliseconds / 1000
            func track(_ property: String, _ values: [Any]) -> CAKeyframeAnimation {
                let animation = CAKeyframeAnimation(keyPath: property)
                animation.duration = group.duration
                animation.values = values
                return animation
            }
            group.animations = [track("position", samples.map { CGPoint(x: $0.x, y: $0.y) }),
                                track("opacity", samples.map(\.opacity)),
                                track("fillColor", samples.map { $0.color.cgColor })]
            let offset = phase.truncatingRemainder(dividingBy: NativeMokuOrbitCycle.milliseconds) / 1000
            group.beginTime = dot.convertTime(media - offset, from: nil)
            if running { group.repeatCount = .infinity } else { group.repeatDuration = offset + fadeDuration }
            dot.add(group, forKey: "moku.orbit")
        }
    }
}
