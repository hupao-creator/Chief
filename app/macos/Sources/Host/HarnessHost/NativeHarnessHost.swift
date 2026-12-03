import Foundation
import ChiefCore
import ChiefPluginAPI

@MainActor
public struct NativeHarnessHostCallbacks {
    public let beforeCommand: () async throws -> Void
    public let canExecute: (HarnessThread) -> Bool
    public let openExternal: (JSONText) async throws -> Void
    public let openFollowUp: (JSONText, JSONText) -> Void
    public let onError: (Error) -> Void
    public let previewAttachment: ((JSONText, JSONText) async throws -> Data)?
    public let resolveAttachmentImage: ((JSONText, JSONText) async throws -> URL)?
    public let resolveMedia: (@Sendable (URL) async throws -> Data)?

    public init(beforeCommand: @escaping () async throws -> Void = {},
                canExecute: @escaping (HarnessThread) -> Bool = { !$0.mokuHistory },
                openExternal: @escaping (JSONText) async throws -> Void,
                openFollowUp: @escaping (JSONText, JSONText) -> Void,
                onError: @escaping (Error) -> Void,
                previewAttachment: ((JSONText, JSONText) async throws -> Data)? = nil,
                resolveAttachmentImage: ((JSONText, JSONText) async throws -> URL)? = nil,
                resolveMedia: (@Sendable (URL) async throws -> Data)? = nil) {
        self.beforeCommand = beforeCommand; self.canExecute = canExecute
        self.openExternal = openExternal; self.openFollowUp = openFollowUp; self.onError = onError
        self.previewAttachment = previewAttachment; self.resolveAttachmentImage = resolveAttachmentImage
        self.resolveMedia = resolveMedia
    }
}

/// Thread workspace navigation can route links and editable drafts to its
/// sidecards while runtime commands remain bound by composition.
@MainActor
public struct NativeHarnessThreadRoutes {
    public let interrupt: (() async throws -> Void)?
    public let openFollowUp: ((JSONText) -> Void)?
    public let openExternal: ((JSONText) async throws -> Void)?
    public init(interrupt: (() async throws -> Void)? = nil,
                openFollowUp: ((JSONText) -> Void)? = nil,
                openExternal: ((JSONText) async throws -> Void)? = nil) {
        self.interrupt = interrupt; self.openFollowUp = openFollowUp; self.openExternal = openExternal
    }
}

/// Application-owned conversations provide current public presentation and
/// lifecycle authority without entering the ordinary thread catalog.
@MainActor
public struct NativeHarnessConversationSource {
    public let read: () -> HarnessThread?
    public let canExecute: () -> Bool
    public init(read: @escaping () -> HarnessThread?, canExecute: @escaping () -> Bool) {
        self.read = read; self.canExecute = canExecute
    }
}

/// Composition owns runtime authority and resource lifetimes. It is deliberately
/// not Observable: a streamed row must never invalidate the workspace catalog.
@MainActor
public final class NativeHarnessHost {
    public let registry: HarnessPluginRegistry
    let client: RuntimeClient
    let callbacks: NativeHarnessHostCallbacks
    private let currentThread: (JSONText) -> HarnessThread?
    private var resources: [String: HarnessContentResource] = [:]
    private var surfaces: [UUID: WeakHarnessSurface] = [:]
    private var settingsSurfaces: [UUID: WeakHarnessSettingsSurface] = [:]
    private var globalSettingsSurfaces: [NativeHarnessSettingsConfiguration: NativeHarnessSettingsSurface] {
        get { settingsLifetime.surfaces }
        set { settingsLifetime.surfaces = newValue }
    }
    private var settingsAuthority: UUID?
    private var taskModelAllowlists: JSONValue?
    public let settingsLifetime = NativeHarnessSettingsLifetime()
    private var allowedGlobalSettings: [NativeHarnessSettingsConfiguration: NativeHarnessSettingsConfiguration]?

    public init(client: RuntimeClient, registry: HarnessPluginRegistry,
                currentThread: @escaping (JSONText) -> HarnessThread?,
                callbacks: NativeHarnessHostCallbacks) {
        self.client = client; self.registry = registry; self.currentThread = currentThread; self.callbacks = callbacks
    }

