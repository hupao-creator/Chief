import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

struct NativeTaskOrchestrationSettings: View {
    let model: NativeSettingsModel
    let harnesses: [AnyHarnessPlugin]
    let locale: DesktopLocale
    let focusRequest: Int
    let onCloseRequest: () -> Void
    @State private var catalog: [JSONText: [TaskCatalogModel]] = [:]
    @State private var catalogError: String?
    @State private var loading = true
    @State private var retry = 0
    @State private var activeHarness = ""
    @State private var search = ""
    @State private var editingRoleID: String?

    private var moku: JSONValue { model.draft.value["moku"] ?? .object([:]) }
    private var roles: [JSONValue] { moku["taskRoles"]?.arrayValue ?? [] }
    private var targets: [String] { moku["targetHarnessIds"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
    private var availableHarnesses: [AnyHarnessPlugin] {
        harnesses.filter { model.supports($0, role: .agentThread) }
    }
    private var harnessID: String {
        availableHarnesses.contains(where: { $0.descriptor.id.string == activeHarness }) ? activeHarness : preferredHarnessID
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
            allowedModels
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

    private func models(_ id: String) -> [TaskCatalogModel] {
        catalog[JSONText(id)] ?? []
    }
    private func allowed(_ id: String) -> [TaskDispatchModel]? {
        moku["modelAllowlists"]?[id]?.arrayValue?.compactMap(TaskDispatchModel.init)
    }
    private func writeList(_ list: [TaskDispatchModel]?) {
        let next = settingsReplacing(model.draft.value, path: ["moku", "modelAllowlists", harnessID],
                                     value: list.map { .array($0.map(\.json)) })
        model.draft.change(next)
    }
    private func toggleModel(_ id: TaskDispatchModel) {
        guard var list = allowed(harnessID) else { return }
        if list.contains(id) { list.removeAll { $0 == id } } else if list.count < 4096 { list.append(id) }
        writeList(list)
    }

    private var allowedModels: some View {
        SettingsGroup(title: locale.text("允许的模型", "Allowed Models")) {
            SettingsRow(label: locale.text("Agent", "Agent")) {
                NativeSettingsSelect(value: .init(get: { JSONText(harnessID) }, set: { activeHarness = $0.string; search = "" }),
                                     options: harnessOptions).nativeSettingsControl("allow.harness")
            }
            if !harnessID.isEmpty {
                SettingsRow(label: locale.text("仅允许选中的模型", "Only allow selected models")) {
                    NativeSettingsToggle(value: .init(get: { allowed(harnessID) != nil },
                        set: { writeList($0 ? [] : nil) })).nativeSettingsControl("allow.restrict")
                }
                if let list = allowed(harnessID) { modelList(list) }
            }
        }
    }

    @ViewBuilder private func modelList(_ list: [TaskDispatchModel]) -> some View {
        let published = models(harnessID)
        let names = Dictionary(published.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        let selectedIDs = Set(list)
        let savedOnly = list.filter { names[$0] == nil }
        let choices = (savedOnly + published.map(\.id)).filter { id in
            search.isEmpty || (names[id] ?? id.label).localizedCaseInsensitiveContains(search)
        }
        VStack(alignment: .leading, spacing: 8) {
            TextField(locale.text("查找模型", "Find a model"), text: $search)
                .textFieldStyle(.roundedBorder)
            if choices.isEmpty {
                Text(loading ? locale.text("正在加载模型…", "Loading models…")
                     : search.isEmpty ? locale.text("尚无已发布的模型。", "No models have been reported yet.")
                     : locale.text("没有匹配的模型。", "No matching models.")).foregroundStyle(.secondary)
            } else {
                NativeScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(choices, id: \.self) { id in
                            let selected = selectedIDs.contains(id)
                            let label = names[id] ?? (id.label + locale.text("（目录中不可用）", " (Unavailable in catalog)"))
                            Button { toggleModel(id) } label: {
                                Label(label, systemImage: selected ? "checkmark.square.fill" : "square")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .nativeSettingsAction("allow.model." + id.selectionID, label: label, selected: selected) { toggleModel(id) }
                        }
                    }.padding(.vertical, 3)
                }.frame(height: min(200, CGFloat(choices.count) * 24 + 8))
            }
            if list.isEmpty {
                Text(locale.text("选中模型后，此 Agent 才能接收新任务。", "Select a model to let this agent take new tasks."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 8)
    }

    private var taskRoles: some View {
        NativeSettingsGroup(title: locale.text("任务角色", "Task Roles"), action: AnyView(
            Button(locale.text("添加角色", "Add Role"), action: addRole)
                .nativeSettingsAction("role.add", label: "Add Role", action: addRole)
                .disabled(roles.count >= 64 || preferredHarnessID.isEmpty)
        )) {
            ForEach(roles.compactMap { $0["id"]?.stringValue }, id: \.self) { id in
                if let role = roles.first(where: { $0["id"] == .text(id) }) {
                    let title = role["name"]?.stringValue ?? ""
                    let label = title.isEmpty ? locale.text("新角色", "New role") : title
                    Button { editingRoleID = editingRoleID == id ? nil : id } label: {
                        HStack {
                            Image(systemName: editingRoleID == id ? "chevron.down" : "chevron.right")
                                .font(.caption)
                            Text(label).fontWeight(.medium)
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
        let role: JSONValue = .object(["id": .text(id), "name": .text(""), "whenToUse": .text(""),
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
    private func roleText(_ id: String, _ field: String) -> Binding<String> {
        .init(get: { roles.first { $0["id"] == .text(id) }?[field]?.stringValue ?? "" },
              set: { updateRole(id, field, $0.isEmpty && field == "instructions" ? nil : .text($0), textEdit: true) })
    }
    private func removeRole(_ id: String) {
        writeRoles(roles.filter { $0["id"] != .text(id) })
        editingRoleID = nil
    }

    @ViewBuilder private func roleEditor(_ role: JSONValue, id: String) -> some View {
        let harness = role["harnessId"]?.stringValue ?? ""
        SettingsRow(label: locale.text("角色名称", "Role name")) {
            NativeSettingsInput(value: roleText(id, "name")).nativeSettingsControl("role.name")
        }
        SettingsRow(label: locale.text("何时使用", "When to use")) {
            NativeSettingsInput(value: roleText(id, "whenToUse")).nativeSettingsControl("role.whenToUse")
        }
        SettingsRow(label: locale.text("Agent", "Agent")) {
            NativeSettingsSelect(value: .init(get: { JSONText(harness) }, set: {
                if $0.string != harness { updateRole(id, "harnessId", .string($0)) }
            }), options: harnessOptions).nativeSettingsControl("role.harness")
        }
        roleModelFields(role, harness: harness, id: id)
        let instructions = locale.text("执行指令（可选）", "Instructions (optional)")
        SettingsRow(label: instructions, stacked: true) {
            SettingsTextArea(text: roleText(id, "instructions"), accessibilityLabel: instructions, onEscape: onCloseRequest)
                .nativeSettingsControl("role.instructions").frame(height: 80)
        }
        if let issue = taskRoleIssue(role, in: roles, locale: locale) {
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
        let list = allowed(harness).map(Set.init)
        let choices = models(harness).filter { entry in list?.contains(entry.id) ?? true }
        let published = choices.first { $0.id == current }
        let blocked = current.map { list?.contains($0) == false } ?? false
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
        } else if blocked {
            Text(locale.text("此角色的模型未列入允许的模型。请选择其他模型，或将其加入清单。",
                             "This role’s model is excluded. Choose another model or add it to Allowed Models."))
                .font(.callout).foregroundStyle(.secondary)
        } else if current != nil || choices.isEmpty {
            Text(loading ? locale.text("正在加载模型…", "Loading models…") :
                    current != nil ? locale.text("已保存的模型不在当前目录中。", "The saved model is unavailable in the current catalog.")
                    : locale.text("没有可选模型。请检查此 Agent 的模型和允许清单。", "No models to choose from. Check this agent’s models and Allowed Models."))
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
