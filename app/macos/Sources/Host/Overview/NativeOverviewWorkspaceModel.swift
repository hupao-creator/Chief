import Foundation
import Observation
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

@MainActor
public struct NativeOverviewApplicationFactories {
    public let gitStatus: (HarnessThread) -> HarnessGitStatus?
    public let projectionCapabilities: (AnyApplicationThreadPlugin, ApplicationThreadCatalogEntry<JSONValue>) throws -> ApplicationCapabilityAccess<ApplicationProjectionPhase>
    public let rendererContext: (AnyApplicationThreadPlugin, ApplicationThreadCatalogEntry<JSONValue>, PluginLifetime) throws -> ApplicationRendererContext
    public init(projectionCapabilities: @escaping (AnyApplicationThreadPlugin, ApplicationThreadCatalogEntry<JSONValue>) throws -> ApplicationCapabilityAccess<ApplicationProjectionPhase>,
                rendererContext: @escaping (AnyApplicationThreadPlugin, ApplicationThreadCatalogEntry<JSONValue>, PluginLifetime) throws -> ApplicationRendererContext,
                gitStatus: @escaping (HarnessThread) -> HarnessGitStatus? = { _ in nil }) {
        self.gitStatus = gitStatus
        self.projectionCapabilities = projectionCapabilities; self.rendererContext = rendererContext
    }
}

public struct NativeOverviewPresentationFacts: Equatable, Sendable {
    public var overviewVisible: Bool
    public var settingsOpen: Bool
    public var selectedThread: ApplicationThreadRef?
    public var followUpThread: ApplicationThreadRef?
    public var focused: Bool
    public var documentVisible: Bool
    public var available: Bool
    public init(overviewVisible: Bool = true, settingsOpen: Bool = false,
                selectedThread: ApplicationThreadRef? = nil, followUpThread: ApplicationThreadRef? = nil,
                focused: Bool = true, documentVisible: Bool = true, available: Bool = true) {
        self.overviewVisible = overviewVisible; self.settingsOpen = settingsOpen
        self.selectedThread = selectedThread; self.followUpThread = followUpThread
        self.focused = focused; self.documentVisible = documentVisible; self.available = available
    }
}

@MainActor
public enum NativeOverviewCardSnapshot {
    case harness(HarnessOverviewSnapshot)
    case application(AnyApplicationThreadPlugin, ApplicationOverviewSnapshot)
    case collection(AnyApplicationThreadPlugin, [ApplicationOverviewSnapshot])
}

public enum NativeOverviewStatusFilter: String {
    case running, unread, all, completed

    func includes(_ thread: HarnessThread, unread: Bool = false) -> Bool {
        switch self {
        case .all: true
        case .unread: unread
        case .running: thread.pendingInput || thread.observation.isExecutionActive || thread.observation.backgroundWork != nil
        case .completed: thread.completedExecutionFinishedAt != nil
        }
    }
}