    public func receive(_ event: RuntimeClientEvent) {
        switch event {
        case let .threadContent(id, state):
            guard let resource = resources[id] else { return }
            switch state {
            case .loading: resource.publish(.loading)
            case .ready(let value): resource.publish(.ready(value))
            case .error(let message): resource.publish(.error(message))
            }
        case .snapshot(let state, let authority), .mutation(_, let state, let authority, _):
            if settingsAuthority != authority {
                releaseGlobalSettings()
                settingsAuthority = authority
            }
            // The shell applies catalog changes before forwarding this event.
            for (id, weakSurface) in surfaces {
                guard let surface = weakSurface.value else { surfaces[id] = nil; continue }
                if !surface.hasAuthority { surface.invalidate() }
            }
            let allowlists = state["settings"]?["moku"]?["modelAllowlists"]
            for (id, weakSurface) in settingsSurfaces {
                guard let surface = weakSurface.value else { settingsSurfaces[id] = nil; continue }
                surface.reconcileAuthority()
                if case .thread = surface.configuration.scope {
                    let harness = surface.configuration.harnessID.string
                    if taskModelAllowlists?[harness] != allowlists?[harness] { surface.taskModelsChanged() }
                }
            }
            taskModelAllowlists = allowlists
        case .connection(let status):
            if status != .connected { setSettingsAvailable(false) }
        case .synchronizing, .overviewFilter, .failure: break
        }
    }

    public func makeThreadSurface(input: HarnessThreadInput,
                                  presentation: HarnessConversationPresentation = .main(excludedExecutionIDs: []),
                                  source: NativeHarnessConversationSource? = nil,
                                  routes: NativeHarnessThreadRoutes? = nil,
                                  onIndexChange: @escaping (ThreadConversationIndex) -> Void = { _ in }) throws -> NativeHarnessThreadSurface {
        _ = try authoritativeThread(threadID: input.thread.id, harnessID: input.thread.harnessID, source: source)
        let surface = NativeHarnessThreadSurface(host: self, plugin: try registry.require(input.thread.harnessID),
                                                 input: input, presentation: presentation, source: source, routes: routes, onIndexChange: onIndexChange)
        surfaces[surface.id] = WeakHarnessSurface(surface)
        return surface
    }

    /// Preparation owns no views or actions and never projects a conversation
    /// on the main actor. The selected route's SwiftUI task owns cancellation.
    public func prefetchReading(input: HarnessThreadInput) async {
        guard !Task.isCancelled,
              (try? authoritativeThread(threadID: input.thread.id, harnessID: input.thread.harnessID)) != nil,
              let plugin = try? registry.require(input.thread.harnessID) else { return }
        let scopes = [.thread] + Array(plugin.readingPrefetchScopes(input).prefix(1))
        let client = client
        await withTaskGroup(of: Void.self) { group in
            for scope in scopes {
                let runtimeScope: RuntimeContentScope
                switch scope {
                case .thread: runtimeScope = .thread
                case .row(let key): runtimeScope = .turn(key: key)
                case .execution(let key): runtimeScope = .execution(key: key)
                }
                group.addTask {
                    await client.prefetchThreadContent(threadId: input.thread.id, scope: runtimeScope)
                }
            }
        }
    }

    /// The registry snapshot owns both envelope and native private view. Keep
    /// this object with a queued layout revision and render its card directly.
    public func overview(input: HarnessThreadInput, availableColumns: Int) throws -> HarnessOverviewSnapshot {
        try registry.require(input.thread.harnessID).projectOverview(input: input, availableColumns: availableColumns)
    }

    public func mokuPresentation(input: HarnessThreadInput) throws -> HarnessMokuPresentation? {
        try registry.require(input.thread.harnessID).projectMokuDock(input: input)
    }

    public func actions(for thread: HarnessThread, source: NativeHarnessConversationSource? = nil,
                        routes: NativeHarnessThreadRoutes? = nil) -> HarnessThreadActions {
        boundActions(threadID: thread.id, harnessID: thread.harnessID,
            observedCancellationID: thread.cancellationID, source: source, routes: { routes }, checkLifetime: {})
    }

