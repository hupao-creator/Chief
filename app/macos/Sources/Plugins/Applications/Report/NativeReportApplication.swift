import Foundation
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

@MainActor public enum NativeReportApplication {
    public static func make() throws -> ApplicationPluginModule {
        let manifest = try ApplicationPluginManifest(id: "report", displayName: "Super Thread Agent", contributes: .init(
            backgroundAgents: ["report.agent"], threadTypes: ["report.document"], settings: ["report.settings"],
            collections: ["report.records"], queries: ["report.read", "report.list", "report.html", "report.cover", "report.relations", "report.context"], commands: ["report.create", "report.update", "report.unlink"]))
        return try ApplicationPluginModule(manifest: manifest, threads: [AnyApplicationThreadPlugin(ReportThreadPlugin())],
                                           settings: [AnyApplicationSettingsPlugin(ReportSettingsPlugin())])
    }
}

@MainActor private struct ReportThreadPlugin: ApplicationThreadPlugin {
    private let coverCache = NativeReportCoverCache()
    private let coverStarts = NativeReportCoverStarts()
    var type: ApplicationValueKey<NativeReportView> { NativeReportContracts.thread }
    var requires: [ApplicationCapabilityRequirement] {
        [ApplicationCapabilities.executionReferencesUI.requirement, ApplicationCapabilities.threadUserActions.requirement,
         ApplicationCapabilities.isolatedHTML.requirement]
    }
    var bookmarkVersion: KeyPath<NativeReportView, JSONText>? { \.contentRevision }
    var overviewCollection: ApplicationOverviewCollectionPolicy? {
        .init(footprint: .init(columns: 1, rows: 2))
    }
    func estimatedReadingSeconds(entry: ApplicationThreadCatalogEntry<NativeReportView>) -> TimeInterval {
        TimeInterval(entry.view.readingSeconds)
    }
    func collectionCard(props: [ApplicationThreadProps<NativeReportView>], initialSelection: ApplicationThreadRef?, active: Bool,
                        onSelection: @escaping (ApplicationThreadRef) -> Void,
                        openThread: @escaping (ApplicationThreadRef) -> Void) -> AnyView {
        AnyView(NativeReportCollection(props: props, initialSelection: initialSelection, active: active,
                                       onSelection: onSelection, openThread: openThread)
            .environment(\.nativeReportCoverCache, coverCache))
    }
    func projectCard(entry: ApplicationThreadCatalogEntry<NativeReportView>, availableColumns: Int,
                     capabilities: ApplicationCapabilityAccess<ApplicationProjectionPhase>) throws -> HarnessOverviewProjection<NativeReportCardProjection> {
        .init(footprint: .init(columns: 1, rows: entry.view.hasCover ? 2 : 1), structureKey: entry.view.hasCover ? "report:1x2:cover" : "report:1x1", excerpt: entry.view.shortDescription,
              view: .init(previewText: entry.view.shortDescription, relatedThreadCount: entry.view.relatedExecutions.count))
    }
    func card(props: ApplicationThreadProps<NativeReportView>, projection: NativeReportCardProjection, openThread: @escaping () -> Void) -> some View {
        NativeReportCard(props: props, projection: projection, openThread: openThread)
            .environment(\.overviewReportCoverStarts, coverStarts)
            .environment(\.nativeReportCoverCache, coverCache)
    }
    func detail(props: ApplicationThreadProps<NativeReportView>) -> some View {
        NativeReportDetail(props: props).id(props.entry.ref)
    }
}

@MainActor private struct ReportSettingsPlugin: ApplicationSettingsPlugin {
    var key: ApplicationValueKey<ApplicationBackgroundExecutionSettings> { nativeBackgroundSettingsKey("report.settings", owner: "report") }
    let label: JSONText = "Super Thread Agent"
    let requires = [ApplicationCapabilities.backgroundConfigurationUI.requirement]
    func settings(props: ApplicationSettingsProps<ApplicationBackgroundExecutionSettings>) -> some View {
        NativeBackgroundSettingsView(props: props,
            description: applicationText(props.locale, "按目录范围自动整理和更新 Super Thread，共用此处的执行设置。", "Organize and update Super Threads within each directory scope using these shared execution settings."))
    }
}

