import ChiefCore
import ChiefPluginUI
import SwiftUI

public enum NativeOverviewTagKind: String, Codable, Sendable { case directory, semantic }

public struct NativeOverviewFilter: Identifiable, Equatable, Sendable {
    public var tag: String
    public var displayTag: String
    public var emoji: String?
    public var scope: String
    public var count: Int
    public var hasActiveTasks: Bool
    public var unreadCount = 0
    public var aliases: [String]
    public var isDirectory: Bool
    public var selectionKey: String
    /// Real directories own the semantic tags shown in their left rail.
    public var children: [NativeOverviewFilter]
    var semanticEmoji: String { emoji.flatMap { $0.isEmpty ? nil : $0 } ?? "🏷️" }
    // Membership changes counts and selectionKey, not the identity of this control.
    public var id: String { "\(isDirectory ? "directory" : "semantic"):\(scope):\(Self.key(tag))" }
    var selection: NativeOverviewTagSelection {
        .init(tag: tag, kind: isDirectory ? .directory : .semantic, scope: scope)
    }

    public init(tag: String, displayTag: String? = nil, emoji: String? = nil, scope: String = "", count: Int, aliases: [String] = [],
                isDirectory: Bool = false, selectionKey: String = "", children: [NativeOverviewFilter] = [], hasActiveTasks: Bool = false) {
        self.tag = tag; self.displayTag = displayTag ?? tag; self.emoji = emoji
        self.scope = scope; self.count = count; self.aliases = aliases
        self.isDirectory = isDirectory; self.selectionKey = selectionKey; self.children = children
        self.hasActiveTasks = hasActiveTasks
    }

    public func matches(_ selectedTag: String, kind: NativeOverviewTagKind? = nil, scope: String? = nil) -> Bool {
        if let kind, isDirectory != (kind == .directory) { return false }
        if let scope, !scope.isEmpty, self.scope != scope { return false }
        let selected = Self.key(selectedTag)
        return Self.key(tag) == selected || aliases.contains { Self.key($0) == selected }
    }

    private static func key(_ text: String) -> String {
        NativeOverviewSelection.key(text)
    }
}

/// Floating Liquid Glass controls. The host owns collection filtering.
public struct NativeOverviewChrome: View {
    private let viewportHeight: CGFloat?
    public var filters: [NativeOverviewFilter]
    public var selectedTag: String
    public var selectedScope: String
    public var selectedKind: NativeOverviewTagKind?
    public var onTagChange: (NativeOverviewFilter?) -> Void
    public var onSettings: (() -> Void)?
    /// Bounds use logical points from the top-left of the zoomable client viewport.
    public var onSettingsWithOrigin: ((CGRect) -> Void)?
    public var onSettingsFrameChange: ((CGRect?) -> Void)?
    public var onRestart: (() -> Void)?
    public var interactions: NativeOverviewChromeInteractions?
    public var strings: NativeOverviewChromeStrings
    @Namespace private var tagGlass
    @Namespace private var actionGlass
    @State private var presentedFilters: [NativeOverviewFilter]
    @State private var hasPresentedFilters: Bool
    @State private var settingsAnchor = OverviewSettingsAnchor()
    @State private var measuredTagsWidth: CGFloat = 0
    @State private var interactionOwner = UUID()

    public init(filters: [NativeOverviewFilter], viewportHeight: CGFloat? = nil, selectedTag: String = "", selectedScope: String = "", selectedKind: NativeOverviewTagKind? = nil,
                strings: NativeOverviewChromeStrings = .init(),
                onTagChange: @escaping (NativeOverviewFilter?) -> Void,
                onSettings: (() -> Void)? = nil, onRestart: (() -> Void)? = nil,
                onSettingsWithOrigin: ((CGRect) -> Void)? = nil,
                onSettingsFrameChange: ((CGRect?) -> Void)? = nil,
                interactions: NativeOverviewChromeInteractions? = nil) {
        self.viewportHeight = viewportHeight
        self.filters = filters; self.selectedTag = selectedTag; self.selectedScope = selectedScope; self.selectedKind = selectedKind
        _presentedFilters = State(initialValue: filters)
        _hasPresentedFilters = State(initialValue: !filters.isEmpty)
        self.strings = strings; self.onTagChange = onTagChange
        self.onSettings = onSettings; self.onRestart = onRestart
        self.interactions = interactions
        self.onSettingsWithOrigin = onSettingsWithOrigin; self.onSettingsFrameChange = onSettingsFrameChange
    }

