import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

/// Native composition for a Harness conversation and one selected sidecard.
/// Plugin identities and contents are supplied by the active registry.
@MainActor
public struct NativeAgentThreadWorkspace: View {
    private let harnessHost: any NativeThreadReadingHost
    private let thread: HarnessThread
    private let registry: SidecardPluginRegistry
    private let executionDisabled: Bool
    private let readingTarget: HarnessReadingTarget?
    private let sidecardsSuppressed: Bool
    private let enabledSidecardIDs: Set<JSONText>?
    private let services: NativeSidecardWorkspaceServices
    private let executionReveal: SidecardExecutionReveal?
    private let onEntranceReady: () -> Bool
    private let onBack: () -> Void
    private let onFollowUpVisibilityChange: (Bool) -> Void
    private let backLabel: String?
    private let onNavigationChange: ((ThreadDetailBackAction?) -> Void)?
    @Environment(\.locale) private var locale
    @State private var nestedNavigation: ThreadDetailBackAction?
    @State private var navigation: ThreadDetailBackAction

    public init(harnessHost: any NativeThreadReadingHost, thread: HarnessThread, registry: SidecardPluginRegistry,
                executionDisabled: Bool = false, readingTarget: HarnessReadingTarget? = nil,
                sidecardsSuppressed: Bool = false,
                enabledSidecardIDs: Set<JSONText>? = nil, services: NativeSidecardWorkspaceServices,
                onBack: @escaping () -> Void, onFollowUpVisibilityChange: @escaping (Bool) -> Void = { _ in },
                backLabel: String? = nil, onNavigationChange: ((ThreadDetailBackAction?) -> Void)? = nil,
                executionReveal: SidecardExecutionReveal? = nil,
                onEntranceReady: @escaping () -> Bool = { true }) {
        self.harnessHost = harnessHost; self.thread = thread; self.registry = registry
        self.executionDisabled = executionDisabled; self.readingTarget = readingTarget
        self.sidecardsSuppressed = sidecardsSuppressed
        self.enabledSidecardIDs = enabledSidecardIDs; self.services = services
        self.onBack = onBack; self.onFollowUpVisibilityChange = onFollowUpVisibilityChange
        self.backLabel = backLabel; self.onNavigationChange = onNavigationChange
        self.executionReveal = executionReveal
        self.onEntranceReady = onEntranceReady
        _navigation = State(initialValue: ThreadDetailBackAction(label: backLabel ?? "返回俯瞰", onBack: onBack))
    }

    public var body: some View {
        let label = backLabel ?? (locale.language.languageCode?.identifier == "zh" ? "返回俯瞰" : "Back to overview")
        ThreadDetailFrame(navigation: navigation, onNavigationChange: { action in
            nestedNavigation = action; onNavigationChange?(action)
        }) {
                NativeThreadWorkspaceBody(harnessHost: harnessHost, thread: thread, registry: registry,
                    executionDisabled: executionDisabled, readingTarget: readingTarget,
                    sidecardsSuppressed: sidecardsSuppressed, enabledSidecardIDs: enabledSidecardIDs,
                    services: services, executionReveal: executionReveal, onEntranceReady: onEntranceReady,
                    onBack: onBack, onFollowUpVisibilityChange: onFollowUpVisibilityChange)
                    .environment(\.nativeAgentHasNestedNavigation, nestedNavigation.map { $0.id != navigation.id } ?? false)
                    .id([thread.id, thread.harnessID])
            }
            .task(id: [thread.id, JSONText(label)]) {
                navigation = ThreadDetailBackAction(label: label, onBack: onBack)
            }
    }
}

private extension EnvironmentValues {
    @Entry var nativeAgentHasNestedNavigation = false
}

extension EnvironmentValues {
    @Entry public var nativeAgentPanelClose: (() -> Void)?
    @Entry var nativeAgentInputTargetChanged: ((UUID, ThreadConversationInputTarget?) -> Void)?
    @Entry var nativeAgentDockContinuation: ApplicationExecutionRef?
}

