import ChiefPluginUI
import SwiftUI

public enum NativeOverviewRailChoice: Identifiable, Equatable {
    case tag(NativeOverviewFilter)
    case status(NativeOverviewStatusFilter)

    public var id: String {
        switch self {
        case .tag(let filter): filter.id
        case .status(let status): status.rawValue
        }
    }
}

struct NativeOverviewTagRail: View {
    let choices: [NativeOverviewRailChoice]
    let selectedID: String?
    let maximumWidth: CGFloat
    let strings: NativeOverviewChromeStrings
    let onSelect: (NativeOverviewRailChoice) -> Void
    let onClearUnread: (String) -> Void
    var interactions: NativeOverviewChromeInteractions?
    @State private var scrolls = false

    var body: some View {
        let height = CGFloat(choices.count) * OverviewTagMetrics.railDiameter
            + CGFloat(max(0, choices.count - 1)) * OverviewTagMetrics.railSpacing
        // Keep the same controls mounted while resize clips or exposes rows.
        ScrollView(.vertical) {
            buttons.padding(.vertical, scrolls ? 4 : 0)
        }
        .scrollDisabled(!scrolls)
        .scrollIndicators(scrolls ? .automatic : .hidden)
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxHeight: height)
        .onGeometryChange(for: Bool.self) { $0.size.height < height } action: { scrolls = $0 }
        .background { if scrolls { Color.clear.modifier(OverviewChromeHitRegion()) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(choices.contains { if case .tag = $0 { true } else { false } } ? strings.filter : strings.statusFilter)
        .accessibilityHidden(choices.isEmpty)
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: OverviewTagMetrics.railSpacing) {
            ForEach(choices) { choice in
                switch choice {
                case .tag(let filter):
                    let activity = filter.hasActiveTasks ? " · \(strings.containsActiveTasks)" : ""
                    button(choice, title: filter.tag, emoji: filter.semanticEmoji, group: .semantic,
                           label: filter.displayTag, value: "\(filter.count)\(activity)\(strings.unreadSuffix(filter.unreadCount))",
                           hasActiveTasks: filter.hasActiveTasks, unreadCount: filter.unreadCount,
                           onHold: { onClearUnread(filter.id) })
                case .status(let status):
                    let (title, emoji) = switch status {
                    case .running: (strings.runningOnly, "⏳")
                    case .unread: (strings.unreadOnly, "🔖")
                    case .all: (strings.allStatuses, "🗂️")
                    case .completed: (strings.completedOnly, "🏁")
                    }
                    button(choice, title: title, emoji: emoji, group: .status, label: title)
                }
            }
        }
    }

    private func button(_ choice: NativeOverviewRailChoice, title: String, emoji: String,
                        group: NativeOverviewControlGroup, label: String, value: String = "",
                        hasActiveTasks: Bool = false, unreadCount: Int = 0, onHold: (() -> Void)? = nil) -> some View {
        let select = { onSelect(choice) }
        return OverviewRailButton(id: choice.id, identifier: group == .status ? "overview-status-" + choice.id : choice.id,
            title: title, emoji: emoji, isStatusFilter: group == .status, label: label, value: value, clearUnread: strings.clearUnread,
            hasActiveTasks: hasActiveTasks, unreadCount: unreadCount, maximumWidth: maximumWidth,
            selected: choice.id == selectedID, action: select, onHold: onHold)
            .modifier(NativeOverviewButtonRegistration(registry: interactions, group: group, id: choice.id, action: select))
    }
}

private struct OverviewRailButton: View {
    let id: String
    let identifier: String
    let title: String
    let emoji: String
    let isStatusFilter: Bool
    let label: String
    let value: String
    let clearUnread: String
    let hasActiveTasks: Bool
    let unreadCount: Int
    let maximumWidth: CGFloat
    let selected: Bool
    let action: () -> Void
    let onHold: (() -> Void)?
    @State private var hovered = false
    @State private var reserveExpandedWidth = false
    @Environment(\.pixelLength) private var pixelLength

