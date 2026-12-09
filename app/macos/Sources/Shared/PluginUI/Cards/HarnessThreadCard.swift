import ChiefCore
import QuartzCore
import SwiftUI

/// The plugin supplies all semantic contents; this view only places/render its cells.
public struct HarnessThreadCard: View {
    public let identity: ThreadCardIdentityView
    public let presentation: ThreadCardPresentation
    private let onRespond: ThreadCardInterventionHandler?
    private let onOpen: (() -> Void)?
    private let slots: [String: AnyView]
    private let interventionDetails: AnyView?
    private let interventionActionLabel: ((ThreadCardDecisionAction) -> String)?
    private let status: ThreadCardStatusProjection?
    private let completedAt: Double?
    private let emoji: String?
    private let providerStatus: AnyView?
    private let state: AnyView?
    private let harnessLogo: AnyView?
    @State private var hovered = false
    @State private var initialStructure: String
    @State private var hasHostedExtensions = false

    public init(identity: ThreadCardIdentityView, presentation: ThreadCardPresentation,
                onRespond: ThreadCardInterventionHandler? = nil, onOpen: (() -> Void)? = nil,
                slots: [String: AnyView] = [:],
                interventionDetails: AnyView? = nil,
                interventionActionLabel: ((ThreadCardDecisionAction) -> String)? = nil,
                status: ThreadCardStatusProjection? = nil, completedAt: Double? = nil, emoji: String? = nil,
                providerStatus: AnyView? = nil, state: AnyView? = nil, harnessLogo: AnyView? = nil,
                onInterventionResponse: ThreadCardInterventionHandler? = nil, onOpenThread: (() -> Void)? = nil) {
        _initialStructure = State(initialValue: presentation.key)
        self.identity = identity; self.presentation = presentation; self.onRespond = onInterventionResponse ?? onRespond
        self.onOpen = onOpenThread ?? onOpen; self.slots = slots
        self.interventionDetails = interventionDetails; self.interventionActionLabel = interventionActionLabel
        self.status = status; self.completedAt = completedAt; self.emoji = emoji; self.providerStatus = providerStatus; self.state = state
        self.harnessLogo = harnessLogo
    }