@MainActor
private struct NativeThreadWorkspaceBody: View {
    let harnessHost: any NativeThreadReadingHost
    let thread: HarnessThread
    let registry: SidecardPluginRegistry
    let executionDisabled: Bool
    let readingTarget: HarnessReadingTarget?
    let sidecardsSuppressed: Bool
    let enabledSidecardIDs: Set<JSONText>?
    let services: NativeSidecardWorkspaceServices
    let executionReveal: SidecardExecutionReveal?
    let onEntranceReady: () -> Bool
    let onBack: () -> Void
    let onFollowUpVisibilityChange: (Bool) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.nativeAgentHasNestedNavigation) private var hasNestedNavigation
    @Environment(\.nativeReadingEntranceReady) private var primaryEntranceReady
    @Environment(\.nativeExecutionDockPlacement) private var executionPlacement
    @State private var model: NativeSidecardWorkspaceModel?
    @State private var auxiliaryStageReady = false
    @State private var inputStageReady = false
    @State private var mainContentReady = false

    private var configuration: NativeSidecardWorkspaceConfiguration {
        NativeSidecardWorkspaceConfiguration(input: HarnessThreadInput(thread: thread, readingTarget: readingTarget),
            executionDisabled: executionDisabled, suppressed: sidecardsSuppressed || !primaryEntranceReady,
            enabledIDs: enabledSidecardIDs,
            locale: locale, executionReveal: executionReveal, mainReadingHistory: hasNestedNavigation,
            entranceReady: auxiliaryStageReady)
    }

    var body: some View {
        Group {
            if let model, let snapshot = model.snapshot {
                NativeSidecardWorkspaceLayout(model: model, snapshot: snapshot,
                    dockCovered: sidecardsSuppressed, onContentStatusChange: { status in
                    guard self.model === model else { return }
                    mainContentReady = status.ready
                }, onDockSettled: {
                    guard self.model === model, snapshot.entranceReady, auxiliaryStageReady, !inputStageReady,
                          primaryEntranceReady else { return }
                    inputStageReady = onEntranceReady()
                })
                    .background {
                        NativeReadingEntranceStage(enabled: primaryEntranceReady && mainContentReady && !auxiliaryStageReady) {
                            guard self.model === model else { return }
                            auxiliaryStageReady = true
                            if executionPlacement == nil { inputStageReady = onEntranceReady() }
                        }
                    }
            } else {
                NativePalette.thread.canvas.swiftUI
            }
        }
        .task {
            let current = model ?? NativeSidecardWorkspaceModel(harnessHost: harnessHost, registry: registry,
                configuration: configuration, services: services, onBack: onBack,
                onVisibilityChange: onFollowUpVisibilityChange)
            model = current
            current.update(configuration: configuration, services: services, onBack: onBack,
                           onVisibilityChange: onFollowUpVisibilityChange)
        }
        .onChange(of: configuration) { _, value in
            model?.update(configuration: value, services: services, onBack: onBack,
                          onVisibilityChange: onFollowUpVisibilityChange)
        }
        .onDisappear {
            model?.release(); model = nil
            auxiliaryStageReady = false; inputStageReady = false; mainContentReady = false
        }
    }
}

@MainActor
struct NativeSidecardWorkspaceLayout: View {
    @Environment(\.nativeThreadPreparing) private var preparing
    let model: NativeSidecardWorkspaceModel
    let snapshot: NativeSidecardWorkspaceSnapshot
    let dockCovered: Bool
    /// Previews/replays can supply the same policy without changing OS settings.
    var onContentStatusChange: (NativeReadingContentStatus) -> Void = { _ in }
    var onDockSettled: () -> Void = {}
    @Environment(\.locale) private var locale
    @Environment(\.nativeAgentHasNestedNavigation) private var hasNestedNavigation
    @Environment(\.nativeExecutionDockPlacement) private var executionPlacement
    @Environment(\.nativeAgentPanelClose) private var panelClose
    @Environment(\.nativeAgentInputTargetChanged) private var inputTargetChanged
    @Environment(\.nativeAgentDockContinuation) private var dockContinuation
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focusedLauncher: JSONText?
    @Environment(\.nativeReadingPanelClosing) private var closing
    @State private var dividerEdge = NativeSidecardDividerEdge()
    @State private var launcherFrames: [JSONText: CGRect] = [:]
    @State private var foldingHandoffID: UUID?
    @State private var immediateHandoffID: UUID?
    @State private var inputTarget: ThreadConversationInputTarget?
    @State private var inputOwner = UUID()

