import AppKit
import SwiftUI

extension EnvironmentValues {
    /// The Agent reader continues the Overview card's Regular Liquid Glass.
    @Entry var nativeAgentReadingUsesGlass = false

    /// The travelling carrier paints the glass until the settled column admits it.
    @Entry var nativeAgentReadingCarrierOwnsGlass = false
}

struct NativeAgentReadingGlass: View {
    @Environment(\.colorScheme) private var scheme

    static func tint(in scheme: ColorScheme) -> Color {
        NativePalette.thread.accentSoft.swiftUI.opacity(scheme == .dark ? 0.26 : 0.22)
    }

    static func rim(in scheme: ColorScheme) -> CGColor {
        NSColor.white.withAlphaComponent(scheme == .dark ? 0.20 : 0.35).cgColor
    }

    static func backingFrame(for size: CGSize) -> CGRect {
        // Keep the system glass edge outside the clip while its backdrop
        // continues sampling the live window.
        let bleed: CGFloat = 2 * NativeGeometry.overviewCardRadius
        return CGRect(origin: .zero, size: size).insetBy(dx: -bleed, dy: -bleed)
    }

    var body: some View {
        Color.clear.overviewAgentCardSurface()
            .overlay {
                RoundedRectangle(cornerRadius: NativeGeometry.overviewCardRadius, style: .continuous)
                    .fill(Self.tint(in: scheme))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// The live material covers the whole aperture before travel begins. Only the
/// compositor can change its visible outline, even while the reader is laying out.
@MainActor
final class NativeAgentMaterialHandoff: NSView {
    private let material: NSHostingView<AnyView>
    private let overlay = NSView()
    private let tint = CALayer()
    private let rim = CAShapeLayer()
    private static let tintKey = "reading.material.tint"

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(in surface: NSView, below reader: NSView?, environment: EnvironmentValues) {
        material = NSHostingView(rootView: AnyView(
            Color.clear.overviewAgentCardSurface().environment(\.self, environment)))
        super.init(frame: .zero)
        wantsLayer = true
        material.sizingOptions = []
        material.safeAreaRegions = []
        overlay.wantsLayer = true
        addSubview(material)
        addSubview(overlay)
        overlay.layer?.addSublayer(tint)
        overlay.layer?.addSublayer(rim)
        tint.name = "agent-reading-tint"
        rim.name = "agent-reading-rim"
        tint.backgroundColor = NativeAgentReadingGlass.tint(in: environment.colorScheme).resolve(in: environment).cgColor
        rim.fillColor = nil
        rim.strokeColor = NativeAgentReadingGlass.rim(in: environment.colorScheme)
        // The shared mask clips the outside half of the stroke.
        rim.lineWidth = 2
        identifier = .init("agent-reading-travel-glass")
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
        surface.addSubview(self, positioned: .below, relativeTo: reader)
        layer?.anchorPoint = .zero
        layer?.position = .zero
    }

    required init?(coder: NSCoder) { nil }

    func cover(cardSize: CGSize, readerSize: CGSize) {
        let extent = CGSize(width: max(cardSize.width, readerSize.width), height: max(cardSize.height, readerSize.height))
        guard frame.size != extent else { return }
        // Keep the backing glass's own edges and corner highlights clear of
        // the moving clip. The compositor draws the rim at the clip itself.
        let bleed = 2 * NativeGeometry.overviewCardRadius
        setFrameSize(extent)
        material.frame = bounds.insetBy(dx: -bleed, dy: -bleed)
        overlay.frame = bounds
        tint.frame = bounds
        rim.frame = bounds
    }

    func follow(aperture: CAShapeLayer, from fromPath: CGPath, to toPath: CGPath,
                cardSize: CGSize, readerSize: CGSize) {
        guard let clip = aperture.animation(forKey: "reading.aperture") as? CABasicAnimation else { return }
        let start = fromPath.boundingBoxOfPath.size
        let end = toPath.boundingBoxOfPath.size
        let fractions = (0...32).map { CGFloat($0) / 32 }
        let distance = hypot(readerSize.width - cardSize.width, readerSize.height - cardSize.height)
        let values = fractions.map { fraction -> Float in
            guard distance > 0 else { return 0 }
            let width = start.width + (end.width - start.width) * fraction
            let height = start.height + (end.height - start.height) * fraction
            let opened = hypot(width - cardSize.width, height - cardSize.height) / distance
            let tint = min(1, max(0, (opened - 0.42) / 0.50))
            return Float(tint * tint * (3 - 2 * tint))
        }
        // Linear keyframes are in geometric progress. The same timing function
        // as the aperture maps them to time in both directions.
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.keyTimes = fractions.map { NSNumber(value: Double($0)) }
        fade.values = values
        fade.duration = clip.duration
        fade.timingFunction = clip.timingFunction
        fade.beginTime = tint.convertTime(clip.beginTime, from: aperture)
        let edge = CABasicAnimation(keyPath: "path")
        edge.fromValue = fromPath
        edge.toValue = toPath
        edge.duration = clip.duration
        edge.timingFunction = clip.timingFunction
        edge.beginTime = rim.convertTime(clip.beginTime, from: aperture)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.opacity = values[values.count - 1]
        rim.path = toPath
        tint.add(fade, forKey: Self.tintKey)
        rim.add(edge, forKey: "reading.material.rim")
        CATransaction.commit()
    }
}
