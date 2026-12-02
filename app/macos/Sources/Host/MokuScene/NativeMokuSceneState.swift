import Foundation
import AppKit
import CoreGraphics
import Observation
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI

/// Navigation lifetime shared by the overview, dock, thread and settings seats.
/// SwiftUI owns presentation and animation; the model owns navigation intent.
@MainActor @Observable public final class NativeMokuSceneState {
    public let settingsCharacter = MokuCharacterController()
    /// Controls outside the Dock that an outside click must treat as inside,
    /// such as the Overview's Return to Automatic View button.
    /// One registry spans the canvas and its overlaid Moku surfaces. A drag
    /// over the capsule must retain control ownership on touch and pointer.
    public let canvasInputRegions = NativeCanvasInputRegions()
    let swipeRegions = NativeOverviewSwipeRegions()
    let executionDockPlacement = NativeExecutionDockPlacement()
    private var landingActive = false
    // The handoff can cue only the Dock currently mounted in this scene.
    @ObservationIgnored weak var dockCharacter: NativeMokuCharacterMotion?
    public private(set) var inputOpen = false {
        didSet { if !inputOpen { conversation = nil; cancelComposerFocusRequest() } }
    }
    struct ConversationVisit: Equatable {
        // A geometry update from a retired reader must never open its successor.
        let id = UUID()
        let readerID: UUID
        var layoutCommit: UUID?
        var presented: Bool { layoutCommit != nil }
    }
    private(set) var conversation: ConversationVisit?
    struct ConversationSource: Hashable {
        let owner: JSONText
        let revision: Int
        let authority: UUID?
        let connection: Int

        @MainActor init?(_ workspace: NativeWorkspaceModel) {
            guard let chief = workspace.catalog.moku else { return nil }
            owner = chief.id; revision = chief.revision
            authority = workspace.snapshotAuthority; connection = workspace.connectionRevision
        }
    }
    struct IdleConversationLayout: Equatable {
        let source: ConversationSource
        let reader: UUID
        let commit = UUID()
    }
    // The mounted entrance owns this receipt. Navigation only takes the seat;
    // the reader rechecks its current page and geometry before admitting ink.
    @ObservationIgnored var idleConversationLayout: IdleConversationLayout?
    // A press can take the live subscription while its page is loading. Only
    // the mounted entrance can turn that reader into a presented visit.
    @ObservationIgnored var idleConversationReader: (source: ConversationSource, id: UUID)?
    var anchoredConversationReader: UUID?
    var conversationOpen: Bool { conversation != nil }
    var mountedConversation: ConversationVisit? {
        if let conversation { return conversation }
        // Hide the old reader immediately, then dismantle its native text views
        // after the fold. Its live page can serve a reversal while still at the latest end.
        if case .conversation(let visit) = retiringInput, visit.presented { return visit }
        return nil
    }
    public private(set) var inputPinnedOpen = false
    public private(set) var inputAdmissionReady = true
    private var inputIdentityReady = true
    private let readingPanelMotion: NativeReadingPageMotion?
    var readingPanelReturning: Bool { readingPanelVisible && readingPanelMotion?.isReturning == true }
    // The mounted identity owns this token through its last frame of Harness ink.
    // An absent or replaced seat must never hold a reader's close request.
    var harnessSeat: UUID?
    func waitForReturningEyes() async {
        guard let seat = harnessSeat else { return }
        for await waiting in Observations({
            self.readingPanelReturning && self.windowVisible && !self.dockCovered && self.harnessSeat == seat
        }) {
            if !waiting { break }
        }
    }
    public var inputInteractionReady: Bool {
        inputAdmissionReady && inputIdentityReady && (!readingPanelVisible || readingPanelMotion?.active != true)
    }
    enum RetiringInput: Equatable { case composer, conversation(ConversationVisit) }
    private(set) var retiringInput: RetiringInput?
    public var inputLeaving: Bool { retiringInput != nil }
    public private(set) var composerGeneration = UUID() {
        didSet { cancelComposerFocusRequest() }
    }
    public private(set) var composerAutofocus = true
    struct ComposerFocusRequest: Equatable {
        let key: Int
        let generation: UUID
    }
    private(set) var composerFocusRequest: ComposerFocusRequest?
    @ObservationIgnored private var composerFocusSequence = 0
    @ObservationIgnored private var composeKeys: NativeMokuComposeKeyHandoff?
    @ObservationIgnored private var composerIdentity: ObjectIdentifier?
    @ObservationIgnored private weak var continuedEditorSource: NativeComposerDraft?
    private var editorVisit = UUID()

