import ChiefPluginUI
import SwiftUI

extension EnvironmentValues {
    @Entry var startupSkilletEntrance: NativeSkilletArrival?
}

struct StartupSkilletChrome: ViewModifier {
    @Environment(\.startupSkilletEntrance) private var entrance

    func body(content: Content) -> some View {
        content.mask {
            // Rails and the Dock draw glass shadows outside their layout seats.
            // Keep the chrome subtree resident when admission expires.
            Group {
                if let entrance { StartupChromeFade(start: entrance.admittedAt) }
                else { Color.white }
            }
            .padding(-64)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct StartupChromeFade: NSViewRepresentable {
    let start: TimeInterval

    final class Surface: NSView {
        let ink = CALayer()
        var start: TimeInterval?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            ink.backgroundColor = CGColor(gray: 1, alpha: 1)
            layer?.addSublayer(ink)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ink.frame = bounds
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }
    func updateNSView(_ view: Surface, context: Context) {
        guard view.start != start else { return }
        view.start = start
        view.ink.removeAnimation(forKey: "startup.chrome")
        let duration = NativeSkilletArrival.duration * 0.80
        guard CACurrentMediaTime() < start + duration else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration
        // With linear x control points the cubic y is exactly t²(3 − 2t).
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 1 / 3, 0, 2 / 3, 1)
        fade.beginTime = view.ink.convertTime(start, from: nil)
        view.ink.add(fade, forKey: "startup.chrome")
    }
}

private struct SkilletSeat: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

public struct NativeOverviewStatusEmptyState: View {
    let title: String
    private let recent: NativeOverviewRecentThreadList?
    private let recentInsets: EdgeInsets
    private let recentInteractive: Bool
    static let markHeight: CGFloat = 182
    @Environment(\.startupSkilletEntrance) private var entrance
    private let palette = NativePalette.overview

    public init(title: String) {
        self.init(title: title, recent: nil, recentInsets: EdgeInsets(), recentInteractive: true)
    }

    init(title: String, recent: NativeOverviewRecentThreadList?, recentInsets: EdgeInsets, recentInteractive: Bool) {
        self.title = title
        self.recent = recent
        self.recentInsets = recentInsets
        self.recentInteractive = recentInteractive
    }

    public var body: some View {
        GeometryReader { viewport in
            let width = min(NativeOverviewRecentThreadList.idealWidth,
                            viewport.size.width - recentInsets.leading - recentInsets.trailing)
            let height = viewport.size.height - recentInsets.top - recentInsets.bottom
            let availableRows = max(0, Int((height - Self.markHeight - NativeOverviewRecentThreadList.verticalChrome)
                                            / NativeOverviewRecentThreadList.rowHeight))
            if let recent, !recent.threads.isEmpty, width >= NativeOverviewRecentThreadList.minimumWidth, availableRows > 0 {
                VStack(spacing: 0) {
                    mark.frame(height: Self.markHeight)
                    NativeOverviewRecentThreadList(title: recent.title,
                        threads: Array(recent.threads.prefix(availableRows)), open: recent.open)
                        .frame(width: width)
                        .modifier(StartupSkilletChrome())
                        .nativeCanvasNavigationRegion()
                        .disabled(!recentInteractive)
                        .allowsHitTesting(recentInteractive)
                        .accessibilityHidden(!recentInteractive)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, recentInsets.top)
                .padding(.bottom, recentInsets.bottom)
            } else { mark }
        }
        .backgroundPreferenceValue(SkilletSeat.self) { seat in
            GeometryReader { viewport in
                if let seat {
                    NativeSkilletArtwork(presentation: .empty(seat: viewport[seat], arrival: entrance))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
    }

    private var mark: some View {
        VStack(spacing: 8) {
            // The 160 transparent pixels on the left center the bowl within the 784 × 272 seat.
            Color.clear.aspectRatio(784.0 / 272.0, contentMode: .fit)
                .anchorPreference(key: SkilletSeat.self, value: .bounds) { $0 }
                .frame(maxWidth: 245, maxHeight: 85)
                .padding(.top, 31.25)
            if let entrance {
                statusTitle.hidden().overlay {
                    SkilletTitleFade(start: entrance.admittedAt,
                        content: statusTitle.padding(.horizontal, 8).padding(.vertical, 3))
                        .padding(.horizontal, -8).padding(.vertical, -3)
                }
            } else { statusTitle }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityIdentifier("overview.status.empty")
        .allowsHitTesting(false)
    }

    private var statusTitle: some View {
        Text(title)
            .font(NativeTypography.inter(size: 15, weight: 650))
            .foregroundStyle(palette.ink.swiftUI)
            .background {
                Capsule().fill(palette.surface.swiftUI).padding(.horizontal, -8).padding(.vertical, -3)
            }
    }
}

/// Keep SwiftUI's localized title, capsule, metrics and environment. Its admitted
/// opacity follows the same absolute clock as the sleeping artwork.
private struct SkilletTitleFade<Content: View>: NSViewRepresentable {
    let start: TimeInterval
    let content: Content
    func makeNSView(context: Context) -> TitleSeat { TitleSeat(frame: .zero) }
    func updateNSView(_ view: TitleSeat, context: Context) {
        view.host.rootView = AnyView(content.environment(\.self, context.environment))
        guard view.start != start, let layer = view.host.layer else { return }
        view.start = start
        guard CACurrentMediaTime() < start + NativeSkilletArrival.duration else { return }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0, 1, 1]
        fade.keyTimes = [0, 0.45, 0.95, 1]
        let linear = CAMediaTimingFunction(name: .linear)
        fade.timingFunctions = [linear, CAMediaTimingFunction(controlPoints: 1 / 3, 0, 2 / 3, 1), linear]
        fade.duration = NativeSkilletArrival.duration
        fade.beginTime = layer.convertTime(start, from: nil)
        layer.add(fade, forKey: "skilletTitle")
    }

    final class TitleSeat: NSView {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        var start: TimeInterval?
        override init(frame: NSRect) {
            super.init(frame: frame)
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.wantsLayer = true
            addSubview(host)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() { super.layout(); host.frame = bounds }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