    private struct MainSurfaceSelection: Hashable {
        let card: JSONText?
        let fold: UUID?
    }

    private var foldingHandoff: NativeSidecardExecutionHandoff? {
        guard let handoff = snapshot.handoff, handoff.id == foldingHandoffID else { return nil }
        return handoff
    }

    private var animatesFold: Bool {
        !snapshot.dragging && scenePhase == .active
            && (snapshot.handoff == nil || immediateHandoffID != snapshot.handoff?.id)
    }

    var body: some View {
        GeometryReader { geometry in
            // The toolbar has an actual layout seat, not merely an offset
            // outside the reader; native hit testing must reach that background.
            let panelSize = CGSize(width: max(1, geometry.size.width - 76), height: geometry.size.height)
            let layout = NativeSidecardWorkspaceGeometry(size: panelSize, snapshot: snapshot)
            let dockFrame = dockFrame(in: layout)
            let mainSize = foldingHandoff == nil
                ? CGSize(width: layout.mainWidth, height: layout.mainHeight) : panelSize
            // Keep the panel's opaque paper across the reserved column until
            // the launcher fold starts; only the document needs its width early.
            let shellSize = snapshot.entranceReady ? mainSize : panelSize
            ZStack(alignment: .topLeading) {
                NativeExecutionHandoffReader(handoff: snapshot.handoff,
                    destinationSize: snapshot.handoff == nil ? mainSize : panelSize,
                    workspaceSize: geometry.size, immediate: !animatesFold,
                    onComplete: model.finishHandoff, onInputTargetChange: { target in
                        inputTarget = target
                        inputTargetChanged?(inputOwner, target)
                    }) {
                    mainConversation
                }
                    .nativeSidecardMainSurface(size: shellSize, documentSize: mainSize, workspaceSize: panelSize,
                        animated: animatesFold, selection: MainSurfaceSelection(card: snapshot.selected, fold: foldingHandoff?.id))
                    .nativeThreadExecutionPanel(label: localize("关闭 Thread", "Close thread"), onClose: panelClose ?? model.closeThread)
                    .accessibilityIdentifier("agent-reading-panel")
                    .zIndex(snapshot.handoff == nil ? 0 : 2)
                NativeSidecardDivider(width: layout.cardWidth, maximumWidth: layout.maximumCardWidth,
                    edge: dividerEdge, active: snapshot.selected != nil && !layout.stacked && snapshot.handoff == nil
                        && !snapshot.suppressed && !preparing && !closing && scenePhase == .active,
                    label: localize("调整卡片宽度", "Resize card"),
                    onWidthChange: { model.resize($0, maximum: layout.maximumCardWidth) },
                    onDraggingChange: model.setDragging)
                    .frame(width: panelSize.width, height: panelSize.height, alignment: .topLeading)
                    .zIndex(2)
                // All sessions remain in this ForEach, including folded and
                // suppressed cards, so child Harness interaction state survives.
                ForEach(snapshot.cards) { card in
                    sidecard(card, layout: layout, source: launcherFrames[card.id])
                }
            }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .overlay(alignment: .topLeading) {
                    launchers
                        .position(x: panelSize.width + 38, y: panelSize.height / 2)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .backgroundPreferenceValue(NativeSidecardLauncherAnchors.self) { anchors in
                            GeometryReader { proxy in
                                let frames = anchors.mapValues { proxy[$0] }
                                Color.clear.onChange(of: frames, initial: true) { _, current in
                                    // Retain the last actual launcher for a retiring card.
                                    launcherFrames.merge(current, uniquingKeysWith: { _, next in next })
                                }
                            }
                            .allowsHitTesting(false)
                        }
                }
                .background(alignment: .topLeading) {
                    // Measure the destination, never the animated aperture.
                    NativeExecutionDockRegion(placement: executionPlacement,
                        active: dockFrame != nil, ready: snapshot.entranceReady && !preparing,
                        dragging: snapshot.dragging, threadID: snapshot.input.thread.id,
                        onSettled: onDockSettled)
                        .destinationFrame(dockFrame, measuredIn: geometry.size.width)
                        .allowsHitTesting(false)
                }
                .onChange(of: geometry.size) { _, _ in
                    guard let handoff = snapshot.handoff else { return }
                    immediateHandoffID = handoff.id
                    foldingHandoffID = handoff.id
                }
        }
        .environment(\.nativeSidecardDividerEdge, dividerEdge)
        .nativeReadingExitCommand {
            closeTopLevel()
        }
        // Input ownership spans the workspace, not either transient reader
        // host. Removing the outgoing host must not clear the incoming target.
        .onDisappear { inputTargetChanged?(inputOwner, nil) }
        .onChange(of: snapshot.selected) { previous, selected in
            if selected == nil, snapshot.focusLauncherOnClose { focusedLauncher = previous }
            else { focusedLauncher = nil }
        }
        .task(id: snapshot.handoff?.id) {
            // Commit the expanded source pose before starting its fold, including
            // when a new execution replaces a cancelled handoff in the same turn.
            await Task.yield()
            guard !Task.isCancelled, let id = snapshot.handoff?.id,
                  model.snapshot?.handoff?.id == id else { return }
            if scenePhase != .active { immediateHandoffID = id }
            foldingHandoffID = id
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active, let handoff = snapshot.handoff else { return }
            immediateHandoffID = handoff.id
            foldingHandoffID = handoff.id
        }
    }