    public static func headerBottom(in size: CGSize, hasFilters: Bool) -> CGFloat {
        OverviewTagMetrics.headerBottom(in: size, hasFilters: hasFilters)
    }

    public var body: some View {
        let showsFilters = !presentedFilters.isEmpty
        let stackedFilterTop = OverviewTagMetrics.stackedFilterTop(viewportHeight: viewportHeight ?? .infinity)
        GeometryReader { geometry in
            let stacked = OverviewTagMetrics.stacksFilters(in: geometry.size.width)
            let inset: CGFloat = stacked ? 14 : 18
            let sideSeat = max(actionWidth + inset, NativeWindowNavigationGeometry.closedWidth) + 16
            let maximumFilterWidth = max(0, geometry.size.width - 2 * (stacked ? inset : sideSeat))
            ZStack(alignment: .top) {
                HStack {
                    Spacer(minLength: 0)
                    actions
                }
                .padding(.horizontal, inset)
                .padding(.top, stacked ? OverviewTagMetrics.compactActionTop : OverviewTagMetrics.singleRowTop)
                // Retain the scroll/container identities while the last tag leaves.
                filtersBar(maximumWidth: maximumFilterWidth)
                    .frame(width: min(naturalFilterWidth, maximumFilterWidth), height: OverviewTagMetrics.barHeight)
                    .padding(.top, stacked ? stackedFilterTop : OverviewTagMetrics.singleRowTop)
                    .opacity(showsFilters ? 1 : 0)
                    .allowsHitTesting(showsFilters)
                    .disabled(!showsFilters)
                    .accessibilityHidden(!showsFilters)
            }
        }
        .frame(height: stackedFilterTop + OverviewTagMetrics.chipHeight)
        .onDisappear { interactions?.removeChrome(owner: interactionOwner) }
        .onChange(of: filters) { _, updated in presentFilters(updated, animated: hasPresentedFilters) }
        .onAppear {
            interactions?.installChrome(owner: interactionOwner)
            presentFilters(filters, animated: false)
        }
    }

    private var actionWidth: CGFloat {
        let count = (onRestart != nil ? 1 : 0)
            + (onSettings != nil || onSettingsWithOrigin != nil ? 1 : 0)
        return CGFloat(count) * OverviewTagMetrics.actionDiameter + CGFloat(max(0, count - 1)) * OverviewTagMetrics.spacing
    }

    private var actions: some View {
        // Match the layout gap so surfaces morph together during transitions
        // while retaining separate outlines at rest.
        GlassEffectContainer(spacing: OverviewTagMetrics.spacing) {
            HStack(spacing: OverviewTagMetrics.spacing) {
                if let onRestart { iconButton("RotateCcw", title: strings.restart, action: onRestart) }
                if onSettings != nil || onSettingsWithOrigin != nil {
                    iconButton("Settings", title: strings.settings,
                               settingsAnchor: settingsAnchor, onSettingsFrameChange: onSettingsFrameChange) {
                        if let rect = settingsAnchor.frame, let onSettingsWithOrigin { onSettingsWithOrigin(rect) }
                        else { onSettings?() }
                    }
                }
            }
            .frame(width: actionWidth, alignment: .trailing)
        }
        .modifier(OverviewToolbarEntry())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(strings.actions)
    }

