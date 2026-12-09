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
        ZStack {
            // Dim perforations distinguish a running card even between passes.
            Color.clear.threadCardBadge {
                BadgePerforations().fill(scheme == .dark ? .white.opacity(0.23) : .black.opacity(0.20))
                    .frame(width: ThreadCardProviderStatus.diameter, height: ThreadCardProviderStatus.diameter)
            }
            ReflectionLayer(title: title, size: size, scale: scale, origin: origin, dark: scheme == .dark)
                .id(MaskID(title: title, size: size, scale: scale))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct MaskID: Hashable {
        let title: String
        let size: CGSize
        let scale: CGFloat
    }
}

private struct ReflectionMask: View {
    let title: String
    let size: CGSize
    private let inset: CGFloat = 18

    var body: some View {
        let rim = RoundedRectangle(cornerRadius: NativeGeometry.overviewCardRadius, style: .continuous)
        ZStack(alignment: .topLeading) {
            ZStack {
                rim.strokeBorder(.white.opacity(0.44), lineWidth: 4).blur(radius: 2)
                rim.strokeBorder(.white, lineWidth: 1.8)
            }
            // Keep the full top rail. Fade the two sides before the beam can
            // intersect the lower corners and compete with the title.
            .mask(LinearGradient(stops: [
                .init(color: .white, location: 0.16), .init(color: .clear, location: 0.48)
            ], startPoint: .top, endPoint: .bottom))

            // Use the production title proposal, including its reserved line
            // and trailing clearance, to illuminate the truncated glyphs.
            Text(verbatim: title)
                .font(NativeTypography.inter(size: 15, weight: 620))
                .lineSpacing(0)
                .lineLimit(1, reservesSpace: true).truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.white)
                .frame(width: size.width - 2 * inset - ThreadCardProviderStatus.cornerClearance, alignment: .leading)
                .padding(inset)

            Color.clear.threadCardBadge {
                let diameter = ThreadCardProviderStatus.diameter
                BadgePerforations().fill(.white)
                    .frame(width: diameter, height: diameter)
                    .overlay { Circle().strokeBorder(.white.opacity(0.72), lineWidth: 1) }
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

private struct BadgePerforations: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = rect.width / 2
        let pitch = (radius - 1) / 4
        var dots = Path()
        // Leave the stationary emoji clear in the middle of the glass.
        for row in -4...4 {
            for col in -4...4 {
                let dx = CGFloat(col) * pitch, dy = CGFloat(row) * pitch
                guard (radius * 0.66...radius - 1).contains(hypot(dx, dy)) else { continue }
                dots.addEllipse(in: CGRect(x: rect.midX + dx - 1, y: rect.midY + dy - 1, width: 2, height: 2))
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
        let renderer = ImageRenderer(content: ReflectionMask(title: title, size: size))
        renderer.scale = scale
        return ReflectionSurface(size: size, mask: renderer.cgImage)
    }

    func updateNSView(_ view: ReflectionSurface, context: Context) {
        view.update(dark: dark, origin: origin)
    }
}

private final class ReflectionSurface: NSView {
    // The top edge leads the same x position on the title by about 32 pt.
    private let angle: CGFloat = .pi * 0.27
    private let band = CAGradientLayer()
    private let size: CGSize
    private var origin: CFTimeInterval?
    override var isFlipped: Bool { true }

    init(size: CGSize, mask image: CGImage?) {
        self.size = size
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        let mask = CALayer()
        mask.contents = image
        mask.frame = bounds
        layer?.mask = mask
        layer?.addSublayer(band)
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        band.locations = [0, 0.22, 0.46, 0.62, 0.74, 0.82, 1]
        band.bounds.size = CGSize(width: 78, height: size.height / cos(angle) + 100)
        band.setAffineTransform(.init(rotationAngle: angle))
    }

    required init?(coder: NSCoder) { nil }

    func update(dark: Bool, origin: CFTimeInterval) {
        // A narrow glint and its steel-blue shoulder share one hue. The
        // shoulder gives white lettering visible relief as the glint passes.
        let steel = dark ? NSColor(srgbRed: 0.51, green: 0.62, blue: 0.70, alpha: 1)
                         : NSColor(srgbRed: 0.35, green: 0.45, blue: 0.52, alpha: 1)
        let glint = dark ? NSColor(srgbRed: 0.84, green: 0.91, blue: 0.96, alpha: 1)
                         : NSColor(srgbRed: 0.22, green: 0.33, blue: 0.40, alpha: 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        band.colors = [(steel, 0.0), (steel, 0.18), (steel, 0.85), (steel, 0.95),
                       (glint, 1), (glint, 0.60), (glint, 0)]
            .map { $0.0.withAlphaComponent($0.1).cgColor }

        guard self.origin != origin else { return }
        self.origin = origin
        // Positions are intercepts on the top edge. On each lower row the
        // same angled front arrives later, from the title down the right rim.
        let offset = size.height / 2 * tan(angle)
        let start = -60 - offset
        let end = size.width + 164 - offset
        band.position = CGPoint(x: start, y: size.height / 2)
        let sweep = CAKeyframeAnimation(keyPath: "position.x")
        sweep.values = [start, end, end]
        sweep.keyTimes = [0, NSNumber(value: SweepTiming.travel / SweepTiming.cycle), 1]
        sweep.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.18, 0.08, 0.75, 0.97),
                                 CAMediaTimingFunction(name: .linear)]
        sweep.duration = SweepTiming.cycle
        sweep.repeatCount = .infinity
        sweep.beginTime = band.convertTime(origin, from: nil)
        band.add(sweep, forKey: "reflection.travel")
    }
}
