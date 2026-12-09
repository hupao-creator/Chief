import AppKit
import Foundation
import Observation
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

private var nativeSettingsDidBecomeActiveNotification: Notification.Name {
    NSApplication.didBecomeActiveNotification
}

public enum NativeHarnessExecutionOwner: String, Hashable, Sendable { case moku }

/// Observable separately from the host, so connection lifecycle changes can
/// reattach editors without making streamed thread resources observable.
@MainActor @Observable
public final class NativeHarnessSettingsLifetime {
    public internal(set) var generation = UUID()
    public internal(set) var available = false
    var configurations: [NativeHarnessSettingsConfiguration] = []
    var surfaces: [NativeHarnessSettingsConfiguration: NativeHarnessSettingsSurface] = [:]
}

public enum NativeHarnessSettingsLoadState: Equatable {
    case loading, ready, failed(String)
}
public enum NativeHarnessSettingsScope: Hashable, Sendable {
    case global(applicationSettings: JSONText? = nil, executionOwner: NativeHarnessExecutionOwner? = nil)
    case thread(JSONText)
}

/// Only the saved settings slice and workspace identity participate in the
/// request key. Draft edits and unrelated streamed revisions do not reload it.
public struct NativeHarnessSettingsConfiguration: Hashable, Sendable {
    public let harnessID: JSONText
    public let cwd: JSONText
    public let source: JSONValue
    public let scope: NativeHarnessSettingsScope
    public init(harnessID: JSONText, cwd: JSONText, source: JSONValue,
                scope: NativeHarnessSettingsScope = .global()) {
        self.harnessID = harnessID; self.cwd = cwd; self.source = source; self.scope = scope
    }
    public static func thread(_ thread: HarnessThread) -> Self {
        .init(harnessID: thread.harnessID, cwd: thread.cwd,
              source: .object(["worktree": thread.worktree ?? .null, "settings": thread.settings,
                               "settingsRevision": .integer(thread.settingsRevision)]),
              scope: .thread(thread.id))
    }
    public static func background(harnessID: JSONText, cwd: JSONText, settingID: JSONText,
                                  saved: ApplicationBackgroundExecutionSettings, chiefSource: JSONValue) -> Self {
        let source: JSONValue
        let previewIndependent: Bool
        switch saved.mode {
        case .inherit(let retained):
            source = retained.map { $0.harnesses[harnessID] ?? .null } ?? chiefSource
            previewIndependent = true
        case .override(let overrides):
            source = overrides.harnesses[harnessID] ?? .null
            // Reuse a preview when its profile becomes the saved choice. Only
            // a missing slot or automatic host needs an initialization read.
            previewIndependent = !saved.enabled || (overrides.harnessPreference != "auto" && source != .null && source != .object([:]))
        }
        return .init(harnessID: harnessID, cwd: cwd,
              source: .object(["previewIndependent": .bool(previewIndependent), "settings": source]),
              scope: .global(applicationSettings: settingID))
    }
    var isIndependentPreview: Bool {
        guard case .global(let application, _) = scope, application != nil else { return false }
        return source["previewIndependent"] == .bool(true)
    }
    /// Saved settings can change on another device while this editor has a draft.
    /// Only changing its workspace or owner replaces the editor's state.
    var editorIdentity: Self {
        .init(harnessID: harnessID, cwd: cwd, source: .null, scope: scope)
    }
    var isExecutionConfiguration: Bool {
        guard case .global(let application, let owner) = scope else { return false }
        return application != nil || owner != nil
    }
    var excludesOpenCodeFreeModels: Bool {
        guard harnessID == "opencode", case .global(let application, let owner) = scope else { return false }
        return owner == .moku || application == "tag.settings" || application == "report.settings"
    }
    func request(refresh: Bool, readPublished: Bool = false) -> JSONValue {
        var object: [JSONText: JSONValue]
        switch scope {
        case .thread(let id): object = ["scope": .text("thread"), "threadId": .string(id)]
        case let .global(applicationSettings, executionOwner):
            object = ["scope": .text("global"), "harnessId": .string(harnessID)]
            object["applicationSettings"] = applicationSettings.map(JSONValue.string)
            object["executionOwner"] = executionOwner.map { .text($0.rawValue) }
            if isIndependentPreview {
                object["previewIndependent"] = .bool(true)
            }
        }
        if readPublished, case .global(applicationSettings: nil, executionOwner: nil) = scope { object["readPublished"] = .bool(true) }
        if refresh { object["refresh"] = .bool(true) }
        return .object(object)
    }
}

