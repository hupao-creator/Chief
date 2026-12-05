import Foundation
import ChiefCore
import SwiftUI

/// Card-composition capacity, not an Overview viewport column count. Plugins
/// may compose a card up to this many grid columns; the layout solver treats the
/// resulting footprint as an input and fits it to the actual viewport.
public enum HarnessOverviewCapacity {
    public static let maximumColumns = 3
}

/// The queued overview revision owns both its public envelope and the exact
/// private projection that produced it. Rendering never projects a second time.
@MainActor
public final class HarnessOverviewSnapshot {
    public let input: HarnessThreadInput
    public let envelope: HarnessOverviewEnvelope
    private let render: (@escaping (HarnessRespondRequest) async throws -> Void, @escaping () -> Void) -> AnyView
    private let cardSettings: JSONValue
    fileprivate init(input: HarnessThreadInput, envelope: HarnessOverviewEnvelope, cardSettings: JSONValue?,
                     render: @escaping (@escaping (HarnessRespondRequest) async throws -> Void, @escaping () -> Void) -> AnyView) {
        self.input = input; self.envelope = envelope; self.render = render
        self.cardSettings = cardSettings ?? input.thread.settings
    }
    /// Roles are ordered by the user and contain only the fields configured for dispatch.
    /// Extra executable, sandbox and session settings belong to the Thread.
    public func matchedTaskRole(in roles: [JSONValue]) -> JSONValue? {
        guard input.thread.moku != true, !input.thread.mokuHistory else { return nil }
        return roles.first { role in
            guard role["harnessId"] == .string(input.thread.harnessID), let options = role["options"]?.objectValue,
                  options["model"]?.stringValue?.isEmpty == false else { return false }
            return options.allSatisfy { cardSettings[$0.key.string] == $0.value }
        }
    }

    public func card(respond: @escaping (HarnessRespondRequest) async throws -> Void, openThread: @escaping () -> Void) -> AnyView {
        render(respond, openThread)
    }
}

/// Typed presentation resources stay in the plugin binding. The host holds this
/// session for its settings resource lifetime and invalidates it at teardown.
/// Global resources may be prefetched and retained across editor mounts.
@MainActor
public final class HarnessSettingsSession {
    public let reload: (_ refresh: Bool) async throws -> Void
    public let invalidate: () -> Void
    public let sourceChanged: () -> Void
    private let ready: () -> Bool
    public var isReady: Bool { ready() }
    public let publishStored: (JSONValue) throws -> Void
    private let published: () -> Bool
    public var hasPublishedPresentation: Bool { published() }
    private let issue: () -> String?
    public var preparationError: String? { issue() }
    private let threadBody: (HarnessThreadInput, @escaping (JSONValue) async throws -> Void) throws -> AnyView
    private let harnessBody: (HarnessSettingsSection, Bool, Bool, ((Bool) async throws -> Void)?, JSONValue, HarnessSettingsHost?, @escaping (JSONValue) throws -> Void) throws -> AnyView
    fileprivate init(reload: @escaping (Bool) async throws -> Void, invalidate: @escaping () -> Void, sourceChanged: @escaping () -> Void,
                     isReady: @escaping () -> Bool, published: @escaping () -> Bool, publishStored: @escaping (JSONValue) throws -> Void, preparationError: @escaping () -> String?,
                     threadBody: @escaping (HarnessThreadInput, @escaping (JSONValue) async throws -> Void) throws -> AnyView,
                     harnessBody: @escaping (HarnessSettingsSection, Bool, Bool, ((Bool) async throws -> Void)?, JSONValue, HarnessSettingsHost?, @escaping (JSONValue) throws -> Void) throws -> AnyView) {
        self.reload = reload; self.invalidate = invalidate; ready = isReady
        self.published = published; self.publishStored = publishStored; issue = preparationError
        self.sourceChanged = sourceChanged
        self.threadBody = threadBody; self.harnessBody = harnessBody
    }
    public func threadSettings(input: HarnessThreadInput, update: @escaping (JSONValue) async throws -> Void) throws -> AnyView {
        try threadBody(input, update)
    }
    public func harnessSettings(section: HarnessSettingsSection, executionSnapshot: Bool = false,
                                settingsFormPage: Bool = false, refreshPublished: ((Bool) async throws -> Void)? = nil, value: JSONValue, host: HarnessSettingsHost?,
                                change: @escaping (JSONValue) throws -> Void) throws -> AnyView {
        try harnessBody(section, executionSnapshot, settingsFormPage, refreshPublished, value, host, change)
    }
}

