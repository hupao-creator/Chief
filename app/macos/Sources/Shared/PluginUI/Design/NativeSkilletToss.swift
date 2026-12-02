import AppKit
import ImageIO
import SwiftUI

/// Artwork is positioned in the original 250 × 152 canvas. Native layers use
/// unflipped coordinates so PNG orientation and the rim's cut share one origin.
@MainActor
final class NativeSkilletToss {
    let carrier = CALayer()
    private let pitched = CALayer()
    private let clip = CALayer()
    private let tucked = CALayer()
    private let agents = [CALayer(), CALayer(), CALayer()]
    private let flicks = CALayer()
    private let pan = CALayer()
    private let faceClip = CALayer()
    private let faces = CALayer()
    private let bowl = CALayer()
    private static let canvas = CGRect(x: 0, y: 0, width: 250, height: 152)
    private static let cast = [
        (image: "TossCodex", x: 85.0, y: 83.0, width: 39.0, delay: 0.0, rise: 28.0, spread: -8.0, tilt: -12.0),
        (image: "TossClaude", x: 125.0, y: 77.0, width: 52.0, delay: 0.06, rise: 43.0, spread: -2.0, tilt: -20.0),
        (image: "TossPi", x: 164.0, y: 80.0, width: 33.0, delay: 0.12, rise: 24.0, spread: 6.0, tilt: -16.0),
    ]

    init() {
        carrier.bounds = Self.canvas
        pitched.bounds = Self.canvas
        pitched.anchorPoint = CGPoint(x: 239 / 250.0, y: 1 - 71 / 152.0)
        pitched.position = CGPoint(x: 239, y: 152 - 71)
        carrier.addSublayer(pitched)
        for group in [clip, flicks] {
            group.frame = Self.canvas
            pitched.addSublayer(group)
        }
        clip.masksToBounds = true
        tucked.frame = Self.canvas
        clip.addSublayer(tucked)
        for (agent, layer) in zip(Self.cast, agents) {
            let image = SkilletArtworkImages.image(agent.image)
            layer.contents = image
            layer.bounds.size = CGSize(width: agent.width, height: agent.width * CGFloat(image.height) / CGFloat(image.width))
            tucked.addSublayer(layer)
        }
        for (x, y, width, mirror) in [(85, 30, 10, false), (190, 51, 8, true)] {
            let flick = CALayer()
            flick.contents = SkilletArtworkImages.image("TossFlick")
            flick.bounds.size = CGSize(width: width, height: width)
            flick.position = CGPoint(x: x, y: 152 - y)
            if mirror { flick.setAffineTransform(.init(scaleX: -1, y: 1)) }
            flicks.addSublayer(flick)
        }
        pan.contents = SkilletArtworkImages.image("TossPan")
        pan.frame = CGRect(x: 55, y: 13, width: 191, height: 77)
        pitched.addSublayer(pan)

        let rect = CGRect(x: 52.5, y: 11, width: 195, height: 85)
        for (layer, isBowl) in [(faceClip, false), (bowl, true)] {
            layer.frame = rect
            let mask = CAShapeLayer()
            mask.frame = layer.bounds
            mask.path = Self.rim(in: mask.bounds, bowl: isBowl)
            layer.mask = mask
            pitched.addSublayer(layer)
        }
        let idle = SkilletArtworkImages.image("ChiefOverviewIdle")
        faces.frame = faceClip.bounds
        faces.contents = idle
        faceClip.addSublayer(faces)
        bowl.contents = idle
    }

    func configure(workspace: Bool) {
        let rect = workspace ? CGRect(x: 0, y: 57, width: 250, height: 95) : Self.canvas
        clip.bounds = rect
        clip.position = CGPoint(x: rect.midX, y: rect.midY)
        pan.isHidden = workspace
        faceClip.isHidden = !workspace
        bowl.isHidden = !workspace
    }

