import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import ChiefUI
import Observation
import SwiftUI

/// The native shell receives the same view models as a workspace, with process-local drafts and sample settings.
@MainActor @Observable
final class DemoWorkspaceShell {
    let motion: NativeReadingPageMotion
    let scene: NativeMokuSceneState
    private let overviewDraft: NativeComposerDraft
    private var threadDrafts: [JSONText: NativeComposerDraft] = [:]
    private(set) var draft: NativeComposerDraft
    private let settingsNavigation = NativeSettingsNavigation()
    let settings: NativeSettingsModel

    init() {
        let motion = NativeReadingPageMotion()
        self.motion = motion
        scene = NativeMokuSceneState(readingPanelMotion: motion)
        let overviewDraft = Self.makeDraft()
        self.overviewDraft = overviewDraft
        draft = overviewDraft
        settings = NativeSettingsModel(settings: .object(["moku": .object([
            "hostHarnessPreference": .text("codex"), "targetHarnessIds": .array([.text("codex")])])]),
            revision: 1, save: { .saved(settings: $0, revision: $1 + 1) },
            loadInstallations: { .object(["codex": .object(["status": .text("installed")])]) },
            generateRoleIdentity: { request in
                try await Task.sleep(for: .seconds(1))
                return Self.sampleCook(chinese: request["language"] == .text("zh"))
            }, loadDispatchOptions: {
                let choices = (Self.codexPresentation["models"]?.arrayValue ?? []).map { row -> JSONValue in
                    .object(["model": row["value"] ?? .null, "name": row["displayName"] ?? .null,
                             "thinking": row["thinking"] ?? .null, "serviceTiers": row["serviceTiers"] ?? .null])
                }
                return .object(["codex": .array(choices)])
            })
        let codex: JSONValue = .object(["key": .text("harness:codex"), "enabled": .bool(true),
            "harnessRoles": .array(["agent", "moku", "tag.settings", "report.settings"].map(JSONValue.text))])
        settings.receive(snapshot: .object(["plugins": .array([codex])]), runtimeAvailable: true)
    }

    // Offline demo fixture. The connected workspace requests its portrait from the Runtime.
    private static func sampleCook(chinese: Bool) -> JSONValue {
        let sprite = [
            "................", ".....00000......", "...00011000.....", "...01111110.....",
            "....000000......", "....022220......", "....023230......", ".....22220......",
            ".....0220.......", "...00144100.....", "..0111441110....", "..0211111120....",
            "...201101120....", "....0111110.....", "....0000000.....", "................"
        ]
        let rows = sprite.flatMap { row in
            let doubled = JSONValue.text(row.map { String(repeating: String($0), count: 2) }.joined())
            return [doubled, doubled]
        }
        return .object(["name": .text(chinese ? "试味员" : "Taste Tester"), "avatar": .object([
            "palette": .array(["#30282D", "#FFF3D6", "#D89A6C", "#452F39", "#D95E42"].map(JSONValue.text)),
            "rows": .array(rows)
        ])])
    }

    private static func makeDraft() -> NativeComposerDraft {
        NativeComposerDraft(services: .init(chooseItems: { _, _ in [] },
            stageFiles: { _, _ in throw DemoThread.readOnly }, discardAttachments: { _ in }))
    }

    func showOverview() {
        scene.readingPanelVisible = false
        scene.overviewVisible = true
        draft = overviewDraft
        scene.setComposerContext(draft, opensInput: false)
    }

    func showReader(threadID: JSONText?, inputReady: Bool = true) {
        scene.readingPanelVisible = true
        scene.overviewVisible = false
        if let threadID {
            let next = threadDrafts[threadID] ?? Self.makeDraft()
            threadDrafts[threadID] = next
            draft = next
        } else {
            draft = overviewDraft
        }
        let admitted = threadID != nil && inputReady
        scene.setComposerContext(draft, opensInput: threadID != nil, keepsInputOpen: threadID != nil,
                                 inputAdmissionReady: admitted, autofocus: false)
        if admitted { scene.setInputOpen(true) }
    }

    func openSettings() {
        settings.draft.beginPageEditing()
        settingsNavigation.section = NativeSettingsNavigation.defaultSection
        settingsNavigation.visit = UUID()
        scene.openSettings()
        Task { await settings.refreshInstallations(force: false) }
    }

    func settingsPage(locale: DesktopLocale, plugins: NativePluginComposition, general: Binding<NativeGeneralPreferences>) -> some View {
        NativeSettingsPage(model: settings, navigation: settingsNavigation, locale: locale,
            harnesses: plugins.harnesses.modules, general: general, harnessSettings: { request in
                do {
                    let plugin = try plugins.harnesses.require(request.harnessID)
                    let session = plugin.makeSettingsSession(load: { _ in Self.codexPresentation }, onError: { _ in })
                    try session.publishStored(Self.codexPresentation)
                    return try session.harnessSettings(section: request.section, executionSnapshot: request.executionSnapshot,
                        settingsFormPage: true, value: request.value.wrappedValue, host: nil, change: { request.value.wrappedValue = $0 })
                } catch { return AnyView(Text(error.localizedDescription)) }
            }, onClose: { [scene] _ in scene.closeSettings() }, mokuController: scene.settingsCharacter)
    }

    private static let codexPresentation: JSONValue = .object([
        "cli": .object(["available": .bool(true)]),
        "models": .array([.object([
            "value": .text("GPT-5.4"), "displayName": .text("GPT-5.4"),
            "thinking": .object(["kind": .text("effort"), "efforts": .array([.text("medium")])]),
            "supportedReasoningEfforts": .array([.object(["value": .text("medium")])]),
            "defaultReasoningEffort": .text("medium"), "serviceTiers": .array([])
        ])])
    ])
}
