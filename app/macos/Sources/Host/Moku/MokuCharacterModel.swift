import AppKit

public enum MokuCharacterMode: Equatable, Sendable {
    case idle, running
    case operation(activity: String, phase: String)
}

/// A prepared additive eye track, expressed in the character's original
/// 640-unit coordinate space. The Settings handoff and feedback share this absolute clock.
public struct MokuEyeMotion: Equatable, Sendable {
    public struct Frame: Equatable, Sendable {
        public var atMilliseconds: Double
        public var offset: CGPoint
        public init(atMilliseconds: Double, offset: CGPoint) {
            self.atMilliseconds = atMilliseconds; self.offset = offset
        }
    }
    public var points: [Frame]
    public var durationMilliseconds: Double
    public var startedAtMilliseconds: Double
    public init(points: [Frame], durationMilliseconds: Double,
                startedAtMilliseconds: Double = ProcessInfo.processInfo.systemUptime * 1000) {
        self.points = points; self.durationMilliseconds = durationMilliseconds
        self.startedAtMilliseconds = startedAtMilliseconds
    }
    public func sample(nowMilliseconds: Double) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        let elapsed = nowMilliseconds - startedAtMilliseconds
        let index = points.lastIndex { $0.atMilliseconds <= elapsed } ?? 0
        let from = points[index], to = points[min(index + 1, points.count - 1)]
        let interval = to.atMilliseconds - from.atMilliseconds
        let p = interval > 0 ? min(1, max(0, (elapsed - from.atMilliseconds) / interval)) : 0
        let eased = p * p * (3 - 2 * p)
        return CGPoint(x: from.offset.x + (to.offset.x - from.offset.x) * eased,
            y: from.offset.y + (to.offset.y - from.offset.y) * eased)
    }
    public func isActive(nowMilliseconds: Double) -> Bool {
        !points.isEmpty && nowMilliseconds < startedAtMilliseconds + durationMilliseconds
    }
}

private struct MokuSpring {
    var value: Double
    private var velocity = 0.0

    init(_ value: Double) { self.value = value }
    mutating func advance(to target: Double, frameScale: Double, stiffness: Double, damping: Double) {
        velocity += (target - value) * stiffness * frameScale
        velocity *= pow(damping, frameScale)
        value += velocity * frameScale
    }
    func settled(at target: Double) -> Bool {
        abs(value - target) < 0.001 && abs(velocity) < 0.001
    }
}

private struct MokuAnimatedEye {
    private let original: MokuEye
    private var x, y, height: MokuSpring

    init(_ eye: MokuEye) {
        original = eye
        x = MokuSpring(eye.x); y = MokuSpring(eye.y); height = MokuSpring(eye.h)
    }
    var eye: MokuEye {
        var eye = original
        eye.x = x.value; eye.y = y.value; eye.h = height.value
        return eye
    }
    mutating func advance(blink: Double, scale: Double, gazeX: Double, gazeY: Double) {
        x.advance(to: original.x + gazeX, frameScale: scale, stiffness: 0.12, damping: 0.82)
        y.advance(to: original.y + gazeY, frameScale: scale, stiffness: 0.12, damping: 0.82)
        height.advance(to: original.h * blink, frameScale: scale, stiffness: 0.12, damping: 0.82)
    }
    func settled(gazeX: Double, gazeY: Double) -> Bool {
        x.settled(at: original.x + gazeX) && y.settled(at: original.y + gazeY) && height.settled(at: original.h)
    }
}

/// Natural blink and gaze in the Settings diagram's 640-point coordinate system.
struct MokuCharacterModel {
    private static let eyes = MokuGeometry.expressions[.idle]!
    private var leftEye = MokuAnimatedEye(Self.eyes.left)
    private var rightEye = MokuAnimatedEye(Self.eyes.right)
    private(set) var lastFrameAt: Double
    private var blinkStarted = -Double.infinity
    private var nextNaturalBlink: Double
    private var nextSweepAt: Double
    private var returnAt = 0.0
    private var gazeX = MokuSpring(0), gazeY = MokuSpring(0)
    private var gazeTargetX = 0.0, gazeTargetY = 0.0

    init(now: Double) {
        lastFrameAt = now
        nextNaturalBlink = now + 3600
        nextSweepAt = now + Double.random(in: 2200..<4800)
    }

    mutating func shiftClock(by delta: Double) {
        guard delta.isFinite && delta > 0 else { return }
        lastFrameAt += delta; nextNaturalBlink += delta; nextSweepAt += delta
        if blinkStarted.isFinite { blinkStarted += delta }
        if returnAt > 0 { returnAt += delta }
    }

    mutating func advance(now: Double) {
        let frameScale = min(34, max(0, now - lastFrameAt)) / (1000 / 60)
        lastFrameAt = now
        if now >= nextNaturalBlink {
            blinkStarted = now; nextNaturalBlink = now + Double.random(in: 3400..<6000)
        }
        let progress = (now - blinkStarted) / 320
        let blink = progress >= 0 && progress <= 1 ? 1 - sin(progress * .pi) * 0.91 : 1
        if now >= nextSweepAt && returnAt <= now {
            gazeTargetX = Double.random(in: -4.5...4.5); gazeTargetY = Double.random(in: -3...3)
            returnAt = now + 320; nextSweepAt = now + 320 + 620
        }
        if returnAt > 0 && now >= returnAt {
            gazeTargetX = 0; gazeTargetY = 0; returnAt = 0; nextSweepAt = now + Double.random(in: 2200..<4800)
        }
        gazeX.advance(to: gazeTargetX, frameScale: frameScale, stiffness: 0.095, damping: 0.84)
        gazeY.advance(to: gazeTargetY, frameScale: frameScale, stiffness: 0.095, damping: 0.84)
        leftEye.advance(blink: blink, scale: frameScale, gazeX: gazeX.value, gazeY: gazeY.value)
        rightEye.advance(blink: blink, scale: frameScale, gazeX: gazeX.value, gazeY: gazeY.value)
    }

    func nextWake(now: Double) -> Double {
        if now - blinkStarted < 320 || !gazeX.settled(at: gazeTargetX) || !gazeY.settled(at: gazeTargetY) { return now }
        if !leftEye.settled(gazeX: gazeTargetX, gazeY: gazeTargetY)
            || !rightEye.settled(gazeX: gazeTargetX, gazeY: gazeTargetY) { return now }
        return min(nextNaturalBlink, returnAt > now ? returnAt : nextSweepAt)
    }

    @MainActor func paint(in context: CGContext, eyeOffset: CGPoint, material: MokuBodyMaterial) {
        MokuBodyMaterial.fill(MokuGeometry.bodyPath, in: context, material: material)
        context.saveGState()
        context.translateBy(x: eyeOffset.x, y: eyeOffset.y)
        Self.paintEye(leftEye.eye, in: context); Self.paintEye(rightEye.eye, in: context)
        context.restoreGState()
    }

    private static func paintEye(_ eye: MokuEye, in context: CGContext) {
        context.saveGState(); context.setAlpha(eye.opacity); context.setFillColor(MokuGeometry.eyeColor.cgColor)
        context.translateBy(x: 320 + eye.x, y: 300 + eye.y); context.rotate(by: eye.rotation * .pi / 180)
        let w = max(0.2, eye.w), h = max(0.2, eye.h), r = max(0, min(eye.radius, w / 2, h / 2))
        context.addPath(CGPath(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
        context.fillPath(); context.restoreGState()
    }
}