    enum EditorIdentity: Hashable { case visit(UUID), draft(ObjectIdentifier) }
    func editorIdentity(for draft: NativeComposerDraft) -> EditorIdentity {
        let identity = ObjectIdentifier(draft)
        // SwiftUI can lay out the source Dock again before installing the
        // destination Dock. Both renders refer to the same native editor.
        return identity == composerIdentity || draft === continuedEditorSource ? .visit(editorVisit) : .draft(identity)
    }
    public private(set) var talkPresentation = NativeMokuTalkState()
    public private(set) var settingsOpen = false
    public private(set) var settingsClosing = false
    public private(set) var settingsTransitioning = false
    var settingsExpanded = false
    var settingsFitted = false
    @ObservationIgnored weak var settingsReveal: NativeSettingsReveal?
    private(set) var settingsTransitionRequest = 0
    @ObservationIgnored var settingsSettle: (() -> Void)?
    public private(set) var flightActive = false
    public private(set) var readReplies: Set<JSONText> = []
    struct TalkReadingOrigin {
        enum Phase: String { case locating, reading }
        let id = UUID()
        let reference: ApplicationExecutionRef
        var space: String
        var phase = Phase.locating
    }
    var talkReadingOrigin: TalkReadingOrigin?

    func cancelPendingTalkReading() {
        if let origin = talkReadingOrigin, origin.phase != .reading { talkReadingOrigin = nil }
    }
    public var readingPanelVisible = false {
        didSet {
            if readingPanelVisible { cancelConversationPreparation() }
            if !dockRouteVisible { setInputOpen(false); dockHitRects = []; dockMentionHitRect = nil }
        }
    }
    public var dockRouteVisible: Bool { overviewVisible || readingPanelVisible }
    public var overviewVisible = true {
        didSet {
            guard overviewVisible != oldValue, !overviewVisible else { return }
            talkPresentation.setPresented(false)
            cancelPendingTalkReading()
            setInputOpen(false)
            if !dockRouteVisible { dockHitRects = []; dockMentionHitRect = nil }
            if !dockRouteVisible, dockInteractionVisible { setDockInteractionVisible(false, question: false) }
        }
    }
    public var disabled = false {
        didSet { if disabled { cancelConversationPreparation() } }
    }
    private(set) var dockVisibleViewport: CGRect?
    public var onSettingsOpenChange: ((Bool) -> Void)?
    public var onFlightActiveChange: ((Bool) -> Void)?
    @ObservationIgnored var command: ((Command) -> Void)?
    @ObservationIgnored var hostOwner: UUID?
    @ObservationIgnored var capsuleTask: Task<Void, Never>?
    @ObservationIgnored var retainedText = ""
    @ObservationIgnored var retainedAttachments: [NativeComposerAttachment] = []
    @ObservationIgnored var retainedDirectories: [NativeComposerDirectory] = []
    /// Caret/selection of the last open Dock editor. It outlives the editor
    /// view so reopening restores the reader's place instead of resetting it.
    @ObservationIgnored var retainedSelection: NSRange?
    @ObservationIgnored private var retainedSelectionText: String?
    @ObservationIgnored var capsuleSealed = false
    @ObservationIgnored var coordinatorFrame: CGRect?
    /// The normal-flow operation notice can scroll the shell without resizing
    /// its viewport. Fixed descendants compensate imperatively, without a new
    /// SwiftUI update while the enclosing clip view is publishing its bounds.
    @ObservationIgnored public private(set) var shellScrollOffset = CGPoint.zero
    public private(set) var windowVisible = false
    @ObservationIgnored var dockHitRects: [CGRect] = []
    @ObservationIgnored var dockMentionHitRect: CGRect?
    @ObservationIgnored private(set) var inputHandledOutsideClick = false
    @ObservationIgnored var capsuleFrame = CGRect.zero
    private(set) var dockInteractionVisible = false
    private(set) var dockInteractionIsQuestion = false
    @ObservationIgnored private var replyReadOrder: [JSONText]
    @ObservationIgnored private let replyReadFileURL: URL?

