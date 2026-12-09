import SwiftUI

public extension EnvironmentValues {
    /// Resolution tier for text inside a transformed overview plane. Layout
    /// remains in world points; only the glyphs are prepared at a larger size.
    @Entry var threadCardTextRasterScale: CGFloat = 1
}

extension EnvironmentValues {
    // The Report card and execution reader also mount the excerpt and clock leaves.
    @Entry package var usesAgentCardInk = false
}

/// Text colors for Agent and Super cards on the dark Overview glass.
public enum DarkOverviewCardInk {
    public static let title = NativePalette.color(0xffffff).swiftUI
    public static let metadata = NativePalette.color(0xeee8ed).swiftUI
    static let body = NativePalette.color(0xfaf6f8).swiftUI
    static let model = NativePalette.color(0xf4eff3).swiftUI
}

package enum AgentCardInk {
    static let body = NativePalette.pair(0x33312f, 0xd9d7d4).swiftUI
    package static let secondary = NativePalette.pair(0x42464b, 0xc9cdd1).swiftUI
}

extension View {
    package func cardFont(size: CGFloat, weight: CGFloat = 400, monospaced: Bool = false,
                          lineSpacing: CGFloat = 0) -> some View {
        modifier(CardFont(size: size, spacing: lineSpacing) { scaledSize in
            monospaced ? .system(size: scaledSize, weight: .regular, design: .monospaced)
                : NativeTypography.inter(size: scaledSize, weight: weight)
        })
    }

    func cardMonoFont(size: CGFloat, weight: CGFloat = 400) -> some View {
        modifier(CardFont(size: size, spacing: 0) { NativeTypography.mono(size: $0, weight: weight) })
    }
}

private struct CardFont: ViewModifier {
    let size: CGFloat
    let spacing: CGFloat
    let font: (CGFloat) -> Font
    @Environment(\.threadCardTextRasterScale) private var resolution

    func body(content: Content) -> some View {
        let scale = resolution.isFinite ? min(32, max(1, resolution)) : 1
        CardTextLayout(scale: scale) {
            content
                .font(font(size * scale))
                .lineSpacing(spacing * scale)
                .scaleEffect(1 / scale, anchor: .topLeading)
        }
        // Resolution tiers change atomically; the outer camera owns motion.
        .animation(nil, value: scale)
    }
}

/// Give Text its scaled wrapping width, then return the original layout size
/// and baseline. The inverse transform cancels the camera's magnification
/// without changing card geometry, hit targets or line limits.
private struct CardTextLayout: Layout {
    let scale: CGFloat
    private func proposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        .init(width: proposal.width.map { $0 * scale }, height: proposal.height.map { $0 * scale })
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let size = text.sizeThatFits(self.proposal(proposal))
        return .init(width: size.width / scale, height: size.height / scale)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                             proposal: self.proposal(.init(bounds.size)))
    }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard let text = subviews.first else { return nil }
        return text.dimensions(in: self.proposal(.init(bounds.size)))[guide] / scale
    }
}
