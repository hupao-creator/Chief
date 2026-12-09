import ChiefCore
import ChiefPluginUI
import SwiftUI

extension EnvironmentValues {
    @Entry var overviewTagActivityVisible = true
}

enum OverviewTagActivityVisibility {
    /// Shared by the activity ring and the still-glyph loader so both honor the
    /// workspace and the scrolling axis they actually live in.
    static func isInViewport(_ geometry: GeometryProxy) -> Bool {
        let disk = CGRect(origin: .zero, size: geometry.size)
        let workspace = geometry.bounds(of: .named(OverviewTagActivityIndicator.Space.workspace)) ?? disk
        let horizontal = geometry.bounds(of: .scrollView(axis: .horizontal)) ?? disk
        let vertical = geometry.bounds(of: .scrollView(axis: .vertical)) ?? disk
        return !disk.intersection(workspace).intersection(horizontal).intersection(vertical).isEmpty
    }
}

/// A scrolling tag glyph starts its still lookup only while its own seat is
/// visible. A hot artwork cache still renders immediately; the gate only stops
/// new work and cancels the task when the seat leaves the viewport.
struct OverviewTagGlyph: View {
    private struct UsageState: Equatable {
        let emoji: String
        let visible: Bool
        let active: Bool
    }

    let emoji: String
    let size: CGFloat
    let surface: StaticString
    let usageID: String
    let active: Bool
    @State private var inViewport = false
    @State private var registeredKey: NativeTagUsageCycles.Key?
    @Environment(\.overviewTagActivityVisible) private var activityVisible
    @Environment(\.nativeEmojiWindowVisibility) private var windowVisibility
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NotoEmojiGlyph(emoji: emoji, size: size)
            .environment(\.notoEmojiLoadingVisible, actualVisible)
            .background {
                Color.clear
                    .onGeometryChange(for: Bool.self) { geometry in
                        OverviewTagActivityVisibility.isInViewport(geometry)
                    } action: { inViewport = $0 }
            }
            .onChange(of: UsageState(emoji: emoji, visible: actualVisible, active: active), initial: true) { _, _ in
                synchronizeUsage()
            }
            .onDisappear { releaseUsage() }
    }

    private var actualVisible: Bool {
        activityVisible && (windowVisibility?.visible ?? true) && inViewport && scenePhase != .background
    }

    private func synchronizeUsage() {
        let next = actualVisible && (windowVisibility?.visibleNow ?? true)
            ? NativeTagUsageCycles.Key(surface: String(describing: surface), id: usageID,
                                       emoji: emoji, active: active)
            : nil
        guard next != registeredKey else { return }
        if let registeredKey { NativeTagUsageCycles.shared.end(registeredKey) }
        registeredKey = next
        guard let next, NativeTagUsageCycles.shared.begin(next) else { return }
        DevDiagnostics.emojiUsage(surface: surface, branch: "displayed", emoji: emoji, active: active)
    }

    private func releaseUsage() {
        if let registeredKey { NativeTagUsageCycles.shared.end(registeredKey) }
        registeredKey = nil
    }
}

struct OverviewTagActivityIndicator: View {
    enum Space { case workspace }
    let diameter: CGFloat
    @State private var inViewport = false
    @Environment(\.overviewTagActivityVisible) private var visible

    var body: some View {
        Color.clear
            .frame(width: diameter, height: diameter)
            .onGeometryChange(for: Bool.self) { geometry in
                OverviewTagActivityVisibility.isInViewport(geometry)
            } action: { inViewport = $0 }
            .overlay {
                if visible && inViewport { NativeTagActivityPerforations() }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
