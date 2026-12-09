import Foundation
import ChiefCore
import SwiftUI

public struct HarnessPluginDescriptor: Hashable, Sendable {
    public let id: JSONText
    public let displayName: JSONText
    public let installationGuide: URL?
    public init(id: JSONText, displayName: JSONText, installationGuide: URL? = nil) {
        self.id = id; self.displayName = displayName
        self.installationGuide = installationGuide
    }
}

public struct HarnessThreadInput: Hashable, Sendable {
    public let thread: HarnessThread
    public let readingTarget: HarnessReadingTarget?
    public let git: HarnessGitStatus?
    public init(thread: HarnessThread, readingTarget: HarnessReadingTarget? = nil, git: HarnessGitStatus? = nil) {
        self.thread = thread; self.readingTarget = readingTarget; self.git = git
    }
}

@MainActor
public struct HarnessThreadActions {
    public let interrupt: () async throws -> Void
    public let respond: (HarnessRespondRequest) async throws -> Void
    public let invokeHarnessExtension: (JSONText, JSONValue) async throws -> JSONValue
    public let forkThread: (JSONValue) async throws -> JSONText
    public let openExternal: (JSONText) async throws -> Void
    public let openFollowUp: (JSONText) -> Void
    public init(interrupt: @escaping () async throws -> Void,
                respond: @escaping (HarnessRespondRequest) async throws -> Void,
                invokeHarnessExtension: @escaping (JSONText, JSONValue) async throws -> JSONValue,
                forkThread: @escaping (JSONValue) async throws -> JSONText,
                openExternal: @escaping (JSONText) async throws -> Void,
                openFollowUp: @escaping (JSONText) -> Void) {
        self.interrupt = interrupt; self.respond = respond
        self.invokeHarnessExtension = invokeHarnessExtension; self.forkThread = forkThread
        self.openExternal = openExternal; self.openFollowUp = openFollowUp
    }
}

public struct HarnessOverviewFootprint: Hashable, Sendable {
    public let columns: Int
    public let rows: Int
    public init(columns: Int, rows: Int) { self.columns = columns; self.rows = rows }
}
public struct HarnessOverviewEnvelope: Hashable, Sendable {
    public let footprint: HarnessOverviewFootprint
    public let structureKey: JSONText
    public let excerpt: JSONText
    public init(footprint: HarnessOverviewFootprint, structureKey: JSONText, excerpt: JSONText) {
        self.footprint = footprint; self.structureKey = structureKey; self.excerpt = excerpt
    }
}
public struct HarnessOverviewProjection<Overview> {
    public let envelope: HarnessOverviewEnvelope
    public let view: Overview
    /// Supply the effective configuration when the card shows native runtime overrides.
    public let cardSettings: JSONValue?
    public init(envelope: HarnessOverviewEnvelope, view: Overview, cardSettings: JSONValue? = nil) {
        self.envelope = envelope; self.view = view; self.cardSettings = cardSettings
    }
    public init(footprint: HarnessOverviewFootprint, structureKey: JSONText, excerpt: JSONText,
                view: Overview, cardSettings: JSONValue? = nil) {
        self.init(envelope: HarnessOverviewEnvelope(footprint: footprint, structureKey: structureKey, excerpt: excerpt),
                  view: view, cardSettings: cardSettings)
    }
}
/// A bounded Overview-eligible agent message and timing for one exact execution.
public struct HarnessExecutionPreview: Hashable, Sendable {
    public let startedAt: Double
    public let finishedAt: Double?
    public let running: Bool
    public let excerpt: JSONText
    public init(startedAt: Double, finishedAt: Double?, running: Bool, excerpt: JSONText) throws {
        guard startedAt.isFinite, startedAt >= 0,
              finishedAt.map({ $0.isFinite && $0 >= startedAt }) ?? true,
              !running || finishedAt == nil else { throw PluginContractError("Invalid execution preview timing") }
        self.startedAt = startedAt; self.finishedAt = finishedAt; self.running = running
        self.excerpt = JSONText(String(excerpt.string.prefix(600)))
    }
}

