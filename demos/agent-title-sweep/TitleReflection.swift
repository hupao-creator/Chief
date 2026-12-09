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
        // Use the same truncated glyphs for the solid reflection and for the
        // clearance around the header perforations, including the ellipsis.
        let ink = Text(verbatim: title)
            .font(NativeTypography.inter(size: 15, weight: 620))
            .lineSpacing(0)
            .lineLimit(1, reservesSpace: true).truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white)
            .frame(width: size.width - 2 * inset - ThreadCardProviderStatus.cornerClearance, alignment: .leading)
            .padding(inset)
        ZStack(alignment: .topLeading) {
            Perforations(surface: .header).fill(.white.opacity(0.48))
                .frame(height: 36)
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0), .init(color: .white, location: 0.24),
                    .init(color: .white, location: 0.68), .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom))
                .padding(.horizontal, inset)
                .padding(.top, 3)
                .frame(maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .topLeading) {
                    ink.shadow(color: .white, radius: 1.5).blendMode(.destinationOut)
                }
                .threadCardBadge {
                    Circle().fill(.white)
                        .frame(width: ThreadCardProviderStatus.diameter, height: ThreadCardProviderStatus.diameter)
                        .shadow(color: .white, radius: 1.5)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
            ink
        }
        .frame(width: size.width, height: size.height)
    }
}

private struct BadgeReflectionMask: View {
    var body: some View {
        Color.clear.threadCardBadge {
            let diameter = ThreadCardProviderStatus.diameter
            Perforations(surface: .badge).fill(.white)
                .frame(width: diameter, height: diameter)
                .overlay { Circle().strokeBorder(.white.opacity(0.72), lineWidth: 1) }
        }
    }
}

private struct Perforations: Shape {
    enum Surface { case header, badge }
    let surface: Surface

    func path(in rect: CGRect) -> Path {
        let radius = rect.width / 2
        let pitch: CGFloat = surface == .badge ? (radius - 1) / 4 : 4.5
        let diameter: CGFloat = surface == .badge ? 2 : 1.6
        let columns = Int(floor(rect.width / (2 * pitch)))
        let rows = Int(floor(rect.height / (2 * pitch)))
        var dots = Path()
        for row in -rows...rows {
            for column in -columns...columns {
                let dx = CGFloat(column) * pitch, dy = CGFloat(row) * pitch
                // The badge reserves its centre for the stationary emoji.
                if surface == .badge && !(radius * 0.66...radius - 1).contains(hypot(dx, dy)) { continue }
                dots.addEllipse(in: CGRect(x: rect.midX + dx - diameter / 2, y: rect.midY + dy - diameter / 2,
                                           width: diameter, height: diameter))
            }
        }
        return dots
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
        let badge = ImageRenderer(content: BadgeReflectionMask().frame(width: size.width, height: size.height))
        edge.scale = scale
        content.scale = scale
        badge.scale = scale
        return ReflectionSurface(size: size, edgeMask: edge.cgImage, contentMask: content.cgImage, badgeMask: badge.cgImage)
    }

    func updateNSView(_ view: ReflectionSurface, context: Context) {
        let environment = context.environment
        let tint = environment.threadCardProviderColor.resolve(in: environment).cgColor
        view.update(dark: dark, edgeTint: tint, origin: origin)
    }
}

private final class ReflectionSurface: NSView {
    private let edge = CAGradientLayer()
    private let response = CAGradientLayer()
    private let badge = CAGradientLayer()
    private let size: CGSize
    private var origin: CFTimeInterval?
    override var isFlipped: Bool { true }

    init(size: CGSize, edgeMask: CGImage?, contentMask: CGImage?, badgeMask: CGImage?) {
        self.size = size
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        for (image, strip) in [(edgeMask, edge), (contentMask, response), (badgeMask, badge)] {
            let plane = CALayer()
            plane.frame = bounds
            let mask = CALayer()
            mask.frame = plane.bounds
            mask.contents = image
            plane.mask = mask
            plane.addSublayer(strip)
            layer?.addSublayer(plane)
        }
        // The badge sees a tighter pool of light from the same spot on the
        // rim. Its near side catches the light as the spot rounds the corner.
        for (light, reach) in [(edge, 176.0), (badge, 96.0)] {
            light.type = .radial
            light.bounds.size = CGSize(width: reach, height: reach)
            light.opacity = 0
            light.startPoint = CGPoint(x: 0.5, y: 0.5)
            light.endPoint = CGPoint(x: 1, y: 1)
            light.locations = [0, 0.14, 0.34, 0.54, 0.72, 1]
        }
        response.bounds.size = CGSize(width: 112, height: size.height)
        response.startPoint = CGPoint(x: 0, y: 0.5)
        response.endPoint = CGPoint(x: 1, y: 0.5)
        response.locations = [0, 0.22, 0.46, 0.62, 0.74, 0.82, 1]
    }

    required init?(coder: NSCoder) { nil }

    func update(dark: Bool, edgeTint: CGColor, origin: CFTimeInterval) {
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
        badge.colors = edge.colors
        response.colors = colors

        guard self.origin != origin else { return }
        self.origin = origin
        let start: CGFloat = -60
        let end = size.width + 164
        // The title and header field read across the card while the rim
        // carries the light source past the top and right of the badge.
        let r = NativeGeometry.overviewCardRadius
        let path = CGMutablePath()
        let entry = CGPoint(x: start, y: r * 0.7)
        path.move(to: entry)
        path.addLine(to: CGPoint(x: 1.5, y: entry.y))
        path.addQuadCurve(to: CGPoint(x: r, y: 1), control: CGPoint(x: 3, y: 1))
        path.addLine(to: CGPoint(x: size.width - r, y: 1))
        path.addQuadCurve(to: CGPoint(x: size.width - 1, y: r), control: CGPoint(x: size.width - 1, y: 1))
        path.addLine(to: CGPoint(x: size.width - 1, y: end - size.width + r / 2))
        edge.position = entry
        badge.position = entry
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
        for (strip, motion) in [(edge, alongRim as CAAnimation), (badge, alongRim), (response, acrossContent)] {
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
