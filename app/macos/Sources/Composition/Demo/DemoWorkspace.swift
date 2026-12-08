import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import ChiefUI
import SwiftUI

/// Renderer composition only. This graph contains no profile, Runtime client or host file services.
@MainActor
private struct DemoCatalog {
    @MainActor enum Card {
        case report(DemoReport)
        case agent(DemoThread, HarnessOverviewSnapshot)

        var id: String {
            switch self {
            case .report(let report): report.snapshot.entry.ref.threadID.string
            case .agent(let sample, _): sample.thread.id.string
            }
        }
        var title: String {
            switch self {
            case .report(let report): report.snapshot.entry.title.string
            case .agent(let sample, _): sample.thread.title.string
            }
        }
        var directory: JSONText {
            switch self {
            case .report(let report): report.source.thread.directoryTag
            case .agent(let sample, _): sample.thread.directoryTag
            }
        }
        var scope: JSONText {
            switch self {
            case .report(let report): report.source.thread.directoryScope
            case .agent(let sample, _): sample.thread.directoryScope
            }
        }
        var tagEmojis: [JSONText: JSONText] {
            switch self {
            case .report(let report): report.snapshot.entry.tags.tagEmojis
            case .agent(let sample, _): sample.thread.tagEmojis
            }
        }
        var running: Bool {
            if case .agent(let sample, _) = self { return sample.thread.observation.isExecutionActive }
            return false
        }
        var footprint: HarnessOverviewFootprint {
            switch self {
            case .report(let report): report.snapshot.envelope.footprint
            case .agent(_, let snapshot): snapshot.envelope.footprint
            }
        }
    }

    let cards: [Card]
    let filters: [NativeOverviewFilter]
    let harness: AnyHarnessPlugin
    let plugins: NativePluginComposition

    init() throws {
        plugins = try NativePlugins.make()
        let harness = try plugins.harnesses.require("codex")
        self.harness = harness
        let now = floor(Date().timeIntervalSince1970 * 1000)
        let plugin = try plugins.applications.requireThread("report.document")
        let boards = [DemoSample.checkout, DemoSample.api, DemoSample.launch]
        var cards: [Card] = []
        for samples in boards {
            for (index, sample) in samples.enumerated() {
                let thread = try DemoThread(sample, at: now - Double(index + 1) * 120_000)
                // A report occupies its cited execution’s place on the board.
                if let story = sample.report {
                    cards.append(.report(try DemoReport(story, plugin: plugin, source: thread, harness: harness)))
                } else {
                    let snapshot = try harness.projectOverview(input: thread.input, availableColumns: HarnessOverviewCapacity.maximumColumns)
                    cards.append(.agent(thread, snapshot))
                }
            }
        }
        self.cards = cards
        var seen = Set<JSONText>()
        filters = cards.compactMap { card in
            guard seen.insert(card.scope).inserted else { return nil }
            let members = cards.filter { $0.scope == card.scope }
            let emojis = members.reduce(into: [JSONText: JSONText]()) { $0.merge($1.tagEmojis) { first, _ in first } }
            let children: [NativeOverviewFilter] = emojis.sorted { $0.key.string < $1.key.string }.map { tag, emoji in
                let matching = members.filter { $0.tagEmojis[tag] != nil }
                return .init(tag: tag.string, displayTag: SemanticTagLabel.display(name: tag.string, emoji: emoji.string),
                    emoji: emoji.string, scope: card.scope.string, count: matching.count, hasActiveTasks: matching.contains(where: \.running))
            }
            return .init(tag: card.directory.string, scope: card.scope.string, count: members.count,
                isDirectory: true, children: children, hasActiveTasks: members.contains(where: \.running))
        }
    }
}

@MainActor @Observable public final class DemoOverviewSelection {
    private var directories: [String] = []
    private var selectedDirectory: String?
    private var choices: [String: NativeOverviewRailChoice] = [:]
    private let onInput: () -> Void

    public init(onInput: @escaping () -> Void = {}) { self.onInput = onInput }

    public var directoryID: String? { selectedDirectory ?? directories.first }
    public func choice(in directory: String) -> NativeOverviewRailChoice? { choices[directory] }

    fileprivate func mount(_ filters: [NativeOverviewFilter]) { directories = filters.map(\.id) }

    fileprivate func selectDirectory(_ id: String) {
        onInput()
        if directoryID == id { choices.removeValue(forKey: id) }
        selectedDirectory = id
    }

