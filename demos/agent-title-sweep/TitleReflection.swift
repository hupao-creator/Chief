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

private struct ReflectionMask: View {
    let title: String
    let size: CGSize
    private let inset: CGFloat = 18

    var body: some View {
        let rim = RoundedRectangle(cornerRadius: NativeGeometry.overviewCardRadius, style: .continuous)
        ZStack(alignment: .topLeading) {
            // A broad, low reflection sits under the fine line on the rim.
            ZStack {
                rim.strokeBorder(.white, lineWidth: 4).blur(radius: 2.5).opacity(0.45)
                rim.strokeBorder(.white, lineWidth: 1.15)
            }
            .mask(RadialGradient(colors: [.white, .white.opacity(0.85), .clear],
                                 center: .topTrailing, startRadius: 24, endRadius: 112))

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
                Canvas { context, size in
                    let radius = size.width / 2
                    let pitch = (radius - 1) / 4
                    var dots = Path()
                    // Leave the stationary emoji clear in the middle of the glass.
                    for row in -4...4 {
                        for col in -4...4 {
                            let dx = CGFloat(col) * pitch, dy = CGFloat(row) * pitch
                            guard (radius * 0.66...radius - 1).contains(hypot(dx, dy)) else { continue }
                            dots.addEllipse(in: CGRect(x: radius + dx - 1, y: radius + dy - 1, width: 2, height: 2))
                        }
                    }
                    context.fill(dots, with: .color(.white))
                }
                .frame(width: diameter, height: diameter)
                .overlay { Circle().strokeBorder(.white.opacity(0.64), lineWidth: 0.9) }
            }
        }
        .frame(width: size.width, height: size.height)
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
        band.locations = [0, 0.16, 0.32, 0.48, 0.59, 0.66, 0.72, 0.82, 1]
        band.bounds.size = CGSize(width: 112, height: size.height / cos(.pi / 6) + 80)
        band.setAffineTransform(.init(rotationAngle: .pi / 6))
    }

    required init?(coder: NSCoder) { nil }

    func update(dark: Bool, origin: CFTimeInterval) {
        // A violet wake, a saturated blue shoulder and a narrow sea-glass
        // crest. The light appearance uses ink tones that hold against white.
        let wake = dark ? NSColor(srgbRed: 0.72, green: 0.62, blue: 1, alpha: 1)
                        : NSColor(srgbRed: 0.39, green: 0.24, blue: 0.62, alpha: 1)
        let blue = dark ? NSColor(srgbRed: 0.47, green: 0.68, blue: 1, alpha: 1)
                        : NSColor(srgbRed: 0.17, green: 0.33, blue: 0.67, alpha: 1)
        let crest = dark ? NSColor(srgbRed: 0.73, green: 1, blue: 0.96, alpha: 1)
                         : NSColor(srgbRed: 0.05, green: 0.43, blue: 0.48, alpha: 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        band.colors = [(wake, 0.0), (wake, 0.28), (wake, 0.82), (blue, 0.65), (blue, 1),
                       (crest, 1), (crest, 0.84), (blue, 0.32), (blue, 0)]
            .map { $0.0.withAlphaComponent($0.1).cgColor }

        guard self.origin != origin else { return }
        self.origin = origin
        // Positions are intercepts on the top edge. On each lower row the
        // same angled front arrives later, from the title down the right rim.
        let offset = size.height / 2 * tan(.pi / 6)
        let start = -68 - offset
        let end = size.width + 140 - offset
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
