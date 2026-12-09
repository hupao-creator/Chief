import AppKit
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import QuartzCore
import SwiftUI

struct NativeReportCollection: View {
    let props: [ApplicationThreadProps<NativeReportView>]
    let active: Bool
    let slow: Bool
    let onSelection: (ApplicationThreadRef) -> Void
    let openThread: (ApplicationThreadRef) -> Void
    @Environment(\.collectionReturnMember) private var returnMember
    @Environment(\.collectionReadingSource) private var readingSource
    @State private var selection: ApplicationThreadRef
    @State private var currentMembers: Set<ApplicationThreadRef>
    @State private var interacting = false
    @State private var hovered = false
    @State private var showingMembers = false
    @State private var panelOwner = UUID()
    @State private var panelSource = NativeCollectionPanelSource()
    @Environment(\.nativeCollectionPanel) private var memberPresentation
    @Environment(\.nativeReportCoverCache) private var coverCache
    @State private var trackingMenus: Set<ObjectIdentifier> = []
    @FocusState private var focusedControl: Control?
    @AccessibilityFocusState private var accessibilityFocusedControl: Control?
    @State private var turn: NativeReportCarouselTurn?
    private var outgoingID: ApplicationThreadRef? { turn?.outgoing }
    @State private var readyCovers: Set<CoverIdentity> = []
    @State private var playbackStarted: CoverIdentity?
    @Environment(\.threadCardAnimationVisibility) private var visibility
    @Environment(\.colorScheme) private var colorScheme