@MainActor @Observable
public final class NativeHarnessSettingsSurface {
    public let id = UUID()
    public private(set) var configuration: NativeHarnessSettingsConfiguration
    public private(set) var isReleased = false
    public private(set) var executionSnapshotError: JSONText?
    public private(set) var isSavingThreadSettings = false
    public private(set) var threadSettingsFailure: String?
    public private(set) var threadSettingsEditorID = UUID()
    private var baselineThreadSettings: ThreadSettingsSnapshot?
    private let catalogIndependentOfProfile: Bool
    @ObservationIgnored private let host: NativeHarnessHost
    @ObservationIgnored private var session: HarnessSettingsSession!
    @ObservationIgnored private var sequence = 0
    static let revalidationInterval: Duration = .seconds(300)
    @ObservationIgnored private var lastLoad: ContinuousClock.Instant?
    @ObservationIgnored private var publicationRead = 0
    var pendingPublication = false
    var prefetchID: UUID?
    private var loadingSequence: Int?

    public var isReady: Bool { !isReleased && session.isReady }
    var hasPublishedPresentation: Bool { !isReleased && session.hasPublishedPresentation }
    public var loadState: NativeHarnessSettingsLoadState {
        guard !isReleased, host.settingsLifetime.available else { return .loading }
        guard prefetchID == nil, loadingSequence == nil, lastLoad != nil else { return .loading }
        if let error = preparationError { return .failed(error) }
        return isReady ? .ready : .loading
    }
    var preparationError: String? {
        if let error = executionSnapshotError?.string ?? session.preparationError { return error }
        guard session.isReady else { return nil }
        // Independent drafts can fill missing choices once their catalog is
        // ready. The mounted editor still requires a complete draft to advance.
        if configuration.isIndependentPreview { return nil }
        let snapshot: JSONValue
        switch configuration.scope {
        case .global(let application, let owner) where application != nil || owner != nil:
            snapshot = application == nil ? configuration.source : configuration.source["settings"] ?? .null
        default: return nil
        }
        // A successful presentation can precede the saved-settings event. Do
        // not admit an execution editor with an empty binding during that gap.
        return snapshot == .null || snapshot == .object([:]) ? "Execution settings are not available yet. Retry loading configuration." : nil
    }

    init(host: NativeHarnessHost, plugin: AnyHarnessPlugin, configuration: NativeHarnessSettingsConfiguration) {
        catalogIndependentOfProfile = plugin.executionCatalogIndependentOfProfile
        self.host = host; self.configuration = configuration
        baselineThreadSettings = ThreadSettingsSnapshot(configuration)
        let global = switch configuration.scope { case .global: true; case .thread: false }
        session = plugin.makeSettingsSession(publishPresentations: global, load: { [weak self] refresh in
            guard let self else { throw CancellationError() }; return try await load(refresh: refresh)
        }, onError: { [weak host] error in host?.callbacks.onError(error) })
    }

    public func reload(refresh: Bool = false) async throws {
        try checkAuthority()
        if configuration.scope == .global(), prefetchID == nil, !refresh {
            try await readStoredPublication()
        } else {
            try await session.reload(refresh)
        }
    }

    var revalidationDeadline: ContinuousClock.Instant? {
        lastLoad?.advanced(by: Self.revalidationInterval)
    }

    private var presentationIsCurrent: Bool {
        guard let revalidationDeadline else { return false }
        if case .thread = configuration.scope { return true }
        return .now < revalidationDeadline
    }

    var hasFreshPresentation: Bool { loadState == .ready && presentationIsCurrent }