    func play(_ poses: [SkilletTossPose], track: SkilletTrack) {
        track.set("transform.rotation.z", on: pitched, values: poses.map { -$0.motion * $0.pitch * .pi / 180 })
        track.set("transform.translation.y", on: tucked, values: poses.map { -48 * $0.tuck })
        track.set("opacity", on: flicks, values: poses.map { $0.motion * pow(sin(.pi * $0.flight), 4) })
        track.set("transform.translation.y", on: faces, values: poses.map { -38 * (1 - $0.sleep) })
        // The faces are wholly behind the cut until they rise; at zero the
        // source image may still touch the rim, so retain the authored gate.
        track.set("opacity", on: faces, values: poses.map { $0.sleep > 0 ? 1.0 : 0.0 }, discrete: true)
        track.set("opacity", on: tucked, values: poses.map { $0.tuck < 1 ? 1.0 : 0.0 }, discrete: true)
        for (agent, layer) in zip(Self.cast, agents) {
            let lifts = poses.map { pose -> Double in
                let t = min(1, max(0, (pose.flight - agent.delay) / 0.88))
                return pose.motion * 4 * t * (1 - t)
            }
            track.set("position", on: layer, values: lifts.map {
                CGPoint(x: agent.x + $0 * agent.spread, y: 152 - agent.y + $0 * agent.rise)
            })
            track.set("transform.rotation.z", on: layer, values: lifts.map { -agent.tilt * (1 - $0) * .pi / 180 })
        }
    }

    private static func rim(in rect: CGRect, bowl: Bool) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 97))
        path.addLine(to: CGPoint(x: 22, y: 97))
        path.addQuadCurve(to: CGPoint(x: 237, y: 120), control: CGPoint(x: 121, y: 121))
        path.addQuadCurve(to: CGPoint(x: 443, y: 102), control: CGPoint(x: 355, y: 121))
        path.addLine(to: CGPoint(x: 452, y: 93))
        path.addLine(to: CGPoint(x: 452, y: 0))
        if bowl {
            path.addLine(to: CGPoint(x: 624, y: 0))
            path.addLine(to: CGPoint(x: 624, y: 272))
            path.addLine(to: CGPoint(x: 0, y: 272))
        } else { path.addLine(to: .zero) }
        path.closeSubpath()
        var transform = CGAffineTransform(a: rect.width / 624, b: 0, c: 0, d: -rect.height / 272,
                                          tx: 0, ty: rect.height)
        return path.copy(using: &transform)!
    }
}

@MainActor
enum SkilletArtworkImages {
    private static var cache: [String: CGImage] = [:]
    static func image(_ name: String) -> CGImage {
        if let image = cache[name] { return image }
        guard let url = NativeResources.bundle.url(forResource: name, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            preconditionFailure("Missing loading artwork: \(name)")
        }
        cache[name] = image
        return image
    }
}

struct SkilletTossPose {
    var pitch = 0.0
    var flight = 0.0
    var motion = 1.0
    var tuck = 0.0
    var sleep = 0.0

    @MainActor static let cycle = SkilletTrack.samples(duration: duration) { toss(at: $0) }
    @MainActor static var duration: TimeInterval { timeline.duration }

    @MainActor static func toss(at elapsed: TimeInterval) -> Self {
        timeline.value(time: max(0, elapsed).truncatingRemainder(dividingBy: duration))
    }

    @MainActor private static let timeline = KeyframeTimeline(initialValue: Self()) {
        KeyframeTrack(\.pitch) {
            CubicKeyframe(-3, duration: 0.52, startVelocity: 0)
            CubicKeyframe(5, duration: 0.26)
            CubicKeyframe(0, duration: 0.66)
            CubicKeyframe(0, duration: 0.36)
            CubicKeyframe(-2.5, duration: 0.32)
            CubicKeyframe(0.7, duration: 0.32)
            CubicKeyframe(0, duration: 0.36, endVelocity: 0)
        }
        KeyframeTrack(\.flight) {
            MoveKeyframe(0)
            LinearKeyframe(0, duration: 0.58)
            LinearKeyframe(1, duration: 1.49)
            LinearKeyframe(1, duration: 0.73)
        }
    }
}