    private func filtersBar(maximumWidth: CGFloat) -> some View {
        filterButtons(maximumWidth: maximumWidth)
            .overlayPreferenceValue(OverviewTagBounds.self) { anchors in
                GeometryReader { reader in
                    if let scroll = anchors["__scroll__"] {
                        let viewport = reader[scroll]
                        unreadBadges(presentedFilters, anchors: anchors, reader: reader, viewport: viewport)
                        ForEach(presentedFilters) { filter in
                            if let anchor = anchors[filter.id], reader[anchor].intersects(viewport) {
                                Color.clear.frame(width: 0, height: 0)
                                    .modifier(NativeOverviewButtonRegistration(registry: interactions,
                                        group: filter.isDirectory ? .directory : .semantic, id: filter.id,
                                        action: { onTagChange(filter) }))
                            }
                        }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .modifier(OverviewToolbarEntry())
            .accessibilityElement(children: .contain)
            .accessibilityLabel(strings.filter)
    }

    // Place unread counts above the glass and keep them inside the horizontal viewport.
    private func unreadBadges(_ filters: [NativeOverviewFilter], anchors: [String: Anchor<CGRect>],
                              reader: GeometryProxy, viewport: CGRect) -> some View {
        let clip = viewport.insetBy(dx: 0, dy: -4 * OverviewTagMetrics.tagScale)
        return ZStack(alignment: .topLeading) {
            ForEach(filters) { filter in
                let count = filter.unreadCount
                let chip = anchors[filter.id].map { reader[$0] } ?? .zero
                let visible = count > 0 && !chip.isEmpty
                ZStack {
                    if visible {
                        OverviewTagUnreadBadge(count: count)
                            .transition(.asymmetric(insertion: .scale(scale: 0.85).combined(with: .opacity),
                                                    removal: .identity))
                    }
                }
                .animation(visible ? tagEntryAnimation : nil, value: visible)
                .frame(width: chip.width, height: chip.height, alignment: .topTrailing)
                .position(x: chip.midX - clip.minX, y: chip.midY - clip.minY)
            }
        }
        .frame(width: clip.width, height: clip.height, alignment: .topLeading)
        .clipped()
        .position(x: clip.midX, y: clip.midY)
    }

    private func isActive(_ filter: NativeOverviewFilter) -> Bool {
        (filter.isDirectory && selectedKind == .semantic && !selectedTag.isEmpty && selectedScope == filter.scope)
            || (!selectedTag.isEmpty && filter.matches(selectedTag, kind: selectedKind, scope: selectedScope))
    }

    private var tagEntryAnimation: Animation? { .smooth(duration: 0.22, extraBounce: 0) }

    private func filterButtons(maximumWidth: CGFloat) -> some View {
        OverviewHorizontalScroll(interactions: interactions, owner: interactionOwner, ids: presentedFilters.map(\.id),
                                 selectedID: presentedFilters.first(where: isActive)?.id,
                                 overflows: naturalFilterWidth > maximumWidth) {
            GlassEffectContainer(spacing: OverviewTagMetrics.spacing) {
                scrollingTagButtons(maximumButtonWidth: max(0, maximumWidth - OverviewTagMetrics.barInset * 2))
            }
        }
        .frame(height: OverviewTagMetrics.chipHeight)
        .overviewTagAnchor("__scroll__")
        .modifier(OverviewChromeHitRegion())
        .padding(.horizontal, OverviewTagMetrics.barInset)
    }

    private func scrollingTagButtons(maximumButtonWidth: CGFloat) -> some View {
        HStack(spacing: OverviewTagMetrics.directorySpacing) {
            ForEach(presentedFilters) { filter in
                let active = isActive(filter)
                let activitySuffix = filter.hasActiveTasks ? " · \(strings.containsActiveTasks)" : ""
                let emoji = filter.isDirectory ? nil : filter.semanticEmoji
                let select = { onTagChange(filter) }
                Button(action: select) {
                    HStack(spacing: OverviewTagMetrics.chipContentSpacing) {
                        OverviewTagPrefix(emoji: emoji, hasActiveTasks: filter.hasActiveTasks)
                            .background {
                                if filter.hasActiveTasks { OverviewTagActivityIndicator(diameter: 26 * OverviewTagMetrics.tagScale) }
                            }
                        OverviewTagTitle(title: filter.isDirectory ? filter.displayTag : filter.tag)
                    }
                    .padding(.horizontal, OverviewTagMetrics.chipLabelInset)
                    .frame(height: OverviewTagMetrics.chipHeight)
                    .frame(maxWidth: maximumButtonWidth)
                }
                .buttonStyle(OverviewTagButtonStyle(glass: .regular, selected: active, emoji: emoji))
                .glassEffectID(filter.id, in: tagGlass)
                .glassEffectTransition(.matchedGeometry)
                .overlay {
                    OverviewTagPointerPress(onClick: select)
                        .accessibilityHidden(true)
                }
                .overviewTagAnchor(filter.id)
                .accessibilityIdentifier(filter.id)
                .accessibilityLabel(Text(filter.displayTag))
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityValue(Text("\(filter.displayTag) · \(filter.count)\(activitySuffix)\(strings.unreadSuffix(filter.unreadCount))"))
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            // The scroll viewport is sized from this measurement in a later
            // update; carry the resize animation across that layout boundary.
            withAnimation(measuredTagsWidth == 0 ? nil : .easeInOut(duration: 0.28)) {
                measuredTagsWidth = width
            }
        }
    }

    private var naturalFilterWidth: CGFloat {
        if presentedFilters.isEmpty { return 0 }
        return measuredTagsWidth > 0
            ? measuredTagsWidth + OverviewTagMetrics.barInset * 2 : 10000
    }

    private func iconButton(_ name: String, title: String,
                            settingsAnchor: OverviewSettingsAnchor? = nil,
                            onSettingsFrameChange: ((CGRect?) -> Void)? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            NativeIcon(name: name, size: 15)
                .frame(width: OverviewTagMetrics.iconButtonSize, height: OverviewTagMetrics.iconButtonSize)
                .frame(width: OverviewTagMetrics.actionDiameter, height: OverviewTagMetrics.actionDiameter)
        }
        .buttonStyle(OverviewChromeIconStyle(settingsAnchor: settingsAnchor,
                                            onSettingsFrameChange: onSettingsFrameChange))
        .modifier(OverviewChromeHitRegion())
        .glassEffectID(name, in: actionGlass)
        .glassEffectTransition(.matchedGeometry)
        .help(title).accessibilityLabel(title)
    }

    private func presentFilters(_ updated: [NativeOverviewFilter], animated: Bool) {
        // A local presentation transaction keeps card/camera/settings updates out
        // of this animation. Initial hydration is immediate.
        var transaction = Transaction(animation: animated ? .smooth(duration: 0.48, extraBounce: 0) : nil)
        transaction.disablesAnimations = !animated
        withTransaction(transaction) {
            presentedFilters = updated
            if !updated.isEmpty && !hasPresentedFilters { hasPresentedFilters = true }
        }
    }
}

struct OverviewTagUnreadBadge: View {
    let count: Int
    static let rise = 3.5 * OverviewTagMetrics.tagScale
    private let scale = OverviewTagMetrics.tagScale

    var body: some View {
        Text(verbatim: String(count))
            .font(.system(size: 10 * scale, weight: .bold, design: .rounded)).monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 4 * scale).frame(minWidth: 16 * scale, minHeight: 15 * scale)
            .background(Color(nsColor: .systemRed), in: Capsule())
            .fixedSize()
            .padding(.trailing, 5 * scale).offset(y: -Self.rise)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct OverviewTagTitle: View {
    let title: String
    var body: some View {
        Text(title)
            .font(NativeTypography.inter(size: OverviewTagMetrics.chipFont, weight: 620))
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

struct OverviewTagPrefix: View {
    var emoji: String?
    var hasActiveTasks = false
    var body: some View {
        Group {
            if let emoji, !emoji.isEmpty {
                Text(emoji).font(.system(size: OverviewTagMetrics.folderIcon))
            } else {
                NativeIcon(name: "Folder", size: OverviewTagMetrics.folderIcon).opacity(0.72)
            }
        }
        .task(id: emoji) {
            if let emoji, !emoji.isEmpty {
                DevDiagnostics.emojiUsage(surface: "tag_top", branch: "displayed", emoji: emoji, active: hasActiveTasks)
            }
        }
        .fixedSize()
        .frame(minWidth: OverviewTagMetrics.folderIcon)
        .accessibilityHidden(true)
    }
}

public struct NativeOverviewChromeStrings: Sendable {
    public var settings = "设置"
    public var restart = "重启开发应用"
    public var actions = "俯瞰视图操作"
    public var filter = "按标签筛选"
    public var runningOnly = "运行中"
    public var unreadOnly = "未读"
    public var allStatuses = "全部状态"
    public var completedOnly = "已完成"
    public var statusFilter = "按状态筛选"
    public var containsActiveTasks = "包含活跃任务"
    public var unread = "条未读"
    var clearUnread = "将标签内全部标为已读"
    func unreadSuffix(_ count: Int) -> String {
        count > 0 ? " · \(count) \(unread)" : ""
    }
    public init() {}
    public init(locale: DesktopLocale) {
        self.init()
        if locale == .english {
            self.settings = "Settings"; self.restart = "Restart development app"; self.actions = "Overview actions"
            self.runningOnly = "Running"
            self.unreadOnly = "Unread"
            self.allStatuses = "All statuses"
            self.completedOnly = "Completed"
            self.statusFilter = "Filter by status"
            self.filter = "Filter by tag"
            self.containsActiveTasks = "Contains active tasks"
            self.unread = "unread"
            self.clearUnread = "Mark all in tag as read"
        }
    }
}

/// Noninteractive empty-state guidance for the current Overview filter.
public struct NativeOverviewEmptyState: View {
    public var title: String
    public var detail: String
    public init(title: String = "还没有会话", detail: String = "切换视图或标签筛选以查看其他 Thread。") {
        self.title = title; self.detail = detail
    }
    public var body: some View {
        VStack(spacing: 5) {
            Text(title).font(NativeTypography.inter(size: 14, weight: 590))
            Text(detail).font(NativeTypography.inter(size: 12))
        }
        .foregroundStyle(NativePalette.overview.ink.swiftUI)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(NativePalette.overview.surface.swiftUI, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

public struct NativeOverviewAttentionIndicator: View {
    public var text: String
    public init(text: String) { self.text = text }
    public var body: some View {
        HStack(spacing: 6) {
            NativeIcon(name: "CircleAlert", size: 13)
            Text(text).font(NativeTypography.inter(size: 12, weight: 620))
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .foregroundStyle(NativePalette.overview.ink.swiftUI)
        .background(NativePalette.overview.surfaceSoft.swiftUI, in: Capsule())
        .overlay(Capsule().stroke(NativePalette.overview.line.swiftUI, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 13, y: 10)
        .allowsHitTesting(false)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

enum OverviewTagMetrics {
    static let iconButtonSize: CGFloat = 30
    static let barInset = 6 * tagScale
    static let labelInset: CGFloat = 12
    static let spacing: CGFloat = 4
    // Keep regular glass shadows and surfaces apart when the directory chips are at rest.
    static let directorySpacing = 8 * tagScale
    static let tagScale: CGFloat = 1.1
    static let railDiameter = chipHeight
    static let railMaximumWidth = 172 * tagScale
    static let railHoverInset: CGFloat = 12
    static let railSpacing = 10 * tagScale
    static let chipScale: CGFloat = 1.125 * 1.1 * tagScale
    static let chipFont = 10.5 * chipScale
    static let folderIcon = 11 * chipScale
    static let chipContentSpacing = 6 * chipScale
    static let chipLabelInset = labelInset * chipScale
    static let chipHeight = NativeWindowNavigationGeometry.height * tagScale
    /// Window controls and circular actions retain their native height.
    static let actionDiameter = NativeWindowNavigationGeometry.height
    static let barHeight = chipHeight
    static let singleRowTop: CGFloat = 16
    static let compactActionTop: CGFloat = 10
    private static let preferredStackedFilterTop: CGFloat = 76
    private static let headerClearance: CGFloat = 2
    private static let minimumCanvasStrip: CGFloat = 8

    /// Keep the preferred filter position when there is room for both rows and canvas input.
    static func stackedFilterTop(viewportHeight: CGFloat) -> CGFloat {
        let latestTop = viewportHeight - chipHeight - headerClearance - minimumCanvasStrip
        return max(compactActionTop + actionDiameter, min(preferredStackedFilterTop, latestTop))
    }
    static func stacksFilters(in width: CGFloat) -> Bool {
        width <= CGFloat(NativeOverviewCameraGeometry.compactViewportWidth)
    }

    static func headerBottom(in size: CGSize, hasFilters: Bool) -> CGFloat {
        guard hasFilters, stacksFilters(in: size.width) else { return singleRowTop + chipHeight + headerClearance }
        return stackedFilterTop(viewportHeight: size.height) + chipHeight + headerClearance
    }
    /// Persistent header extents reported by the workspace visibility probe.
    static let wideToolbarClearance = 18 + chipHeight
    static let narrowToolbarClearance = preferredStackedFilterTop + chipHeight + headerClearance
}

struct OverviewTagButtonStyle: ButtonStyle {
    let glass: Glass
    let selected: Bool
    var emoji: String?
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(OverviewTagGlass(glass: glass, selected: selected, emoji: emoji))
    }
}

struct OverviewTagGlass: ViewModifier {
    let glass: Glass
    let selected: Bool
    let emoji: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let tint = selected ? NativeEmojiTint.glassTint(for: emoji, contrast: contrast,
            reduceTransparency: reduceTransparency) : nil
        return content
            .foregroundStyle(.primary)
            .background {
                if reduceTransparency {
                    Capsule().fill(NativeEmojiTint.opaqueFace(for: scheme))
                }
            }
            .contentShape(Capsule())
            .glassEffect(glass.tint(tint).interactive(), in: Capsule())
    }
}

/// Settings and restart keep a frosted face beneath their interactive glass.
private struct OverviewActionGlassSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        content
            .foregroundStyle(scheme == .dark ? .white : NativePalette.overview.ink.swiftUI)
            .background {
                if reduceTransparency {
                    shape.fill(Color(white: scheme == .dark ? 0.16 : 0.94))
                } else {
                    shape.fill(.thinMaterial)
                }
            }
            .contentShape(shape)
            .glassEffect(.clear.interactive(), in: shape)
    }
}

private struct OverviewChromeIconStyle: ButtonStyle {
    var settingsAnchor: OverviewSettingsAnchor?
    var onSettingsFrameChange: ((CGRect?) -> Void)?
    func makeBody(configuration: Configuration) -> some View {
        OverviewChromeIconBody(configuration: configuration,
                               settingsAnchor: settingsAnchor, onSettingsFrameChange: onSettingsFrameChange)
    }
}

private struct OverviewChromeIconBody: View {
    let configuration: ButtonStyleConfiguration
    var settingsAnchor: OverviewSettingsAnchor?
    var onSettingsFrameChange: ((CGRect?) -> Void)?
    var body: some View {
        configuration.label.modifier(OverviewActionGlassSurface(shape: Capsule()))
            .background {
                if let settingsAnchor {
                    OverviewSettingsFrameReader(anchor: settingsAnchor, onChange: onSettingsFrameChange)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.18), value: configuration.isPressed)
    }
}

/// The top-level bar retains its scroll identity through filter revisions.
private struct OverviewHorizontalScroll<Content: View>: View {
    let interactions: NativeOverviewChromeInteractions?
    let owner: UUID
    let ids: [String]
    let selectedID: String?
    let overflows: Bool
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollViewReader { proxy in
            NativeScrollView(.horizontal) {
                content()
            }
            .scrollIndicators(.never)
            .scrollClipDisabled()
            // At rest the glass can cast its shadow beyond all four edges.
            .clipShape(OverviewDirectoryViewport(overflows: overflows))
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: ids.isEmpty, initial: true) { _, empty in
                if !empty, overflows, let selectedID { proxy.scrollTo(selectedID) }
            }
            .onChange(of: selectedID) { _, id in
                if overflows, let id { proxy.scrollTo(id) }
            }
            .modifier(NativeOverviewFilterScrollRegistration(registry: interactions, root: owner, ids: ids, enabled: !ids.isEmpty,
                scroll: { id in proxy.scrollTo(id, anchor: .center) }))
        }
    }
}

private struct OverviewDirectoryViewport: Shape {
    let overflows: Bool

    func path(in rect: CGRect) -> Path {
        let bleed = OverviewTagMetrics.chipHeight
        return Path(rect.insetBy(dx: overflows ? 0 : -bleed, dy: -bleed))
    }
}

@MainActor private final class OverviewSettingsAnchor {
    var frame: CGRect?
}

private struct OverviewSettingsFrameReader: View {
    let anchor: OverviewSettingsAnchor
    var onChange: ((CGRect?) -> Void)?
    var body: some View {
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("workspace")) } action: { frame in
                anchor.frame = frame
                onChange?(frame)
            }
            .onDisappear { anchor.frame = nil; onChange?(nil) }
            .allowsHitTesting(false)
    }
}

private struct OverviewToolbarEntry: ViewModifier {
    @State private var entered = false
    func body(content: Content) -> some View {
        content.opacity(entered ? 1 : 0).offset(y: entered ? 0 : -6).scaleEffect(entered ? 1 : 0.98)
            .onAppear {
                withAnimation(.timingCurve(0.16, 1, 0.3, 1, duration: 0.32)) { entered = true }
            }
    }
}