    fileprivate var needsEditorLoad: Bool {
        // A mounted editor observes workspace retries and their terminal error.
        // Revisiting the page must not start another retry budget.
        if prefetchID != nil { return false }
        if case .failed = loadState { return false }
        return !hasFreshPresentation
    }

    public func loadIfNeeded() async throws {
        try checkAuthority()
        if configuration.scope == .global(), prefetchID == nil, hasPublishedPresentation { return }
        if !presentationIsCurrent || !session.isReady || preparationError != nil { try await reload() }
    }

    /// Global resources outlive tab/host selection; thread resources still
    /// belong exclusively to their mounted editor. Full teardown revokes both.
    func unmount() {
        if case .thread = configuration.scope { release() }
    }

    func updateSource(_ next: NativeHarnessSettingsConfiguration, localChiefEdit: Bool = false) throws {
        try checkAuthority()
        guard next.editorIdentity == configuration.editorIdentity else { throw CancellationError() }
        guard next != configuration else { return }
        // Only an exact local save may carry its already usable catalog across
        // the edit. Preserve the original freshness deadline.
        if localChiefEdit, catalogIndependentOfProfile, hasFreshPresentation {
            configuration = next
            return
        }
        configuration = next; sequence += 1; publicationRead += 1; lastLoad = nil
        prefetchID = nil; loadingSequence = nil; executionSnapshotError = nil
        session.sourceChanged()
    }

    public func release() {
        guard !isReleased else { return }
        isReleased = true; sequence += 1; executionSnapshotError = nil
        session.invalidate(); host.unregisterSettingsSurface(id)
    }

    func reconcileAuthority() {
        guard case .thread(let threadID) = configuration.scope else { return }
        do {
            try checkAuthority()
            let current = try host.authoritativeThread(threadID: threadID, harnessID: configuration.harnessID)
            try updateSource(.thread(current))
        } catch { release() }
    }

    func checkAuthority() throws {
        guard !isReleased else { throw CancellationError() }
        if case .thread(let threadID) = configuration.scope {
            let current = try host.authoritativeThread(threadID: threadID, harnessID: configuration.harnessID)
            guard NativeHarnessSettingsConfiguration.thread(current).editorIdentity == configuration.editorIdentity,
                  baselineThreadSettings != nil else {
                throw PluginContractError("Thread settings belong to another workspace")
            }
        }
    }

    // Read independently of native discovery. A newer notification or a source
    // change fences a delayed response; the provider's retry state stays intact.
    func readStoredPublication() async throws {
        let owner = configuration
        guard owner.scope == .global(), !isReleased else { return }
        publicationRead += 1
        let read = publicationRead
        let reply = try await host.client.invoke("harness:settings-presentation", args: [owner.request(refresh: false, readPublished: true)])
        guard !Task.isCancelled, !isReleased, configuration == owner, publicationRead == read else { throw CancellationError() }
        guard reply["scope"] == .text("global"), reply["harnessId"] == .string(owner.harnessID), let value = reply["value"] else {
            throw PluginContractError("Published settings returned a mismatched scope or Harness")
        }
        try session.publishStored(value)
    }

    private func load(refresh: Bool) async throws -> JSONValue {
        try checkAuthority()
        sequence += 1
        let requestSequence = sequence
        loadingSequence = requestSequence
        defer {
            if sequence == requestSequence { lastLoad = .now }
            if loadingSequence == requestSequence { loadingSequence = nil }
        }
        let result = try await host.client.invoke("harness:settings-presentation", args: [configuration.request(refresh: refresh, readPublished: prefetchID == nil && !refresh)])
        try checkAuthority()
        guard requestSequence == sequence else { throw CancellationError() }
        let expectedScope: JSONValue
        switch configuration.scope {
        case .global: expectedScope = .text("global")
        case .thread(let threadID):
            expectedScope = .text("thread")
            guard result["threadId"] == .string(threadID) else { throw PluginContractError("Settings presentation returned another thread") }
        }
        guard result["scope"] == expectedScope, result["harnessId"] == .string(configuration.harnessID),
              let value = result["value"] else { throw PluginContractError("Settings presentation returned a mismatched scope or Harness") }
        if let error = result["executionSnapshotError"] {
            guard case .string(let text) = error else { throw PluginContractError("Invalid execution settings snapshot error") }
            executionSnapshotError = text
        } else { executionSnapshotError = nil }
        return value
    }

