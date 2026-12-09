import AppKit
import ChiefPluginUI
import QuartzCore
import SwiftUI

enum SweepTiming {
    static let travel = 6.4
    static let rest = 1.6
    static let cycle = travel + rest
}

/// The finished card supplies the readable ink and the badge. Only the light
/// reflected by their surfaces is painted into this display-only overlay.
struct TitleReflection: View {
    let title: String
    let size: CGSize
    let origin: CFTimeInterval
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ReflectionLayer(title: title, size: size, scale: scale, origin: origin, dark: scheme == .dark)
            .id(MaskID(title: title, size: size, scale: scale))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct MaskID: Hashable {
        let title: String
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

private struct ReflectionMask: View {
    let title: String
    let size: CGSize
    private let inset: CGFloat = 18

    var body: some View {
        let clearance = ThreadCardProviderStatus.cornerClearance
        Text(verbatim: title)
            .font(NativeTypography.inter(size: 15, weight: 620))
            .lineSpacing(0)
            .lineLimit(1, reservesSpace: true).truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white)
            .frame(width: size.width - 2 * inset - clearance, alignment: .leading)
            .padding(inset)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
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
        let across = smoothstep(1.2, 3.5, inset) * (1 - smoothstep(10, 16, inset))
        let alongTurn = corner * atan2(max(0, dx), max(0, dy)) + max(0, y - corner)
        let fullTurn = corner * .pi / 2
        let fade = x < width / 2
            ? smoothstep(0, fullTurn, alongTurn)
            : smoothstep(fullTurn * 0.65, fullTurn + rightReach - corner, alongTurn)
        return across * (1 - fade)
    }

    private func smoothstep(_ start: CGFloat, _ end: CGFloat, _ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, (value - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }
}

private struct ReflectionLayer: NSViewRepresentable {
    let title: String
    let size: CGSize
    let scale: CGFloat
    let origin: CFTimeInterval
    let dark: Bool

    func makeNSView(context: Context) -> ReflectionSurface {
        let edge = ImageRenderer(content: EdgeReflectionMask(size: size))
        let content = ImageRenderer(content: ReflectionMask(title: title, size: size))
        let perforations = ImageRenderer(content: PerforationMask().frame(width: size.width, height: size.height))
        edge.scale = scale
        content.scale = scale
        perforations.scale = scale
        return ReflectionSurface(size: size, edgeMask: edge.cgImage, contentMask: content.cgImage, perforationMask: perforations.cgImage)
    }

    func updateNSView(_ view: ReflectionSurface, context: Context) {
        let environment = context.environment
        let tint = environment.threadCardProviderColor
        let perforationTint = tint.mix(with: dark ? .white : .black, by: dark ? 0.72 : 0.50)
        view.update(dark: dark, edgeTint: tint.resolve(in: environment).cgColor,
                    perforationTint: perforationTint.resolve(in: environment).cgColor, origin: origin)
    }
}

private final class ReflectionSurface: NSView {
    private let edge = CAGradientLayer()
    private let response = CAGradientLayer()
    private let perforations = CAGradientLayer()
    private let size: CGSize
    private var origin: CFTimeInterval?
    override var isFlipped: Bool { true }

    init(size: CGSize, edgeMask: CGImage?, contentMask: CGImage?, perforationMask: CGImage?) {
        self.size = size
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        for (image, strip) in [(edgeMask, edge), (contentMask, response), (perforationMask, perforations)] {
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
        response.bounds.size = CGSize(width: 112, height: size.height)
        response.startPoint = CGPoint(x: 0, y: 0.5)
        response.endPoint = CGPoint(x: 1, y: 0.5)
        response.locations = [0, 0.22, 0.46, 0.62, 0.74, 0.82, 1]
    }

    required init?(coder: NSCoder) { nil }

    func update(dark: Bool, edgeTint: CGColor, perforationTint: CGColor, origin: CFTimeInterval) {
        // A narrow glint and its steel-blue shoulder share one hue. The
        // shoulder gives white lettering visible relief as the glint passes.
        let steel = dark ? NSColor(srgbRed: 0.51, green: 0.62, blue: 0.70, alpha: 1)
                         : NSColor(srgbRed: 0.35, green: 0.45, blue: 0.52, alpha: 1)
        let glint = dark ? NSColor(srgbRed: 0.84, green: 0.91, blue: 0.96, alpha: 1)
                         : NSColor(srgbRed: 0.22, green: 0.33, blue: 0.40, alpha: 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let colors = [(steel, 0.0), (steel, 0.18), (steel, 0.85), (steel, 0.95),
                       (glint, 1), (glint, 0.60), (glint, 0)]
            .map { $0.0.withAlphaComponent($0.1).cgColor }
        edge.colors = [1.0, 0.96, 0.68, 0.24, 0.035, 0].map { edgeTint.copy(alpha: edgeTint.alpha * $0) ?? edgeTint }
        perforations.colors = [1.0, 1, 0.88, 0.52, 0.10, 0].map { perforationTint.copy(alpha: perforationTint.alpha * $0) ?? perforationTint }
        response.colors = colors

        guard self.origin != origin else { return }
        self.origin = origin
        let start: CGFloat = -60
        let end = size.width + 164
        // The title reads across the card while the rim light rounds the badge.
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
        path.addLine(to: CGPoint(x: size.width - inset, y: end - size.width + r / 2))
        edge.position = entry
        perforations.position = entry
        let alongRim = CAKeyframeAnimation(keyPath: "position")
        alongRim.path = path
        alongRim.calculationMode = .paced

        let lead: CGFloat = 32
        response.position = CGPoint(x: start - lead, y: size.height / 2)
        let acrossContent = CABasicAnimation(keyPath: "position.x")
        acrossContent.fromValue = start - lead
        acrossContent.toValue = end - lead

        // Ease the common clock around the paced path so the rim does not
        // pause at either tangent. Both model positions are clear during rest.
        for (strip, motion) in [(edge, alongRim as CAAnimation), (perforations, alongRim), (response, acrossContent)] {
            motion.duration = SweepTiming.travel
            let pass = CAAnimationGroup()
            pass.animations = [motion]
            pass.duration = SweepTiming.travel
            pass.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.08, 0.75, 0.97)
            let cycle = CAAnimationGroup()
            cycle.animations = [pass]
            if strip !== response {
                // Fade in wall-clock time, independently of the eased contour travel.
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, 1, 1, 0]
                fade.keyTimes = [0, 0.32, 0.48, 1]
                let ease = CAMediaTimingFunction(name: .easeInEaseOut)
                fade.timingFunctions = [ease, CAMediaTimingFunction(name: .linear), ease]
                fade.duration = SweepTiming.travel
                cycle.animations = [pass, fade]
            }
            cycle.duration = SweepTiming.cycle
            cycle.repeatCount = .infinity
            cycle.beginTime = strip.convertTime(origin, from: nil)
            strip.add(cycle, forKey: "reflection.travel")
        }
    }
}