    var body: some View {
        let diameter = OverviewTagMetrics.railDiameter
        let font = NativeTypography.interPlatformFont(size: OverviewTagMetrics.chipFont, weight: 620)
        let titleWidth = (title as NSString).size(withAttributes: [.font: font]).width
        let fitted = min(maximumWidth, diameter + titleWidth + OverviewTagMetrics.labelInset * OverviewTagMetrics.tagScale)
        let width = max(diameter, (fitted / pixelLength).rounded() * pixelLength)
        let expanded = selected || hovered
        let badgeRise = unreadCount > 0 ? OverviewTagUnreadBadge.rise : 0
        ZStack(alignment: .leading) {
            OverviewRailSurface(title: title, emoji: emoji, selected: selected, unreadCount: unreadCount,
                fittedWidth: width, maximumWidth: maximumWidth, expanded: expanded, onHover: { hovered = $0 },
                onCollapsed: { reserveExpandedWidth = false }, onClick: action, onHold: onHold)
                .frame(width: width + 2 * OverviewTagMetrics.railHoverInset, height: diameter)
                .padding(.horizontal, -OverviewTagMetrics.railHoverInset)
                .accessibilityHidden(true)
            // The SwiftUI button keeps keyboard focus, VoiceOver and the viewport-aware activity glyph.
            // The native surface below owns pointer input at the moving capsule boundary.
            Button(action: action) {
                // The bundled still stays still; only the activity ring behind it moves.
                OverviewTagGlyph(emoji: emoji, size: 19 * OverviewTagMetrics.tagScale,
                                 surface: isStatusFilter ? "filter_left" : "tag_left",
                                 usageID: id, active: hasActiveTasks)
                    .fixedSize()
                    .background { if hasActiveTasks { OverviewTagActivityIndicator(diameter: 36 * OverviewTagMetrics.tagScale) } }
                    .frame(width: diameter, height: diameter)
                    .frame(width: expanded ? width : diameter, alignment: .leading)
                    .contentShape(Capsule())
            }
            .buttonStyle(OverviewRailGlyphStyle())
            .overviewTagAnchor(id)
            .padding(.top, badgeRise)
            .contentShape(.accessibility, Rectangle())
            .padding(.top, -badgeRise)
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text(value))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityActions {
                if unreadCount > 0, let onHold { Button(clearUnread, action: onHold) }
            }
            .allowsHitTesting(false)
        }
        .frame(width: expanded || reserveExpandedWidth ? width : diameter, alignment: .leading)
        .transaction { $0.animation = nil }
        .onChange(of: expanded, initial: true) { _, open in
            if open { reserveExpandedWidth = true }
        }
        .onDisappear {
            hovered = false
            reserveExpandedWidth = false
        }
    }
}

// The reading backdrop fades the whole rail. Closing keyboard and AX input
// must not apply a second disabled-state fade to the glyph.
private struct OverviewRailGlyphStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

// Canvas labels can lie over white even in Dark Mode. Keep the edge centered
// on monochrome ink so there is no displaced copy of the glyph.
struct OverviewCanvasLabelEdge: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder func body(content: Content) -> some View {
        if scheme == .dark {
            content.shadow(color: .black.opacity(0.9), radius: 0.75)
        } else {
            content
        }
    }
}

extension NativeOverviewChrome {
    static func railGeometry(viewportWidth: CGFloat, topSemantic: Bool) -> (inset: CGFloat, maximumWidth: CGFloat) {
        let inset = min(12, viewportWidth * 0.015)
        let width = topSemantic ? viewportWidth / 2 - inset : viewportWidth * 0.15 * OverviewTagMetrics.tagScale
        return (inset, min(OverviewTagMetrics.railMaximumWidth, width))
    }

    public static func rail(choices: [NativeOverviewRailChoice], selectedID: String?, viewportWidth: CGFloat,
                            topSemantic: Bool = false, strings: NativeOverviewChromeStrings,
                            onSelect: @escaping (NativeOverviewRailChoice) -> Void,
                            onClearUnread: @escaping (String) -> Void,
                            interactions: NativeOverviewChromeInteractions? = nil) -> some View {
        let geometry = railGeometry(viewportWidth: viewportWidth, topSemantic: topSemantic)
        return NativeOverviewTagRail(choices: choices, selectedID: selectedID,
            maximumWidth: geometry.maximumWidth, strings: strings,
            onSelect: onSelect, onClearUnread: onClearUnread, interactions: interactions)
            .padding(.leading, geometry.inset)
    }
}
