import SwiftUI

/// A loading state for an entire workspace, sheet or reader viewport.
public struct NativeSurfaceLoading: View {
    @Environment(\.locale) private var locale
    private let caption: String?
    private var startedAt: TimeInterval?

    public init(_ caption: String? = nil) { self.caption = caption }

    package init(startedAt: TimeInterval) {
        self.caption = nil
        self.startedAt = startedAt
    }

    public var body: some View {
        VStack(spacing: 6) {
            NativeLoadingMark(startedAt: startedAt)
            if let caption {
                Text(caption).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption ?? (locale.language.languageCode?.identifier == "zh" ? "正在加载…" : "Loading…"))
    }
}

struct NativeLoadingMark: View {
    var startedAt: TimeInterval?
    @State private var mountedAt = CACurrentMediaTime()

    var body: some View {
        NativeSkilletArtwork(presentation: .loading(since: startedAt ?? mountedAt, workspace: startedAt != nil))
        .aspectRatio(250.0 / 152.0, contentMode: .fit)
        .frame(maxWidth: 250, maxHeight: 152)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
