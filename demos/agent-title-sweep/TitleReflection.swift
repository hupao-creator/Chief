import AppKit
import ChiefPluginUI
import QuartzCore
import SwiftUI

enum SweepTiming {
    static let travel = 6.4
    static let rest = 1.6
    static let cycle = travel + rest
}

/// Display-only light on the card rim, header perforations and badge.
struct CardReflection: View {
    let size: CGSize
    let origin: CFTimeInterval
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ReflectionLayer(size: size, scale: scale, origin: origin, dark: scheme == .dark)
            .id(MaskID(size: size, scale: scale))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct MaskID: Hashable {
        let size: CGSize
        let scale: CGFloat
    }
}

private struct EdgeReflectionMask: View {
    let size: CGSize

    var body: some View {
        let rim = RoundedRectangle(cornerRadius: NativeGeometry.overviewCardRadius, style: .continuous)
        ZStack {
            rim.strokeBorder(.white.opacity(0.44), lineWidth: 4).blur(radius: 2)
            rim.strokeBorder(.white, lineWidth: 1.8)
        }
        .mask {
            HStack(spacing: 0) {
                ForEach([NativeGeometry.overviewCardRadius, 84], id: \.self) { reach in
                    LinearGradient(stops: [.init(color: .white, location: 0.38),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: reach)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

private struct BadgeBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct PerforationMask: View {
    var body: some View {
        Color.clear.threadCardBadge {
            let diameter = ThreadCardProviderStatus.diameter
            Circle().strokeBorder(.white.opacity(0.36), lineWidth: 0.8)
                .frame(width: diameter, height: diameter)
                .anchorPreference(key: BadgeBounds.self, value: .bounds) { $0 }
        }
        .overlayPreferenceValue(BadgeBounds.self) { anchor in
            GeometryReader { geometry in
                if let anchor {
                    Perforations(badge: geometry[anchor])
                }
            }
        }
    }
}

private struct Perforations: View {
    let badge: CGRect

    var body: some View {
        Canvas { context, size in
            let radius = badge.width / 2
            let pitch = (radius - 1) / 4
            let diameter: CGFloat = 1.2
            let rightReach = badge.maxY
            let firstColumn = Int(ceil(-badge.midX / pitch))
            let lastColumn = Int(floor((size.width - badge.midX) / pitch))
            let firstRow = Int(ceil(-badge.midY / pitch))
            let lastRow = Int(floor((rightReach - badge.midY) / pitch))

            for row in firstRow...lastRow {
                for column in firstColumn...lastColumn {
                    let dx = CGFloat(column) * pitch, dy = CGFloat(row) * pitch
                    let x = badge.midX + dx, y = badge.midY + dy
                    let onBadge = (radius * 0.66...radius - 1).contains(hypot(dx, dy))
                    let opacity = onBadge ? 1 : rimOpacity(x: x, y: y, width: size.width, rightReach: rightReach)
                    guard opacity > 0 else { continue }
                    let dot = CGRect(x: x - diameter / 2, y: y - diameter / 2,
                                     width: diameter, height: diameter)
                    context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(opacity)))
                }
            }
        }
    }

    // Sample one ribbon on the fixed badge grid. Around a corner the distance
    // to the rim changes continuously while each individual hole stays round.
    private func rimOpacity(x: CGFloat, y: CGFloat, width: CGFloat, rightReach: CGFloat) -> CGFloat {
        let corner = NativeGeometry.overviewCardRadius
        let sideInset = min(x, width - x)
        let dx = corner - sideInset, dy = corner - y
        let inset = corner - hypot(max(0, dx), max(0, dy)) - min(0, max(dx, dy))
        let alongTurn = corner * atan2(max(0, dx), max(0, dy)) + max(0, y - corner)
        let fullTurn = corner * .pi / 2
        let side = smoothstep(0, fullTurn, alongTurn)
        let left = x < width / 2
        // Keep two rows along the top. On the left arc let the outer grid
        // column catch light a little closer to the card edge.
        let outerShift: CGFloat = left ? side : 0
        let across = smoothstep(1.2 - outerShift, 3.5 - outerShift, inset)
            * (1 - smoothstep(7 + 3 * side, 11 + 5 * side, inset))
        let fade = left
            ? smoothstep(fullTurn * 0.22, fullTurn * 1.18, alongTurn)
            : smoothstep(fullTurn * 0.65, fullTurn + rightReach - corner, alongTurn)
        return across * (1 - fade)
    }

    private func smoothstep(_ start: CGFloat, _ end: CGFloat, _ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, (value - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }
}

private struct ReflectionLayer: NSViewRepresentable {
    let size: CGSize
    let scale: CGFloat
    let origin: CFTimeInterval
    let dark: Bool

    func makeNSView(context: Context) -> ReflectionSurface {
        let edge = ImageRenderer(content: EdgeReflectionMask(size: size))
        let perforations = ImageRenderer(content: PerforationMask().frame(width: size.width, height: size.height))
        edge.scale = scale
        perforations.scale = scale
        return ReflectionSurface(size: size, edgeMask: edge.cgImage, perforationMask: perforations.cgImage)
    }

    func updateNSView(_ view: ReflectionSurface, context: Context) {
        let environment = context.environment
        let tint = environment.threadCardProviderColor
        let perforationTint = tint.mix(with: dark ? .white : .black, by: dark ? 0.72 : 0.50)
        view.update(edgeTint: tint.resolve(in: environment).cgColor,
                    perforationTint: perforationTint.resolve(in: environment).cgColor, origin: origin)
    }
}

private final class ReflectionSurface: NSView {
    private let edge = CAGradientLayer()
    private let perforations = CAGradientLayer()
    private let size: CGSize
    private var origin: CFTimeInterval?
    override var isFlipped: Bool { true }

    init(size: CGSize, edgeMask: CGImage?, perforationMask: CGImage?) {
        self.size = size
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        for (image, strip) in [(edgeMask, edge), (perforationMask, perforations)] {
            let plane = CALayer()
            plane.frame = bounds
            let mask = CALayer()
            mask.frame = plane.bounds
            mask.contents = image
            plane.mask = mask
            plane.addSublayer(strip)
            layer?.addSublayer(plane)
        }
        // One pool of light follows the rim across both perforated surfaces.
        for (light, reach) in [(edge, 176.0), (perforations, 124.0)] {
            light.type = .radial
            light.bounds.size = CGSize(width: reach, height: reach)
            light.opacity = 0
            light.startPoint = CGPoint(x: 0.5, y: 0.5)
            light.endPoint = CGPoint(x: 1, y: 1)
        }
        edge.locations = [0, 0.14, 0.34, 0.54, 0.72, 1]
        perforations.locations = [0, 0.28, 0.50, 0.70, 0.88, 1]
    }

    required init?(coder: NSCoder) { nil }

    func update(edgeTint: CGColor, perforationTint: CGColor, origin: CFTimeInterval) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        edge.colors = [1.0, 0.96, 0.68, 0.24, 0.035, 0].map { edgeTint.copy(alpha: edgeTint.alpha * $0) ?? edgeTint }
        perforations.colors = [1.0, 1, 0.88, 0.52, 0.10, 0].map { perforationTint.copy(alpha: perforationTint.alpha * $0) ?? perforationTint }

        guard self.origin != origin else { return }
        self.origin = origin
        let r = NativeGeometry.overviewCardRadius
        let path = CGMutablePath()
        // Approach along the left tangent so the glint is already turning
        // smoothly when it becomes visible in the short entry arc.
        let inset: CGFloat = 1
        let entry = CGPoint(x: inset, y: r + 60)
        path.move(to: entry)
        path.addArc(center: CGPoint(x: r, y: r), radius: r - inset,
                    startAngle: .pi, endAngle: .pi * 1.5, clockwise: false)
        path.addLine(to: CGPoint(x: size.width - r, y: inset))
        path.addArc(center: CGPoint(x: size.width - r, y: r), radius: r - inset,
                    startAngle: -.pi / 2, endAngle: 0, clockwise: false)
        path.addLine(to: CGPoint(x: size.width - inset, y: 164 + r / 2))
        edge.position = entry
        perforations.position = entry
        let alongRim = CAKeyframeAnimation(keyPath: "position")
        alongRim.path = path
        alongRim.calculationMode = .paced

        alongRim.duration = SweepTiming.travel
        let pass = CAAnimationGroup()
        pass.animations = [alongRim]
        pass.duration = SweepTiming.travel
        pass.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.08, 0.75, 0.97)

        // Fade in wall-clock time, independently of the eased contour travel.
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.32, 0.48, 1]
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        fade.timingFunctions = [ease, CAMediaTimingFunction(name: .linear), ease]
        fade.duration = SweepTiming.travel

        let cycle = CAAnimationGroup()
        cycle.animations = [pass, fade]
        cycle.duration = SweepTiming.cycle
        cycle.repeatCount = .infinity
        for light in [edge, perforations] {
            cycle.beginTime = light.convertTime(origin, from: nil)
            light.add(cycle, forKey: "reflection.travel")
        }
    }
}
