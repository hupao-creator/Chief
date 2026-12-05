import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

struct NativeTaskOrchestrationSettings: View {
    let model: NativeSettingsModel
    let harnesses: [AnyHarnessPlugin]
    let locale: DesktopLocale
    let focusRequest: Int
    @State private var catalog: [JSONText: [TaskCatalogModel]] = [:]
    @State private var catalogError: String?
    @State private var loading = true
    @State private var retry = 0
    @State private var editingRoleID: String?

    private var moku: JSONValue { model.draft.value["moku"] ?? .object([:]) }
    private var roles: [JSONValue] { moku["taskRoles"]?.arrayValue ?? [] }
    private var targets: [String] { moku["targetHarnessIds"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
    private var availableHarnesses: [AnyHarnessPlugin] {
        harnesses.filter { model.supports($0, role: .agentThread) }
    }
    private var preferredHarnessID: String {
        availableHarnesses.first { targets.contains($0.descriptor.id.string) }?.descriptor.id.string
            ?? availableHarnesses.first?.descriptor.id.string ?? ""
    }
    private var harnessOptions: [NativeSettingsOption] {
        availableHarnesses.map { .init(id: $0.descriptor.id, label: $0.descriptor.displayName.string) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let catalogError {
                SettingsNotice(catalogError, error: true) {
                    Button(locale.text("重试", "Retry")) { retry += 1 }
                }
            }
            taskRoles
        }
        .environment(\.nativeSettingsInteractionScope, "orchestration")
        .frame(maxWidth: NativeSettingsContentLayout.formWidth, alignment: .leading)
        .task(id: [model.dispatchPresentationVersions, .integer(retry)]) {
            loading = true
            do {
                let snapshot = try await model.loadDispatchOptions()
                try Task.checkCancellation()
                catalog = (snapshot.objectValue ?? [:]).reduce(into: [:]) { result, pair in
                    result[pair.key] = (pair.value.arrayValue ?? []).compactMap {
                        TaskCatalogModel($0, harness: pair.key.string, locale: locale)
                    }
                }
                catalogError = nil
            } catch {
                guard !Task.isCancelled else { return }
                catalogError = error.localizedDescription
            }
            loading = false
        }
        .onChange(of: focusRequest, initial: true) { _, _ in
            if let field = model.draft.firstInvalidField, field.hasPrefix("role.") {
                editingRoleID = String(field.dropFirst("role.".count))
            }
        }
    }

    private var taskRoles: some View {
        NativeSettingsGroup(title: locale.text("任务角色", "Task Roles"), action: AnyView(
            Button(locale.text("添加角色", "Add Role"), action: addRole)
                .nativeSettingsAction("role.add", label: "Add Role", action: addRole)
                .disabled(roles.count >= 64 || preferredHarnessID.isEmpty)
        )) {
            ForEach(roles.compactMap { $0["id"]?.stringValue }, id: \.self) { id in
                if let role = roles.first(where: { $0["id"] == .text(id) }) {
                    let purpose = role["whenToUse"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let title = role["name"]?.stringValue ?? purpose
                    let label = title.isEmpty ? locale.text("新角色", "New role") : title
                    Button { editingRoleID = editingRoleID == id ? nil : id } label: {
                        HStack {
                            Image(systemName: editingRoleID == id ? "chevron.down" : "chevron.right")
                                .font(.caption)
                            Text(label).fontWeight(.medium).lineLimit(1)
                            Spacer()
                            if let target = TaskDispatchModel(role["options"]) {
                                Text(target.label).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            }
                        }.contentShape(Rectangle()).padding(.vertical, 8)
                    }.buttonStyle(.plain)
                        .nativeSettingsAction("role.edit." + id, label: label, selected: editingRoleID == id) {
                            editingRoleID = editingRoleID == id ? nil : id
                        }.id("role." + id)
                    if editingRoleID == id { roleEditor(role, id: id) }
                }
            }
        }
    }

    private func addRole() {
        let id = UUID().uuidString.lowercased()
        let role: JSONValue = .object(["id": .text(id), "whenToUse": .text(""),
                                       "harnessId": .text(preferredHarnessID), "options": .object([:])])
        writeRoles(roles + [role])
        editingRoleID = id
    }
    private func writeRoles(_ next: [JSONValue], textEdit: Bool = false) {
        model.draft.change(settingsReplacing(model.draft.value, path: ["moku", "taskRoles"], value: .array(next)), textEdit: textEdit)
    }
    private func updateRole(_ id: String, _ field: String, _ value: JSONValue?, textEdit: Bool = false) {
        guard let index = roles.firstIndex(where: { $0["id"] == .text(id) }) else { return }
        var next = roles
        next[index] = settingsReplacing(next[index], path: [field], value: value)
        if field == "harnessId" { next[index] = settingsReplacing(next[index], path: ["options"], value: .object([:])) }
        writeRoles(next, textEdit: textEdit)
    }
    private func removeRole(_ id: String) {
        writeRoles(roles.filter { $0["id"] != .text(id) })
        editingRoleID = nil
    }

    @ViewBuilder private func roleEditor(_ role: JSONValue, id: String) -> some View {
        let harness = role["harnessId"]?.stringValue ?? ""
        SettingsRow(label: locale.text("何时使用", "When to use")) {
            NativeSettingsInput(value: .init(get: {
                roles.first { $0["id"] == .text(id) }?["whenToUse"]?.stringValue ?? ""
            }, set: { updateRole(id, "whenToUse", .text($0), textEdit: true) })).nativeSettingsControl("role.whenToUse")
        }
        SettingsRow(label: locale.text("Agent", "Agent")) {
            NativeSettingsSelect(value: .init(get: { JSONText(harness) }, set: {
                if $0.string != harness { updateRole(id, "harnessId", .string($0)) }
            }), options: harnessOptions).nativeSettingsControl("role.harness")
        }
        roleModelFields(role, harness: harness, id: id)
        if let issue = taskRoleIssue(role, locale: locale) {
            Text(issue).font(.callout).foregroundStyle(.secondary)
        } else if !targets.contains(harness) {
            Text(locale.text("请在 Chief Agent 中启用此任务目标。", "Enable this target on the Chief Agent tab to use this role."))
                .font(.callout).foregroundStyle(.secondary)
        }
        Button(locale.text("移除角色", "Remove Role"), role: .destructive) { removeRole(id) }
            .nativeSettingsAction("role.remove", label: "Remove Role") { removeRole(id) }
            .padding(.vertical, 8)
    }

    @ViewBuilder private func roleModelFields(_ role: JSONValue, harness: String, id: String) -> some View {
        let options = role["options"]
        let current = TaskDispatchModel(options)
        let choices = catalog[JSONText(harness)] ?? []
        let published = choices.first { $0.id == current }
        let placeholder = NativeSettingsOption(id: "", label: locale.text("选择模型", "Choose a model"), disabled: true)
        let unavailable = current.map { NativeSettingsOption(id: JSONText($0.selectionID), label: $0.label, disabled: true) }
        let selectable = choices.map { entry in
            NativeSettingsOption(id: JSONText(entry.id.selectionID), label: entry.label,
                                 disabled: entry.startingOptions == nil)
        }
        SettingsRow(label: locale.text("模型", "Model")) {
            NativeSettingsSelect(value: .init(get: { JSONText(current?.selectionID ?? "") }, set: { selection in
                guard let entry = choices.first(where: { $0.id.selectionID == selection.string }),
                      let next = entry.startingOptions else { return }
                if current != entry.id { updateRole(id, "options", next) }
            }), options: (current == nil ? [placeholder] : published == nil ? [unavailable].compactMap { $0 } : []) + selectable)
                .nativeSettingsControl("role.model")
        }
        if let published, let options {
            nativeOptions(published, options: options, harness: harness, id: id)
        } else if current != nil || choices.isEmpty {
            Text(loading ? locale.text("正在加载模型…", "Loading models…") :
                    current != nil ? locale.text("已保存的模型不在当前目录中。", "The saved model is unavailable in the current catalog.")
                    : locale.text("此 Agent 尚无可选模型。", "No models are available for this agent."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func nativeOptions(_ published: TaskCatalogModel, options: JSONValue, harness: String, id: String) -> some View {
        let choices = published.thinking
        if !choices.isEmpty {
            let current = choices.first(where: { $0.matches(options) })?.id
                ?? options["variant"]?.stringValue ?? options["thinkingLevel"]?.stringValue
                ?? options["thinking"]?["effort"]?.stringValue ?? options["thinking"]?["mode"]?.stringValue ?? ""
            SettingsRow(label: locale.text("思考强度", "Thinking")) {
                NativeSettingsSelect(value: .init(get: { JSONText(current) }, set: { value in
                    guard let choice = choices.first(where: { $0.id == value.string }) else { return }
                    var fields = options.objectValue ?? [:]
                    for key in ["variant", "thinkingLevel"] { fields[JSONText(key)] = nil }
                    fields.merge(choice.fields) { _, new in new }
                    updateRole(id, "options", .object(fields))
                }), options: choices.map { .init(id: JSONText($0.id), label: $0.label) }).nativeSettingsControl("role.thinking")
            }
        }
        if harness == "codex" {
            SettingsRow(label: locale.text("服务档位", "Service tier")) {
                NativeSettingsSelect(value: .init(get: { JSONText(options["serviceTier"]?.stringValue ?? "") }, set: {
                    updateRole(id, "options", settingsReplacing(options, path: ["serviceTier"], value: .string($0)))
                }), options: published.tiers).nativeSettingsControl("role.serviceTier")
            }
        }
    }
}
