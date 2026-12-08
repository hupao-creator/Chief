import SwiftUI

private struct ThreadCardFlatMaterialsKey: EnvironmentKey {
    static let defaultValue = false
}

private struct AgentThreadEmojiGlassKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    /// The isolated Overview benchmark can override the product badge material.
    @Entry var overviewBenchmarkUsesFlatEmojiBadge = false

    /// Supplied to the Harness renderer by its Overview card surface.
    var agentThreadEmojiUsesLiquidGlass: Bool {
        get { self[AgentThreadEmojiGlassKey.self] }
        set { self[AgentThreadEmojiGlassKey.self] = newValue }
    }

    /// Card renderers opt into static surfaces; shared controls elsewhere keep
    /// their own material composition. This is not a user preference.
    var threadCardUsesFlatMaterials: Bool {
        get { self[ThreadCardFlatMaterialsKey.self] }
        set { self[ThreadCardFlatMaterialsKey.self] = newValue }
    }
}

public extension View {
    func overviewCardSurface(glass: Glass = .regular, tint: Color? = nil,
                             cornerRadius: CGFloat = NativeGeometry.overviewCardRadius) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                Color.clear
                    .modifier(NativeCardGlass(glass: glass, shape: RoundedRectangle(cornerRadius: cornerRadius),
                                              opaque: NativePalette.overview.surface.swiftUI, tint: tint, interactive: false))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    func overviewAgentCardSurface(glass: Glass = .regular, tint: Color? = nil,
                                 cornerRadius: CGFloat = NativeGeometry.overviewCardRadius) -> some View {
        modifier(OverviewAgentBadgeMaterial())
            .overviewCardSurface(glass: glass, tint: tint, cornerRadius: cornerRadius)
    }

    /// A system glass surface with an opaque accessibility fallback. Apply to
    /// the backdrop alone when foreground ink has an independent reveal mask.
    func nativeRegularCardGlass<S: Shape>(in shape: S, opaque: Color,
                                         tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(NativeCardGlass(glass: .regular, shape: shape, opaque: opaque, tint: tint, interactive: interactive))
    }
}

private struct OverviewAgentBadgeMaterial: ViewModifier {
    @Environment(\.overviewBenchmarkUsesFlatEmojiBadge) private var flatEmojiBadge

    func body(content: Content) -> some View {
        content.environment(\.agentThreadEmojiUsesLiquidGlass, !flatEmojiBadge)
    }
}

private struct NativeCardGlass<S: Shape>: ViewModifier {
    let glass: Glass
    let shape: S
    let opaque: Color
    let tint: Color?
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(opaque, in: shape)
        } else {
            if let tint {
                content.glassEffect(glass.tint(tint).interactive(interactive), in: shape)
            } else {
                content.glassEffect(glass.interactive(interactive), in: shape)
            }
        }
    }
}