    fileprivate func selectRail(_ choice: NativeOverviewRailChoice, in directory: String) {
        guard directory == directoryID else { return }
        onInput()
        choices[directory] = choice
    }

    public func stepDirectory(forward: Bool) -> Bool {
        guard let index = directories.firstIndex(where: { $0 == directoryID }) else { return false }
        let next = index + (forward ? 1 : -1)
        if directories.indices.contains(next) { selectDirectory(directories[next]) }
        return true
    }
}

public struct DemoWorkspace: View {
    @State private var catalog = Result { try DemoCatalog() }
    @State private var general = NativeGeneralPreferences()
    @State private var canvas = NativeOverviewCanvasState()
    @State private var reportSidecards = NativeReportSidecardPresentation()
    @State private var shell = DemoWorkspaceShell()
    @State private var selection: DemoOverviewSelection
    @State private var reading: DemoCatalog.Card?
    @State private var reportExecution: ApplicationExecutionRef?
    @State private var reportExecutionBack: (() -> Void)?
    @State private var sourceFrame: CGRect?
    @Environment(\.colorScheme) private var scheme
    private let locale: DesktopLocale
    private let demoControls: NativeOverviewChromeInteractions?
    private let overviewOnly: Bool

    public init() {
        locale = .system
        demoControls = nil
        overviewOnly = false
        _selection = State(initialValue: DemoOverviewSelection())
    }

    #if OVERVIEW_MOTION_DEMO
    public init(controls: NativeOverviewChromeInteractions, canvas: NativeOverviewCanvasState,
                selection: DemoOverviewSelection? = nil) {
        locale = .english
        demoControls = controls
        overviewOnly = selection != nil
        _selection = State(initialValue: selection ?? DemoOverviewSelection())
        _canvas = State(initialValue: canvas)
    }
    #endif

    public var body: some View {
        Group {
            switch catalog {
            case .success(let catalog): workspace(catalog)
            case .failure(let error): Text(error.localizedDescription).textSelection(.enabled)
            }
        }
        .nativeVimWorkspace(enabled: general.vimNavigationEnabled, route: vimRoute, page: { vimPage }, perform: vimCommand)
        .environment(\.nativeReportSidecards, reportSidecards)
        .coordinateSpace(name: "workspace")
        .environment(\.locale, Locale(identifier: locale.rawValue))
        .environment(\.nativeOfflineDraftEditing, true)
        .modifier(NativeWorkspaceWindowSurface(preferences: general))
    }

    private var vimRoute: [String] {
        let folder = selection.directoryID ?? (try? catalog.get())?.filters.first?.id ?? ""
        return [reading?.id ?? "", folder, selection.choice(in: folder)?.id ?? "", String(describing: vimPage)]
    }

    private var vimPage: NativeVimPage {
        guard !shell.scene.settingsOpen, !shell.motion.active else { return .inactive }
        switch reading {
        case .agent: return .thread
        case .report:
            if reportSidecards.active == .browser { return .inactive }
            return reportSidecards.selectedExecution != nil && reportSidecards.active == .relatedExecutions ? .source : .report
        case nil: return .overview
        }
    }
    private func vimCommand(_ command: NativeVimCommand) -> Bool {
        switch command {
        case .compose:
            guard vimPage != .report, shell.scene.inputInteractionReady else { return false }
            shell.scene.beginComposing()
        case .leaveEditor:
            if !shell.scene.inputPinnedOpen { shell.scene.setInputOpen(false) }
        case .back:
            if shell.scene.inputOpen && !shell.scene.inputPinnedOpen { shell.scene.setInputOpen(false) }
            else if reading != nil { closeReader() }
            else { return false }
        default: return false
        }
        return true
    }