    private func dockFrame(in layout: NativeSidecardWorkspaceGeometry) -> CGRect? {
        // A returning reader suppresses its controls while the column still belongs
        // to the visit. The native marker gates publication on reading readiness.
        guard !preparing, !dockCovered, snapshot.handoff == nil,
              let card = snapshot.cards.first(where: { $0.id == snapshot.selected && $0.view.available }) else { return nil }
        // Activity-specific input belongs to that card's column. Otherwise the
        // Thread input follows execution ownership, with other activities in main.
        if card.view.composer != nil || card.view.pendingExecution {
            return CGRect(x: layout.surfaceX, y: layout.surfaceY, width: layout.surfaceWidth, height: layout.surfaceHeight)
        }
        let thread = snapshot.input.thread
        let latest = thread.observation.latestExecution?.executionID
        let historicalInput = inputTarget.map { !$0.followsLatest && $0.executionID != latest } ?? false
        let continuingInCard = dockContinuation?.thread.threadID == thread.id && dockContinuation?.executionID == latest
        if thread.observation.isExecutionActive, let latest,
           card.view.excludeExecutionID == latest, !historicalInput || continuingInCard {
            return CGRect(x: layout.surfaceX, y: layout.surfaceY, width: layout.surfaceWidth, height: layout.surfaceHeight)
        }
        return CGRect(x: 0, y: 0, width: layout.mainWidth, height: layout.mainHeight)
    }

    private var contentHandoff: NativeReadingContentHandoff? {
        guard let handoff = snapshot.handoff else { return nil }
        return NativeReadingContentHandoff(id: handoff.id, executionID: handoff.executionID) {
            model.receiveMainExecutionReady(handoff.executionID, handoffID: handoff.id)
        }
    }