    public func threadSettings(input: HarnessThreadInput) throws -> AnyView {
        try checkAuthority()
        guard case .thread(let id) = configuration.scope, id == input.thread.id else {
            throw PluginContractError("Settings surface belongs to another thread")
        }
        guard let baselineThreadSettings, case .object(var values) = input.thread.json else {
            throw PluginContractError("Thread settings have no saved version")
        }
        // Keep the plugin's baseline stable while delivering the live execution
        // observation, so remote saves neither erase its draft nor enable edits
        // during an execution. The host owns the shared conflict interaction.
        values["settings"] = baselineThreadSettings.settings
        values["settingsRevision"] = .integer(baselineThreadSettings.revision)
        let editorInput = HarnessThreadInput(thread: try HarnessThread(json: .object(values)),
                                            readingTarget: input.readingTarget, git: input.git)
        return try session.threadSettings(input: editorInput) { [weak self] change in
            guard let self else { throw CancellationError() }
            try await saveThreadSettings(change, expectedRevision: baselineThreadSettings.revision)
        }
    }

    func saveThreadSettings(_ change: JSONValue, expectedRevision: Int) async throws {
        try checkAuthority()
        guard !isSavingThreadSettings, case .thread(let id) = configuration.scope else { throw CancellationError() }
        isSavingThreadSettings = true; threadSettingsFailure = nil
        defer { isSavingThreadSettings = false }
        do {
            let result = try await host.updateThreadSettings(threadID: id, harnessID: configuration.harnessID,
                change: change, expectedSettingsRevision: expectedRevision) { [weak self] in
                    guard let self else { throw CancellationError() }; try checkAuthority()
                }
            guard result.saved else {
                throw PluginContractError("Thread settings changed on another device. Your draft is retained; choose retry or reload above.")
            }
            guard result.settingsRevision >= expectedRevision else {
                throw PluginContractError("Thread settings update returned an older version")
            }
            baselineThreadSettings = ThreadSettingsSnapshot(revision: result.settingsRevision, settings: result.settings)
            threadSettingsEditorID = UUID()
        } catch {
            threadSettingsFailure = error.localizedDescription
            throw error
        }
    }

    public func harnessSettings(section: HarnessSettingsSection, executionSnapshot: Bool = false,
                                settingsFormPage: Bool = false, refreshPublished: ((Bool) async throws -> Void)? = nil, value: JSONValue,
                                change: @escaping (JSONValue) throws -> Void) throws -> AnyView {
        try checkAuthority()
        let harnessID = configuration.harnessID
        let settingsHost = HarnessSettingsHost(cwd: configuration.cwd,
            invokeExtension: { [weak self] method, payload in
                guard let self else { throw CancellationError() }
                try checkAuthority(); try await host.callbacks.beforeCommand(); try checkAuthority()
                return try await host.client.invoke("harness:extension", args: [.object([
                    "harnessId": .string(harnessID), "method": .string(method), "payload": payload
                ])])
            }, openExternal: { [weak self] url in
                guard let self else { throw CancellationError() }; try checkAuthority()
                try await host.callbacks.openExternal(url)
            })
        return try session.harnessSettings(section: section, executionSnapshot: executionSnapshot,
            settingsFormPage: settingsFormPage, refreshPublished: refreshPublished, value: value, host: settingsHost, change: { [weak self] value in
                guard let self else { throw CancellationError() }; try checkAuthority(); try change(value)
            })
    }
}

private struct ThreadSettingsSnapshot {
    let revision: Int
    let settings: JSONValue

    init(revision: Int, settings: JSONValue) { self.revision = revision; self.settings = settings }
    init?(_ configuration: NativeHarnessSettingsConfiguration) {
        guard case .thread = configuration.scope, let revision = configuration.source["settingsRevision"]?.intValue,
              revision >= 0, let settings = configuration.source["settings"] else { return nil }
        self.init(revision: revision, settings: settings)
    }
}