private struct NativeReportHTML: View {
    let props: ApplicationThreadProps<NativeReportView>
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            switch Result(catching: { () throws -> (ApplicationIsolatedHTML, ApplicationHTMLSource) in
                let capability = try props.context.capabilities.require(ApplicationCapabilities.isolatedHTML)
                let source = try ApplicationHTMLSource(query: NativeReportContracts.html, input: props.entry.ref.threadID,
                                                      contentRevision: props.entry.view.contentRevision)
                return (capability, source)
            }) {
            case .failure(let error): NativeApplicationFailure(message: error.localizedDescription)
            case .success(let (capability, source)):
                // The surface owns loading errors and Retry for this visit.
                capability.surface(source: source) { _ in }
            }
        }
    }
}

struct NativeReportDetail: View {
    private struct Opening {
        struct Edge {
            let source: ApplicationExecutionRef
            let destination: ApplicationExecutionRef
            let direction: NativeReportExecutionDirection
        }
        let id = UUID()
        let selection: UUID
        let reference: ApplicationExecutionRef
        let edge: Edge?
    }

    let props: ApplicationThreadProps<NativeReportView>
    @State private var references: [ApplicationExecutionPresentation] = []
    @State private var opening: Opening?
    @State private var relations: NativeReportRelations?
    @State private var relationsRefresh = 0
    @State private var relationsLoading = false
    @State private var relationsPending = false
    @State private var relationsFailure: String?
    @State private var unsubscribe: (() -> Void)?
    @State private var failure: String?
    @State private var localSidecards = NativeReportSidecardPresentation()
    @State private var entranceAdmitted = false
    @Environment(\.nativeVimNavigation) private var vim
    @State private var referencesRevealed = false
    @State private var excerpts: [JSONText: String] = [:]
    @Environment(\.nativeReportSidecards) private var sharedSidecards
    @FocusState private var launcherFocused: Bool
    @Environment(\.nativeReadingEntranceReady) private var entranceReady
    @Environment(\.nativeReadingAuxiliarySuppressed) private var suppressed
    @Environment(\.nativeReportPanelReturn) private var returning
    @Environment(\.nativeReadingAuxiliaryLauncherPosition) private var launcherPosition
    private var locale: JSONText { props.context.locale }
    private var sidecards: NativeReportSidecardPresentation { sharedSidecards ?? localSidecards }
    private var selected: ApplicationExecutionRef? { sidecards.selectedExecution }
    private var expanded: Bool { sidecards.active == .relatedExecutions }
    var body: some View {
        let excerptSources = Set(references.compactMap { $0.preview?.excerpt }.filter { !$0.codeUnits.isEmpty })
        let excerptsReady = excerptSources.isSubset(of: excerpts.keys)
        let peeking = vim?.numbers == .sources && entranceAdmitted && sidecards.admitted && !suppressed && returning == nil
        let transientList = peeking && (!expanded || selected != nil)
        let excerptPreparation = (expanded || peeking) && !suppressed && returning == nil ? excerptSources : nil
        let listVisible = excerptsReady && referencesRevealed
        GeometryReader { geometry in
            let layout = NativeSidecardWorkspaceGeometry(size: geometry.size, open: expanded,
                preferredWidth: selected == nil ? 0.3 : 0.5)
            let source = launcherPosition.map { CGRect(x: $0.x - 21, y: $0.y - 21, width: 42, height: 42) }
            ZStack(alignment: .topLeading) {
                NativeReportHTML(props: props)
                    .onPreferenceChange(NativeApplicationHTMLReadinessKey.self) { readiness in
                        guard let readiness else { sidecards.updateDocument(nil); return }
                        guard readiness.thread == props.entry.ref,
                              readiness.source.contentRevision == props.entry.view.contentRevision else { return }
                        sidecards.updateDocument(readiness)
                    }
                    .modifier(NativeReportDocumentFrame(size: CGSize(width: layout.mainWidth, height: layout.mainHeight)))
                VStack(alignment: .leading, spacing: 0) {
                    if let selected {
                        let visit = sidecards.executionVisit
                        let connection = sidecards.connection
                        let direction = connection != nil || sidecards.continuedExecution ? .next : sidecards.edgeDirection
                        let awaitingReceipt = connection.map { $0.destination == nil } ?? false
                        NativeReportExecutionScroll(visit: sidecards.pageVisit, direction: direction,
                            active: expanded && !suppressed && returning == nil,
                            connection: awaitingReceipt || !sidecards.executionReady ? connection : nil,
                            onReady: { sidecards.admitExecution(visit: visit) }) {
                            if !awaitingReceipt { execution(selected).id(selected) }
                        }
                            .modifier(executionEdges)
                            .overlay(alignment: .topLeading) {
                                Button { if !sidecards.retainingForReturn { sidecards.selectExecution(nil) } } label: {
                                    Image(systemName: "chevron.left")
                                        .font(.system(size: 12, weight: .semibold))
                                        .frame(width: 36, height: 36)
                                        .contentShape(Circle())
                                        .glassEffect(.regular.interactive(), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(applicationText(locale, "返回关联执行", "Back to related executions"))
                                .padding(12)
                            }
                    } else {
                        referencesContent(visible: expanded && !suppressed && listVisible)
                            .opacity(listVisible ? 1 : 0)
                            .allowsHitTesting(listVisible)
                            .disabled(!listVisible)
                            .accessibilityHidden(!listVisible)
                            .overlay {
                                if expanded && !suppressed && !excerptsReady {
                                    NativeSurfaceLoading()
                                }
                            }
                    }
                }
                .environment(\.nativeReadingNavigation, nil)
                // Selection animates the shell, not insertion/removal or the
                // initial native layout of its newly mounted execution reader.
                // Later reader-owned animation transactions remain independent.
                .transaction(value: selected) { $0.animation = nil }
                .clipShape(RoundedRectangle(cornerRadius: 21))
                .modifier(NativeSidecardFold(progress: expanded ? 1 : 0, source: source,
                    destination: CGRect(x: layout.surfaceX, y: layout.surfaceY,
                        width: layout.surfaceWidth, height: layout.surfaceHeight),
                    frameIdentifier: "report-executions-sidecard", reportReturn: true))
                // Retain the execution reader while folded, but exclude native
                // controls and accessibility until this surface is expanded.
                .allowsHitTesting(expanded && !suppressed)
                .disabled(!expanded || suppressed)
                .accessibilityHidden(!expanded || suppressed)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(applicationText(locale, "关联执行", "Related executions"))
            }
            .overlay(alignment: .trailing) {
                if transientList {
                    referencesContent(visible: true)
                        .frame(width: max(min(300, geometry.size.width), geometry.size.width * 0.34))
                        .background(NativePalette.thread.surface.swiftUI, in: RoundedRectangle(cornerRadius: 22))
                }
            }
            .animation(NativeSidecardTiming.foldAnimation, value: expanded)
            .animation(NativeSidecardTiming.foldAnimation, value: selected)
            .animation(NativeSidecardTiming.foldAnimation, value: layout.stacked)
            .background {
                NativeReadingEntranceStage(enabled: entranceReady && !suppressed && !entranceAdmitted) {
                    entranceAdmitted = true
                    sidecards.updateLayout(ready: entranceReady, suppressed: suppressed, retainingForReturn: returning != nil)
                }
            }
            .preference(key: NativeReportExecutionInputKey.self,
                value: expanded && !suppressed && returning == nil ? sidecards.composerExecution.map {
                    NativeReportExecutionInput(reference: $0, frame: CGRect(x: layout.surfaceX, y: layout.surfaceY,
                        width: layout.surfaceWidth, height: layout.surfaceHeight), ready: sidecards.connection != nil || (sidecards.executionReady && sidecards.inputReady))
                } : nil)
        }
        .onAppear { subscribeReferences(); refresh() }
        .onDisappear { unsubscribe?(); unsubscribe = nil; sidecards.cancel(); entranceAdmitted = false }
        .onChange(of: expanded) { _, open in
            if open { refresh() }
        }
        .onChange(of: expanded && !suppressed && selected == nil && excerptsReady, initial: true) { _, ready in
            if ready && !referencesRevealed {
                withAnimation(.easeOut(duration: 0.2)) { referencesRevealed = true }
            }
        }
        .task(id: excerptPreparation) {
            guard let sources = excerptPreparation else { return }
            // Keep prepared text with the Report, across replacements of the
            // list by the execution reader. Publish only a complete source set.
            var prepared = excerpts.filter { sources.contains($0.key) }
            for source in sources where prepared[source] == nil {
                let text = await NativeMarkdownSummary.plainText(source.string, limit: 600)
                guard !Task.isCancelled else { return }
                prepared[source] = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            if !Task.isCancelled, prepared != excerpts { excerpts = prepared }
        }
        .onChange(of: [entranceReady && entranceAdmitted && !suppressed, returning != nil]) { _, _ in
            sidecards.updateLayout(ready: entranceReady && entranceAdmitted && !suppressed,
                suppressed: suppressed, retainingForReturn: returning != nil)
            if returning == nil { refresh() }
        }
        .onChange(of: props.entry.view.contentRevision) { _, _ in
            if !sidecards.admitted { sidecards.updateDocument(nil) }
        }
        .onChange(of: props.entry.view.relatedExecutions) { _, _ in subscribeReferences(); refresh() }
        .onChange(of: props.entry.revision) { _, _ in
            if opening?.edge != nil { opening = nil }
            refresh()
        }
        .task(id: relationsRefresh) {
            // The long-lived subscription only invalidates State. Read from
            // this render's props, never the report captured at subscription.
            refreshReferences()
            guard expanded, !suppressed else { return }
            relationsLoading = true; relationsPending = false
            defer {
                relationsLoading = false
                if relationsPending, !Task.isCancelled { relationsRefresh += 1 }
            }
            do {
                let result = try await props.context.domain.query(NativeReportContracts.relations,
                    input: props.entry.ref.threadID, lifetime: props.context.lifetime)
                try Task.checkCancellation()
                guard matchesReport(result) else { return }
                relations = result; relationsFailure = nil
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                relations = nil; relationsFailure = error.localizedDescription
            }
        }
        .task(id: opening?.id) {
            guard let request = opening else { return }
            defer { if opening?.id == request.id { opening = nil } }
            guard expanded, !suppressed, !sidecards.retainingForReturn, sidecards.selectionID == request.selection else { return }
            do {
                // Resolve at click or release, independently of the report's evidence
                // reference and the possibly older list snapshot.
                let result = try await props.context.domain.query(NativeReportContracts.relations,
                    input: props.entry.ref.threadID, lifetime: props.context.lifetime)
                try Task.checkCancellation()
                guard expanded, !suppressed, !sidecards.retainingForReturn,
                      sidecards.selectionID == request.selection, opening?.id == request.id else { return }
                let matches = matchesReport(result)
                if matches { relations = result; relationsFailure = nil }
                if let edge = request.edge {
                    guard matches, executionEdgeSource == edge.source else { return }
                    let neighbors = executionNeighbors(of: edge.source, in: result)
                    let target = edge.direction == .previous ? neighbors.previous : neighbors.next
                    // If a refresh changed what the strip offered, leave this
                    // visit in place. A new pull can offer the updated neighbor.
                    guard target?.reference == request.reference, target?.openingExecution == edge.destination else { return }
                    sidecards.selectExecution(edge.destination, position: .executionStart, edgeDirection: edge.direction)
                    return
                }
                guard result.reportID == props.entry.ref.threadID,
                      let destination = result.items.first(where: { $0.reference == request.reference })?.openingExecution else {
                    failure = applicationText(locale, "此 Thread 暂无可用执行。", "No execution is available for this Thread.")
                    return
                }
                sidecards.selectExecution(destination)
            } catch is CancellationError {} catch {
                guard !Task.isCancelled, expanded, !suppressed,
                      !sidecards.retainingForReturn, sidecards.selectionID == request.selection, opening?.id == request.id else { return }
                if request.edge == nil { failure = error.localizedDescription }
                else { DevDiagnostics.failure("report.edge_open", error) }
            }
        }
        .preference(key: NativeReadingAuxiliaryToolbarKey.self, value: AnyView(
            NativeSidecardToggle(expanded: expanded || sidecards.pending == .relatedExecutions,
                label: applicationText(locale, "关联执行", "Related executions"), action: {
                    sidecards.toggle(.relatedExecutions)
                    launcherFocused = !expanded
                }) {
                    NativeIcon(name: "PanelRight", size: 17, strokeWidth: 1.8)
                }
                .focused($launcherFocused)
                .disabled(!entranceAdmitted || suppressed)
                .accessibilityIdentifier("sidecard-toggle-report-executions")
        ))
        .preference(key: NativeReadingAuxiliaryBackKey.self, value: auxiliaryBack)
    }

    private func matchesReport(_ result: NativeReportRelations) -> Bool {
        result.reportID == props.entry.ref.threadID && result.revision == props.entry.revision
            && result.items.map(\.reference) == props.entry.view.relatedExecutions
    }

    private var executionEdgeSource: ApplicationExecutionRef? {
        guard expanded, !suppressed, returning == nil, !sidecards.retainingForReturn,
              sidecards.executionReady, sidecards.inputReady, sidecards.connection == nil else { return nil }
        return sidecards.inputExecution
    }

    private func executionNeighbors(of source: ApplicationExecutionRef, in relations: NativeReportRelations)
        -> (previous: NativeReportRelation?, next: NativeReportRelation?) {
        let listed = Set(references.filter { !$0.missing }.map(\.reference))
        let openable = relations.items.filter { listed.contains($0.reference) && $0.openingExecution != nil }
        guard let index = openable.firstIndex(where: { $0.reference.thread == source.thread }) else { return (nil, nil) }
        return (index > 0 ? openable[index - 1] : nil, openable.dropFirst(index + 1).first)
    }

    private var executionEdges: NativeReportExecutionEdges {
        guard opening == nil, let source = executionEdgeSource else {
            return .init(source: nil, previous: nil, next: nil) { _, _ in }
        }
        let neighbors = relations.flatMap { $0.revision == props.entry.revision ? executionNeighbors(of: source, in: $0) : nil }
            ?? (previous: nil, next: nil)
        let targets = [neighbors.previous?.openingExecution, neighbors.next?.openingExecution].compactMap { $0 }
        let presentations = (try? props.context.capabilities.require(ApplicationCapabilities.executionReferencesUI)
            .read(targets)) ?? []
        func presentation(for relation: NativeReportRelation?) -> ApplicationExecutionPresentation? {
            presentations.first { $0.reference == relation?.openingExecution && !$0.missing }
        }
        return .init(source: source, previous: presentation(for: neighbors.previous), next: presentation(for: neighbors.next)) { destination, direction in
            guard opening == nil, executionEdgeSource == source else { return }
            if destination.thread == source.thread {
                sidecards.selectExecution(destination, position: .executionStart, edgeDirection: direction)
                return
            }
            guard let target = direction == .previous ? neighbors.previous : neighbors.next else { return }
            opening = Opening(selection: sidecards.selectionID, reference: target.reference,
                edge: .init(source: source, destination: destination, direction: direction))
        }
    }

    private func referencesContent(visible: Bool) -> some View {
        NativeScrollView {
            GlassEffectContainer(spacing: 8) {
                VStack(alignment: .leading, spacing: 14) {
                    if opening != nil { ProgressView().controlSize(.small) }
                    if let failure { Text(failure).foregroundStyle(.red) }
                    if let relationsFailure { Text(relationsFailure).foregroundStyle(.red) }
                    if references.isEmpty {
                        Text(applicationText(locale, "暂无关联执行", "No related executions"))
                            .foregroundStyle(.secondary).padding(12)
                    }
                    ForEach(references, id: \.reference) { item in
                        let open = {
                            guard !sidecards.retainingForReturn, !item.missing, opening == nil else { return }
                            if !expanded { sidecards.open(.relatedExecutions) }
                            guard sidecards.active == .relatedExecutions else { return }
                            failure = nil
                            opening = Opening(selection: sidecards.selectionID, reference: item.reference, edge: nil)
                        }
                        NativeReportExecutionRow(item: item, locale: locale, logo: { id in
                            try props.context.capabilities.require(ApplicationCapabilities.executionReferencesUI).logo(id, 12)
                        },
                            relation: relations?.revision == props.entry.revision ? relations?.items.first(where: { $0.reference == item.reference }) : nil,
                            excerpt: item.preview.flatMap { excerpts[$0.excerpt] } ?? "",
                            visible: visible, open: open)
                        .nativeNumberTarget(.sources, id: item.reference, title: item.title.string, available: {
                            visible && !item.missing && opening == nil && !sidecards.retainingForReturn
                                && props.entry.view.relatedExecutions.contains(item.reference)
                                && (relations?.items.first { $0.reference == item.reference }.map { $0.openingExecution != nil } ?? true)
                        }, open: open)
                        .disabled(opening != nil)
                    }
                }.padding(16)
            }
        }
    }

    private var auxiliaryBack: NativeReadingAuxiliaryBackAction? {
        // The reference list belongs to the Report's default view. Only an
        // explicitly opened execution adds a nested Back step.
        guard let reference = selected, expanded || sidecards.pending == .relatedExecutions else { return nil }
        let selectionID = sidecards.selectionID
        let referenceID = reference.thread.threadID.string + ":" + reference.executionID.string
        return NativeReadingAuxiliaryBackAction(id: selectionID.uuidString + referenceID) {
            guard !sidecards.retainingForReturn, selectionID == sidecards.selectionID, reference == selected,
                  sidecards.active == .relatedExecutions || sidecards.pending == .relatedExecutions else { return }
            if expanded { sidecards.selectExecution(nil) }
            else { sidecards.close(); launcherFocused = true }
        }
    }

    private func refresh() {
        guard !sidecards.retainingForReturn else { return }
        invalidateRelations()
        refreshReferences()
    }
    private func subscribeReferences() {
        unsubscribe?(); unsubscribe = nil
        do {
            unsubscribe = try props.context.capabilities.require(ApplicationCapabilities.executionReferencesUI)
                .subscribe(props.entry.view.relatedExecutions, invalidateRelations)
        } catch {
            DevDiagnostics.failure("report.reference_subscription", error)
            failure = error.localizedDescription
        }
    }
    private func invalidateRelations() {
        if relationsLoading { relationsPending = true }
        else { relationsRefresh += 1 }
    }
    private func refreshReferences() {
        guard !sidecards.retainingForReturn else { return }
        do {
            references = try props.context.capabilities.require(ApplicationCapabilities.executionReferencesUI).read(props.entry.view.relatedExecutions)
            // List clicks can select a newer execution than the cited one.
            // Retain it while its Thread remains linked; accepted continuations
            // belong to this visit even if the authored list later changes.
            if let selected, !sidecards.continuedExecution,
               !references.contains(where: { $0.reference.thread == selected.thread && !$0.missing }) {
                sidecards.selectExecution(nil)
            }
            failure = nil
        } catch {
            DevDiagnostics.failure("report.reference_projection", error)
            failure = error.localizedDescription
        }
    }
    @ViewBuilder private func execution(_ reference: ApplicationExecutionRef) -> some View {
        switch Result(catching: { try props.context.capabilities.require(ApplicationCapabilities.executionReferencesUI).execution(reference) }) {
        case .success(let view): view
        case .failure(let error): NativeApplicationFailure(message: error.localizedDescription).nativeReadingContentReady()
        }
    }
}

/// HTML must receive the shell's presented size, not its final size ahead of
/// travel: a centered responsive page otherwise jumps before the shell moves.
/// Keep interpolation below the retained document so only its viewport relayouts.
private struct NativeReportDocumentFrame: ViewModifier, @MainActor Animatable {
    var size: CGSize
    @Environment(\.nativeReportPanelReturn) private var returning
    @State private var presentation = ReportDocumentPresentation()

    var animatableData: CGSize.AnimatableData {
        get { size.animatableData }
        set { size.animatableData = newValue }
    }

    func body(content: Content) -> some View {
        let size = presentation.size(size, retaining: returning != nil)
        content
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .nativeReadingPanelViewport(topInset: 8, balancedVerticalInsets: true)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(NativePalette.thread.canvas.swiftUI, in: RoundedRectangle(cornerRadius: 22))
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(NativePalette.thread.line.swiftUI.opacity(0.6)))
            // `size` already contains this animation frame's interpolation.
            // A second implicit animation would put WebKit behind its shell.
            .transaction(value: size) { $0.animation = nil }
            .nativeReportMainReturn(size: size)
    }
}

/// A render-only memo, not observable application state. Save the interpolated
/// size below the animation boundary so Close during width travel retains the
/// last presented document layout instead of snapping to its destination width.
@MainActor private final class ReportDocumentPresentation {
    private var presented: CGSize?
    func size(_ proposed: CGSize, retaining: Bool) -> CGSize {
        if !retaining || presented == nil { presented = proposed }
        return presented ?? proposed
    }
}