    enum Command { case settings(Bool), coordinator(CGRect?, Bool), position, visibility, shellScroll, settle }
    public init(replyReadFileURL: URL? = nil,
                readingPanelMotion: NativeReadingPageMotion? = nil) {
        self.readingPanelMotion = readingPanelMotion
        self.replyReadFileURL = replyReadFileURL
        let stored = replyReadFileURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONValue.parse(data: $0) }?.arrayValue ?? []
        replyReadOrder = Array(stored.compactMap { value -> JSONText? in
            guard case let .string(text) = value else { return nil }
            return text
        }.suffix(256))
        readReplies = Set(replyReadOrder)
    }
    public var dockCovered: Bool { settingsOpen || flightActive }
    /// The resident Dock is available in Overview and ordinary Agent reading.
    /// Settings and flights own their own surfaces.
    public var dockContentVisible: Bool {
        windowVisible && !dockCovered && (dockRouteVisible || inputOpen || dockInteractionVisible)
    }
    public var interactionPaused: Bool { settingsOpen || flightActive || inputOpen }
    public var canOpenSettings: Bool { overviewVisible && !flightActive }

    /// Entrance belongs to the scene, so remounting or uncovering the Dock
    /// cannot reopen input over the resident character or a waiting notification.
    func updateLanding(_ active: Bool) -> Bool {
        guard active != landingActive else { return false }
        landingActive = active
        return true
    }
    public func toggleInput(focusOnOpening: Bool = false) {
        guard dockRouteVisible, inputInteractionReady else { return }
        let opening = !inputOpen
        let refocusingPinnedInput = inputPinnedOpen && inputOpen && !dockCovered
        if !refocusingPinnedInput { setInputOpen(!inputOpen) }

        // Compose accepts typing during the ink animation. In a pinned Agent
        // editor it can refocus even when TOC navigation suppressed autofocus.
        if refocusingPinnedInput || opening && focusOnOpening {
            focusOpenComposer(bufferOpeningKeys: opening && !inputPinnedOpen)
        }
    }
    public func beginComposing() {
        if inputOpen { focusOpenComposer() }
        else { toggleInput(focusOnOpening: true) }
    }
    func focusOpenComposer(bufferOpeningKeys: Bool = false) {
        guard inputOpen, inputInteractionReady, dockRouteVisible, !dockCovered else { return }
        let key = nextComposerFocusKey()
        composerFocusRequest = .init(key: key, generation: composerGeneration)
        if bufferOpeningKeys { composeKeys = .init(key: key) }
    }
    func nextComposerFocusKey() -> Int {
        composerFocusSequence += 1
        return composerFocusSequence
    }
    func cancelComposerFocusRequest() {
        composerFocusRequest = nil
        composeKeys?.cancel()
        composeKeys = nil
    }
    func composerDidAcquireFocus(key: Int, editor: NSTextView) {
        guard composeKeys?.key == key else { return }
        composeKeys?.focused(editor)
    }
    /// Draft ownership changes synchronously with navigation. Retiring ink and
    /// editor selection must never cross from Moku or one Thread to another.
    public func setComposerContext(_ draft: NativeComposerDraft, opensInput: Bool, keepsInputOpen: Bool = false,
                                   inputAdmissionReady: Bool = true, waitsForHarnessIdentity: Bool = false,
                                   autofocus: Bool = true, retainingOpenInput: Bool = false,
                                   continuingEditorFrom source: NativeComposerDraft? = nil) {
        let identity = ObjectIdentifier(draft)
        // A document change inside an admitted reader replaces the draft, but
        // the pinned shell and its settled Harness mark still belong to the visit.
        let retainOpenInput = retainingOpenInput && opensInput && keepsInputOpen && inputPinnedOpen
            && inputOpen && inputInteractionReady && inputAdmissionReady
        inputPinnedOpen = keepsInputOpen
        if !waitsForHarnessIdentity { inputIdentityReady = true }
        else if !retainOpenInput, !inputAdmissionReady || composerIdentity != identity { inputIdentityReady = false }
        if self.inputAdmissionReady != inputAdmissionReady {
            self.inputAdmissionReady = inputAdmissionReady
            if !inputAdmissionReady {
                // Route entry must retire the previous editor immediately, even
                // when the same draft is retained. No leaving ink or focus task
                // may cross the primary entrance into a replacement visit.
                composerGeneration = UUID()
                capsuleTask?.cancel(); capsuleTask = nil
                inputOpen = false; retiringInput = nil; capsuleSealed = false
            }
        }
        guard composerIdentity != identity else { return }
        let continuesEditor = retainOpenInput && source.map { ObjectIdentifier($0) == composerIdentity } == true
        continuedEditorSource = continuesEditor ? source : nil
        composerIdentity = identity
        composerAutofocus = autofocus
        composerGeneration = UUID()
        capsuleTask?.cancel(); capsuleTask = nil
        inputOpen = retainOpenInput; retiringInput = nil; capsuleSealed = false
        if !continuesEditor {
            editorVisit = composerGeneration
            retainedSelection = nil; retainedSelectionText = nil
        }
        retainDraft(draft)
        setInputOpen(opensInput)
        command?(.position)
    }
    func retireInputIdentity(generation: UUID) {
        // Reopening the same reader during its fold retains the draft and
        // generation. Its next expansion still needs a settled Harness mark.
        if composerGeneration == generation { inputIdentityReady = false }
    }
    func completeInputIdentity(generation: UUID) {
        // A removed flip may report after route replacement or Dock teardown.
        // Only the admitted composer visit can release its own expansion.
        guard composerGeneration == generation, inputAdmissionReady, !readingPanelReturning, !inputIdentityReady else { return }
        inputIdentityReady = true
        if inputPinnedOpen, !dockCovered, !dockInteractionVisible { setInputOpen(true) }
    }
    func ownsComposer(_ draft: NativeComposerDraft) -> Bool {
        composerIdentity == nil || composerIdentity == ObjectIdentifier(draft)
    }
    func openConversation(source: ConversationSource? = nil) {
        guard overviewVisible, !readingPanelVisible, !dockCovered, !dockInteractionVisible,
              !disabled, inputInteractionReady, conversation == nil else { return }
        if case .conversation(let outgoing) = retiringInput, outgoing.presented,
           anchoredConversationReader == outgoing.readerID {
            conversation = ConversationVisit(readerID: outgoing.readerID)
        } else if let idle = idleConversationReader, idle.source == source {
            conversation = ConversationVisit(readerID: idle.id)
        } else { conversation = ConversationVisit(readerID: UUID()) }
    }

    func presentConversation(_ visit: UUID, commit: UUID) {
        guard conversation?.id == visit, conversation?.presented == false, overviewVisible, windowVisible,
              !readingPanelVisible, !dockCovered, !dockInteractionVisible, !disabled, inputInteractionReady else { return }
        let openingEditor = !inputOpen
        conversation?.layoutCommit = commit
        setInputOpen(true)
        if openingEditor { focusOpenComposer(bufferOpeningKeys: true) }
    }

    func cancelConversationPreparation(for visit: UUID? = nil) {
        if let visit, visit != conversation?.id { return }
        if conversation?.presented == false { conversation = nil }
    }
    func closeConversation() {
        if !landingActive { setInputOpen(false) }
        conversation = nil
    }
    public func setInputOpen(_ open: Bool) {
        guard !open || inputInteractionReady else { return }
        guard !settingsOpen else { return }
        guard !disabled || !open else { return }
        // Agent detail owns a persistent editor. Covering routes/interventions
        // may replace its surface; ordinary toggles and sends cannot fold it.
        guard open || !inputPinnedOpen || !dockRouteVisible || dockCovered || dockInteractionVisible else { return }
        cancelConversationPreparation()
        guard open != inputOpen else { return }
        capsuleTask?.cancel(); capsuleTask = nil
        if open {
            talkPresentation.setPresented(false)
            cancelPendingTalkReading()
            retiringInput = nil; capsuleSealed = false; inputOpen = true
        }
        else if inputOpen {
            retiringInput = conversation.map(RetiringInput.conversation) ?? .composer
            inputOpen = false
            let foldDuration = readingPanelVisible ? NativeReadingPageTiming.duration : NativeMokuCapsuleLayout.overviewExpansionDuration
            capsuleTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(foldDuration))
                guard !Task.isCancelled, let self else { return }
                self.retiringInput = nil
            }
        }
        command?(.position)
    }

    /// Outside clicks leave bottom-Dock input mode; landing keeps its composer open.
    @discardableResult
    public func dismissInputForOutsideClick() -> Bool {
        guard inputOpen || conversationOpen, !inputPinnedOpen, !landingActive || conversationOpen, dockRouteVisible, !dockCovered else { return false }
        closeConversation()
        inputHandledOutsideClick = true
        return true
    }
    func beginOutsideClick() {
        inputHandledOutsideClick = false
    }
    func preserveInputForOwnedClick() {
        // Composition or a transient control owns this press, even if AppKit
        // commits the mark or removes the popup before mouse-up.
        inputHandledOutsideClick = true
    }
    /// Reading and the Dock share cancellation priority even after focus has
    /// moved away from the editor. Landing retains input, just as for outside clicks.
    /// This retires presentation, never its draft.
    func dismissInputForEscape() -> Bool {
        guard inputOpen || conversationOpen, !inputPinnedOpen, !landingActive || conversationOpen, dockContentVisible, !dockInteractionVisible else { return false }
        if conversation?.presented == false {
            cancelConversationPreparation()
            return true
        }
        closeConversation()
        return true
    }
    public func receiveTalk(_ message: NativeMokuTalkMessage?) { talkPresentation.receive(message) }
    func setTalkPresented(_ visible: Bool) { talkPresentation.setPresented(visible) }
    func expireTalk(id: JSONText, deadline: ContinuousClock.Instant) { talkPresentation.expire(id: id, deadline: deadline) }
    public func dismissTalk() { talkPresentation.dismiss() }

    public func retainDraft(_ draft: NativeComposerDraft, seal: Bool = false) {
        // A retiring view or late preview/import may still publish after
        // navigation has admitted another draft into this shared capsule.
        guard ownsComposer(draft), !capsuleSealed else { return }
        retainedText = draft.text; retainedAttachments = draft.attachments; retainedDirectories = draft.directories
        capsuleSealed = seal
    }
    func retainSelection(_ selection: NSRange, text: String) {
        guard selection.location != NSNotFound else { return }
        retainedSelection = selection; retainedSelectionText = text
    }
    func selectionForReopening(text: String) -> NSRange? {
        guard let retainedSelection, let retainedSelectionText else { return nil }
        // A send, paste or external draft replacement may have changed the
        // UTF-16 buffer while hidden. Never apply offsets from different text.
        return retainedSelectionText.utf16.elementsEqual(text.utf16)
            ? retainedSelection : NSRange(location: text.utf16.count, length: 0)
    }
    public func openSettings() {
        guard canOpenSettings else { return }
        guard !settingsOpen || settingsClosing else { return }
        cancelConversationPreparation()
        cancelPendingTalkReading()
        talkPresentation.setPresented(false)
        // Keep the underlying input visit alive. Settings temporarily owns
        // the capsule; a pending intervention is admitted after it retires.
        if !settingsOpen { settle() }
        settingsClosing = false; settingsOpen = true
        settingsTransitioning = settingsSettle != nil
        settingsTransitionRequest += 1
        onSettingsOpenChange?(true)
        command?(.settings(true))
    }
    public func closeSettings() {
        guard settingsOpen, !settingsClosing else { return }
        settingsClosing = true
        settingsTransitioning = settingsSettle != nil
        settingsTransitionRequest += 1
        if settingsSettle == nil { finishSettingsTransition() }
    }
    public func setCoordinatorFrame(_ rect: CGRect?, pending: Bool) {
        coordinatorFrame = rect
        command?(.coordinator(rect, pending))
    }
    public func setShellScrollOffset(_ offset: CGPoint) {
        guard offset.x.isFinite, offset.y.isFinite, shellScrollOffset != offset else { return }
        shellScrollOffset = offset
        command?(.shellScroll)
    }
    public func settle() { settingsSettle?(); command?(.settle) }
    func setDockInteractionVisible(_ value: Bool, question: Bool) {
        if value { cancelConversationPreparation() }
        if value && !settingsOpen { talkPresentation.setPresented(false); cancelPendingTalkReading() }
        dockInteractionVisible = value; dockInteractionIsQuestion = question; command?(.position)
    }
    public func markReplyRead(_ key: JSONText) {
        guard !readReplies.contains(key) else { return }
        replyReadOrder = Array((replyReadOrder + [key]).suffix(256))
        readReplies = Set(replyReadOrder)
        guard let replyReadFileURL else { return }
        // Each native data directory has the same isolation as an Electron
        // profile's localStorage. A storage failure never interrupts reading.
        do {
            try FileManager.default.createDirectory(at: replyReadFileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONValue.array(replyReadOrder.map(JSONValue.string)).encodedData().write(to: replyReadFileURL, options: .atomic)
        } catch {}
    }
    func finishSettingsTransition() {
        settingsTransitioning = false
        guard settingsClosing else { return }
        settingsClosing = false; settingsOpen = false; settingsFitted = false
        if dockInteractionVisible { cancelPendingTalkReading(); setInputOpen(false) }
        onSettingsOpenChange?(false)
    }
    func setWindowVisible(_ value: Bool) {
        if !value {
            cancelConversationPreparation()
            dockCharacter?.cancelOnboardingBlink()
            talkPresentation.setPresented(false)
        }
        windowVisible = value
    }
    func dockViewport(in size: CGSize) -> CGRect {
        dockVisibleViewport ?? CGRect(origin: .zero, size: size)
    }
}
