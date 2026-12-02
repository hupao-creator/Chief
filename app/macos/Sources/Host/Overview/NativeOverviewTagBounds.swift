import SwiftUI

struct OverviewTagBounds: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

extension View {
    func overviewTagAnchor(_ id: String) -> some View {
        // A bar/scroll anchor must preserve the anchors of its descendants.
        let anchored = transformAnchorPreference(key: OverviewTagBounds.self, value: .bounds) { bounds, anchor in
            bounds[id] = anchor
        }
        #if OVERVIEW_MOTION_DEMO
        return anchored.modifier(DemoTagLocation(id: id))
        #else
        return anchored
        #endif
    }
}

#if OVERVIEW_MOTION_DEMO
extension EnvironmentValues {
    @Entry var measureOverviewDemoControls: Bool = false
}

private struct DemoTagLocation: ViewModifier {
    let id: String
    @Environment(\.measureOverviewDemoControls) private var measure
    func body(content: Content) -> some View {
        content.background {
            if measure { OverviewDemoTagAnchor(id: id).allowsHitTesting(false).accessibilityHidden(true) }
        }
    }
}

// SwiftUI anchor preferences end at the retained reading parent's NSHostingView.
// A local AppKit anchor gives the replay the mounted chip's actual window position.
struct OverviewDemoTagAnchor: NSViewRepresentable {
    final class Location: NSView {
        var tagID = ""
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    let id: String
    func makeNSView(context: Context) -> Location { Location() }
    func updateNSView(_ view: Location, context: Context) { view.tagID = id }
}
#endif
