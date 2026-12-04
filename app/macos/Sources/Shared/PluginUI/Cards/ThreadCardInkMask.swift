import QuartzCore
import SwiftUI

/// The feathered edge of a stationary-ink exchange sweeps across the viewport.
public struct ThreadCardInkMask: View {
    public var progress: CGFloat
    public let outgoing: Bool

    private static let widthMultiplier = CGFloat(2.4)
    private static let outgoingStops: [(location: CGFloat, alpha: CGFloat)] = [(0.45, 1), (0.53, 0.36), (0.56, 0.20), (0.58, 0)]
    private static let incomingStops: [(location: CGFloat, alpha: CGFloat)] = [(0.45, 0), (0.55, 1)]

    public init(progress: CGFloat, outgoing: Bool) {
        self.progress = progress; self.outgoing = outgoing
    }

    public var body: some View {
        let stops = outgoing ? Self.outgoingStops : Self.incomingStops
        GeometryReader { geometry in
            LinearGradient(stops: stops.map { .init(color: .white.opacity($0.alpha), location: $0.location) },
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: geometry.size.width * Self.widthMultiplier, height: geometry.size.height)
                .offset(x: -geometry.size.width * (Self.widthMultiplier - 1) * progress)
        }
    }

    /// The caller supplies a clock in the masked layer's time space. The mask
    /// holds its final geometry even if the main thread delivers completion late.
    @MainActor public static func layer(in bounds: CGRect, outgoing: Bool, mirrored: Bool,
                                        animation: CABasicAnimation) -> CAGradientLayer {
        let stops = outgoing ? outgoingStops : incomingStops
        let gradient = CAGradientLayer()
        gradient.locations = stops.map { NSNumber(value: Double($0.location)) }
        gradient.colors = stops.map { CGColor(gray: 1, alpha: $0.alpha) }
        gradient.startPoint = CGPoint(x: mirrored ? 1 : 0, y: 0.5)
        gradient.endPoint = CGPoint(x: mirrored ? 0 : 1, y: 0.5)
        gradient.anchorPoint = .zero
        gradient.bounds = CGRect(x: 0, y: 0, width: bounds.width * widthMultiplier, height: bounds.height)
        let left = bounds.maxX - gradient.bounds.width
        let right = bounds.minX
        let end = mirrored ? right : left
        gradient.position = CGPoint(x: end, y: bounds.minY)
        let move = animation.copy() as! CABasicAnimation
        move.keyPath = "position.x"
        move.fromValue = mirrored ? left : right
        move.toValue = end
        gradient.add(move, forKey: "card.ink.sweep")
        return gradient
    }
}