    private var mainConversation: some View {
        VStack(spacing: 0) {
            NativeThreadPreparedReader(bodyLayoutReady: snapshot.entranceReady) {
                model.harnessHost.conversation(input: snapshot.input,
                presentation: .main(excludedExecutionIDs: snapshot.excludedExecutionIDs),
                routes: model.routes, onIndexChange: model.receiveIndex)
                .environment(\.threadRetainedMainExecution, snapshot.cards.lazy.compactMap(\.view.retainedMainExecutionID).first)
                .environment(\.threadContinuationRequestID, snapshot.continuationRequestID)
                .environment(\.nativeReadingContentHandoff, contentHandoff)
                .environment(\.nativeReadingContentReady, contentHandoff?.ready)
                .disabled(snapshot.executionDisabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(\.nativeThreadUsesLoadingSkeleton, snapshot.handoff == nil)
        .transformPreference(NativeReadingContentStatusKey.self) { status in
            // The identity-only preparation reader has no loaded document. Its
            // placeholder must not leave a ready value for the live reader.
            if preparing { status = .init() }
        }
        .onPreferenceChange(NativeReadingContentStatusKey.self, perform: onContentStatusChange)
        .environment(\.nativeThreadReservesSidecardColumn, snapshot.layoutSelection != nil)
        .nativeThreadReadingViewport()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localize("对话轮次", "Conversation turns"))
        // History owns its own Escape. Keep this fallback out of Sidecards so
        // their browser, annotation and nested conversation handlers act first.
        .nativeReadingEscape(perform: snapshot.suppressed || hasNestedNavigation ? nil : { closeTopLevel() })
    }

    private func closeTopLevel() {
        guard !snapshot.suppressed else { return }
        if let selected = snapshot.selected { model.close(selected) }
        else { model.closeThread() }
    }

    private func sidecard(_ card: NativeSidecardWorkspaceCard, layout: NativeSidecardWorkspaceGeometry, source: CGRect?) -> some View {
        let expanded = snapshot.selected == card.id
        let promoting = snapshot.handoff?.cardID == card.id
        let fold = promoting ? foldingHandoff : nil
        let destination = CGRect(x: layout.surfaceX, y: layout.surfaceY,
            width: layout.surfaceWidth, height: layout.surfaceHeight)
        return ZStack(alignment: .topLeading) {
            if !preparing { card.view.content }
        }
            // Only the main reading body may drive the window's navigation chrome.
            // Sidecards reuse timelines and can contain further nested reading views.
            .environment(\.nativeReadingNavigation, nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 21))
            .background {
                NativeSidecardContentFocus(request: snapshot.selectionRevision,
                    enabled: card.view.focusContentOnOpen && expanded && !snapshot.suppressed && !snapshot.transitioning && !promoting)
            }
            .modifier(NativeSidecardFold(progress: fold == nil && expanded ? 1 : 0, source: source, destination: destination,
                frameIdentifier: "sidecard-aperture-" + card.id.string, animated: animatesFold,
                completionID: fold?.id, onCompletion: model.completeHandoffTravel))
            .zIndex(promoting ? 3 : (expanded ? 1 : 0))
            .allowsHitTesting(expanded && !snapshot.suppressed && !promoting)
            // Native documents retain their suppression policy during travel;
            // the separate launcher remains available to reverse the choice.
            .disabled(!expanded || snapshot.suppressed || promoting)
            .accessibilityHidden(!expanded || snapshot.suppressed || promoting)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(card.view.label.string)
            .nativeReadingExitCommand(perform: expanded && !snapshot.suppressed ? { model.close(card.id) } : nil)
    }

    private var launchers: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 14) {
                ForEach(snapshot.available) { card in
                    NativeSidecardToggle(expanded: snapshot.selected == card.id, label: card.view.label.string,
                        action: { model.activate(card.id) }) {
                        card.icon.frame(width: 42, height: 42).contentShape(Circle())
                            .overlay(alignment: .topTrailing) {
                                if let indicator = card.view.indicator {
                                    Circle().fill((indicator == .attention ? NativePalette.thread.warning : NativePalette.thread.accent).swiftUI)
                                        .frame(width: 5, height: 5).padding(7).accessibilityHidden(true)
                                }
                            }
                    }
                    .anchorPreference(key: NativeSidecardLauncherAnchors.self, value: .bounds) { [card.id: $0] }
                    .focused($focusedLauncher, equals: card.id)
                    .accessibilityIdentifier("sidecard-toggle-" + card.id.string)
                }
            }
        }
        .disabled(snapshot.suppressed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localize("Thread 卡片", "Thread cards"))
    }

    private func localize(_ chinese: String, _ english: String) -> String {
        locale.language.languageCode?.identifier == "zh" ? chinese : english
    }
}

extension NativeSidecardWorkspaceGeometry {
    init(size: CGSize, snapshot: NativeSidecardWorkspaceSnapshot) {
        let owner = snapshot.layoutSelection ?? snapshot.lastSelected
        self.init(size: size, open: snapshot.layoutSelection != nil,
            preferredWidth: snapshot.cards.first(where: { $0.id == owner })?.view.preferredWidth ?? 1 / 3,
            retainedWidth: owner.flatMap { snapshot.widths[$0] })
    }
}

private struct NativeSidecardLauncherAnchors: PreferenceKey {
    static let defaultValue: [JSONText: Anchor<CGRect>] = [:]
    static func reduce(value: inout [JSONText: Anchor<CGRect>], nextValue: () -> [JSONText: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}