@MainActor
private final class HarnessProjectionCache<Plugin: HarnessPlugin> {
    let plugin: Plugin
    private var entries: [JSONText: [Int: HarnessOverviewSnapshot]] = [:]
    private var recency: [JSONText] = []
    init(_ plugin: Plugin) { self.plugin = plugin }
    func project(_ input: HarnessThreadInput, columns: Int) throws -> HarnessOverviewSnapshot {
        guard (1...HarnessOverviewCapacity.maximumColumns).contains(columns) else {
            throw PluginContractError("Overview requires one to \(HarnessOverviewCapacity.maximumColumns) available columns")
        }
        guard input.thread.harnessID == plugin.descriptor.id else { throw PluginContractError("Thread belongs to a different Harness") }
        if let snapshot = entries[input.thread.id]?[columns], snapshot.input == input { return snapshot }
        let projection = try plugin.projectOverview(input: input, availableColumns: columns)
        guard projection.envelope.footprint.columns > 0, projection.envelope.footprint.rows > 0,
              projection.envelope.footprint.columns <= columns,
              !projection.envelope.structureKey.codeUnits.isEmpty else {
            throw PluginContractError("Harness produced an invalid overview footprint")
        }
        let snapshot = HarnessOverviewSnapshot(input: input, envelope: projection.envelope, cardSettings: projection.cardSettings) { [plugin] respond, open in
            AnyView(plugin.overviewCard(input: input, projection: projection.view, respond: respond, openThread: open))
        }
        // Keep at most one revision per width and bounded recent threads. Old
        // choreography snapshots survive only while their owning host retains them.
        entries[input.thread.id, default: [:]][columns] = snapshot
        recency.removeAll { $0 == input.thread.id }; recency.append(input.thread.id)
        while recency.count > 128 { entries.removeValue(forKey: recency.removeFirst()) }
        return snapshot
    }
    func clear() { entries.removeAll(); recency.removeAll() }
}

/// The single heterogeneous collection boundary. It erases native Swift views,
/// never serializes a UI tree, and never gives plugins the runtime transport.
@MainActor
public final class AnyHarnessPlugin {
    public let descriptor: HarnessPluginDescriptor
    public private(set) lazy var logoSource = loadLogoSource()
    public let executionCatalogIndependentOfProfile: Bool
    public let themeColor: Color?
    public private(set) lazy var translations = loadTranslations()
    private let loadLogoSource: () -> String
    private let loadTranslations: () -> HarnessTranslationCatalog
    private let logoBody: (CGFloat) -> AnyView
    private let threadBody: (HarnessThreadInput, HarnessThreadActions, HarnessRenderContext) -> AnyView
    private let overview: (HarnessThreadInput, Int) throws -> HarnessOverviewSnapshot
    private let moku: (HarnessThreadInput) throws -> HarnessMokuPresentation?
    private let preview: (HarnessThread, JSONText) throws -> HarnessExecutionPreview?
    private let settings: (Bool, @escaping (Bool) async throws -> JSONValue, @escaping (Error) -> Void) -> HarnessSettingsSession
    public let readingPrefetchScopes: (HarnessThreadInput) -> [HarnessContentScope]
    public let clearProjectionCache: () -> Void

