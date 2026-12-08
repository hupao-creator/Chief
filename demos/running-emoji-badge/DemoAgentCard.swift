import ChiefHarnessCodex
import ChiefPluginUI
import SwiftUI

/// Mount the Harness renderer with the same surface, clip and running reflection as Overview.
struct DemoAgentCard: View {
    let identity: ThreadCardIdentityView
    let presentation: ThreadCardPresentation
    let status: ThreadCardStatusProjection
    let emoji: String
    var glass: Glass = .clear
    var tint: Color? = NativePalette.overviewAgentGlassTint
    var cornerRadius = NativeGeometry.overviewCardRadius
    private let plugin = CodexHarnessPlugin()

    var body: some View {
        HarnessThreadCard(identity: identity, presentation: presentation, status: status, emoji: emoji,
                          harnessLogo: AnyView(plugin.logo(size: 12)))
            .overviewAgentCardSurface(glass: glass, tint: tint, cornerRadius: cornerRadius)
            .clipShape(.rect(cornerRadius: cornerRadius))
            .threadCardRunningEdge(cornerRadius: cornerRadius)
            .environment(\.threadCardProviderColor, plugin.themeColor ?? NativePalette.overview.provider.swiftUI)
    }
}