    init(props: [ApplicationThreadProps<NativeReportView>], initialSelection: ApplicationThreadRef? = nil,
         active: Bool, slow: Bool = false, onSelection: @escaping (ApplicationThreadRef) -> Void,
         openThread: @escaping (ApplicationThreadRef) -> Void) {
        self.props = props; self.active = active; self.slow = slow
        self.onSelection = onSelection; self.openThread = openThread
        _selection = State(initialValue: initialSelection.flatMap { ref in props.contains { $0.entry.ref == ref } ? ref : nil } ?? props[0].entry.ref)
        _currentMembers = State(initialValue: Set(props.map { $0.entry.ref }))
    }
    private var members: [ApplicationThreadRef] { props.map { $0.entry.ref } }
    private var selected: ApplicationThreadRef { members.contains(selection) ? selection : members[0] }
    private var page: Int { members.firstIndex(of: selected) ?? 0 }
    private var playing: Bool { active && readingSource == nil && visibility?.isVisible != false && !interacting && !showingMembers && trackingMenus.isEmpty }
    private enum Control: Hashable {
        case allMembers, previous, member(ApplicationThreadRef), menu, next
    }
    private var controlsVisible: Bool {
        active && hovered && !showingMembers && visibility?.isVisible != false
    }
    private struct CoverIdentity: Hashable {
        let reference: ApplicationThreadRef
        let revision: JSONText
        let dark: Bool
    }
    private func identity(_ member: ApplicationThreadProps<NativeReportView>) -> CoverIdentity {
        .init(reference: member.entry.ref, revision: member.entry.view.coverRevision, dark: colorScheme == .dark)
    }
    private var renderedIdentities: Set<CoverIdentity> { Set(rendered.map(identity)) }
    private struct ClockKey: Hashable {
        let selection: ApplicationThreadRef
        let members: [ApplicationThreadRef]
        let playing: Bool
        let cover: CoverIdentity
    }
    private var clockKey: ClockKey {
        let member = props[page], cover = identity(member)
        return .init(selection: selected, members: members,
            playing: playing && selected != returnMember && outgoingID == nil && (!member.entry.view.hasCover
                || (readyCovers.contains(cover) && (playbackStarted == cover))), cover: cover)
    }
    private var locale: JSONText { props[0].context.locale }
    // Keep at most four WebKit covers alive: visible, retiring, and neighbors.
    // An arbitrarily large collection must not mount one browser per report.
    private var rendered: [ApplicationThreadProps<NativeReportView>] {
        let adjacent = [members[(page + 1) % members.count], members[(page + members.count - 1) % members.count]]
        return props.filter { $0.entry.ref == selected || $0.entry.ref == outgoingID || adjacent.contains($0.entry.ref) }
    }
    private func step(_ value: Int) {
        select(members[(page + value + members.count) % members.count], direction: value)
    }
    private func select(_ id: ApplicationThreadRef, direction: Int) {
        // Native menus can retain old View/action values across a collection update;
        // read membership through State so those actions see the latest admission.
        guard active, outgoingID == nil, currentMembers.contains(id), id != selected else { return }
        // The old and new live pages remain mounted until the compositor finishes.
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            turn = NativeReportCarouselTurn(outgoing: selected, direction: direction, duration: 0.46 * (slow ? 3 : 1))
            selection = id
        }
        onSelection(id)
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = NativeReportCoverLayout(cardWidth: geometry.size.width)
            ZStack(alignment: .top) {
                VStack(spacing: 4) {
                    // Preload covers in their own clipped viewport. Metadata never
                    // inherits these horizontal offsets or cover clipping bounds.
                    ZStack {
                        ForEach(rendered, id: \.entry.ref) { member in
                            let incoming = member.entry.ref == selected
                            let visible = incoming || member.entry.ref == outgoingID
                            NativeReportCarouselPlane(part: .cover, turn: visible ? turn : nil, outgoing: !incoming,
                                finished: { id in if incoming && turn?.id == id { turn = nil } }) {
                                    cover(member, visible: visible)
                                }
                                .opacity(visible ? 1 : 0)
                        }
                    }.modifier(layout).allowsHitTesting(false).accessibilityHidden(true)
                    NativeReportCollectionBody(props: rendered, selected: selected, turn: turn, active: active,
                        allowsActions: { active && outgoingID == nil && $0 == selected }, openThread: openThread)
                        .frame(maxHeight: .infinity).clipped()
                }
                NativeReportCarouselInput(step: step, open: { if active && outgoingID == nil { openThread(selected) } }, interacting: { interacting = $0 })
                    .frame(height: layout.artworkSectionHeight).nativeCanvasNavigationRegion().accessibilityHidden(true).zIndex(3)
                GlassEffectContainer(spacing: 12) {
                    VStack {
                        HStack {
                            Spacer()
                            Button { toggleMembers() } label: {
                                Text("\(page + 1)/\(members.count)").font(.system(size: 13.2, weight: .medium)).monospacedDigit()
                                    // Center the visible digit/slash ink within the font's line box.
                                    .offset(y: -1.25)
                                    .padding(.horizontal, 12).padding(.vertical, 7.2)
                                    .contentShape(Capsule())
                            }.buttonStyle(NativeReportCarouselButtonStyle())
                                .focused($focusedControl, equals: .allMembers)
                                .accessibilityFocused($accessibilityFocusedControl, equals: .allMembers)
                                .accessibilityValue(applicationText(locale, showingMembers ? "已展开" : "已收起", showingMembers ? "Expanded" : "Collapsed"))
                                .accessibilityLabel(applicationText(locale, "显示全部 Super Thread，当前为第 \(page + 1) 条，共 \(members.count) 条", "Show all Super Threads, \(page + 1) of \(members.count)"))
                                .disabled(!active || outgoingID != nil)
                                .glassEffect(.regular.interactive(), in: Capsule())
                        }
                        Spacer()
                    }
                    .padding(14)
                    .frame(width: geometry.size.width, height: layout.artworkSectionHeight)
                    .overlay(alignment: .bottom) {
                        // The navigation row's intrinsic width must not size the
                        // cover stack or move the top-trailing count.
                        // Native Liquid Glass can draw outside a transparent SwiftUI
                        // mask. Retire the whole control surface when not hovered,
                        // including its native hit targets and accessibility children.
                        if controlsVisible {
                            HStack(spacing: 12) {
                                Button { step(-1) } label: {
                                    Image(systemName: "chevron.left").frame(width: 28, height: 28).contentShape(Rectangle())
                                }.accessibilityLabel(applicationText(locale, "上一个 Super Thread", "Previous Super Thread"))
                                    .focused($focusedControl, equals: .previous)
                                    .accessibilityFocused($accessibilityFocusedControl, equals: .previous)
                                if props.count <= 7 {
                                    HStack(spacing: 7) {
                                        ForEach(Array(props.enumerated()), id: \.element.entry.ref) { index, member in
                                            Button { select(member.entry.ref, direction: index >= page ? 1 : -1) } label: {
                                                Capsule().fill(member.entry.ref == selected
                                                    ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                                    .frame(width: member.entry.ref == selected ? 16 : 5, height: 5)
                                                    .frame(minWidth: 16, minHeight: 28).contentShape(Rectangle())
                                            }.accessibilityLabel(member.entry.title.string)
                                                .accessibilityAddTraits(member.entry.ref == selected ? .isSelected : [])
                                                .focused($focusedControl, equals: .member(member.entry.ref))
                                                .accessibilityFocused($accessibilityFocusedControl, equals: .member(member.entry.ref))
                                        }
                                    }
                                }
                                Menu {
                                    ForEach(Array(props.enumerated()), id: \.element.entry.ref) { index, member in
                                        Button(member.entry.title.string) { select(member.entry.ref, direction: index >= page ? 1 : -1) }
                                    }
                                } label: {
                                    // Keep the borderless menu's spacing and disclosure
                                    // while letting the chrome style own all its ink.
                                    HStack(spacing: 4) {
                                        Text("\(page + 1) / \(members.count)").font(.system(size: 10, weight: .medium)).monospacedDigit()
                                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                                    }.padding(.leading, 3).padding(.trailing, 2)
                                }.menuStyle(.button).fixedSize()
                                    .accessibilityLabel(applicationText(locale, "选择 Super Thread", "Select Super Thread"))
                                    .focused($focusedControl, equals: .menu)
                                    .accessibilityFocused($accessibilityFocusedControl, equals: .menu)
                                Button { step(1) } label: {
                                    Image(systemName: "chevron.right").frame(width: 28, height: 28).contentShape(Rectangle())
                                }.accessibilityLabel(applicationText(locale, "下一个 Super Thread", "Next Super Thread"))
                                    .focused($focusedControl, equals: .next)
                                    .accessibilityFocused($accessibilityFocusedControl, equals: .next)
                            }.modifier(NativeReportCarouselChrome(blocked: !active || outgoingID != nil))
                                .padding(.bottom, 14)
                                .transition(.identity)
                        }
                    }
                    .foregroundStyle(.primary)
                }.zIndex(4)
            }
        }
        .background(NativeCollectionPanelAnchor(panelSource))
        .background {
            if let preparing = turn, preparing.start == nil {
                NativeReadingEntranceStage(enabled: true) {
                    guard turn?.id == preparing.id, turn?.start == nil else { return }
                    turn?.start = CACurrentMediaTime()
                }.id(preparing.id)
            }
        }
        .background {
            if let readingSource, selected == readingSource.member, outgoingID == nil {
                NativeReadingEntranceStage(enabled: true, onReady: readingSource.onReady).id(readingSource.id)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 22))
        .nativeNumberTarget(.overview, id: panelOwner, title: applicationText(locale, "Super Thread 合集", "Super Thread collection"), available: {
            active && !showingMembers && memberPresentation != nil
        }, open: toggleMembers)
        .onChange(of: props.map(\.entry)) { _, _ in refreshMembers() }
        .onChange(of: locale) { _, _ in refreshMembers() }
        .onChange(of: showingMembers) { _, value in
            if !value { memberPresentation?.dismiss(owner: panelOwner) }
        }
        .onHover { hovered = $0 && active && !showingMembers && visibility?.isVisible != false }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { notification in
            // Pause auto-advance for native menu tracking, but never use it to
            // keep the capsule visible after the pointer leaves the card.
            guard active, hovered || focusedControl == .menu || accessibilityFocusedControl == .menu || !trackingMenus.isEmpty,
                  let menu = notification.object as? NSMenu else { return }
            trackingMenus.insert(ObjectIdentifier(menu))
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            trackingMenus.remove(ObjectIdentifier(menu))
        }
        .onDisappear { hovered = false; showingMembers = false; memberPresentation?.dismiss(owner: panelOwner); trackingMenus.removeAll(); settle() }
        .onChange(of: returnMember, initial: true) { _, ref in restoreReturnMember(ref) }
        .onChange(of: readingSource?.id, initial: true) { _, _ in revealReadingSource() }
        .onChange(of: outgoingID) { _, outgoing in if outgoing == nil { revealReadingSource() } }
        .onChange(of: renderedIdentities) { _, keys in readyCovers.formIntersection(keys) }
        .onChange(of: playing) { _, value in
            if !value { playbackStarted = nil }
        }
        .onChange(of: members) { _, next in
            currentMembers = Set(next)
            settle()
            if !next.contains(selection) { selection = next[0] }
            if readingSource != nil { revealReadingSource() } else { restoreReturnMember(returnMember) }
        }
        .onChange(of: active) { _, value in
            if value { restoreReturnMember(returnMember); refreshMembers() }
            else {
                hovered = false; settle()
                if memberPresentation?.readingMember == nil { showingMembers = false }
            }
        }
        .onChange(of: visibility?.isVisible) { _, visible in
            if visible == false {
                // Resizing can move the source card outside the canvas while
                // its workspace panel is open. Only pause the carousel here.
                hovered = false; settle()
            }
        }
        .task(id: clockKey) {
            guard clockKey.playing else { return }
            do {
                try await Task.sleep(for: .seconds(NativeReportCoverTiming.dwell))
                try Task.checkCancellation()
                step(1)
            } catch { /* Leaving the view or manual input cancels this page's dwell. */ }
        }
    }
    private func restoreReturnMember(_ ref: ApplicationThreadRef?) {
        guard readingSource == nil, let ref, members.contains(ref) else { return }
        settle()
        selection = ref
        onSelection(ref)
    }

    private func revealReadingSource() {
        guard let ref = readingSource?.member, let index = members.firstIndex(of: ref) else { return }
        if !active {
            settle()
            selection = ref
            onSelection(ref)
        } else if outgoingID == nil, ref != selected {
            select(ref, direction: index >= page ? 1 : -1)
        }
    }

    private func toggleMembers() {
        guard let memberPresentation else { return }
        if showingMembers { memberPresentation.close(owner: panelOwner); return }
        hovered = false
        showingMembers = true
        memberPresentation.present(owner: panelOwner, source: panelSource, content: AnyView(memberPanel)) { restoreFocus in
            hovered = false
            showingMembers = false
            guard restoreFocus else { return }
            focusedControl = .allMembers
            accessibilityFocusedControl = .allMembers
        }
    }

    private func refreshMembers() {
        guard showingMembers else { return }
        memberPresentation?.update(owner: panelOwner, content: AnyView(memberPanel))
    }

    private func allowsMemberAction(_ reference: ApplicationThreadRef) -> Bool {
        memberPresentation?.owner == panelOwner && active && currentMembers.contains(reference)
            && memberPresentation?.closing == false && memberPresentation?.readingMember == nil
    }

    private var memberPanel: some View {
        // This content is retained outside the card's view updates. Its captured
        // State value can still say showingMembers=false while drawing; the
        // observable presentation is the live authority for this panel visit.
        NativeReportCollectionMembers(props: props, locale: locale,
            close: { memberPresentation?.close(owner: panelOwner) },
            allowsActions: allowsMemberAction,
            openThread: { reference in
                guard allowsMemberAction(reference) else { return }
                openThread(reference)
                // A host without a reader handoff still releases its member grid.
                memberPresentation?.dismiss(owner: panelOwner)
            })
            .environment(\.nativeReportCoverCache, coverCache)
    }

    private func settle() {
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            turn = nil
            interacting = false
        }
    }
    @ViewBuilder private func cover(_ member: ApplicationThreadProps<NativeReportView>, visible: Bool) -> some View {
        if member.entry.view.hasCover {
            let key = identity(member)
            NativeReportCover(props: member, playback: coverPlayback(member.entry.ref),
                onReady: { readyCovers.insert(key) }, onPlaybackStarted: {
                    // Start dwell after WebKit acknowledges playback, not when a
                    // SwiftUI update merely queues IPC to its content process.
                    if playing && outgoingID == nil && identity(props[page]) == key { playbackStarted = key }
                })
        } else {
            NotoEmojiGlyph(emoji: member.entry.view.emoji.string, size: 72,
                           usageSurface: "report_cover")
                .environment(\.notoEmojiLoadingVisible, visible && (visibility?.isVisible ?? true))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func coverPlayback(_ reference: ApplicationThreadRef) -> NativeReportCoverPlayback {
        if reference == outgoingID { return .paused }
        // Incoming and preloaded documents stay on their first frame until the
        // shared native entrance settles; outgoing pages keep their last pose.
        guard reference == selected, outgoingID == nil else { return .reset }
        return playing ? .playingOnce : .paused
    }

}

/// Keep the metadata in its original viewport while old/new ink swaps. Disabling
/// its Button would dim the whole label independently of the mask, so input and
/// accessibility are gated separately; the action guard also covers keyboard use.
struct NativeReportCollectionBody: View {
    let props: [ApplicationThreadProps<NativeReportView>]
    let selected: ApplicationThreadRef
    let turn: NativeReportCarouselTurn?
    let active: Bool
    let allowsActions: (ApplicationThreadRef) -> Bool
    let openThread: (ApplicationThreadRef) -> Void

    var body: some View {
        ZStack {
            ForEach(props.filter { $0.entry.ref == selected || $0.entry.ref == turn?.outgoing }, id: \.entry.ref) { member in
                let outgoing = member.entry.ref == turn?.outgoing
                NativeReportCarouselPlane(part: .metadata, turn: turn, outgoing: outgoing, interactive: active && turn == nil && !outgoing) {
                    NativeReportCard(props: member,
                        openThread: { openThread(member.entry.ref) }, showsCover: false,
                        allowsActions: { allowsActions(member.entry.ref) })
                        .disabled(!active)
                }
                .zIndex(outgoing ? 1 : 0)
                .allowsHitTesting(active && turn == nil && !outgoing)
                .accessibilityHidden(!active || turn != nil || outgoing)
            }
        }
    }
}

/// Disable the real controls (including Menu and keyboard/AX activation), but
/// keep the surrounding glass outside that environment boundary. A transient
/// input lock must not restyle the material or dim all the navigation labels.
struct NativeReportCarouselChrome: ViewModifier {
    let blocked: Bool
    func body(content: Content) -> some View {
        content.font(.system(size: 11, weight: .semibold))
            .buttonStyle(NativeReportCarouselButtonStyle())
            .disabled(blocked)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .glassEffect(.regular.interactive(), in: Capsule())
    }
}

private struct NativeReportCarouselButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