public enum HarnessSettingsSection: String, Sendable { case cli, thread }
@MainActor
public struct HarnessSettingsHost {
    public let cwd: JSONText
    public let invokeExtension: (JSONText, JSONValue) async throws -> JSONValue
    public let openExternal: (JSONText) async throws -> Void
    public init(cwd: JSONText, invokeExtension: @escaping (JSONText, JSONValue) async throws -> JSONValue,
                openExternal: @escaping (JSONText) async throws -> Void) {
        self.cwd = cwd; self.invokeExtension = invokeExtension; self.openExternal = openExternal
    }
}
@MainActor
public struct HarnessSettingsProps<Value, Presentation> {
    public let section: HarnessSettingsSection
    public let executionSnapshot: Bool
    public let settingsFormPage: Bool
    public let value: Value
    public let resource: HarnessSettingsResource<Presentation>
    public let host: HarnessSettingsHost?
    public let change: (Value) -> Void
    public init(section: HarnessSettingsSection, executionSnapshot: Bool = false, settingsFormPage: Bool = false,
                value: Value, resource: HarnessSettingsResource<Presentation>, host: HarnessSettingsHost?,
                change: @escaping (Value) -> Void) {
        self.section = section; self.executionSnapshot = executionSnapshot; self.settingsFormPage = settingsFormPage
        self.value = value; self.resource = resource; self.host = host; self.change = change
    }
}

/// Statically linked Swift plugin. Its native history and overview representation
/// are private associated types; Core cannot inspect them or invent a timeline.
@MainActor
public protocol HarnessPlugin {
    associatedtype Overview
    associatedtype Logo: View
    associatedtype ThreadSettingsUpdate
    associatedtype HarnessSettings
    associatedtype SettingsPresentation
    associatedtype ThreadBody: View
    associatedtype OverviewBody: View
    associatedtype ThreadSettingsBody: View
    associatedtype HarnessSettingsBody: View
    var descriptor: HarnessPluginDescriptor { get }
    /// Compatibility/source metadata only. Visible host marks use logo(size:).
    var logoSource: String { get }
    @ViewBuilder func logo(size: CGFloat) -> Logo
    /// Adaptive brand accent for host presentation of this Harness.
    var themeColor: Color? { get }
    var translations: HarnessTranslationCatalog { get }
    var threadSettingsCodec: PluginValueCodec<ThreadSettingsUpdate> { get }
    var harnessSettingsCodec: PluginValueCodec<HarnessSettings> { get }
    var settingsPresentationCodec: PluginValueCodec<SettingsPresentation> { get }
    /// True when global execution presentation does not depend on any field
    /// of the saved profile, including model and executable selection.
    var executionCatalogIndependentOfProfile: Bool { get }
    /// A decoded response may still contain a failed CLI or an incomplete catalog.
    /// Keep that interpretation in the owning Harness, independent of mounted UI.
    func settingsPresentationIssue(_ presentation: SettingsPresentation) -> String?
    func projectOverview(input: HarnessThreadInput, availableColumns: Int) throws -> HarnessOverviewProjection<Overview>
    func executionPreview(thread: HarnessThread, executionID: JSONText) throws -> HarnessExecutionPreview?
    func readingPrefetchScopes(input: HarnessThreadInput) -> [HarnessContentScope]
    func projectMokuDock(input: HarnessThreadInput) throws -> HarnessMokuPresentation?
    @ViewBuilder func threadView(input: HarnessThreadInput, actions: HarnessThreadActions,
                                 context: HarnessRenderContext) -> ThreadBody
    /// Overview may answer an existing interaction, but never originate task input.
    @ViewBuilder func overviewCard(input: HarnessThreadInput, projection: Overview,
                                   respond: @escaping (HarnessRespondRequest) async throws -> Void,
                                   openThread: @escaping () -> Void) -> OverviewBody
    @ViewBuilder func threadSettings(input: HarnessThreadInput, resource: HarnessSettingsResource<SettingsPresentation>,
                                     update: @escaping (ThreadSettingsUpdate) async throws -> Void) -> ThreadSettingsBody
    @ViewBuilder func harnessSettings(props: HarnessSettingsProps<HarnessSettings, SettingsPresentation>) -> HarnessSettingsBody
}

extension HarnessPlugin {
    public var themeColor: Color? { nil }
    public var executionCatalogIndependentOfProfile: Bool { false }
    public func settingsPresentationIssue(_ presentation: SettingsPresentation) -> String? { nil }
    public func readingPrefetchScopes(input: HarnessThreadInput) -> [HarnessContentScope] { [] }
    public var translations: HarnessTranslationCatalog { [:] }
    public func executionPreview(thread: HarnessThread, executionID: JSONText) throws -> HarnessExecutionPreview? {
        guard let execution = thread.observation.latestExecution, execution.executionID == executionID else { return nil }
        return try .init(startedAt: execution.startedAt, finishedAt: execution.finishedAt,
                         running: execution.status == .running || execution.status == .waitingForUser,
                         excerpt: execution.summary ?? "")
    }
    public func projectMokuDock(input: HarnessThreadInput) throws -> HarnessMokuPresentation? { nil }
}