    private func workspace(_ catalog: DemoCatalog) -> some View {
        let agent: DemoThread? = if case .agent(let sample, _) = reading { sample } else { nil }
        let detail: DemoThread? = if case .report(let report) = reading, reportExecution == report.source.reference {
            report.source
        } else { agent }
        return NativeMokuScene(state: shell.scene) {
            NativeReadingPageStack(open: reading != nil, identity: JSONText(reading?.id ?? "overview"), motion: shell.motion,
                enabled: !shell.scene.settingsOpen, focusBlur: true, stationaryParent: true, emphasizedOpening: true,
                panel: true, isolatesParent: true, panelSource: { sourceFrame }, panelFrontIdentity: "workspace-reading-front",
                threadPanelMotion: agent != nil, reportPanelMotion: agent == nil && reading != nil,
                onPanelOutsideClick: closeReader, onClose: {
                    reading = nil
                    reportExecution = nil
                    reportExecutionBack = nil
                    shell.showOverview()
                }) {
                if let folder = catalog.filters.first(where: { $0.id == selection.directoryID }) ?? catalog.filters.first {
                    overview(catalog, folder: folder)
                }
            } front: {
                if let reading { reader(reading, catalog: catalog) }
            }
        } dock: {
            NativeMokuDock(state: shell.scene, draft: shell.draft, cwd: detail?.thread.cwd ?? "",
                threadID: detail?.thread.id, threadHarness: detail == nil ? nil : catalog.harness,
                onThreadClose: reportExecutionBack ?? closeReader, mode: detail?.thread.observation.isExecutionActive == true ? .running : .idle,
                running: detail?.thread.observation.isExecutionActive == true, disabled: true,
                onSend: { _ in throw DemoThread.readOnly }, onCancel: {})
                .allowsHitTesting(!overviewOnly)
        } settings: {
            if shell.scene.settingsOpen { shell.settingsPage(locale: locale, plugins: catalog.plugins, general: $general) }
        }
        .overlay(alignment: .topLeading) {
            NativeWindowNavigationView(action: nil, hidden: reading != nil, suspended: shell.scene.settingsOpen)
        }
        .nativeWorkspaceWallpaper(in: shell.scene)
        .onAppear {
            selection.mount(catalog.filters)
            shell.showOverview()
        }
    }

    private func overview(_ catalog: DemoCatalog, folder: NativeOverviewFilter) -> some View {
        let choice = selection.choice(in: folder.id)
        let tag: NativeOverviewFilter? = if case .tag(let tag) = choice { tag } else { nil }
        let cards = catalog.cards.filter { card in
            guard card.scope.string == folder.scope else { return false }
            switch choice {
            case .tag(let tag): return card.tagEmojis[JSONText(tag.tag)] != nil
            case .status(.running): return card.running
            case .status(.unread): return false
            default: return true
            }
        }
        let items = cards.map { card in
            let providesSurface = if case .agent = card { true } else { false }
            return NativeOverviewItem(id: card.id, columns: card.footprint.columns, rows: card.footprint.rows,
                                      providesCardSurface: providesSurface)
        }
        let choices = folder.children.map(NativeOverviewRailChoice.tag) + [.status(.running), .status(.unread)]
        let openSettings: (() -> Void)? = overviewOnly ? nil : { shell.openSettings() }
        let board = GeometryReader { geometry in
            let viewport = NativeOverviewWorkspaceView.viewport(in: geometry.size, hasFilters: true, hasDock: true)
            NativeOverviewCanvas(items: items, sceneKey: folder.id + (choice?.id ?? ""), state: canvas,
                selectionID: tag?.id ?? folder.id, toolbarBottom: viewport.toolbarBottom,
                bottomReservedHeight: viewport.bottomReservedHeight,
                headerInputBottom: NativeOverviewChrome.headerBottom(in: geometry.size, hasFilters: true),
                interactionPaused: shell.scene.interactionPaused || shell.motion.active,
                inputRegions: shell.scene.canvasInputRegions) { item in
                if let card = catalog.cards.first(where: { $0.id == item.id }) {
                    cardView(card).nativeNumberTarget(.overview, id: item.id, title: card.title,
                        available: { canvas.allowsActivation(cardID: item.id) }) { open(card) }
                        .environment(\.threadCardNativeDecorationsEnabled, true)
                        .allowsHitTesting(!overviewOnly)
                }
            }
            .overlay {
                if cards.isEmpty {
                    NativeOverviewStatusEmptyState(title: locale.text("没有未读会话", "No unread conversations"))
                }
            }
            .overlay(alignment: .leading) {
                NativeOverviewChrome.rail(choices: choices,
                    selectedID: choice?.id, viewportWidth: geometry.size.width, strings: .init(locale: locale),
                    onSelect: { selection.selectRail($0, in: folder.id) }, onClearUnread: { _ in }, interactions: demoControls)
                    .opacity(reading == nil ? 1 : 0)
            }
            .overlay(alignment: .top) {
                NativeOverviewChrome(filters: catalog.filters, viewportHeight: geometry.size.height,
                    selectedTag: tag?.tag ?? folder.tag, selectedScope: folder.scope, selectedKind: tag == nil ? .directory : .semantic,
                    strings: .init(locale: locale), onTagChange: { next in
                        if let next { selection.selectDirectory(next.id) }
                    }, onSettings: openSettings, interactions: demoControls)
                    .opacity(reading == nil ? 1 : 0)
            }
        }
        return board.nativeVimCommands(.overview, active: reading == nil && !shell.scene.inputOpen) { command in
            switch command {
            case .top(let direction):
                let current = catalog.filters.firstIndex { $0.id == folder.id }
                if let index = overviewCyclicIndex(count: catalog.filters.count, current: current, forward: direction > 0) {
                    selection.selectDirectory(catalog.filters[index].id)
                }
            case .filter(let direction):
                let current = choices.firstIndex { $0.id == choice?.id }
                if let index = overviewCyclicIndex(count: choices.count, current: current, forward: direction > 0) {
                    selection.selectRail(choices[index], in: folder.id)
                }
            case .pan(let direction):
                canvas.camera.scroll(by: Double(direction) * canvas.cardRegionInWindow.width * 0.8)
            default: return false
            }
            return true
        }
        .nativeOverviewActivity(visible: reading == nil && !shell.scene.settingsOpen)
    }

