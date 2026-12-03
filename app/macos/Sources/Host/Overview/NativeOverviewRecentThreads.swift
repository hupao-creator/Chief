import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

struct NativeOverviewRecentThread: Identifiable {
    let id: JSONText
    let title: String
    let harness: AnyHarnessPlugin
    let date: Date
}

struct NativeOverviewRecentThreadList: View {
    static let idealWidth: CGFloat = 344
    static let minimumWidth: CGFloat = 222
    static let rowHeight: CGFloat = 32
    fileprivate static let horizontalInset: CGFloat = 12
    fileprivate static let rowEndInset: CGFloat = 4
    private static let headingHeight: CGFloat = 24
    static let verticalChrome = headingHeight + 2 * rowEndInset

    let title: String
    let threads: [NativeOverviewRecentThread]
    let open: (JSONText) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.threadCardUsesFlatMaterials) private var flatMaterials
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    private let shell = RoundedRectangle(cornerRadius: 16, style: .continuous)

    static func relativeTime(for date: Date, now: Date, locale: Locale) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed >= 0 && elapsed < 60 {
            return DesktopLocale(primaryLanguage: locale.identifier).text("刚刚", "Just now")
        }
        return Date.RelativeFormatStyle(presentation: .numeric, unitsStyle: .narrow, locale: locale).format(date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(NativeTypography.inter(size: 12, weight: 620))
                .foregroundStyle(NativePalette.overview.ink.swiftUI)
                .frame(height: Self.headingHeight, alignment: .bottomLeading)
                .padding(.horizontal, Self.horizontalInset)
                .accessibilityAddTraits(.isHeader)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let now = context.date
                VStack(spacing: 0) {
                    ForEach(threads) { thread in
                        NativeOverviewRecentThreadRow(title: thread.title, harness: thread.harness,
                            metadata: Self.relativeTime(for: thread.date, now: now, locale: locale),
                            first: thread.id == threads.first?.id,
                            last: thread.id == threads.last?.id) { open(thread.id) }
                    }
                }
            }
        }
        .clipShape(shell)
        .background {
            let surface = NativePalette.thread.surface.swiftUI
            if !flatMaterials && !reduceTransparency && contrast != .increased {
                Color.clear.nativeRegularCardGlass(in: shell, opaque: surface)
                    .allowsHitTesting(false)
            } else {
                shell.fill(surface)
                    .strokeBorder(.primary.opacity(0.16))
            }
        }
    }
}

struct NativeOverviewRecentThreadRow: View {
    let title: String
    let harness: AnyHarnessPlugin
    let metadata: String
    var first = false
    var last = false
    let open: () -> Void

    var body: some View {
        let name = harness.descriptor.displayName.string
        Button(action: open) {
            HStack(spacing: 8) {
                harness.logo(size: 17)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(title)
                    .font(NativeTypography.inter(size: 13, weight: 560))
                    .lineLimit(1)
                Spacer(minLength: 12)
                Text(metadata)
                    .font(NativeTypography.inter(size: 11, weight: 480))
                    .monospacedDigit()
            }
            .padding(.horizontal, NativeOverviewRecentThreadList.horizontalInset)
            .frame(minHeight: NativeOverviewRecentThreadList.rowHeight)
            // Include the end insets in the row's fill and hit area.
            .padding(.top, first ? NativeOverviewRecentThreadList.rowEndInset : 0)
            .padding(.bottom, last ? NativeOverviewRecentThreadList.rowEndInset : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(NativeOverviewRecentThreadButtonStyle(last: last))
        .help(name)
        .accessibilityLabel("\(title), \(name)")
        .accessibilityValue(metadata)
    }
}

private struct NativeOverviewRecentThreadButtonStyle: ButtonStyle {
    let last: Bool
    @Environment(\.isFocused) private var focused
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let palette = NativePalette.overview
        let focusShape = UnevenRoundedRectangle(
            topLeadingRadius: 7, bottomLeadingRadius: last ? 15 : 7,
            bottomTrailingRadius: last ? 15 : 7, topTrailingRadius: 7)
        return configuration.label
            .foregroundStyle(palette.ink.swiftUI)
            .background {
                if hovered || configuration.isPressed {
                    Color.primary.opacity(configuration.isPressed ? 0.17 : 0.10)
                }
            }
            .overlay {
                if focused {
                    focusShape
                        .strokeBorder(.primary.opacity(0.75), lineWidth: 2)
                        .padding(1)
                        .allowsHitTesting(false)
                }
            }
            .onHover { hovered = $0 }
    }
}
