import AppKit
import ChiefPluginUI
import QuartzCore
import SwiftUI

/// Display-only ink over the single-cell fixture's production title.
struct TitleReflection: View {
    let title: String
    let cardWidth: CGFloat
    let tint: Color
    @Environment(\.displayScale) private var scale

    private let inset: CGFloat = 18

    var body: some View {
        let width = cardWidth - 2 * inset - ThreadCardProviderStatus.cornerClearance
        // Match the production title proposal so the same glyphs, including the
        // trailing ellipsis, make up the mask. The card keeps the semantic title.
        let ink = Text(title)
            .font(NativeTypography.inter(size: 15, weight: 620))
            .lineSpacing(0)
            .lineLimit(1, reservesSpace: true).truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white)
            .frame(width: width, alignment: .leading)
        ink.hidden()
            .overlay {
                ReflectionLayer(ink: ink, scale: scale, tint: tint,
                                badgeDiagonal: cardWidth - 17 + 12, titleDiagonal: 2 * inset)
                    .id(MaskID(title: title, width: width, scale: scale))
            }
            .padding(inset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct MaskID: Hashable {
        let title: String
        let width: CGFloat
        let scale: CGFloat
    }
}

private struct ReflectionLayer<Ink: View>: NSViewRepresentable {
    let ink: Ink
    let scale: CGFloat
    let tint: Color
    let badgeDiagonal: CGFloat
    let titleDiagonal: CGFloat

    func makeNSView(context: Context) -> TitleReflectionSurface {
        let renderer = ImageRenderer(content: ink)
        renderer.scale = scale
        return TitleReflectionSurface(maskImage: renderer.cgImage, badgeDiagonal: badgeDiagonal, titleDiagonal: titleDiagonal)
    }

    func updateNSView(_ view: TitleReflectionSurface, context: Context) {
        view.setColor(tint.resolve(in: context.environment).cgColor)
    }
}

private final class TitleReflectionSurface: NSView {
    private static let cycle = 2.8
    private static let travel = 2.25
    private let mask = CALayer()
    private let band = CAGradientLayer()
    private let badgeDiagonal: CGFloat
    private let titleDiagonal: CGFloat
    private var animatedSize: CGSize?

    override var isFlipped: Bool { true }

    init(maskImage: CGImage?, badgeDiagonal: CGFloat, titleDiagonal: CGFloat) {
        self.badgeDiagonal = badgeDiagonal
        self.titleDiagonal = titleDiagonal
        super.init(frame: .zero)
        wantsLayer = true
        mask.contents = maskImage
        layer?.mask = mask
        layer?.addSublayer(band)
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        band.locations = [0, 0.24, 0.5, 0.76, 1]
        band.setAffineTransform(.init(rotationAngle: .pi / 4))
    }

    required init?(coder: NSCoder) { nil }

    func setColor(_ color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        band.colors = [0.0, 0.3, 0.90, 0.3, 0].map { color.copy(alpha: $0) ?? color }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTrack()
    }

    override func layout() {
        super.layout()
        updateTrack()
    }

    private func updateTrack() {
        guard window != nil, !bounds.isEmpty else {
            band.removeAnimation(forKey: "title.crest")
            animatedSize = nil
            return
        }
        guard animatedSize != bounds.size else { return }
        animatedSize = bounds.size
        let pitch = (ThreadCardProviderStatus.diameter / 2 - 1) / 4
        let middleY = bounds.midY
        let positions: [NSValue] = (0...84).map { frame in
            let time = Double(frame) / 30
            let diagonal = min(1, time / Self.travel) * 20 - 10
            let outside = max(0, abs(diagonal) - 6) / 4
            let edgeTravel = (diagonal < 0 ? -156 : 156) * outside * outside
            // Extend the crest upstream to pass the leading glyphs. The
            // extension has tapered to zero when the crest reaches the lit rim.
            let leadIn = max(0, (-8.5 - diagonal) / 1.5)
            let crest = badgeDiagonal + pitch * diagonal + edgeTravel - 112 * leadIn * leadIn
            return NSValue(point: CGPoint(x: crest - titleDiagonal - middleY, y: middleY))
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = bounds
        band.bounds = CGRect(x: 0, y: 0, width: sqrt(2) * 6 * pitch, height: sqrt(2) * bounds.height + 64)
        band.position = positions[0].pointValue
        let animation = CAKeyframeAnimation(keyPath: "position")
        animation.values = positions
        animation.duration = Self.cycle
        animation.repeatCount = .infinity
        // Use RunningSweep's wall-clock phase so remounting the title joins
        // the production badge and rim already in flight.
        let phase = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.cycle)
        animation.beginTime = band.convertTime(CACurrentMediaTime(), from: nil) - phase
        band.add(animation, forKey: "title.crest")
        CATransaction.commit()
    }
}