    public var body: some View {
        GeometryReader { geometry in
            let columns = max(1, presentation.size.cols)
            let rows = max(1, presentation.size.rows)
            let cell = CGSize(width: max(0, (geometry.size.width - CGFloat(columns - 1) * 16) / CGFloat(columns)),
                              height: max(0, (geometry.size.height - CGFloat(rows - 1) * 16) / CGFloat(rows)))
            ZStack(alignment: .topLeading) {
                let expanded = presentation.composition.identitySize.rows > 1
                let expandedStandard: Bool = if case .standard = presentation.composition { expanded } else { false }
                ThreadCardIdentity(identity: identity, projection: presentation.projection.identity,
                                   expanded: expanded, expandedStandard: expandedStandard,
                                   status: status, completedAt: completedAt, emoji: emoji, providerStatus: providerStatus, state: state,
                                   harnessLogo: harnessLogo, hovered: hovered)
                    .frame(width: span(presentation.composition.identitySize.cols, cell.width),
                           height: span(presentation.composition.identitySize.rows, cell.height), alignment: .topLeading)
                switch presentation.composition {
                case .slots(_, _, let cells, _):
                    ForEach(cells) { slot in
                        slots[slot.id]
                            .frame(width: span(slot.size.cols, cell.width), height: span(slot.size.rows, cell.height), alignment: .topLeading)
                            .offset(x: CGFloat(slot.col) * (cell.width + 16), y: CGFloat(slot.row) * (cell.height + 16))
                    }
                case .standard(_, _, let placements, _):
                    if !placements.isEmpty || hasHostedExtensions {
                        ThreadCardExtensionPlanes(initialStructure: initialStructure, structure: presentation.key, cells: placements.compactMap { placement in
                            guard let item = extensionProjection(placement.kind) else { return nil }
                            let frame = CGRect(x: CGFloat(placement.col) * (cell.width + 16),
                                               y: CGFloat(placement.row) * (cell.height + 16),
                                               width: span(placement.selectedSize.cols, cell.width),
                                               height: span(placement.selectedSize.rows, cell.height))
                            let content = extensionContent(item, placement: placement)
                                .padding(.horizontal, 18).padding(.vertical, 16)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .clipped()
                            return .init(kind: placement.kind, frame: frame,
                                         insertion: CGPoint(x: placement.col > 0 ? -16 : 0, y: placement.row > 0 ? -16 : 0),
                                         content: AnyView(content))
                        })
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .onAppear { hasHostedExtensions = true }
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
        }
        .frame(idealWidth: CGFloat(presentation.size.cols) * NativeGeometry.overviewCard.width
                   + CGFloat(max(0, presentation.size.cols - 1)) * NativeGeometry.overviewCardGap,
               idealHeight: CGFloat(presentation.size.rows) * NativeGeometry.overviewCard.height
                   + CGFloat(max(0, presentation.size.rows - 1)) * NativeGeometry.overviewCardGap)
        .contentShape(RoundedRectangle(cornerRadius: NativeGeometry.overviewCardRadius))
        .onHover { hovered = $0 }
        .environment(\.threadCardUsesFlatMaterials, true)
        .environment(\.usesAgentCardInk, true)
        .animation(.easeOut(duration: 0.22), value: presentation.key)
    }
    private func span(_ count: Int, _ cell: CGFloat) -> CGFloat { CGFloat(count) * cell + CGFloat(max(0, count - 1)) * 16 }
    private func extensionProjection(_ kind: ThreadCardExtensionKind) -> ThreadCardExtensionProjection? {
        guard case .standard(_, let extensions) = presentation.projection else { return nil }
        return extensions.last { $0.kind == kind }
    }
    @ViewBuilder private func extensionContent(_ item: ThreadCardExtensionProjection, placement: ThreadCardExtensionPlacement) -> some View {
        switch item {
        case .git(let status): ThreadCardGitExtension(status: status)
        case .todo(let steps): CardPlanLadder(steps: steps, variant: placement.variant)
        case .derived(let rows): CardDerivedWork(rows: rows, variant: placement.variant, capacity: placement.selectedSize.rows > 1 ? 12 : 6)
        case .intervention(let intervention):
            CardInterventionPanel(intervention: intervention, variant: placement.variant, onRespond: onRespond,
                                  onOpenThread: onOpen, details: interventionDetails, actionLabel: interventionActionLabel)
                .id(intervention.id)
        }
    }
}

private struct ThreadCardIdentity: View {
    let identity: ThreadCardIdentityView
    let projection: ThreadCardIdentityProjection?
    let expanded: Bool
    let expandedStandard: Bool
    let status: ThreadCardStatusProjection?
    let completedAt: Double?
    let emoji: String?
    let providerStatus: AnyView?
    let state: AnyView?
    let harnessLogo: AnyView?
    let hovered: Bool
    @Environment(\.threadCardRole) private var role
    @Environment(\.nativeThreadIdentityKey) private var threadID
    @Environment(\.locale) private var locale
    @Environment(\.threadCardProviderColor) private var providerColor
    @Environment(\.agentThreadEmojiUsesLiquidGlass) private var emojiUsesLiquidGlass
    @Environment(\.colorScheme) private var scheme
    private var metadataInk: Color { scheme == .dark ? DarkOverviewCardInk.metadata : AgentCardInk.secondary }
    private var emphasisInk: Color {
        scheme == .dark ? DarkOverviewCardInk.metadata : providerColor.mix(with: NativePalette.overview.ink.swiftUI, by: 0.48)
    }
    private var fastEffortInk: Color { providerColor.mix(with: NativePalette.overview.ink.swiftUI, by: 0.48) }
    private var cornerClearance: CGFloat { ThreadCardProviderStatus.cornerClearance }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let state { state.padding(.bottom, 6).padding(.trailing, cornerClearance) }
            else if let status, identity.initialResponse == nil, status.showsState { ThreadCardTaskState(status: status).padding(.bottom, 6).padding(.trailing, cornerClearance) }
            else if let state = identity.state { Text(state).font(NativeTypography.inter(size: 12, weight: 650)).padding(.bottom, 6).padding(.trailing, cornerClearance) }
            CardTitleSwap(text: identity.title)
                .foregroundStyle(NativePalette.overview.ink.swiftUI)
                // Prompt-derived and generated titles share one line in every state.
                .lineLimit(1, reservesSpace: true).truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .threadIdentityElement("title", detail: false, text: identity.title)
                .padding(.trailing, cornerClearance).help(identity.title)
                .accessibilityLabel(identity.title)
            if let role, let name = role["name"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }) ?? role["whenToUse"]?.stringValue {
                HStack(spacing: 5) {
                    NativeRolePortrait(role: role).frame(width: 16, height: 16)
                    Text(verbatim: name).cardFont(size: 11, weight: 580)
                        .lineLimit(1).truncationMode(.tail)
                        .accessibilityIdentifier("agent-card.role." + (threadID ?? ""))
                }
                .foregroundStyle(NativePalette.overview.ink.swiftUI)
                .padding(.top, 5).padding(.trailing, cornerClearance)
                .preference(key: ThreadCardBadgePreference.self, value: .object(["kind": .text("role"), "text": .text(name)]))
            } else if identity.harness != nil || identity.model != nil || effort != nil || identity.fastMode {
                HStack(spacing: 5) {
                    if let harnessLogo { harnessLogo.frame(width: 12, height: 12) }
                    else if let harness = identity.harness { ThreadCardBrandLogo(logoSource: harness.logoSource, label: harness.label) }
                    HStack(spacing: 0) {
                        if let model = identity.model {
                            Text(model).cardFont(size: 11, weight: 580)
                                .foregroundStyle(scheme == .dark ? DarkOverviewCardInk.model : AgentCardInk.body)
                                .accessibilityIdentifier("agent-card.model." + (threadID ?? ""))
                                .preference(key: ThreadCardBadgePreference.self, value: .object(["kind": .text("model"), "text": .text(model)]))
                        }
                        if effort != nil || identity.fastMode {
                            if identity.model != nil { Text(" · ").cardFont(size: 11).foregroundStyle(metadataInk) }
                            HStack(spacing: 1) {
                                if identity.fastMode { NativeIcon(name: "Zap", size: 10) }
                                if let effort { Text(effort).cardFont(size: 11, weight: identity.fastMode ? 600 : 400) }
                            }.font(NativeTypography.inter(size: 11, weight: identity.fastMode ? 600 : 400))
                                .foregroundStyle(identity.fastMode ? fastEffortInk : metadataInk)
                        }
                    }.lineLimit(1)
                }
                .font(NativeTypography.inter(size: 11)).foregroundStyle(AgentCardInk.secondary)
                .padding(.top, 5).padding(.trailing, cornerClearance)
            }
            let showsTime = completedAt != nil || identity.runtime != nil
            if showsTime || projection?.usage?.parts.isEmpty == false {
                HStack(alignment: .center, spacing: 10) {
                    if let completedAt {
                        ThreadCardCompletionAge(finishedAt: completedAt)
                    } else if let runtime = identity.runtime {
                        ThreadCardRuntime(startedAt: runtime.startedAt, endedAt: runtime.endedAt)
                    }
                    if let usage = projection?.usage, !usage.parts.isEmpty {
                        if showsTime { Rectangle().fill(NativePalette.overview.muted.swiftUI.opacity(0.35)).frame(width: 1, height: 10) }
                        ThreadCardUsage(usage: usage)
                    }
                }.padding(.top, 5)
            }
            if let steer = identity.steer, !steer.isEmpty {
                HStack(spacing: 4) {
                    NativeIcon(name: "CornerDownRight", size: 11).foregroundStyle(emphasisInk)
                    Text(steer).lineLimit(1)
                }.font(NativeTypography.inter(size: 10)).foregroundStyle(metadataInk)
                    .padding(.top, 8).help(steer)
            }
            // The excerpt yields height to identity metadata and tools, then
            // truncates to the remaining proposal rather than a fixed row count.
            ThreadCardBody(identity: identity, showsPreviousMessage: expandedStandard)
                .padding(.top, 10).layoutPriority(-1)
            if expanded {
                ForEach(Array(recentTools.enumerated()), id: \.offset) { index, tool in
                    ThreadCardLatestTool(tool: tool).padding(.top, index == 0 ? 14 : 7)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .threadCardBadge {
            ThreadCardArchiveBadge(hovered: hovered) { showsArchive in
                if providerStatus == nil, let label = badgeLabel {
                    ThreadCardProviderStatus(label: label, emoji: emoji, terminal: status?.terminal,
                                             emojiUsesLiquidGlass: emojiUsesLiquidGlass, running: status?.kind == .running,
                                             usesNotoEmoji: true, showsArchive: showsArchive)
                } else {
                    ZStack {
                        providerStatus.opacity(showsArchive ? 0 : 1)
                        if showsArchive {
                            ThreadCardArchiveGlyph().background(NativePalette.overview.surfaceStrong.swiftUI, in: Circle())
                        }
                    }
                }
            }
        }
        .clipped()
    }
    private var badgeLabel: String? {
        status?.providerLabel(identity.harness?.label, locale: locale) ?? identity.providerStatus
            ?? (emoji == nil ? nil : identity.title)
    }
    private var effort: String? {
        if let value = identity.effort, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           value.trimmingCharacters(in: .whitespacesAndNewlines) != "default" {
            // Harness-provided effort values are shown verbatim; only the
            // shared "not selected" placeholder is renderer copy.
            return value == "未选择" ? cardLocalized(value, locale) : value
        }
        return identity.model == nil ? nil : cardLocalized("默认", locale)
    }
    private var recentTools: [ThreadCardIdentityTool] {
        Array((projection?.recentTools ?? projection?.latestTool.map { [$0] } ?? []).suffix(expandedStandard ? 5 : 3))
    }
}

private struct CardTitleSwap: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.threadCardAnimationVisibility) private var visibility
    @State private var displayed: String
    @State private var pending: String
    @State private var exchange: Exchange?

    private struct Exchange {
        let start = CACurrentMediaTime()
        let previous: String
        var incoming: String
    }
    private struct Input: Equatable { let text: String; let animates: Bool }

    init(text: String) {
        self.text = text
        _displayed = State(initialValue: text)
        _pending = State(initialValue: text)
    }

    private func ink(_ value: String) -> some View {
        Text(value).cardFont(size: 15, weight: 620)
            .foregroundStyle(scheme == .dark ? DarkOverviewCardInk.title : NativePalette.overview.ink.swiftUI)
            .lineLimit(1, reservesSpace: true).truncationMode(.tail)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ink(displayed)
            if let exchange { ink(exchange.incoming).hidden() }
        }
            .opacity(exchange == nil ? 1 : 0)
            .overlay(alignment: .topLeading) {
                if let exchange {
                    ThreadCardInkExchange(effect: .title, start: exchange.start,
                                          previous: ink(exchange.previous), incoming: ink(exchange.incoming))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onChange(of: Input(text: text, animates: scenePhase != .background
                && (visibility?.isVisible ?? true)), initial: true) { _, input in
                pending = input.text
                if !input.animates {
                    exchange = nil
                    displayed = input.text
                } else if var active = exchange {
                    // The outgoing beat accepts the newest title without resetting its clock.
                    if CACurrentMediaTime() < active.start + 0.15, active.incoming != input.text {
                        active.incoming = input.text
                        exchange = active
                    }
                } else if displayed != input.text {
                    exchange = Exchange(previous: displayed, incoming: input.text)
                }
            }
            .task(id: exchange?.start) {
                guard let exchange else { return }
                let end = exchange.start + 0.3 + NativeFrameRate.interval
                do { try await Task.sleep(for: .seconds(max(0, end - CACurrentMediaTime()))) }
                catch { return }
                guard let active = self.exchange, active.start == exchange.start else { return }
                displayed = active.incoming
                self.exchange = pending != active.incoming ? Exchange(previous: active.incoming, incoming: pending) : nil
            }
            .onDisappear {
                displayed = pending
                exchange = nil
            }
    }
}

public struct ThreadCardLatestTool: View {
    public let tool: ThreadCardIdentityTool
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.threadCardCloudAnimationsEnabled) private var enabled
    @Environment(\.threadCardAnimationVisibility) private var visibility
    @Environment(\.threadCardProviderColor) private var providerColor
    private var animates: Bool {
        tool.status == .running && scenePhase != .background && enabled && (visibility?.isVisible ?? true)
    }
    public init(tool: ThreadCardIdentityTool) { self.tool = tool }
    public var body: some View {
        HStack(spacing: 6) {
            NativeIcon(name: kindIcon, size: 13).foregroundStyle(providerColor)
            Text(tool.name).font(NativeTypography.inter(size: 10, weight: 650)).lineLimit(1)
            if let summary = tool.summary { Text(summary).lineLimit(1).help(summary).frame(maxWidth: .infinity, alignment: .leading) }
            else { Spacer(minLength: 0) }
            // Flipping state cannot retract a repeatForever animation because
            // that change is animated too; only the schedule pauses at its source.
            TimelineView(.animation(minimumInterval: NativeFrameRate.interval, paused: !animates)) { context in
                NativeIcon(name: statusIcon, size: 13)
                    .foregroundStyle(tool.status == .failed ? NativePalette.overview.danger.swiftUI : tool.status == .running ? NativePalette.overviewWorkStatusMark.swiftUI : NativePalette.overview.faint.swiftUI)
                    .rotationEffect(.degrees(rotation(at: context.date)))
            }
            .accessibilityLabel(cardLocalized(statusLabel, locale))
        }.font(NativeTypography.inter(size: 10)).foregroundStyle(AgentCardInk.secondary)
    }
    private func rotation(at date: Date) -> Double {
        guard animates else { return 0 }
        let period = NativeStatusSpinner.revolution
        return date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period * 360
    }
    private var kindIcon: String { switch tool.kind { case .command: "Terminal"; case .file: "FileText"; case .search: "Search"; case .tool: "Wrench" } }
    private var statusIcon: String { switch tool.status { case .running: "LoaderCircle"; case .failed: "CircleX"; case .cancelled: "CircleAlert"; case .completed: "CheckCircle2" } }
    private var statusLabel: String { switch tool.status { case .running: "运行中"; case .failed: "失败"; case .cancelled: "已取消"; case .completed: "已完成" } }
}

public struct ThreadCardUsage: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.usesAgentCardInk) private var usesAgentCardInk
    private var ink: Color { usesAgentCardInk && scheme == .dark ? DarkOverviewCardInk.metadata : AgentCardInk.secondary }
    public let usage: ThreadCardIdentityUsage
    public init(usage: ThreadCardIdentityUsage) { self.usage = usage }
    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            ForEach(Array(usage.parts.enumerated()), id: \.element.id) { index, part in
                if index > 0 { Text(" · ").cardFont(size: 11) }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if let label = part.label { Text(label) }
                    HStack(alignment: .center, spacing: 4) {
                        if part.suffix == "tokens" { NativeIcon(name: "Combine", size: 12) }
                        if part.numericValue == nil { Text(part.value) } else { RollingNumberText(value: part.value, color: ink) }
                    }
                    if let suffix = part.suffix, suffix != "tokens" { Text(suffix).font(.custom("Rockwell", size: 10)) }
                }
                .help(part.description ?? "")
                .focusable()
                .accessibilityLabel(part.numericValue.map { "\($0.formatted()) \(part.suffix ?? "")" } ?? part.value)
            }
        }.font(NativeTypography.inter(size: 11)).foregroundStyle(ink)
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct ThreadCardProviderColorKey: EnvironmentKey {
    static let defaultValue = NativePalette.overview.provider.swiftUI
}
public extension EnvironmentValues {
    /// The owning Harness supplies its original brand accent without shared semantic lookup.
    var threadCardProviderColor: Color {
        get { self[ThreadCardProviderColorKey.self] }
        set { self[ThreadCardProviderColorKey.self] = newValue }
    }
}