/// Owns public catalog selection and the committed presentation session. Call receive
/// synchronously after EACH runtime transaction has been installed in the workspace;
/// observing SwiftUI renders instead would lose A → B → A structural transitions.
@MainActor @Observable
public final class NativeOverviewWorkspaceModel {
    public let workspace: NativeWorkspaceModel
    public let canvasState: NativeOverviewCanvasState
    public let content = NativeOverviewContentStore()
    public let applicationFactories: NativeOverviewApplicationFactories
    public let chromeInteractions = NativeOverviewChromeInteractions()
    public private(set) var tagSelection: NativeOverviewTagSelection?
    private var topTagStatus = NativeOverviewStatusFilter.all
    private var browsingUnread = false
    var isTopSemanticSelected: Bool { selectedFilter?.isDirectory == false && selectedDirectory == nil }
    var statusFilter: NativeOverviewStatusFilter {
        if browsingUnread { return .unread }
        if selectedFilter == nil || tagSelection?.runningTag == true { return .running }
        return isTopSemanticSelected ? topTagStatus : .all
    }
    var showsEmptyState: Bool {
        content.isEmpty && globalConversationCount != nil && error == nil && canvasState.layoutError == nil
    }
    var showsStatusEmptyState: Bool { showsEmptyState && statusFilter != .all }
    var recentStatusThreads: [NativeOverviewRecentThread] {
        let status = statusFilter
        guard showsEmptyState, status == .running || status == .unread else { return [] }
        let reads = status == .unread ? workspace.preferences.threadReadHistory.recentAgentReads : [:]
        guard status == .running || !reads.isEmpty else { return [] }

        // Resolve the same pre-status membership as the selected Overview.
        _ = workspace.catalog.revision
        let membership = status == .unread ? unreadMembership : selectedFilter.flatMap { filterMembers[$0.selectionKey] }
        let ids = membership?.threads ?? Array(globalThreadIDs)
        let candidates = ids.compactMap { id -> (thread: HarnessThread, date: Double)? in
            guard let thread = workspace.catalog.thread(id), thread.archived != true,
                  thread.canOpenReader(at: nil) else { return nil }
            let date: Double?
            if status == .running {
                guard membership != nil || thread.tags.isEmpty else { return nil }
                date = thread.completedExecutionFinishedAt.map { $0 / 1_000 }
            } else {
                guard unreadVersions[.init(threadID: id, typeID: "agent")] == nil else { return nil }
                date = reads[id]
            }
            guard let date, date.isFinite, date >= 0 else { return nil }
            return (thread, date)
        }.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.thread.id.codeUnits.lexicographicallyPrecedes($1.thread.id.codeUnits)
        }
        return Array(candidates.lazy.compactMap { candidate -> NativeOverviewRecentThread? in
            let thread = candidate.thread
            guard let harness = try? self.workspace.harnessHost.registry.require(thread.harnessID) else { return nil }
            let title = thread.title.string
            return .init(id: thread.id,
                         title: title.isEmpty ? self.workspace.locale.text("未命名会话", "Untitled conversation") : title,
                         harness: harness, date: Date(timeIntervalSince1970: candidate.date))
        }.prefix(3))
    }
    var railChoices: [NativeOverviewRailChoice] {
        let presets: [NativeOverviewRailChoice] = [.status(.running), .status(.unread)]
        guard selectedFilter != nil else {
            return browsingUnread || (globalConversationCount ?? 0) > 0 ? presets : []
        }
        if let directory = selectedDirectory {
            return directory.children.map(NativeOverviewRailChoice.tag) + presets
        }
        return presets + [.status(.all), .status(.completed)]
    }
    var selectedRailID: String? {
        if browsingUnread || isTopSemanticSelected || tagSelection?.runningTag == true
            || (selectedFilter == nil && !railChoices.isEmpty) {
            return statusFilter.rawValue
        }
        guard let selectedFilter, !selectedFilter.isDirectory else { return nil }
        return selectedFilter.id
    }
    // The delta path must also detect a selected tag member becoming visible.
    @ObservationIgnored private var statusHiddenThreads = Set<JSONText>()
    public private(set) var selectedTag = ""
    public private(set) var selectedScope = ""
    public private(set) var selectedFilter: NativeOverviewFilter?
    public private(set) var filters: [NativeOverviewFilter] = []
    public var visibleFilters: [NativeOverviewFilter] { filters }
    var selectedDirectory: NativeOverviewFilter? {
        guard !selectedScope.isEmpty else { return nil }
        return filters.first { $0.scope == selectedScope && $0.isDirectory }
    }

    private var selectedTopFilter: NativeOverviewFilter? { selectedDirectory ?? selectedFilter }

    private var untaggedRunningIDs = Set<JSONText>()

    public private(set) var sceneKey = "\u{0}default"
    public var items: [NativeOverviewItem] { content.items }
    /// Global eligible cards, before tags and report coverage. Nil means
    /// no catalog has been projected yet; an unloaded workspace is not empty.
    public private(set) var globalConversationCount: Int?
    public private(set) var hasEstablishedConversation = false
    public private(set) var revisions: [NativeOverviewLayoutRevision] = [] {
        didSet { queuedPresentationIDs = Set(revisions.flatMap { $0.items.map(\.presentationID) }) }
    }
    public private(set) var recoveryEpoch: UInt64 = 0
    public private(set) var operations: [NativeOverviewMokuOperation] = []
    public var featuredOperation: NativeOverviewMokuOperation? { operations.last(where: { $0.phase == .running }) ?? operations.last }
    public private(set) var error: String?
    public private(set) var facts = NativeOverviewPresentationFacts()
    public private(set) var presentationActive = true
    @ObservationIgnored private var presentationDirty = false
    @ObservationIgnored private var collectionSources: [ApplicationThreadRef: String] = [:]
    @ObservationIgnored private var collectionReadingOwners: [ApplicationThreadRef: Set<ApplicationThreadRef>] = [:]
    @ObservationIgnored private var collectionSelections: [String: ApplicationThreadRef] = [:]
    @ObservationIgnored private var unsavedReading: [ApplicationThreadRef: (base: ApplicationCollectionReading, value: ApplicationCollectionReading)] = [:]
    @ObservationIgnored private var applicationVisit: NativeOverviewCollectionVisit?
    @ObservationIgnored private var applicationReadDeadline: Task<Void, Never>?
    private(set) var returnMember: ApplicationThreadRef?
    var readingSource: NativeOverviewReadingSource?
    // A member reader covers a live grid. Save its ranking inputs before the
    // visit writes reading evidence, so Back can restore the same grid seat.
    @ObservationIgnored private var heldCollectionRanks: [ApplicationThreadRef: (idle: Bool, qualifiedAt: Double?)] = [:]
    @ObservationIgnored private var projectedCollectionScene: String?
    @ObservationIgnored private var collectionWindowSize: CGSize?
    @ObservationIgnored private var hasCollectionCandidates = false
    @ObservationIgnored private var projectedReadingRevision: UInt64 = 0
    private var collectionRanksChanged: Bool {
        hasCollectionCandidates && projectedReadingRevision != workspace.preferences.collectionReadingRevision
    }
    @ObservationIgnored private var collectionAgeSample = Date().timeIntervalSince1970
    @ObservationIgnored private var snapshots: [String: NativeOverviewCardSnapshot] = [:]
    @ObservationIgnored private var harnessCache: [JSONText: HarnessOverviewSnapshot] = [:]
    @ObservationIgnored private var applicationCache: [JSONText: (JSONValue, ApplicationOverviewSnapshot)] = [:]
    @ObservationIgnored private(set) var membershipBuildCount = 0
    @ObservationIgnored private var queuedPresentationIDs = Set<String>()
    @ObservationIgnored private var catalogIDs = Set<String>()
    @ObservationIgnored private var catalogGeneration: UInt64?
    @ObservationIgnored private var membershipFacts: NativeOverviewMembershipFacts?
    @ObservationIgnored private(set) var filterContextFacts: [JSONValue] = []
    @ObservationIgnored private var membershipIndex = NativeOverviewMembershipIndex()
    private var filterMembers: [String: NativeOverviewMembership] { membershipIndex.members }
    private var unreadMembership: NativeOverviewMembership? {
        selectedTopFilter.map { filterMembers[$0.selectionKey]! }
    }
    @ObservationIgnored private var checkedReadingInputs = OverviewReadingInputs()
    @ObservationIgnored private var receiptNames: Set<String> = []
    @ObservationIgnored private var matchedReceiptNames = false
    @ObservationIgnored private var sharedReadingTask: Task<Void, Never>?
    @ObservationIgnored private var sharedReadingRequested = false
    @ObservationIgnored private var unreadVersions: [ApplicationThreadRef: JSONText] = [:] {
        didSet { matchedReceiptNames = false }
    }
    @ObservationIgnored private var activeThreadIDs = Set<JSONText>()
    @ObservationIgnored private var globalApplicationIDs = Set<JSONText>()
    @ObservationIgnored private var establishedThreadIDs = Set<JSONText>()
    @ObservationIgnored private var pendingInsertedIDs = Set<String>()
    @ObservationIgnored private var globalThreadIDs = Set<JSONText>()
    @ObservationIgnored private var overviewEntries: [ApplicationThreadRef: (JSONValue, NativeOverviewApplicationEntry)] = [:]
    @ObservationIgnored private var operationProjectionReady = false
    @ObservationIgnored private var operationThreadID: JSONText?
    @ObservationIgnored private var operationTranscript: JSONValue?
    private var catalogThreads: [HarnessThread] { workspace.catalog.threads }
    @ObservationIgnored private var applicationRecords = RuntimeRecordCollection<NativeOverviewApplicationEntry>()
    // Whole reads use the runtime's authoritative order. The typed index only
    // owns decoding, so changed-ID Set iteration cannot reorder tied cards.
    private var catalogApplications: [NativeOverviewApplicationEntry] {
        workspace.catalog.applicationIDs.compactMap { applicationRecords[$0] }
    }
    @ObservationIgnored private var applicationsByRef: [ApplicationThreadRef: NativeOverviewApplicationEntry] = [:]
    @ObservationIgnored private var catalogApplicationJSON: [JSONText: JSONValue] = [:]
    @ObservationIgnored private var directoryTags = NativeOverviewDirectoryTagCache()
    @ObservationIgnored private var retainedPresentationIDs = Set<String>()
    @ObservationIgnored private var revision: UInt64 = 0
    @ObservationIgnored private var snapshotAuthority: UUID?
    @ObservationIgnored private var previouslyTagged = Set<JSONText>()
    @ObservationIgnored private var deferredFirstTag: NativeOverviewTagSelection?
    @ObservationIgnored private var contextID = UUID().uuidString
    @ObservationIgnored private var contextRevision = 0
    @ObservationIgnored private var committedContext: JSONValue?
    @ObservationIgnored private var committedFacts: JSONValue?
    @ObservationIgnored private var actions: [JSONValue] = []
    @ObservationIgnored private var actionSequence = 0
    @ObservationIgnored private var publication: Task<Void, Never>?
    @ObservationIgnored private var active = true

    public init(workspace: NativeWorkspaceModel, applications: NativeOverviewApplicationFactories,
                canvasState: NativeOverviewCanvasState = .init()) {
        self.workspace = workspace; applicationFactories = applications; self.canvasState = canvasState
    }

    public func receive(_ event: RuntimeClientEvent, deferFirstTag: Bool = false) {
        guard active else { return }
        switch event {
        case .snapshot(_, let authority):
            acceptAuthority(authority)
            baselineTagHistory()
            // Observer overflow replays the same authority's current catalog.
            // Refresh its content without invalidating an already issued filter
            // request or discarding the structural stages still in flight.
            reconcile(captureMutation: false)
            _ = refreshSharedReading()
        case .mutation(_, _, let authority, let replayed):
            let hasBaseline = snapshotAuthority == authority && !workspace.catalog.changes.reset
            acceptAuthority(authority)
            if hasBaseline {
                let first = recordTagAssignments()
                let assignments = replayed ? [] : first
                reconcile(captureMutation: true, firstAssignments: deferFirstTag ? [] : assignments, incrementalCatalog: true)
                if deferFirstTag, let filter = firstAssignedFilter(assignments) { deferredFirstTag = filter.selection }
            } else {
                baselineTagHistory()
                reconcile(captureMutation: true)
            }
        case .connection, .synchronizing: publishContext()
        case .overviewFilter(let request): receiveFilter(request)
        case .failure, .threadContent: break
        }
    }

    private func baselineTagHistory() {
        previouslyTagged = Set(catalogThreads.lazy.filter {
            self.previouslyTagged.contains($0.id) || $0.hadSemanticTag || !$0.tags.isEmpty
        }.map(\.id))
    }

    private func recordTagAssignments() -> [HarnessThread] {
        var first: [HarnessThread] = []
        for id in workspace.catalog.changes.threadIDs {
            guard let thread = workspace.catalog.thread(id), thread.moku != true else {
                previouslyTagged.remove(id)
                continue
            }
            guard thread.hadSemanticTag || !thread.tags.isEmpty else { continue }
            let newlyObserved = previouslyTagged.insert(id).inserted
            if newlyObserved, !thread.hadSemanticTag, thread.archived != true, !thread.isHiddenFromUser {
                first.append(thread)
            }
        }
        // All assignments are consumed, even when only one destination can win.
        return first.sorted { workspace.catalog.threadPosition($0.id)! < workspace.catalog.threadPosition($1.id)! }
    }

    private func firstAssignedFilter(_ threads: [HarnessThread]) -> NativeOverviewFilter? {
        for thread in threads {
            let scope = NativeOverviewSelection.scope(thread)
            for tag in thread.tags {
                if let filter = matchingFilter(tag: tag.string, scope: scope, kind: .semantic) { return filter }
            }
        }
        return nil
    }

    func applyDeferredFirstTag() {
        guard let requested = deferredFirstTag else { return }
        deferredFirstTag = nil
        guard let selection = redirected(requested),
              let filter = matchingFilter(tag: selection.tag, scope: selection.scope, kind: selection.kind) else { return }
        topTagStatus = .all
        selectTagValue(filter.tag, scope: filter.scope, kind: selection.kind)
    }

    private func acceptAuthority(_ authority: UUID) {
        if snapshotAuthority != authority {
            if snapshotAuthority == workspace.client.cachedSnapshotAuthority {
                // A fallback shown offline is provisional. The live catalog
                // resolves the saved preference again.
                tagSelection = nil
            }
            snapshotAuthority = authority
            catalogGeneration = nil; membershipFacts = nil
            overviewEntries.removeAll()
            operationThreadID = nil; operationTranscript = nil; operationProjectionReady = false
            recoveryEpoch += 1
            contextID = UUID().uuidString
            committedFacts = nil
            revisions.removeAll()
        }
    }

    /// Also useful after a host factory or plugin registry changes at startup.
    public func refresh() {
        catalogGeneration = nil; membershipFacts = nil
        operationThreadID = nil; operationTranscript = nil; operationProjectionReady = false
        reconcile(captureMutation: false)
        _ = refreshSharedReading()
    }

    /// Host observations can change card geometry without changing catalog membership.
    public func refreshCardExtensions() { reconcile(captureMutation: true) }

    func setCollectionWindowSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0, collectionWindowSize != size else { return }
        collectionWindowSize = size
        if hasCollectionCandidates, presentationActive { reconcile(captureMutation: false, refreshSelection: false) }
    }

    /// The reading stack owns this gate: its parent still participates in opening
    /// and return motion even though the logical route already points at detail.
    public func setPresentationActive(_ value: Bool) {
        guard active, presentationActive != value else { return }
        presentationActive = value
        revisions.removeAll()
        if value {
            _ = refreshSharedReading()
            collectionAgeSample = Date().timeIntervalSince1970
            recoveryEpoch += 1
            if presentationDirty { reconcile(captureMutation: false) }
        } else {
            presentationDirty = true
        }
    }

    public func setPresentation(_ value: NativeOverviewPresentationFacts) {
        guard facts != value else { return }
        let becameVisible = !facts.overviewVisible && value.overviewVisible
        let regainedFocus = value.focused && value.documentVisible && !value.settingsOpen
            && (!facts.focused || !facts.documentVisible || facts.settingsOpen)
        if facts.overviewVisible != value.overviewVisible {
            revisions.removeAll()
            // Leaving retains the committed canvas as the reading backdrop.
            // Recover hidden structural changes when Overview becomes active.
            if value.overviewVisible { recoveryEpoch += 1 }
        }
        facts = value
        if becameVisible { collectionAgeSample = Date().timeIntervalSince1970 }
        // Direct navigation/recovery can bypass an animated return.
        if value.overviewVisible {
            if presentationActive {
                let changed = (becameVisible || regainedFocus) && refreshSharedReading()
                if presentationDirty || becameVisible || changed { reconcile(captureMutation: false) }
            } else {
                setPresentationActive(true)
            }
        }
        pruneSnapshots()
        publishContext()
    }

    func selectTopFilter(_ filter: NativeOverviewFilter?) {
        let keepUnread = browsingUnread && filter?.id != selectedTopFilter?.id
        guard let filter, filter.isDirectory, filter.scope != selectedScope,
              let directory = filters.first(where: { $0.isDirectory && $0.scope == filter.scope }) else {
            selectTag(filter, unread: keepUnread)
            return
        }
        if workspace.preferences.overviewRunningDirectories.contains(directory.scope) {
            selectRunningTag(in: directory, unread: keepUnread)
            return
        }
        let children = directory.children
        let saved = workspace.preferences.overviewDirectoryTags[directory.scope].flatMap { tag in
            redirected(.init(tag: tag, kind: .semantic, scope: directory.scope))
        }
        let child = saved.flatMap { selection in children.first { $0.matches(selection.tag) } }
        selectTag(child ?? children.first ?? directory, unread: keepUnread)
    }

    public func selectTag(_ filter: NativeOverviewFilter?) { selectTag(filter, unread: false) }

    private func selectTag(_ filter: NativeOverviewFilter?, unread: Bool) {
        let tag = filter?.tag ?? ""
        appendAction(["kind": .text("filter"), "tag": tag.isEmpty ? .null : .text(tag)])
        selectTagValue(tag, scope: filter?.scope ?? "",
                       kind: filter.map { $0.isDirectory ? .directory : .semantic }, unread: unread)
    }

    func stepTopFilter(forward: Bool, wraps: Bool) -> Bool {
        let choices = visibleFilters
        let selectedID = selectedTopFilter?.id
        let current = choices.firstIndex { $0.id == selectedID }
        let index = wraps
            ? overviewCyclicIndex(count: choices.count, current: current, forward: forward)
            : (current ?? (forward ? -1 : 0)) + (forward ? 1 : -1)
        if let index, choices.indices.contains(index) { selectTopFilter(choices[index]) }
        return true
    }

    func navigateByKey(_ command: NativeVimCommand) -> Bool {
        switch command {
        case .top(let offset):
            return stepTopFilter(forward: offset > 0, wraps: true)
        case .filter(let offset):
            let choices = railChoices
            let selectedID = selectedRailID
            let current = choices.firstIndex { $0.id == selectedID }
            if let index = overviewCyclicIndex(count: choices.count, current: current, forward: offset > 0) {
                selectRailChoice(choices[index])
            }
        case .pan(let direction):
            if canvasState.canScroll, let viewport = canvasState.camera.viewport {
                canvasState.camera.scroll(by: Double(direction) * max(1, viewport.width * 0.8))
            }
        default: return false
        }
        return true
    }

    func stepRail(up: Bool) -> Bool {
        let choices = railChoices
        let previousID = selectedRailID
        let current = choices.firstIndex { $0.id == previousID }
        guard previousID == nil || current != nil,
              let index = overviewCyclicIndex(count: choices.count, current: current, forward: up) else { return false }
        let previousScene = sceneKey, previousRevision = content.structureRevision
        selectRailChoice(choices[index])
        if sceneKey != previousScene || content.structureRevision != previousRevision {
            canvasState.pendingRailSwipe = (sceneKey, content.structureRevision, up)
        }
        return selectedRailID != previousID
    }

    func selectRailChoice(_ choice: NativeOverviewRailChoice) {
        canvasState.pendingRailSwipe = nil
        switch choice {
        case .tag(let filter):
            selectTag(filter)
        case .status(.unread):
            let entering = !browsingUnread
            browsingUnread = true
            let changed = refreshSharedReading()
            guard entering || changed else { return }
            reconcile(captureMutation: false, refreshSelection: false)
        case .status(let status):
            if let directory = selectedDirectory {
                if status == .running { selectRunningTag(in: directory) }
            } else if isTopSemanticSelected, browsingUnread || topTagStatus != status {
                browsingUnread = false
                topTagStatus = status
                reconcile(captureMutation: false, refreshSelection: false)
            } else if status == .running, browsingUnread {
                browsingUnread = false
                reconcile(captureMutation: false, refreshSelection: false)
            }
        }
    }

    private func selectRunningTag(in directory: NativeOverviewFilter, unread: Bool = false) {
        // Running owns the folder's membership, including work under its other tags.
        selectTagValue(directory.tag, scope: directory.scope, kind: .directory, runningTag: true, unread: unread)
    }

    private var browseSceneKey: String {
        if browsingUnread { return (selectedTopFilter?.selectionKey ?? "") + "\u{0}unread" }
        return (selectedFilter?.selectionKey.nonEmpty ?? (selectedScope.isEmpty ? selectedTag : "\(selectedScope)\u{0}\(selectedTag)"))
            + (tagSelection?.runningTag == true ? "\u{0}running" : "\u{0}default")
    }

    public func consumeRevisions(through value: UInt64) {
        revisions.removeAll { $0.revision <= value }
        pruneSnapshots()
    }
    public func retainPresentations(_ values: Set<String>) {
        retainedPresentationIDs = values
        pruneSnapshots()
    }
    public func snapshot(for item: NativeOverviewItem) -> NativeOverviewCardSnapshot? { snapshots[item.presentationID] }

    public func sourceCardID(for reference: ApplicationThreadRef) -> String? { collectionSources[reference] }

    func visibleCardID(for reference: ApplicationThreadRef) -> String? {
        let id = sourceCardID(for: reference) ?? reference.threadID.string
        return content.activeIDs.contains(id) ? id : nil
    }

    func revealExecutionDestination(_ reference: ApplicationThreadRef) {
        if browsingUnread {
            if unreadVersions[reference] != nil, unreadMembership?.contains(reference) != false { return }
            browsingUnread = false
            reconcile(captureMutation: false, refreshSelection: false)
        }
        if let current = selectedFilter, filterMembers[current.selectionKey]?.contains(reference) == true {
            if tagSelection?.runningTag == true,
               reference.typeID != "agent" || workspace.catalog.thread(reference.threadID).map({ statusFilter.includes($0) }) != true {
                selectTag(current)
            }
            return
        }
        // A citation from a semantic tag can lead to a sibling in the same folder.
        // Keep that level of detail before broadening to the directory.
        func matches(_ filter: NativeOverviewFilter) -> Bool {
            filterMembers[filter.selectionKey]?.contains(reference) == true
        }
        let sibling = tagSelection?.kind == .semantic ? selectedDirectory?.children.first(where: matches) : nil
        if let match = sibling ?? allFilters.first(where: matches) {
            selectTag(match)
        } else if reference.typeID == "agent", let thread = workspace.catalog.thread(reference.threadID),
                  let directory = filters.first(where: { $0.isDirectory && $0.scope == NativeOverviewSelection.scope(thread) }),
                  directory.selectionKey != selectedFilter?.selectionKey {
            // An archived or failed Thread can still have a directory even without a card.
            selectTag(directory)
        }
    }

    public func selectedCollectionMember(for item: NativeOverviewItem) -> ApplicationThreadRef? {
        guard case .collection(_, let members) = snapshot(for: item) else { return nil }
        if let returnMember, members.contains(where: { $0.entry.ref == returnMember }) { return returnMember }
        if let selected = collectionSelections[item.id], members.contains(where: { $0.entry.ref == selected }) { return selected }
        return members.first?.entry.ref
    }

    public func selectCollectionMember(_ reference: ApplicationThreadRef, cardID: String) {
        guard collectionSources[reference] == cardID else { return }
        if let returnMember, collectionSources[returnMember] == cardID, returnMember != reference { self.returnMember = nil }
        collectionSelections[cardID] = reference
    }

    func collectionReadingOwner(of thread: ApplicationThreadRef) -> ApplicationThreadRef? {
        guard let owners = collectionReadingOwners[thread], owners.count == 1 else { return nil }
        return owners.first
    }

    /// Report and associated Agent routes share one visit while their owner is
    /// unchanged. Coverage is matched by Thread, not by its current execution.
    public func recordReadingRoute(_ route: ApplicationThreadRef?, at date: Date = .now,
                                   uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let reference: ApplicationThreadRef?
        if let route, route.typeID == "agent" {
            reference = collectionReadingOwner(of: route)
        } else { reference = route }
        guard applicationVisit?.reference != reference || workspace.preferences.hasQueuedWrites else { return }
        workspace.preferences.whenWritable { [self] in
            guard applicationVisit?.reference != reference else { return }
            closeVisit(at: date, uptime: uptime)
            if let reference { openVisit(reference, at: date, uptime: uptime) }
        }
    }

    /// Repeated opens of the same reading owner do not reset foreground dwell.
    public func recordApplicationOpen(_ reference: ApplicationThreadRef, at date: Date = .now,
                                      uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        workspace.preferences.whenWritable { self.openVisit(reference, at: date, uptime: uptime) }
    }

    private func openVisit(_ reference: ApplicationThreadRef, at date: Date, uptime: TimeInterval) {
        guard applicationVisit?.reference != reference,
              let plugin = try? workspace.plugins.applications.requireThread(reference.typeID),
              plugin.overviewCollection != nil,
              let entry = try? workspace.catalog.applicationEntry(reference),
              let estimate = try? plugin.estimatedReadingSeconds(entry) else { return }
        closeVisit(at: date, uptime: uptime)
        let now = date.timeIntervalSince1970
        applicationVisit = updateReading(reference) { evidence in
            NativeOverviewCollectionVisit(reference: reference, openedAt: now, estimate: estimate,
                                          createdAt: entry.createdAt / 1000, evidence: &evidence)
        }
        returnMember = reference
        readingChanged()
    }

    public func recordApplicationClose(at date: Date = .now, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        applicationReadDeadline?.cancel()
        guard applicationVisit != nil || workspace.preferences.hasQueuedWrites else { return }
        workspace.preferences.whenWritable { self.closeVisit(at: date, uptime: uptime) }
    }

    private func closeVisit(at date: Date, uptime: TimeInterval) {
        advanceVisit(visible: false, uptime: uptime)
        guard let visit = applicationVisit else { return }
        applicationVisit = nil
        updateReading(visit.reference) { visit.close(at: date.timeIntervalSince1970, evidence: &$0) }
        readingChanged()
    }

    public func updateApplicationReading(visible: Bool, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // Focus loss takes effect before an outstanding writer can release the
        // profile. Its old foreground timer must never enqueue a later resume.
        if !visible { applicationReadDeadline?.cancel() }
        guard applicationVisit != nil || workspace.preferences.hasQueuedWrites else { return }
        workspace.preferences.whenWritable { self.advanceVisit(visible: visible, uptime: uptime) }
    }

    private func advanceVisit(visible: Bool, uptime: TimeInterval) {
        applicationReadDeadline?.cancel()
        applicationReadDeadline = nil
        guard var visit = applicationVisit else { return }
        let wasQualified = visit.qualified
        visit.advance(visible: visible, uptime: uptime)
        applicationVisit = visit
        guard !wasQualified else { return }
        if visit.qualified {
            updateReading(visit.reference) { visit.promote(&$0) }
            readingChanged()
        } else if visible {
            let delay = max(0.01, visit.threshold - visit.elapsed)
            applicationReadDeadline = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(delay))
                    try Task.checkCancellation()
                    self?.updateApplicationReading(visible: true)
                } catch { }
            }
        }
    }

    func holdCollectionRank(for reference: ApplicationThreadRef) {
        guard heldCollectionRanks[reference] == nil,
              let entry = try? workspace.catalog.applicationEntry(reference) else { return }
        heldCollectionRanks[reference] = (isIdle(entry, now: collectionAgeSample), reading(reference)?.lastQualifiedAt)
    }

    func releaseCollectionRanks() {
        guard !heldCollectionRanks.isEmpty else { return }
        heldCollectionRanks.removeAll()
        readingChanged()
    }

    private func reading(_ reference: ApplicationThreadRef) -> ApplicationCollectionReading? {
        unsavedReading[reference]?.value ?? workspace.preferences.applicationCollectionReading[readingHistoryKey(reference)]
    }

    private func updateCollectionReadingOwners(_ entry: NativeOverviewApplicationEntry, inserting: Bool) {
        guard (try? workspace.plugins.applications.requireThread(entry.entry.ref.typeID))?.overviewCollection != nil else { return }
        for reference in entry.coveredExecutions where reference.thread.typeID == "agent" {
            if inserting { collectionReadingOwners[reference.thread, default: []].insert(entry.entry.ref) }
            else {
                collectionReadingOwners[reference.thread]?.remove(entry.entry.ref)
                if collectionReadingOwners[reference.thread]?.isEmpty == true { collectionReadingOwners.removeValue(forKey: reference.thread) }
            }
        }
    }

    private func isIdle(_ entry: ApplicationThreadCatalogEntry<JSONValue>, now: Double) -> Bool {
        let evidence = reading(entry.ref) ?? .init()
        if applicationVisit?.reference == entry.ref { return evidence.staysCollected == true }
        return evidence.isIdle(createdAt: entry.createdAt / 1000, now: now)
    }

    private func updateReading<Value>(_ reference: ApplicationThreadRef,
                                      _ edit: (inout ApplicationCollectionReading) -> Value) -> Value {
        let key = readingHistoryKey(reference), pending = unsavedReading[reference]
        do {
            let result = try workspace.preferences.updateApplicationReading(key: key) { current in
                // Retry session evidence only against the record it came from.
                if let pending, pending.base == current { current = pending.value }
                return edit(&current)
            }
            unsavedReading.removeValue(forKey: reference)
            return result
        } catch {
            workspace.report(error)
            let base = pending?.base ?? workspace.preferences.applicationCollectionReading[key] ?? .init()
            var local = pending?.value ?? base
            let result = edit(&local)
            unsavedReading[reference] = (base, local)
            return result
        }
    }

    private func readingChanged() {
        presentationDirty = true
        if facts.overviewVisible && presentationActive { reconcile(captureMutation: true) }
    }

    public func collectionEligibility(_ reference: ApplicationThreadRef, at now: Date = .now) -> JSONValue? {
        guard let entry = overviewEntries[reference]?.1.entry,
              (try? workspace.plugins.applications.requireThread(reference.typeID))?.overviewCollection != nil else { return nil }
        let state = reading(reference)
        return .object([
            "lastClosedAt": state?.lastClosedAt.map { .number($0 * 1000) } ?? .null,
            "lastQualifiedAt": state?.lastQualifiedAt.map { .number($0 * 1000) } ?? .null,
            "defaultsToCollection": .bool(isIdle(entry, now: now.timeIntervalSince1970)),
            "collected": .bool(collectionSources[reference] != nil)
        ])
    }

    private func readingHistoryKey(_ reference: ApplicationThreadRef) -> String {
        reference.typeID.string + ":" + reference.threadID.string
    }

    /// Await this before a user submission so its intent has crossed the runtime
    /// boundary. UTF-16 truncation matches JS slice(0, 4000), including surrogates.
    public func recordUserAction(kind: String, thread: ApplicationThreadRef? = nil, text: JSONText? = nil) async {
        var fields: [JSONText: JSONValue] = ["kind": .text(kind)]
        fields["thread"] = thread?.json
        fields["text"] = text.map { .string(JSONText(codeUnits: Array($0.codeUnits.prefix(4000)))) }
        appendAction(fields)
        publishContext()
        await publication?.value
    }

    private func selectTagValue(_ tag: String, scope: String, kind: NativeOverviewTagKind? = nil,
                                runningTag: Bool = false, unread: Bool = false) {
        deferredFirstTag = nil
        canvasState.pendingRailSwipe = nil
        if let current = tagSelection, current.kind == kind, current.scope == scope, current.tag == tag,
           (current.runningTag == true) == runningTag, browsingUnread == unread,
           presentationActive, !presentationDirty, !collectionRanksChanged, error == nil,
           catalogGeneration == workspace.catalog.installGeneration, membershipFacts?.localeIsCurrent == true,
           workspace.preferences.hasCurrentOverviewSpace(current) {
            publishContext()
            return
        }
        browsingUnread = unread
        let filter = matchingFilter(tag: tag, scope: scope, kind: kind)
        let resolvedKind = kind ?? (filter?.isDirectory == true ? .directory : .semantic)
        tagSelection = tag.isEmpty ? filters.first?.selection
            : .init(tag: tag, kind: resolvedKind, scope: filter?.scope ?? scope, runningTag: runningTag)
        reconcile(captureMutation: false, explicitSelection: true)
    }

    private var allFilters: [NativeOverviewFilter] {
        filters + filters.flatMap(\.children)
    }

    private func matchingFilter(tag: String, scope: String, kind: NativeOverviewTagKind?) -> NativeOverviewFilter? {
        guard !tag.isEmpty else { return nil }
        return allFilters.first { $0.matches(tag, kind: kind, scope: scope.isEmpty ? nil : scope) }
    }

    private func redirected(_ selection: NativeOverviewTagSelection) -> NativeOverviewTagSelection? {
        NativeOverviewSelection.resolve(selection, redirects: workspace.catalog.tagRedirects) { name in
            catalogThreads.contains { thread in
                !thread.isHiddenFromUser && thread.archived != true && thread.tags.contains(name)
                    && NativeOverviewSelection.scope(thread) == selection.scope
            } || applicationsByRef.values.contains { item in
                item.visible && !item.directoryOnly && !item.entry.archived && item.entry.tags.semanticTags.contains(name)
                    && (item.entry.scope?.string ?? NativeOverviewSelection.inboxScope) == selection.scope
            }
        }
    }

    private func resolveSelection(_ requested: NativeOverviewTagSelection?, refreshRedirects: Bool) -> NativeOverviewFilter? {
        // Use the same top-row order and eligibility as the mounted chrome.
        // An unloaded or temporarily empty catalog must leave the saved choice intact.
        guard let first = filters.first else { return nil }
        guard let selection = requested else { return first }
        let directory = filters.first { $0.isDirectory && $0.scope == selection.scope }
        if selection.kind == .directory { return directory ?? first }
        let candidate = refreshRedirects ? redirected(selection) : selection
        if let candidate, let match = matchingFilter(tag: candidate.tag, scope: candidate.scope, kind: candidate.kind) {
            return match
        }
        // Keep the existing in-session child-removal behavior. A saved child
        // missing on first admission falls back in top-row order.
        return (tagSelection != nil ? directory : nil) ?? first
    }

    private func reconcile(captureMutation: Bool, refreshSelection: Bool = true, explicitSelection: Bool = false,
                           firstAssignments: [HarnessThread] = [], incrementalCatalog: Bool = false) {
        do {
            // A pending catalog delta cannot satisfy a concurrent navigation or receipt refresh.
            if incrementalCatalog, try applyCatalogChanges(captureMutation: captureMutation, hasFirstAssignments: !firstAssignments.isEmpty) { return }
            let previousCatalogIDs = catalogIDs
            let previousItems = items
            let previousScene = sceneKey
            if catalogGeneration != workspace.catalog.installGeneration {
                let nextApplications = try workspace.catalog.applicationThreads.map { raw in
                    guard case .string(let id)? = raw["ref"]?["threadId"], case .string(let type)? = raw["ref"]?["typeId"] else {
                        throw PluginContractError("Invalid application thread identity")
                    }
                    let ref = ApplicationThreadRef(threadID: id, typeID: type)
                    if let cached = overviewEntries[ref], cached.0 == raw { return cached.1 }
                    let entry = try NativeOverviewApplicationEntry(entry: workspace.catalog.applicationEntry(json: raw))
                    overviewEntries[ref] = (raw, entry)
                    return entry
                }
                let liveRefs = Set(nextApplications.map { $0.entry.ref })
                overviewEntries = overviewEntries.filter { liveRefs.contains($0.key) }
                refreshMokuOperations()
                applicationRecords = .init()
                for item in nextApplications { applicationRecords.updateValue(item, forKey: item.entry.ref.threadID) }
                catalogIDs = Set(catalogThreads.map { $0.id.string } + nextApplications.map { $0.entry.ref.threadID.string })
                applicationsByRef = Dictionary(uniqueKeysWithValues: nextApplications.map { ($0.entry.ref, $0) })
                collectionReadingOwners.removeAll()
                for entry in nextApplications { updateCollectionReadingOwners(entry, inserting: true) }
                catalogApplicationJSON = Dictionary(uniqueKeysWithValues: zip(nextApplications, workspace.catalog.applicationThreads).map { ($0.0.entry.ref.threadID, $0.1) })
                directoryTags.update(threads: catalogThreads)
                untaggedRunningIDs = Set(catalogThreads.filter(Self.isUntaggedRunning).map(\.id))
                let nextActiveThreadIDs = Set(catalogThreads.filter { $0.moku != true && $0.observation.isExecutionActive }.map(\.id))
                let changedActivity = activeThreadIDs != nextActiveThreadIDs
                activeThreadIDs = nextActiveThreadIDs
                var nextUnread: [ApplicationThreadRef: JSONText] = [:]
                for thread in catalogThreads {
                    let ref = ApplicationThreadRef(threadID: thread.id, typeID: "agent")
                    nextUnread[ref] = unreadAgentVersion(ref, thread)
                }
                for item in nextApplications {
                    nextUnread[item.entry.ref] = try unreadApplicationVersion(item)
                }
                let changedUnread = nextUnread != unreadVersions
                if changedUnread { unreadVersions = nextUnread }
                let nextFacts = NativeOverviewMembershipFacts(threads: catalogThreads, applications: nextApplications)
                if membershipFacts != nextFacts {
                    rebuildMembership()
                    membershipFacts = nextFacts
                } else if changedActivity || changedUnread {
                    refreshFilterIndicators(filters)
                }
                let harnessIDs = Set(catalogThreads.map(\.id)), applicationIDs = Set(nextApplications.map { $0.entry.ref.threadID })
                harnessCache = harnessCache.filter { harnessIDs.contains($0.key) }
                applicationCache = applicationCache.filter { applicationIDs.contains($0.key) }
                catalogGeneration = workspace.catalog.installGeneration
            }
            // Redirects depend on selection too; selecting another tag must not
            // wait for the next catalog transaction.
            let assigned = firstAssignedFilter(firstAssignments)
            let requested = assigned?.selection ?? tagSelection ?? workspace.preferences.overviewSelection
            let nextFilter = resolveSelection(requested, refreshRedirects: refreshSelection || tagSelection == nil)
            var resolved = nextFilter?.selection
            if requested?.runningTag == true, requested?.kind == .directory,
               nextFilter?.isDirectory == true, requested?.scope == nextFilter?.scope {
                resolved?.runningTag = true
            }
            tagSelection = resolved
            selectedTag = tagSelection?.tag ?? ""
            selectedScope = tagSelection?.scope ?? ""
            if assigned != nil || selectedFilter?.id != nextFilter?.id { topTagStatus = .all }
            selectedFilter = nextFilter
            if let tagSelection, explicitSelection || snapshotAuthority != workspace.client.cachedSnapshotAuthority {
                workspace.preferences.whenWritable { [workspace] in
                    do { try workspace.preferences.selectOverviewSpace(tagSelection, explicit: explicitSelection) }
                    catch { workspace.report(error) }
                }
            }
            guard presentationActive else {
                presentationDirty = true
                publishContext()
                return
            }
            // Scene identity belongs to the retained presentation too. Advancing
            // it while hidden could bookmark the old camera under a new selection.
            sceneKey = browseSceneKey
            let nextItems = try project(selectedCollection())
            if sceneKey != previousScene { revisions.removeAll() }
            if captureMutation, facts.overviewVisible, previousScene == sceneKey,
               previousItems.map(\.structuralIdentity) != nextItems.map(\.structuralIdentity) {
                revision += 1
                let inserted = catalogIDs.subtracting(previousCatalogIDs).union(pendingInsertedIDs)
                revisions.append(.init(revision: revision, sceneKey: sceneKey, items: nextItems, instantEntryIDs: inserted))
            }
            content.install(nextItems)
            presentationDirty = false
            error = nil
            pendingInsertedIDs.removeAll()
            pruneSnapshots()
            publishContext()
        } catch { self.error = error.localizedDescription; workspace.report(error) }
    }

    /// A catalog mutation carries its accepted identities all the way to card
    /// slots. Unchanged membership/order leaves every other card and filter alone.
    private func applyCatalogChanges(captureMutation: Bool, hasFirstAssignments: Bool) throws -> Bool {
        let change = workspace.catalog.changes
        guard error == nil, let generation = catalogGeneration, generation &+ 1 == workspace.catalog.installGeneration,
              !change.reset, let membershipFacts, membershipFacts.localeIsCurrent,
              !change.threadOrderChanged, !change.applicationOrderChanged,
              change.fields.isDisjoint(with: ["tagRedirects", "plugins", "settings"]) else { return false }
        var changedThreads: [HarnessThread] = []
        var changedApplications: [(id: JSONText, raw: JSONValue?, old: NativeOverviewApplicationEntry?, next: NativeOverviewApplicationEntry?)] = []
        var membershipThreads = Set<JSONText>(), membershipApplications = Set<JSONText>()
        var changedActivity = false, changedUnread = false, changedUntagged = false
        for id in change.threadIDs {
            let thread = workspace.catalog.thread(id)
            let ordinary = thread.flatMap { $0.moku == true ? nil : $0 }
            if !membershipFacts.matches(thread, id: id)
                || (change.threadStructureIDs.contains(id) && (ordinary != nil || !membershipFacts.matches(nil, id: id))) {
                membershipThreads.insert(id)
            }
            if let ordinary { changedThreads.append(ordinary) }
        }
        for id in change.applicationIDs {
            let raw = workspace.catalog.applicationJSON(id), previous = applicationRecords[id]
            let next = try raw.map { try NativeOverviewApplicationEntry(entry: workspace.catalog.applicationEntry(json: $0)) }
            let ref = next?.entry.ref ?? previous?.entry.ref
            if change.applicationStructureIDs.contains(id) || previous?.entry.ref != next?.entry.ref
                || ref.map({ !membershipFacts.matches(next, ref: $0) }) == true { membershipApplications.insert(id) }
            changedApplications.append((id, raw, previous, next))
        }
        let changedMembership = !membershipThreads.isEmpty || !membershipApplications.isEmpty
        for id in change.threadIDs {
            let thread = workspace.catalog.thread(id)
            let untaggedRunning = thread.map(Self.isUntaggedRunning) == true
            if untaggedRunning != untaggedRunningIDs.contains(id) {
                changedUntagged = true
                if untaggedRunning { untaggedRunningIDs.insert(id) } else { untaggedRunningIDs.remove(id) }
            }
            if thread?.moku != true && thread?.observation.isExecutionActive == true {
                changedActivity = activeThreadIDs.insert(id).inserted || changedActivity
            } else {
                changedActivity = activeThreadIDs.remove(id) != nil || changedActivity
            }
            let ref = ApplicationThreadRef(threadID: id, typeID: "agent")
            let version = unreadAgentVersion(ref, thread)
            if unreadVersions[ref] != version { unreadVersions[ref] = version; changedUnread = true }
            directoryTags.update(thread, id: id)
            if let thread, thread.moku != true {
                if catalogIDs.insert(id.string).inserted { pendingInsertedIDs.insert(id.string) }
            } else { catalogIDs.remove(id.string); harnessCache.removeValue(forKey: id) }
            if membershipThreads.contains(id) {
                membershipFacts.update(thread, id: id)
                let candidates = NativeOverviewSelection.candidates(threads: thread.map { $0.moku == true ? [] : [$0] } ?? [], applications: [])
                if let candidate = candidates.threads.first {
                    globalThreadIDs.insert(id)
                    if candidate.observation.latestExecution != nil { establishedThreadIDs.insert(id) }
                    else { establishedThreadIDs.remove(id) }
                } else { globalThreadIDs.remove(id); establishedThreadIDs.remove(id) }
            }
        }
        for (id, raw, previous, next) in changedApplications {
            if let previous { updateCollectionReadingOwners(previous, inserting: false) }
            if let next { updateCollectionReadingOwners(next, inserting: true) }
            if let previous, previous.entry.ref != next?.entry.ref {
                if unreadVersions.removeValue(forKey: previous.entry.ref) != nil { changedUnread = true }
                overviewEntries.removeValue(forKey: previous.entry.ref); applicationsByRef.removeValue(forKey: previous.entry.ref)
                applicationCache.removeValue(forKey: id)
            }
            if let raw, let next {
                let version = try unreadApplicationVersion(next)
                if unreadVersions[next.entry.ref] != version { unreadVersions[next.entry.ref] = version; changedUnread = true }
                overviewEntries[next.entry.ref] = (raw, next); applicationsByRef[next.entry.ref] = next
                applicationRecords.updateValue(next, forKey: id); catalogApplicationJSON[id] = raw
                if catalogIDs.insert(id.string).inserted { pendingInsertedIDs.insert(id.string) }
            } else {
                applicationRecords.removeValue(forKey: id); catalogApplicationJSON.removeValue(forKey: id)
                catalogIDs.remove(id.string); applicationCache.removeValue(forKey: id)
            }
            if membershipApplications.contains(id) {
                membershipFacts.update(next, previous: previous?.entry.ref)
                if !NativeOverviewSelection.candidates(threads: [], applications: next.map { [$0] } ?? []).applications.isEmpty { globalApplicationIDs.insert(id) }
                else { globalApplicationIDs.remove(id) }
            }
        }
        var affectedScopes = Set<String>()
        if changedMembership {
            membershipBuildCount += 1
            affectedScopes = membershipIndex.update(threadIDs: membershipThreads, applicationIDs: membershipApplications,
                catalog: workspace.catalog, directoryTags: directoryTags.values, application: { applicationRecords[$0] })
            publishMembership(); refreshGlobalAvailability()
        } else if changedActivity || changedUnread {
            refreshFilterIndicators(filters)
            selectedFilter = matchingFilter(tag: selectedTag, scope: selectedScope, kind: tagSelection?.kind)
        }
        if !operationProjectionReady || operationThreadID != workspace.catalog.moku?.id
            || workspace.catalog.moku.map({ change.threadIDs.contains($0.id) }) == true { refreshMokuOperations() }
        catalogGeneration = workspace.catalog.installGeneration
        // Resolve a live assignment against the updated filters before publishing
        // a selection or projecting the canvas for this transaction.
        if hasFirstAssignments || (changedUntagged && selectedFilter == nil) { return false }
        // A covered canvas retains its cards and camera, but the published selection
        // must already refer to the new membership when a tag or directory disappears.
        if changedMembership {
            let current = matchingFilter(tag: selectedTag, scope: selectedScope, kind: tagSelection?.kind)
            if current == nil || affectedScopes.contains(selectedScope) {
                reconcile(captureMutation: captureMutation, refreshSelection: false)
                return true
            }
            selectedFilter = current
            publishContext()
        }
        guard presentationActive else {
            presentationDirty = true
            return true
        }
        let changedStatusMembership = browsingUnread ? changedUnread : statusFilter != .all && changedThreads.contains { thread in
            statusFilter.includes(thread) ? statusHiddenThreads.contains(thread.id) : content.activeIDs.contains(thread.id.string)
        }
        if changedStatusMembership {
            reconcile(captureMutation: captureMutation, refreshSelection: false)
            return true
        }
        if changedApplications.contains(where: { change in
            collectionSources.keys.contains(where: { $0.threadID == change.id })
        }) {
            reconcile(captureMutation: captureMutation, refreshSelection: false)
            return true
        }
        let selected = NativeOverviewCollection(
            threads: changedThreads.filter { content.activeIDs.contains($0.id.string) },
            applications: changedApplications.compactMap(\.next).filter { content.activeIDs.contains($0.entry.ref.threadID.string) })
        let next = try project(selected, groupCollections: false)
        let previousTokens = next.compactMap { content.records[$0.id]?.presentationID }
        guard content.update(next) else {
            reconcile(captureMutation: captureMutation, refreshSelection: false)
            return true
        }
        let currentTokens = Set(next.map(\.presentationID))
        for token in previousTokens where !retainedPresentationIDs.contains(token) && !queuedPresentationIDs.contains(token) {
            if !currentTokens.contains(token) { snapshots.removeValue(forKey: token) }
        }
        error = nil
        return true
    }

    nonisolated private static func isUntaggedRunning(_ thread: HarnessThread) -> Bool {
        thread.archived != true && !thread.isHiddenFromUser
            && thread.tags.isEmpty && NativeOverviewStatusFilter.running.includes(thread)
    }

    private func selectedCollection() -> NativeOverviewCollection {
        statusHiddenThreads.removeAll(keepingCapacity: true)
        let status = statusFilter
        if status == .unread {
            // The top badge owns the folder-wide or semantic membership, including Report coverage.
            let candidates = unreadMembership.map(resolve)
                ?? NativeOverviewCollection(threads: catalogThreads, applications: catalogApplications)
            return .init(threads: candidates.threads.filter {
                status.includes($0, unread: unreadVersions[.init(threadID: $0.id, typeID: "agent")] != nil)
            }, applications: candidates.applications.filter { unreadVersions[$0.entry.ref] != nil })
        }
        let selected = selectedFilter.flatMap { filterMembers[$0.selectionKey] }.map(resolve)
            ?? NativeOverviewCollection(threads: catalogThreads.filter { untaggedRunningIDs.contains($0.id) }, applications: [])
        guard status != .all else { return selected }
        let threads = selected.threads.filter { thread in
            if status.includes(thread) { return true }
            statusHiddenThreads.insert(thread.id)
            return false
        }
        return .init(threads: threads, applications: status == .completed ? selected.applications : [])
    }

    private func refreshMokuOperations() {
        operationThreadID = workspace.catalog.moku?.id
        if !operationProjectionReady || operationTranscript != workspace.catalog.moku?.transcript {
            operationProjectionReady = true
            operationTranscript = workspace.catalog.moku?.transcript
            operations = NativeOverviewMokuOperation.project(transcript: operationTranscript)
        }
    }

    private func resolve(_ membership: NativeOverviewMembership) -> NativeOverviewCollection {
        .init(threads: membership.threads.map { workspace.catalog.thread($0)! },
              applications: membership.applications.map { applicationsByRef[$0]! })
    }

    private func rebuildMembership() {
        membershipBuildCount += 1
        let threads = catalogThreads, applications = catalogApplications
        let candidates = NativeOverviewSelection.candidates(threads: threads, applications: applications)
        globalThreadIDs = Set(candidates.threads.map(\.id))
        globalApplicationIDs = Set(candidates.applications.map { $0.entry.ref.threadID })
        establishedThreadIDs = Set(candidates.threads.filter { $0.observation.latestExecution != nil }.map(\.id))
        refreshGlobalAvailability()
        membershipIndex.reset(threads: threads, applications: applications, catalog: workspace.catalog,
            directoryTags: directoryTags.values, application: { applicationRecords[$0] })
        publishMembership()
    }

    private func refreshGlobalAvailability() {
        globalConversationCount = workspace.catalog.revision >= 0 ? globalThreadIDs.count + globalApplicationIDs.count : nil
        hasEstablishedConversation = !globalApplicationIDs.isEmpty || !establishedThreadIDs.isEmpty
    }

    private func publishMembership() {
        refreshFilterIndicators(membershipIndex.filters)
        filterContextFacts = membershipIndex.contextFacts(filters: filters)
    }

    private func refreshFilterIndicators(_ source: [NativeOverviewFilter]) {
        // Reuse the exact browsing memberships, including report coverage and
        // hidden/archived exclusions. Activity never changes membership/context.
        func hasActiveTasks(_ membership: NativeOverviewMembership) -> Bool {
            membership.threads.contains { activeThreadIDs.contains($0) }
        }
        func decorated(_ filter: NativeOverviewFilter) -> NativeOverviewFilter {
            let members = filterMembers[filter.selectionKey]!
            var result = filter
            result.hasActiveTasks = hasActiveTasks(members)
            result.unreadCount = members.threads.count {
                unreadVersions[ApplicationThreadRef(threadID: $0, typeID: "agent")] != nil
            } + members.applications.count { unreadVersions[$0] != nil }
            result.children = filter.children.map(decorated)
            return result
        }
        let next = source.map(decorated)
        if filters != next { filters = next }
    }

    private func unreadAgentVersion(_ ref: ApplicationThreadRef, _ thread: HarnessThread?) -> JSONText? {
        let version = thread.flatMap { $0.archived == true || $0.isHiddenFromUser ? nil : $0.bookmarkVersion }
        return workspace.preferences.threadReadHistory.unreadVersion(ref, version: version)
    }

    private func unreadApplicationVersion(_ item: NativeOverviewApplicationEntry) throws -> JSONText? {
        guard item.visible, !item.entry.archived,
              let plugin = try? workspace.plugins.applications.requireThread(item.entry.ref.typeID),
              let version = try plugin.bookmarkVersion?(item.entry.view) else { return nil }
        return workspace.preferences.threadReadHistory.unreadVersion(item.entry.ref, version: version)
    }

    func markRead(_ ref: ApplicationThreadRef, version: JSONText) throws {
        if try recordReadReceipt(ref, version: version) { refreshUnreadIndicators() }
    }

    func clearUnread(inTag id: String) {
        // Resolve the mounted choice again so a hold cannot acknowledge a tag
        // that moved out of the rail while the catalog or selection changed.
        guard let filter = selectedDirectory?.children.first(where: { $0.id == id }),
              filter.unreadCount > 0, let members = filterMembers[filter.selectionKey] else { return }
        let agents = members.threads.map { ApplicationThreadRef(threadID: $0, typeID: "agent") }
        var changed = false
        for ref in agents + members.applications {
            guard let version = unreadVersions[ref] else { continue }
            do {
                if try recordReadReceipt(ref, version: version) { changed = true }
            } catch { workspace.report(error) }
        }
        if changed { refreshUnreadIndicators() }
    }

    private func recordReadReceipt(_ ref: ApplicationThreadRef, version: JSONText) throws -> Bool {
        try workspace.preferences.threadReadHistory.markRead(ref, version: version)
        // A ready reader can still acknowledge an older document during a revision change.
        guard unreadVersions[ref] == version else { return false }
        unreadVersions.removeValue(forKey: ref)
        return true
    }

    private func refreshUnreadIndicators() {
        updateUnreadCounts()
        if browsingUnread { reconcile(captureMutation: true, refreshSelection: false) }
    }

    private func updateUnreadCounts() {
        refreshFilterIndicators(filters)
        selectedFilter = matchingFilter(tag: selectedTag, scope: selectedScope, kind: tagSelection?.kind)
    }

    private func applyReceiptNames() -> Bool {
        guard !matchedReceiptNames else { return false }
        let confirmed = workspace.preferences.threadReadHistory.confirmedReads(in: unreadVersions, matching: receiptNames)
        for ref in confirmed { unreadVersions.removeValue(forKey: ref) }
        matchedReceiptNames = true
        guard !confirmed.isEmpty else { return false }
        updateUnreadCounts()
        return true
    }

    private func refreshSharedReading() -> Bool {
        let changed = applyReceiptNames()
        requestSharedReading()
        return browsingUnread ? changed : collectionRanksChanged
    }

    private func requestSharedReading() {
        guard active else { return }
        if sharedReadingTask != nil { sharedReadingRequested = true; return }
        let history = workspace.preferences.threadReadHistory
        var inputs = OverviewReadingInputs()
        if !unreadVersions.isEmpty {
            let file = OverviewReadingFile(history.directoryURL)
            if file != checkedReadingInputs.receipts { inputs.receipts = file }
        }
        if browsingUnread {
            let file = OverviewReadingFile(history.recentReadsURL)
            if file != checkedReadingInputs.visits { inputs.visits = file }
        }
        if !applicationsByRef.isEmpty {
            let file = OverviewReadingFile(workspace.preferences.stateURL)
            if file != checkedReadingInputs.preferences { inputs.preferences = file }
        }
        guard !inputs.isEmpty else { return }
        let authority = snapshotAuthority, catalog = workspace.catalog.installGeneration
        let work = Task.detached(priority: .userInitiated) { [inputs] in inputs.load() }
        sharedReadingTask = Task { [weak self] in
            let result = await work.value
            guard let self, !Task.isCancelled, self.active else { return }
            self.sharedReadingTask = nil
            let requested = self.sharedReadingRequested
            self.sharedReadingRequested = false
            guard self.snapshotAuthority == authority, self.workspace.catalog.installGeneration == catalog else {
                self.requestSharedReading()
                return
            }
            let stale = self.installSharedReading(result, inputs: inputs)
            if requested || stale { self.requestSharedReading() }
        }
    }

    private func installSharedReading(_ result: OverviewSharedReading, inputs: OverviewReadingInputs) -> Bool {
        var stale = false, changed = false
        if let file = inputs.receipts {
            if !file.isCurrent { stale = true }
            else if case .success(let names) = result.names {
                checkedReadingInputs.receipts = file
                if receiptNames != names { receiptNames = names; matchedReceiptNames = false }
                changed = applyReceiptNames() && browsingUnread
            }
        }
        if let file = inputs.visits {
            if !file.isCurrent { stale = true }
            else if case .success(let values) = result.visits {
                checkedReadingInputs.visits = file
                workspace.preferences.threadReadHistory.installRecentAgentReads(values)
            }
        }
        if let file = inputs.preferences {
            if !file.isCurrent { stale = true }
            else if let reading = result.reading {
                do {
                    workspace.preferences.installReading(try reading.get())
                    checkedReadingInputs.preferences = file
                    changed = changed || collectionRanksChanged
                } catch { workspace.report(error) }
            }
        }
        if changed {
            if presentationActive && facts.overviewVisible { reconcile(captureMutation: true, refreshSelection: false) }
            else { presentationDirty = true }
        }
        return stale
    }

    func containsGlobalThread(_ id: JSONText) -> Bool { globalThreadIDs.contains(id) }

    private typealias CardEntry = (created: Double, index: Int, item: NativeOverviewItem)

    private func project(_ collection: NativeOverviewCollection, groupCollections: Bool = true) throws -> [NativeOverviewItem] {
        var entries: [CardEntry] = []
        for thread in collection.threads {
            let input = HarnessThreadInput(thread: thread, git: applicationFactories.gitStatus(thread))
            let projection: HarnessOverviewSnapshot
            if let cached = harnessCache[thread.id], cached.input == input { projection = cached }
            else { projection = try workspace.harnessHost.overview(input: input, availableColumns: HarnessOverviewCapacity.maximumColumns); harnessCache[thread.id] = projection }
            let token = "agent:\(thread.id.string):\(ObjectIdentifier(projection))"
            snapshots[token] = .harness(projection)
            entries.append((thread.createdAt, entries.count, .init(id: thread.id.string,
                columns: projection.envelope.footprint.columns, rows: projection.envelope.footprint.rows,
                structureKey: projection.envelope.structureKey.string,
                needsAttention: thread.observation.latestExecution?.status == .waitingForUser, presentationID: token,
                providesCardSurface: true)))
        }
        for application in collection.applications {
            let entry = application.entry
            let plugin = try workspace.plugins.applications.requireThread(entry.ref.typeID)
            let projection: ApplicationOverviewSnapshot
            let json = catalogApplicationJSON[entry.ref.threadID]!
            if let cached = applicationCache[entry.ref.threadID], cached.0 == json { projection = cached.1 }
            else {
                projection = try plugin.projectCard(entry: entry, availableColumns: HarnessOverviewCapacity.maximumColumns,
                    capabilities: applicationFactories.projectionCapabilities(plugin, entry))
                applicationCache[entry.ref.threadID] = (json, projection)
            }
            let token = "application:\(entry.ref.typeID.string):\(entry.ref.threadID.string):\(ObjectIdentifier(projection))"
            snapshots[token] = .application(plugin, projection)
            entries.append((entry.createdAt, entries.count, .init(id: entry.ref.threadID.string,
                columns: projection.envelope.footprint.columns, rows: projection.envelope.footprint.rows,
                structureKey: projection.envelope.structureKey.string, presentationID: token, providesCardSurface: true)))
        }
        entries.sort { a, b in
            return a.created == b.created ? a.index < b.index : a.created < b.created
        }
        if groupCollections {
            try groupApplications(collection.applications, in: &entries)
            projectedReadingRevision = workspace.preferences.collectionReadingRevision
        }
        return entries.map(\.item)
    }

    private func groupApplications(_ applications: [NativeOverviewApplicationEntry], in entries: inout [CardEntry]) throws {
        if projectedCollectionScene != browseSceneKey { collectionAgeSample = Date().timeIntervalSince1970 }
        projectedCollectionScene = browseSceneKey
        if browsingUnread {
            hasCollectionCandidates = false
            collectionSources.removeAll()
            return
        }
        let now = collectionAgeSample
        var plans: [(group: NativeOverviewCollectionBudget, plugin: AnyApplicationThreadPlugin,
                     providesCardSurface: Bool, snapshots: [ApplicationOverviewSnapshot])] = []
        var visitedTypes = Set<JSONText>()
        for application in applications where visitedTypes.insert(application.entry.ref.typeID).inserted {
            let typeID = application.entry.ref.typeID
            let plugin = try workspace.plugins.applications.requireThread(typeID)
            guard let policy = plugin.overviewCollection else { continue }
            let snapshotsForType = applications.filter { $0.entry.ref.typeID == typeID }.map { applicationCache[$0.entry.ref.threadID]!.1 }
            guard snapshotsForType.count >= 2 else { continue }
            let ranked = snapshotsForType.map { snapshot in
                let entry = snapshot.entry
                let rank = heldCollectionRanks[entry.ref] ?? (isIdle(entry, now: now), reading(entry.ref)?.lastQualifiedAt)
                let qualified = rank.qualifiedAt
                return (snapshot: snapshot, qualified: qualified != nil, idle: rank.idle,
                        priority: qualified ?? entry.createdAt / 1000)
            }.sorted { a, b in
                if a.idle != b.idle { return a.idle }
                if a.qualified != b.qualified { return !a.qualified }
                return a.priority < b.priority
            }
            let id = "\u{0}application-collection:\(plugin.id.string):\(browseSceneKey)"
            let card = NativeOverviewMember(id: id, columns: policy.footprint.columns, rows: policy.footprint.rows)
            plans.append((.init(card: card, rankedIDs: ranked.map { $0.snapshot.entry.ref.threadID.string },
                                idleCount: ranked.prefix(while: { $0.idle }).count), plugin, policy.providesCardSurface, snapshotsForType))
        }
        let counts = plans.isEmpty ? [] : try NativeOverviewCollectionBudget.memberCounts(in: entries.map { $0.item.member },
            groups: plans.map(\.group), windowSize: collectionWindowSize)
        hasCollectionCandidates = !plans.isEmpty
        collectionSources.removeAll()
        for (plan, count) in zip(plans, counts) where count > 0 {
            let card = plan.group.card
            let ids = Set(plan.group.rankedIDs.prefix(count))
            let members = plan.snapshots.filter { ids.contains($0.entry.ref.threadID.string) }
            let token = card.id + ":" + members.map { String(describing: ObjectIdentifier($0)) }.joined(separator: ",")
            snapshots[token] = .collection(plan.plugin, members)
            for member in members { collectionSources[member.entry.ref] = card.id }
            let origin = entries.firstIndex { ids.contains($0.item.id) }!
            entries[origin].item = .init(id: card.id, columns: card.columns, rows: card.rows,
                structureKey: "application-collection", presentationID: token,
                providesCardSurface: plan.providesCardSurface)
            entries.removeAll { ids.contains($0.item.id) }
        }
    }

    private func pruneSnapshots() {
        let used = retainedPresentationIDs.union(content.retainedPresentationIDs)
            .union(items.map(\.presentationID)).union(revisions.flatMap { $0.items.map(\.presentationID) })
        snapshots = snapshots.filter { used.contains($0.key) }
    }

    private func appendAction(_ fields: [JSONText: JSONValue]) {
        var fields = fields
        fields["at"] = .number(Date().timeIntervalSince1970 * 1000)
        actions.append(.object(fields)); actions = Array(actions.suffix(20)); actionSequence += 1
    }

    private func publishContext() {
        guard active else { return }
        var fields: [JSONText: JSONValue] = [
            "overviewVisible": .bool(facts.overviewVisible), "mokuOpen": .bool(false), "settingsOpen": .bool(facts.settingsOpen),
            "selectedThread": facts.selectedThread?.json ?? .null, "followUpThread": facts.followUpThread?.json ?? .null,
            "focused": .bool(facts.focused), "documentVisible": .bool(facts.documentVisible), "view": .text("default"),
            "selectedTag": (selectedFilter?.tag ?? selectedTag).nonEmpty.map(JSONValue.text) ?? .null,
            "selectedScope": (selectedFilter?.scope ?? selectedScope).nonEmpty.map(JSONValue.text) ?? .null,
            "filters": .array(filterContextFacts), "recentActions": .array(actions)]
        let factKey = JSONValue.array([.text(contextID), .object(fields), .integer(actionSequence)])
        guard factKey != committedFacts else { return }
        committedFacts = factKey
        contextRevision += 1
        fields["contextId"] = .text(contextID); fields["revision"] = .integer(contextRevision)
        let context = JSONValue.object(fields)
        committedContext = context
        let previous = publication, client = workspace.client
        publication = Task { await previous?.value; try? await client.updateOverviewContext(context) }
    }

    public func receiveFilter(_ request: JSONValue) {
        guard active, let requestID = request["requestId"]?.stringValue else { return }
        publishContext()
        Task { [weak self] in
            guard let self, self.active, let before = self.committedContext else { return }
            var status = self.filterStatus(request, context: before)
            if status == nil || status == "unchanged" {
                let claimed = (try? await self.workspace.client.claimOverviewFilter(requestID)) ?? false
                guard self.active else { return }
                self.publishContext()
                status = claimed && self.committedContext != nil ? self.filterStatus(request, context: self.committedContext!) : "unavailable"
                if status == nil {
                    let scope = request["scope"]?.stringValue ?? ""
                    self.selectTagValue(request["tag"]?.stringValue ?? "", scope: scope)
                    status = self.committedContext?["selectedTag"] == request["tag"] && (scope.isEmpty || self.selectedScope == scope)
                        ? "applied" : "unavailable"
                }
            }
            guard let context = self.committedContext else { return }
            try? await self.workspace.client.acknowledgeOverviewFilter(.object([
                "requestId": .text(requestID), "status": .text(status ?? "unavailable"), "context": context]))
        }
    }

    private func filterStatus(_ request: JSONValue, context: JSONValue) -> String? {
        guard facts.available, workspace.connection == .connected,
              let expiry = request["expiresAt"]?.numberValue, Date().timeIntervalSince1970 * 1000 < expiry else { return "unavailable" }
        guard request["contextId"] == context["contextId"], request["revision"] == context["revision"] else { return "stale" }
        let scope = request["scope"]?.stringValue ?? ""
        if request["tag"] == .null { return selectedFilter == nil ? "unchanged" : "unavailable" }
        guard allFilters.contains(where: { .text($0.tag) == request["tag"] && (scope.isEmpty || $0.scope == scope) }) else {
            return "unavailable"
        }
        // An explicit tag request can leave a preset even if the tag is already in context.
        return !browsingUnread && tagSelection?.runningTag != true && request["tag"] == context["selectedTag"]
            && (scope.isEmpty || scope == selectedScope) ? "unchanged" : nil
    }

    public func stop() async {
        applicationReadDeadline?.cancel()
        sharedReadingTask?.cancel()
        sharedReadingTask = nil
        active = false
        if workspace.preferences.hasQueuedWrites {
            // Preserve the final ordered close before the visit is torn down.
            await withCheckedContinuation { continuation in
                workspace.preferences.whenWritable { continuation.resume() }
            }
        }
        collectionSources.removeAll(); collectionSelections.removeAll(); unsavedReading.removeAll()
        collectionReadingOwners.removeAll(); heldCollectionRanks.removeAll()
        applicationReadDeadline?.cancel(); applicationReadDeadline = nil
        applicationVisit = nil
        await publication?.value
        try? await workspace.client.updateOverviewContext(nil)
        content.stop()
        snapshots.removeAll(); revisions.removeAll(); harnessCache.removeAll(); applicationCache.removeAll(); directoryTags.removeAll()
        membershipFacts = nil; membershipIndex = .init(); applicationsByRef.removeAll()
        statusHiddenThreads.removeAll(); untaggedRunningIDs.removeAll()
        previouslyTagged.removeAll()
        deferredFirstTag = nil
        unreadVersions.removeAll(); activeThreadIDs.removeAll()
        globalThreadIDs.removeAll(); globalConversationCount = nil; hasEstablishedConversation = false
        applicationRecords = .init(); catalogIDs.removeAll()
        globalApplicationIDs.removeAll(); establishedThreadIDs.removeAll(); pendingInsertedIDs.removeAll()
    }
}

private extension String { var nonEmpty: String? { isEmpty ? nil : self } }