@MainActor
public struct NativeHarnessSettingsView: View {
    private let host: NativeHarnessHost
    private let configuration: NativeHarnessSettingsConfiguration
    private let section: HarnessSettingsSection
    private let executionSnapshot: Bool
    private let settingsFormPage: Bool
    private let readOnly: Bool
    private let chiefPresentation: NativeHarnessSettingsConfiguration?
    private let centersLoading: Bool
    private let refreshSequence: Int
    @Binding private var value: JSONValue
    @State private var surface: NativeHarnessSettingsSurface?
    @State private var failure: String?
    @State private var opening = false
    @State private var openID = UUID()
    @Environment(\.locale) private var locale

    private func text(_ chinese: String, _ english: String) -> String {
        locale.language.languageCode?.identifier == "zh" ? chinese : english
    }

    public init(host: NativeHarnessHost, configuration: NativeHarnessSettingsConfiguration,
                section: HarnessSettingsSection, executionSnapshot: Bool = false,
                settingsFormPage: Bool = false, readOnly: Bool = false, refreshSequence: Int = 0,
                centersLoading: Bool = false, chiefPresentation: NativeHarnessSettingsConfiguration? = nil, value: Binding<JSONValue>) {
        self.host = host; self.configuration = configuration; self.section = section
        self.executionSnapshot = executionSnapshot; self.settingsFormPage = settingsFormPage; _value = value
        self.readOnly = readOnly
        self.centersLoading = centersLoading; self.chiefPresentation = chiefPresentation
        self.refreshSequence = refreshSequence
    }