    public init<P: HarnessPlugin>(_ plugin: P) {
        readingPrefetchScopes = { plugin.readingPrefetchScopes(input: $0) }
        executionCatalogIndependentOfProfile = plugin.executionCatalogIndependentOfProfile
        descriptor = plugin.descriptor
        loadLogoSource = { plugin.logoSource }
        loadTranslations = { plugin.translations }
        themeColor = plugin.themeColor
        logoBody = { size in AnyView(plugin.logo(size: size)) }
        let cache = HarnessProjectionCache(plugin)
        threadBody = { input, actions, context in AnyView(plugin.threadView(input: input, actions: actions, context: context)) }
        overview = { input, columns in try cache.project(input, columns: columns) }
        moku = { try plugin.projectMokuDock(input: $0) }
        preview = { try plugin.executionPreview(thread: $0, executionID: $1) }
        clearProjectionCache = { cache.clear() }
        settings = { publishPresentations, load, onError in
            let usable: ((P.SettingsPresentation) -> Bool)? = publishPresentations ? { plugin.settingsPresentationIssue($0) == nil } : nil
            let resource = HarnessSettingsResource<P.SettingsPresentation>(publishIf: usable) { refresh in
                try plugin.settingsPresentationCodec.decode(try await load(refresh))
            }
            return HarnessSettingsSession(reload: { try await resource.reload(refresh: $0) }, invalidate: { resource.invalidate() },
                sourceChanged: { resource.invalidate(keepingValue: true) },
                isReady: { if case .ready = resource.state { return true }; return false },
                published: { resource.published != nil },
                publishStored: { resource.publish(try plugin.settingsPresentationCodec.decode($0)) },
                preparationError: {
                    switch resource.state {
                    case .loading: nil
                    case .error(let message): message
                    case .ready(let value): plugin.settingsPresentationIssue(value)
                    }
                },
                threadBody: { input, update in
                    guard input.thread.harnessID == plugin.descriptor.id else { throw PluginContractError("Thread settings belong to a different Harness") }
                    return AnyView(plugin.threadSettings(input: input, resource: resource) { value in
                        try await update(plugin.threadSettingsCodec.encode(value))
                    })
                }, harnessBody: { section, snapshot, page, refreshPublished, value, host, change in
                    let typed = try plugin.harnessSettingsCodec.decode(value)
                    return AnyView(plugin.harnessSettings(props: HarnessSettingsProps(section: section,
                        executionSnapshot: snapshot, settingsFormPage: page, value: typed,
                        resource: refreshPublished.map(resource.presentingPublished) ?? resource, host: host,
                        change: { newValue in
                            do { try change(plugin.harnessSettingsCodec.encode(newValue)) }
                            catch { onError(error) }
                        })))
                })
        }
    }
    /// Remains a native view so the caller's color scheme reaches its owning plugin.
    public func logo(size: CGFloat) -> AnyView { logoBody(size) }

    private func validate(_ thread: HarnessThread) throws {
        guard thread.harnessID == descriptor.id else { throw PluginContractError("Thread belongs to a different Harness") }
    }
    public func threadView(input: HarnessThreadInput, actions: HarnessThreadActions, context: HarnessRenderContext) throws -> AnyView {
        try validate(input.thread); return threadBody(input, actions, context)
    }
    public func projectOverview(input: HarnessThreadInput, availableColumns: Int) throws -> HarnessOverviewSnapshot {
        try overview(input, availableColumns)
    }
    public func projectMokuDock(input: HarnessThreadInput) throws -> HarnessMokuPresentation? {
        try validate(input.thread); return try moku(input)
    }
    public func executionPreview(thread: HarnessThread, executionID: JSONText) throws -> HarnessExecutionPreview? {
        try validate(thread); return try preview(thread, executionID)
    }
    public func makeSettingsSession(publishPresentations: Bool = false, load: @escaping (Bool) async throws -> JSONValue,
                                    onError: @escaping (Error) -> Void) -> HarnessSettingsSession {
        settings(publishPresentations, load, onError)
    }
}

@MainActor
public final class HarnessPluginRegistry {
    public let modules: [AnyHarnessPlugin]
    private let byID: [JSONText: AnyHarnessPlugin]
    public init(_ modules: [AnyHarnessPlugin]) throws {
        var index: [JSONText: AnyHarnessPlugin] = [:]
        for module in modules {
            guard !module.descriptor.id.codeUnits.isEmpty, index[module.descriptor.id] == nil else {
                throw PluginContractError("Duplicate or empty Harness module identity")
            }
            index[module.descriptor.id] = module
        }
        self.modules = modules; byID = index
    }
    public func require(_ id: JSONText) throws -> AnyHarnessPlugin {
        guard let module = byID[id] else { throw PluginContractError("Harness is not registered: \(id.string)") }
        return module
    }
}
