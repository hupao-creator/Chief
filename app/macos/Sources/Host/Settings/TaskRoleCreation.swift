import ChiefCore
import ChiefPluginAPI
import Observation
import QuartzCore

/// A Settings visit owns the in-flight generation. Closing the visit or cancelling
/// invalidates its token even when a Harness finishes after cancellation.
@MainActor @Observable final class TaskRoleCreation {
    var editor: RoleDraft?
    private(set) var pending: UUID?
    private(set) var failure: String?
    private(set) var arrivals: [String: CFTimeInterval] = [:]
    @ObservationIgnored private var job: Task<Void, Never>?

    func edit(_ draft: RoleDraft?) {
        guard pending == nil else { return }
        failure = nil
        editor = draft
    }

    func reset() {
        job?.cancel()
        job = nil
        pending = nil
        failure = nil
        editor = nil
        arrivals.removeAll()
    }

    func cancelGeneration() {
        job?.cancel()
        job = nil
        pending = nil
    }

    func generate(_ draft: RoleDraft, model: NativeSettingsModel, locale: DesktopLocale) {
        guard pending == nil, editor === draft else { return }
        let token = UUID()
        let configuration = draft.value
        let saved = model.savedSettings["moku"]
        let staged = model.draft.value["moku"]
        var input: [JSONText: JSONValue] = ["whenToUse": configuration["whenToUse"] ?? .text(draft.purpose), "language": .text(locale == .chinese ? "zh" : "en")]
        if saved?["hostHarnessPreference"] != staged?["hostHarnessPreference"] {
            input["chiefPreference"] = staged?["hostHarnessPreference"]
        }
        let changed = (staged?["executionHarnesses"]?.objectValue ?? [:]).filter {
            $0.value != saved?["executionHarnesses"]?[$0.key.string]
        }
        if !changed.isEmpty { input["chiefProfiles"] = .object(changed) }
        pending = token
        failure = nil
        let generate = model.generateRoleIdentity
        job = Task { [weak self, weak model] in
            do {
                let identity = try await generate(.object(input))
                try Task.checkCancellation()
                guard let self, let model, pending == token else { return }
                guard let name = identity["name"]?.stringValue, !name.isEmpty, let avatar = identity["avatar"] else {
                    throw PluginContractError(locale.text("角色生成结果不完整。", "Chief returned an incomplete role."))
                }
                let roles = model.draft.value["moku"]?["taskRoles"]?.arrayValue ?? []
                guard roles.count < 64 else {
                    throw PluginContractError(locale.text("最多可保存 64 个角色。", "You can save up to 64 roles."))
                }
                var fields = configuration.objectValue ?? [:]
                fields["name"] = .text(name)
                fields["avatar"] = avatar
                arrivals[draft.id] = CACurrentMediaTime()
                model.draft.change(settingsReplacing(model.draft.value, path: ["moku", "taskRoles"], value: .array(roles + [.object(fields)])))
                editor = nil
            } catch {
                guard let self, !Task.isCancelled, pending == token else { return }
                failure = error.localizedDescription
            }
            guard let self, pending == token else { return }
            pending = nil
            job = nil
        }
    }
}