    public var body: some View {
        // Resource acquisition and incomplete plugin input independently report
        // readiness; neither may overwrite the other's current value.
        let cached = host.cachedSettingsSurface(configuration: configuration)
        let displayed = cached ?? surface
        // Only the options come from the preview. The form always edits the role binding.
        let available: NativeHarnessSettingsSurface? = {
            guard case .global = configuration.scope else { return nil }
            if displayed?.configuration == configuration, displayed?.hasPublishedPresentation == true { return displayed }
            guard let chief = chiefPresentation else { return nil }
            guard let seed = host.cachedSettingsSurface(configuration: chief), seed.hasPublishedPresentation else { return nil }
            return seed
        }()
        let acquired = !opening && failure == nil
            && displayed?.configuration == configuration
            && displayed?.isReleased == false && displayed?.loadState == .ready
            && (!executionSnapshot || displayed?.executionSnapshotError == nil)
        let previewReady = available != nil && (chiefPresentation != nil || !executionSnapshot)
        let resourceReady = host.settingsLifetime.available && (previewReady || acquired)
            && (!executionSnapshot || (value != .null && value != .object([:])))
        VStack(alignment: .leading, spacing: 8) {
            if !host.settingsLifetime.available {
                NativeSettingsNotice(message: text("连接后台服务后可读取 Agent 配置。", "Connect to the runtime service to load Agent configuration."))
            } else if let failure, !opening, available == nil {
                NativeSettingsNotice(message: text("读取设置失败：", "Unable to load settings: ") + failure, kind: .error,
                                     action: AnyView(retry))
            } else if let surface = available ?? displayed, !surface.isReleased,
                      available != nil || (surface.configuration.editorIdentity == configuration.editorIdentity && (surface.isReady || surface.loadState != .loading)) {
                if case .failed(let error) = displayed?.loadState {
                    NativeSettingsNotice(message: text("读取配置失败：", "Unable to load configuration: ") + error,
                                         kind: .error, action: AnyView(retry))
                }
                if executionSnapshot, surface.executionSnapshotError == nil, surface.isReady, value == .null || value == .object([:]) {
                    NativeHarnessStatusView(message: "运行配置尚未固定。请明确填写以下配置后保存。",
                                            english: "Execution settings are not pinned yet. Fill in the configuration below and save.")
                }
                content(surface, published: available != nil && (configuration.scope == .global() || surface !== displayed || surface.loadState != .ready))
            } else {
                let message = text("正在读取 Agent 配置…", "Loading Agent configuration…")
                if centersLoading {
                    NativeSettingsNotice.loading(message, alignment: .center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    NativeSettingsNotice.loading(message)
                }
            }
        }
        .task(id: SettingsLoadIdentity(configuration: configuration, generation: host.settingsLifetime.generation,
                                      resourceID: cached?.id)) {
            if host.settingsLifetime.available { await open() }
        }
        .onChange(of: refreshSequence) { _, _ in refresh() }
        .background { Color.clear.nativeSettingsEditorReady(resourceReady) }
        .onReceive(NotificationCenter.default.publisher(for: nativeSettingsDidBecomeActiveNotification)) { _ in refresh(force: false) }
        .onDisappear { openID = UUID(); opening = false; failure = nil; surface?.unmount(); surface = nil }
    }

    @ViewBuilder private func content(_ surface: NativeHarnessSettingsSurface, published: Bool = false) -> some View {
        // A refresh initiated by a preview belongs to the editor's destination.
        let refreshPublished: ((Bool) async throws -> Void)? = published ? { force in
            try await host.makeSettingsSurface(configuration: configuration).reload(refresh: force)
        } : nil
        switch Result(catching: { try surface.harnessSettings(section: section, executionSnapshot: executionSnapshot,
            settingsFormPage: settingsFormPage, refreshPublished: refreshPublished, value: value, change: { if !readOnly { value = $0 } }) }) {
        // Keep resource retry outside the disabled configuration controls.
        case .success(let content): content.environment(\.nativeSettingsReadOnly, readOnly)
                .environment(\.nativeSettingsExcludeOpenCodeFreeModels, configuration.excludesOpenCodeFreeModels)
        case .failure(let error): NativeHarnessStatusView(message: "此 Harness 的设置暂时不可用。", english: "This Harness settings view is unavailable.", detail: error.localizedDescription)
                .nativeSettingsEditorReady(false)
        }
    }
    private var retry: some View {
        Button(text(opening ? "重试中…" : "重试", opening ? "Retrying…" : "Retry")) { refresh() }
            .buttonStyle(.borderless).disabled(opening || !host.settingsLifetime.available)
            .nativeSettingsAction("retryLoad", label: "Retry loading settings") { refresh() }
    }

    private func open(refresh: Bool? = nil) async {
        guard !Task.isCancelled else { return }
        if refresh != true, let cached = host.cachedSettingsSurface(configuration: configuration),
           !cached.needsEditorLoad {
            openID = UUID(); opening = false; failure = nil; surface = cached
            return
        }
        let requestID = UUID(); openID = requestID; opening = true; failure = nil
        defer { if openID == requestID { opening = false } }
        do {
            let next: NativeHarnessSettingsSurface
            if case .thread = configuration.scope, let surface, !surface.isReleased,
               surface.configuration.editorIdentity == configuration.editorIdentity {
                try surface.updateSource(configuration)
                next = surface
            } else {
                surface?.unmount()
                next = try host.makeSettingsSurface(configuration: configuration)
                surface = next
            }
            if let refresh { try await next.reload(refresh: refresh) }
            else { try await next.loadIfNeeded() }
        } catch is CancellationError { }
        catch {
            // A shared read publishes its own error and may recover during a
            // workspace retry. Only keep errors the surface cannot present.
            guard !Task.isCancelled, openID == requestID else { return }
            if surface?.configuration != configuration || surface?.preparationError == nil {
                failure = error.localizedDescription
            }
        }
    }
    private func refresh(force: Bool = true) {
        guard !opening, host.settingsLifetime.available else { return }
        Task { await open(refresh: force) }
    }
}

private struct SettingsLoadIdentity: Equatable {
    let configuration: NativeHarnessSettingsConfiguration
    let generation: UUID
    // A page can mount before installation admits its global resource. Join
    // the workspace's eventual handle even when the saved source is unchanged.
    let resourceID: UUID?
}
