import AppKit
import ChiefPluginUI
import SwiftUI

typealias SettingsGroup = NativeSettingsGroup

struct SettingsRow<Content: View>: View {
    var label: String
    var stacked = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        NativeSettingsRow(label: label, layout: stacked ? .stacked : .inline, content: content)
    }
}

struct SettingsNotice<Content: View>: View {
    var error = false
    var text: String
    @ViewBuilder var actions: () -> Content
    init(_ text: String, error: Bool = false, @ViewBuilder actions: @escaping () -> Content = { EmptyView() }) {
        self.text = text; self.error = error; self.actions = actions
    }
    var body: some View {
        NativeSettingsNotice(message: text, kind: error ? .error : .info,
                             action: Content.self == EmptyView.self ? nil : AnyView(actions()))
            .accessibilityElement(children: .contain)
    }
}

/// Keep programmatic entry focus without presenting it as keyboard navigation.
struct SettingsNavigationFocusRing: ViewModifier {
    let visible: Bool
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content.focusEffectDisabled().overlay {
            if visible && enabled {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(NativeAppKitPalette.settings.accent.swiftUI, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }
}