    private func open(_ card: DemoCatalog.Card) {
        sourceFrame = canvas.displayedFrame(for: card.id)
        reading = card
        let threadID: JSONText? = if case .agent(let sample, _) = card { sample.thread.id } else { nil }
        shell.showReader(threadID: threadID)
    }

    private func closeReader() { shell.motion.close() }

    @ViewBuilder private func cardView(_ card: DemoCatalog.Card) -> some View {
        switch card {
        case .agent(let sample, let snapshot):
            Button { open(card) } label: {
                snapshot.card(respond: { _ in throw DemoThread.readOnly }, openThread: { open(card) })
                    .overviewAgentCardSurface()
                    .environment(\.threadCardRole, snapshot.matchedTaskRole(in: shell.settings.savedSettings["moku"]?["taskRoles"]?.arrayValue ?? []))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).help(sample.thread.title.string)
        case .report(let report):
            render {
                try report.snapshot.card(context: report.context(theme: theme, locale: JSONText(locale.rawValue)),
                                         openThread: { open(card) })
            }
        }
    }

    private var theme: PluginTheme { scheme == .dark ? .dark : .light }
    @ViewBuilder private func reader(_ card: DemoCatalog.Card, catalog: DemoCatalog) -> some View {
        switch card {
        case .agent(let sample, _):
            NativeAgentThreadWorkspace(harnessHost: DemoReadingHost(harness: catalog.harness),
                thread: sample.thread, registry: catalog.plugins.sidecards,
                services: .init(send: { _, _ in throw DemoThread.readOnly },
                    stageAttachments: { _ in throw DemoThread.readOnly }, discardAttachments: { _ in },
                    openExternal: { _ in throw DemoThread.readOnly }),
                onBack: closeReader, onFollowUpVisibilityChange: { _ in })
            .environment(\.nativeAgentPanelClose, closeReader)
        case .report(let report):
            render {
                try report.plugin.detail(props: .init(entry: report.snapshot.entry,
                    context: report.context(theme: theme, locale: JSONText(locale.rawValue))))
            }
            .modifier(NativeApplicationReadingPanel(enabled: true, onClose: closeReader))
            .environment(\.nativeApplicationReadingPanel, true)
            .environment(\.nativeReportExecutionInputChanged, { reference, ready, back in
                guard reading?.id == card.id else { return }
                let visible = reference == report.source.reference ? reference : nil
                let admitted = visible != nil && ready
                guard visible != reportExecution || admitted != shell.scene.inputAdmissionReady else { return }
                reportExecution = visible
                reportExecutionBack = visible == nil ? nil : back
                shell.showReader(threadID: visible?.thread.threadID, inputReady: admitted)
            })
        }
    }

    @ViewBuilder private func render(_ build: () throws -> AnyView) -> some View {
        switch Result(catching: build) {
        case .success(let view): view
        case .failure(let error): Text(error.localizedDescription)
        }
    }
}