    func authoritativeThread(threadID: JSONText, harnessID: JSONText, execution: Bool = false,
                             source: NativeHarnessConversationSource? = nil) throws -> HarnessThread {
        let current: HarnessThread?
        if let source { current = source.read() }
        else { current = currentThread(threadID) }
        guard let thread = current, thread.id == threadID, thread.harnessID == harnessID else {
            throw PluginContractError("This thread is no longer available to its Harness")
        }
        if execution && (thread.mokuHistory || !callbacks.canExecute(thread) || source?.canExecute() == false) {
            throw PluginContractError("This thread currently cannot accept actions")
        }
        return thread
    }

    func register(_ resource: HarnessContentResource, id: String) { resources[id] = resource }
    func unregisterResource(_ id: String) { resources[id] = nil }
    func unregisterSurface(_ id: UUID) { surfaces[id] = nil }
    func unregisterSettingsSurface(_ id: UUID) {
        settingsSurfaces[id] = nil
        globalSettingsSurfaces = globalSettingsSurfaces.filter { $0.value.id != id }
    }

    public func makeSettingsSurface(configuration: NativeHarnessSettingsConfiguration) throws -> NativeHarnessSettingsSurface {
        if case .global = configuration.scope {
            guard settingsLifetime.available else { throw CancellationError() }
            if let allowedGlobalSettings, allowedGlobalSettings[configuration.editorIdentity] != configuration {
                throw CancellationError()
            }
        }
        if case .global = configuration.scope,
           let surface = globalSettingsSurfaces[configuration.editorIdentity], !surface.isReleased {
            try surface.updateSource(configuration)
            return surface
        }
        let surface = NativeHarnessSettingsSurface(host: self, plugin: try registry.require(configuration.harnessID), configuration: configuration)
        try surface.checkAuthority()
        settingsSurfaces[surface.id] = WeakHarnessSettingsSurface(surface)
        if case .global = configuration.scope { globalSettingsSurfaces[configuration.editorIdentity] = surface }
        return surface
    }

    func receivePublishedSettings(_ id: JSONText) {
        for surface in globalSettingsSurfaces.values where surface.configuration.harnessID == id && surface.configuration.scope == .global() {
            if surface.prefetchID != nil { surface.pendingPublication = true }
            else { Task { try? await surface.readStoredPublication() } }
        }
    }

    func cachedSettingsSurface(configuration: NativeHarnessSettingsConfiguration) -> NativeHarnessSettingsSurface? {
        guard settingsLifetime.available,
              let surface = globalSettingsSurfaces[configuration.editorIdentity],
              !surface.isReleased, surface.configuration == configuration else { return nil }
        return surface
    }

    func settingsPreparation(harnessID: JSONText) -> NativeHarnessSettingsLoadState {
        guard settingsLifetime.available else { return .loading }
        let required = onboardingConfigurations(harnessID: harnessID)
        guard !required.isEmpty else { return .loading }
        let states = required.map { cachedSettingsSurface(configuration: $0)?.loadState ?? .loading }
        // Show terminal errors even while another scope is still loading.
        for state in states { if case .failed = state { return state } }
        return states.allSatisfy { $0 == .ready } ? .ready : .loading
    }

    private func onboardingConfigurations(harnessID: JSONText) -> [NativeHarnessSettingsConfiguration] {
        let configurations = settingsLifetime.configurations.filter { $0.harnessID == harnessID }
        let execution = configurations.filter(\.isExecutionConfiguration)
        // Onboarding mounts execution editors, never ordinary Thread defaults.
        // A Harness without execution-host capability still needs its defaults.
        return execution.isEmpty ? configurations : execution
    }

    func retrySettingsPreparation(harnessID: JSONText) async {
        let failed = onboardingConfigurations(harnessID: harnessID).filter {
            if case .failed? = cachedSettingsSurface(configuration: $0)?.loadState { return true }
            return false
        }
        await prefetchSettings(configurations: failed, refresh: true)
    }

