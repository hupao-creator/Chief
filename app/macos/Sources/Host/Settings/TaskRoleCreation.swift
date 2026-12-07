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
    private(set) var isBuildingTeam = false
    private(set) var teamResult: JSONValue?
    private(set) var teamFailure: String?
    var selectedSuggestions = Set<Int>()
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
        discardTeam()
        editor = nil
        arrivals.removeAll()
    }

    func cancelGeneration() {
        job?.cancel()
        job = nil
        pending = nil
        isBuildingTeam = false
    }

    func generate(_ draft: RoleDraft, model: NativeSettingsModel, locale: DesktopLocale) {
        guard pending == nil, editor === draft else { return }
        let token = UUID()
        let configuration = draft.value
        var input = completionInput(model: model, locale: locale)
        input["whenToUse"] = configuration["whenToUse"] ?? .text(draft.purpose)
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

    private func completionInput(model: NativeSettingsModel, locale: DesktopLocale) -> [JSONText: JSONValue] {
        let saved = model.savedSettings["moku"]
        let staged = model.draft.value["moku"]
        var input: [JSONText: JSONValue] = ["language": .text(locale == .chinese ? "zh" : "en")]
        if saved?["hostHarnessPreference"] != staged?["hostHarnessPreference"] {
            input["chiefPreference"] = staged?["hostHarnessPreference"]
        }
        let changed = (staged?["executionHarnesses"]?.objectValue ?? [:]).filter {
            $0.value != saved?["executionHarnesses"]?[$0.key.string]
        }
        if !changed.isEmpty { input["chiefProfiles"] = .object(changed) }
        return input
    }

    func buildTeam(targets: [JSONValue], model: NativeSettingsModel, locale: DesktopLocale) {
        guard pending == nil, editor == nil else { return }
        let token = UUID()
        var input = completionInput(model: model, locale: locale)
        let staged = model.draft.value["moku"]?["targetHarnessIds"]
        if staged != model.savedSettings["moku"]?["targetHarnessIds"] {
            input["targetHarnessIds"] = staged
        }
        input["targets"] = .array(targets)
        discardTeam()
        isBuildingTeam = true
        pending = token
        let recommend = model.recommendTeam
        job = Task { [weak self] in
            do {
                let result = try await recommend(.object(input))
                try Task.checkCancellation()
                guard let self, pending == token else { return }
                guard let status = result["status"]?.stringValue,
                      ["ready", "noHistory", "noRecentModels", "noTargets", "noSuggestions"].contains(status) else {
                    throw PluginContractError(locale.text("Chief 返回了不完整的团队建议。", "Chief returned an incomplete team recommendation."))
                }
                teamResult = result
                selectedSuggestions = Set((result["roles"]?.arrayValue ?? []).indices)
            } catch {
                guard let self, !Task.isCancelled, pending == token else { return }
                teamFailure = error.localizedDescription
            }
            guard let self, pending == token else { return }
            pending = nil
            isBuildingTeam = false
            job = nil
        }
    }

    func discardTeam() {
        teamResult = nil
        teamFailure = nil
        selectedSuggestions.removeAll()
        isBuildingTeam = false
    }

    func addTeam(_ suggestions: [JSONValue], model: NativeSettingsModel, locale: DesktopLocale) {
        guard pending == nil, editor == nil, teamResult != nil else { return }
        let roles = model.draft.value["moku"]?["taskRoles"]?.arrayValue ?? []
        guard !suggestions.isEmpty, roles.count + suggestions.count <= 64 else { return }
        let added = suggestions.compactMap { suggestion -> JSONValue? in
            let id = UUID().uuidString.lowercased()
            var fields: [JSONText: JSONValue] = ["id": .text(id)]
            for key in ["name", "whenToUse", "harnessId", "options"] {
                fields[JSONText(key)] = suggestion[key]
            }
            let role = JSONValue.object(fields)
            return taskRoleIssue(role, locale: locale) == nil ? role : nil
        }
        guard added.count == suggestions.count else { return }
        for role in added {
            if let id = role["id"]?.stringValue { arrivals[id] = CACurrentMediaTime() }
        }
        model.draft.change(settingsReplacing(model.draft.value, path: ["moku", "taskRoles"], value: .array(roles + added)))
        discardTeam()
    }
}