    public func prefetchSettings(configurations: [NativeHarnessSettingsConfiguration], reload: Bool = false, refresh: Bool = false) async {
        await withTaskGroup(of: Void.self) { group in
            for configuration in configurations {
                group.addTask { await self.prefetchSettings(configuration, reload: reload, refresh: refresh) }
            }
        }
    }

    /// Each saved scope owns its retry budget independently of other discoveries.
    func prefetchSettings(_ configuration: NativeHarnessSettingsConfiguration, reload: Bool = false, refresh: Bool = false,
                          restorePublished: Bool = false) async {
        guard case .global = configuration.scope, !Task.isCancelled,
              let surface = try? makeSettingsSurface(configuration: configuration) else { return }
        if !reload && !refresh && surface.hasFreshPresentation { return }
        if restorePublished, configuration.scope == .global(), !surface.hasPublishedPresentation, surface.prefetchID == nil {
            // Restore this profile's persisted catalog before the separate native refresh.
            try? await surface.readStoredPublication()
            guard !Task.isCancelled, !surface.isReleased, surface.configuration == configuration else { return }
        }
        let prefetchID = UUID()
        surface.prefetchID = prefetchID
        defer {
            if surface.prefetchID == prefetchID {
                surface.prefetchID = nil
                if surface.pendingPublication {
                    surface.pendingPublication = false
                    Task { try? await surface.readStoredPublication() }
                }
            }
        }
        for delay in [0, 1, 3] {
            do {
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                try Task.checkCancellation()
                guard !surface.isReleased, surface.configuration == configuration,
                      surface.prefetchID == prefetchID else { return }
                if delay == 0 { try await surface.reload(refresh: refresh) }
                else { try await surface.loadIfNeeded() }
                if surface.preparationError == nil { return }
            } catch is CancellationError { return }
            catch { /* Keep the resource's failure visible to its editor. */ }
        }
    }

    /// Evict removed workspaces/scopes, without retaining every previous cwd.
    public func retainGlobalSettings(configurations: [NativeHarnessSettingsConfiguration],
                                     availablePreviews: [NativeHarnessSettingsConfiguration] = [],
                                     submittedChiefProfiles: [JSONText: JSONValue] = [:]) {
        let allowed = configurations + availablePreviews
        let sources = Dictionary(uniqueKeysWithValues: allowed.map { ($0.editorIdentity, $0) })
        settingsLifetime.configurations = configurations
        allowedGlobalSettings = sources
        for (identity, surface) in globalSettingsSurfaces {
            // Fence an outstanding preview even when its editor is unmounted.
            if let source = sources[identity] {
                let localChiefEdit = source.scope == .global(executionOwner: .moku)
                    && submittedChiefProfiles[source.harnessID] == source.source
                try? surface.updateSource(source, localChiefEdit: localChiefEdit)
            }
            else { surface.release() }
        }
    }

    public func releaseGlobalSettings(harnessID: JSONText? = nil) {
        if harnessID == nil { settingsLifetime.generation = UUID() }
        let current = globalSettingsSurfaces.values.filter { harnessID == nil || $0.configuration.harnessID == harnessID }
        for surface in current { surface.release() }
    }

    public func setSettingsAvailable(_ available: Bool) {
        guard settingsLifetime.available != available else { return }
        settingsLifetime.available = available
        if !available { releaseGlobalSettings() }
        else { settingsLifetime.generation = UUID() }
    }

    public func releaseAll() async {
        setSettingsAvailable(false)
        let current = surfaces.values.compactMap(\.value)
        let settings = settingsSurfaces.values.compactMap(\.value)
        for surface in settings { surface.release() }
        for surface in current { await surface.release() }
        let orphaned = resources.values
        resources.removeAll(); surfaces.removeAll(); settingsSurfaces.removeAll()
        for resource in orphaned { await resource.release() }
        for module in registry.modules { module.clearProjectionCache() }
    }
}

@MainActor private final class WeakHarnessSurface {
    weak var value: NativeHarnessThreadSurface?
    init(_ value: NativeHarnessThreadSurface) { self.value = value }
}
@MainActor private final class WeakHarnessSettingsSurface {
    weak var value: NativeHarnessSettingsSurface?
    init(_ value: NativeHarnessSettingsSurface) { self.value = value }
}
