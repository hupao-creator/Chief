import AppKit
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import Observation
import SwiftUI

enum RoleStep: Int, CaseIterable {
    case harness, model, purpose

    func title(in locale: DesktopLocale) -> String {
        switch self {
        case .harness: locale.text("选择 Harness", "Choose Harness")
        case .model: locale.text("模型配置", "Model settings")
        case .purpose: locale.text("使用场景", "When to use")
        }
    }
}

// SwiftUI can keep the outgoing controls alive while the glass contracts.
// Give them their own draft lifetime across that transition.
@Observable final class RoleDraft {
    let id: String
    let original: JSONValue?
    var step: RoleStep
    var harnessID: String
    var options: JSONValue
    var purpose: String
    var composing = false

    init(role: JSONValue? = nil) {
        original = role
        id = role?["id"]?.stringValue ?? UUID().uuidString.lowercased()
        harnessID = role?["harnessId"]?.stringValue ?? ""
        options = role?["options"] ?? .object([:])
        purpose = role?["whenToUse"]?.stringValue ?? ""
        step = role == nil ? .harness : .purpose
    }

    var value: JSONValue {
        var fields = original?.objectValue ?? [:]
        fields["id"] = .text(id)
        fields["harnessId"] = .text(harnessID)
        fields["options"] = options
        fields["whenToUse"] = .text(purpose.trimmingCharacters(in: .whitespacesAndNewlines))
        return .object(fields)
    }
}

struct RoleEditor: View {
    @Bindable var draft: RoleDraft
    let harnesses: [AnyHarnessPlugin]
    let catalog: [JSONText: [TaskCatalogModel]]
    let locale: DesktopLocale
    let loading: Bool
    let targets: [String]
    let failure: String?
    var cancel: () -> Void
    var remove: () -> Void
    var save: (RoleDraft) -> Void

    private var models: [TaskCatalogModel] { catalog[JSONText(draft.harnessID)] ?? [] }
    private var usesProviderPicker: Bool { draft.harnessID == "opencode" }
    private var provider: String? { draft.options["provider"]?.stringValue }
    private var providerModels: [TaskCatalogModel] {
        guard usesProviderPicker else { return models }
        guard let provider else { return [] }
        return models.filter { $0.id.provider == provider }
    }
    private var selected: TaskCatalogModel? { providerModels.first { $0.id == current } }
    private var agent: AnyHarnessPlugin? { harnesses.first { $0.descriptor.id.string == draft.harnessID } }
    private var current: TaskDispatchModel? { TaskDispatchModel(draft.options) }
    private var hasSavedSelection: Bool {
        guard let original = draft.original else { return false }
        return original["harnessId"] == .text(draft.harnessID) && original["options"] == draft.options && current != nil
    }
    private var publishedSelection: Bool {
        guard let selected, selected.startingOptions != nil else { return false }
        let thinkingOK = selected.thinking.isEmpty || selected.thinking.contains { $0.matches(draft.options) }
        let tier = draft.options["serviceTier"]?.stringValue
        return thinkingOK && (selected.tiers.isEmpty || selected.tiers.contains { $0.id.string == tier })
    }
    private var selectionReady: Bool { hasSavedSelection || publishedSelection }
    private var canSave: Bool { !draft.composing && selectionReady && taskRoleIssue(draft.value, locale: locale) == nil }
    private var providerChoices: [NativeSettingsOption] {
        var seen = Set<String>()
        let providers = models.compactMap(\.id.provider).filter { seen.insert($0).inserted }
        var options = providers.map { NativeSettingsOption(id: JSONText($0), label: $0) }
        if let provider, !seen.contains(provider) {
            options.insert(.init(id: JSONText(provider), label: provider + " · " + locale.text("目录中不可用", "Unavailable in catalog"), disabled: true), at: 0)
        } else if provider == nil {
            options.insert(.init(id: "", label: locale.text("选择提供商…", "Choose a provider…"), disabled: true), at: 0)
        }
        return options
    }
    private var modelChoices: [NativeSettingsOption] {
        var options = providerModels.map { NativeSettingsOption(id: JSONText($0.id.selectionID), label: $0.label, disabled: $0.startingOptions == nil) }
        if let current, selected == nil {
            options.insert(.init(id: JSONText(current.selectionID), label: current.label, disabled: true), at: 0)
        } else if current == nil {
            options.insert(.init(id: "", label: locale.text("选择模型…", "Choose a model…"), disabled: true), at: 0)
        }
        return options
    }
    private var configurationNotice: String? {
        if loading { return locale.text("正在加载模型…", "Loading models…") }
        if current != nil && !publishedSelection {
            return locale.text("当前目录中没有此配置。", "This configuration is unavailable in the current catalog.")
        }
        if models.isEmpty { return locale.text("此 Harness 没有可选模型。", "No models are available for this Harness.") }
        return nil
    }
    private var finishTitle: String {
        if failure != nil { return locale.text("重试", "Retry") }
        return draft.original == nil ? locale.text("完成", "Finish") : locale.text("保存修改", "Save changes")
    }

    var body: some View {
        controls
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(rolePanelContentInset)
            .tint(nil)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text(draft.original == nil ? locale.text("添加角色", "Add Role") : locale.text("编辑角色", "Edit Role"))
                    .font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                RoleGlassButton(title: locale.text("取消编辑", "Cancel editing"), symbol: "xmark", action: cancel)
                    .font(.system(size: 11, weight: .semibold)).buttonBorderShape(.circle)
                .accessibilityLabel(locale.text("取消编辑", "Cancel editing")).help(locale.text("取消编辑", "Cancel editing"))
                .nativeSettingsAction("role.cancel", label: locale.text("取消编辑", "Cancel editing"), action: cancel)
                .accessibilityIdentifier("roles.cancel")
            }
            HStack(spacing: 9) {
                ForEach(RoleStep.allCases, id: \.self) { step in
                    if step != .harness {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(RoleInk.secondary).accessibilityHidden(true)
                    }
                    if step != draft.step && canVisit(step) {
                        RoleGlassButton(title: step.title(in: locale)) { move(to: step) }
                            .font(.system(size: 12))
                            .buttonBorderShape(.capsule).controlSize(.small)
                            .accessibilityIdentifier("roles.step." + String(step.rawValue))
                            .nativeSettingsAction("role.step." + String(step.rawValue), label: step.title(in: locale)) { move(to: step) }
                    } else {
                        Text(step.title(in: locale))
                            .font(.system(size: 12, weight: step == draft.step ? .bold : .regular))
                            .foregroundStyle(step == draft.step ? Color.primary : RoleInk.secondary)
                            .accessibilityAddTraits(step == draft.step ? .isSelected : [])
                    }
                }
            }.frame(minHeight: 24)
            Divider()
            switch draft.step {
            case .harness:
                harnessChoices
            case .model:
                modelConfiguration
            case .purpose:
                scenario
            }
        }
    }

    private var harnessChoices: some View {
        LazyVGrid(columns: [.init(.adaptive(minimum: 96), spacing: 9)], spacing: 9) {
            ForEach(harnesses, id: \.descriptor.id) { harness in
                let id = harness.descriptor.id.string
                let choose = {
                    if draft.harnessID != id { draft.options = .object([:]) }
                    draft.harnessID = id
                    draft.step = .model
                }
                Button(action: choose) {
                    HarnessSeat(harness: harness, selected: draft.harnessID == id)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(harness.descriptor.displayName.string)
                .accessibilityAddTraits(draft.harnessID == id ? .isSelected : [])
                .accessibilityIdentifier("roles.harness." + id)
                .nativeSettingsAction("role.harness." + id, label: harness.descriptor.displayName.string, selected: draft.harnessID == id, action: choose)
            }
        }
    }

    private var modelConfiguration: some View {
        VStack(alignment: .leading, spacing: 15) {
            if usesProviderPicker {
                RoleChoiceField(title: locale.text("提供商", "Provider"), id: "role.provider",
                                selection: Binding(get: { provider ?? "" }, set: { next in
                    guard !next.isEmpty, next != provider else { return }
                    draft.options = .object(["provider": .text(next)])
                }), options: providerChoices)
            }
            HStack(alignment: .top, spacing: 16) {
                RoleChoiceField(title: locale.text("模型", "Model"),
                                id: "role.model", selection: Binding(get: { current?.selectionID ?? "" }, set: { id in
                    guard let entry = providerModels.first(where: { $0.id.selectionID == id }),
                          entry.id != selected?.id, let initial = entry.startingOptions else { return }
                    draft.options = initial
                }), options: modelChoices)
                .disabled(usesProviderPicker && provider == nil)
                if let selected, !selected.thinking.isEmpty {
                    RoleChoiceField(title: locale.text("思考强度", "Thinking"), id: "role.thinking", selection: Binding(get: {
                        selected.thinking.first { $0.matches(draft.options) }?.id ?? ""
                    }, set: { choiceID in
                        guard let choice = selected.thinking.first(where: { $0.id == choiceID }) else { return }
                        var fields = draft.options.objectValue ?? [:]
                        fields["variant"] = nil
                        fields["thinkingLevel"] = nil
                        fields.merge(choice.fields) { _, new in new }
                        draft.options = .object(fields)
                    }), options: selected.thinking.map { .init(id: JSONText($0.id), label: $0.label) })
                }
                if let selected, !selected.tiers.isEmpty {
                    RoleChoiceField(title: locale.text("服务档位", "Service tier"), id: "role.serviceTier",
                                    selection: Binding(get: { draft.options["serviceTier"]?.stringValue ?? "default" },
                        set: { draft.options = settingsReplacing(draft.options, path: ["serviceTier"], value: .text($0)) }),
                                    options: selected.tiers)
                }
            }
            if let configurationNotice { Text(configurationNotice).font(.callout).foregroundStyle(RoleInk.secondary) }
            HStack {
                backButton(to: .harness)
                Spacer()
                RoleStepAction(title: locale.text("下一步", "Next"), id: "role.next", enabled: selectionReady) { move(to: .purpose) }
            }.buttonBorderShape(.capsule).controlSize(.large)
        }
    }

    private var scenario: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let current {
                HStack(spacing: 7) {
                    if let agent { agent.logo(size: 15) }
                    Text(verbatim: [agent?.descriptor.displayName.string ?? draft.harnessID, current.label,
                        selected?.thinking.first { $0.matches(draft.options) }?.label,
                        selected?.tiers.first { $0.id.string == draft.options["serviceTier"]?.stringValue }?.label]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(RoleInk.secondary).lineLimit(2)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(locale.text("何时使用这个角色？", "When should Chief use this role?")).font(.callout).fontWeight(.medium)
                RoleScenarioField(text: $draft.purpose, composing: $draft.composing, autofocus: draft.original == nil, locale: locale)
                    .nativeSettingsControl("role.whenToUse")
                    .frame(maxWidth: .infinity).frame(height: 76)
            }
            if (draft.value["whenToUse"]?.stringValue?.utf16.count ?? 0) > 2000 {
                Text(locale.text("使用场景最多 2,000 个字符。", "Use up to 2,000 characters.")).font(.callout).foregroundStyle(RoleInk.secondary)
            }
            if !targets.contains(draft.harnessID) {
                Text(locale.text("请在 Chief Agent 中启用此任务目标。", "Enable this target on the Chief Agent tab to use this role."))
                    .font(.callout).foregroundStyle(RoleInk.secondary)
            }
            if let failure {
                Text(failure).font(.callout).foregroundStyle(.primary).textSelection(.enabled)
                    .accessibilityIdentifier("roles.generationError")
            }
            HStack {
                backButton(to: .model)
                if draft.original != nil {
                    RoleGlassButton(title: locale.text("移除角色", "Remove Role"), role: .destructive, action: remove)
                        .nativeSettingsAction("role.remove", label: locale.text("移除角色", "Remove Role"), action: remove)
                }
                Spacer()
                RoleStepAction(title: finishTitle, id: "role.finish",
                               enabled: canSave) { save(draft) }
            }.buttonBorderShape(.capsule).controlSize(.large)
        }
    }

    private func backButton(to step: RoleStep) -> some View {
        RoleGlassButton(title: locale.text("上一步", "Back")) { move(to: step) }
            .nativeSettingsAction("role.back", label: locale.text("上一步", "Back")) { move(to: step) }
            .accessibilityIdentifier("roles.back")
    }

    private func canVisit(_ step: RoleStep) -> Bool {
        switch step {
        case .harness: true
        case .model: agent != nil || hasSavedSelection
        case .purpose: selectionReady
        }
    }

    private func move(to step: RoleStep) {
        guard canVisit(step) else { return }
        draft.step = step
    }
}

/// Glass can lose its accent when a window resigns key. Draw the label above
/// the native bezel so it uses the same appearance-aware ink as the form text.
struct RoleGlassButton: View {
    let title: String
    var symbol: String?
    var role: ButtonRole?
    var tint: Color?
    let action: () -> Void

    @ViewBuilder private var label: some View {
        if let symbol { Image(systemName: symbol).frame(width: 14, height: 14) }
        else { Text(title) }
    }

    var body: some View {
        Button(role: role, action: action) { label.hidden() }
            .buttonStyle(.glass).tint(tint)
            .overlay {
                label.foregroundStyle(Color.primary).allowsHitTesting(false).accessibilityHidden(true)
            }
            .accessibilityLabel(title)
    }
}

private struct RoleStepAction: View {
    let title: String
    let id: String
    let enabled: Bool
    let action: () -> Void
    var body: some View {
        Group {
            if enabled {
                RoleGlassButton(title: title, tint: NativePalette.settings.accent.swiftUI.opacity(0.22), action: action)
                    .font(.system(size: 13, weight: .semibold)).accessibilityIdentifier(id)
            } else {
                DisabledRoleAction(title: title, id: id).fixedSize()
                    .overlay {
                        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(RoleInk.secondary)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
            }
        }
        .nativeSettingsAction(id, label: title, action: action)
        .disabled(!enabled)
    }
}

private struct DisabledRoleAction: NSViewRepresentable {
    let title: String
    let id: String
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: nil, action: nil)
        button.bezelStyle = .glass
        button.controlSize = .large
        button.isEnabled = false
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        button.setAccessibilityLabel(title)
        button.setAccessibilityIdentifier(id)
        button.setAccessibilityEnabled(false)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        let ink = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
        return CGSize(width: ceil(ink.width) + 28, height: 28)
    }
}

private struct RoleChoiceField: View {
    let title: String
    let id: String
    @Binding var selection: String
    let options: [NativeSettingsOption]
    private var value: String { options.first { $0.id.string == selection }?.label ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(RoleInk.secondary)
            Picker(title, selection: $selection) {
                ForEach(options, id: \.id) { option in
                    Text(verbatim: option.label).tag(option.id.string).disabled(option.disabled)
                }
            }
            .labelsHidden().pickerStyle(.menu).menuStyle(.borderlessButton)
            .buttonStyle(.borderless).buttonSizing(.flexible)
            .controlSize(.large)
            .accessibilityIdentifier(id)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 33)
            .modifier(RoleGlass(cornerRadius: 17, interactive: true))
            .background(NativeSettingsControlRegistration(descriptor: .object([
                "kind": .text("select"), "label": .text(title), "value": .text(selection),
                "operations": .array([.text("select")]), "invalid": .bool(false),
                "options": .array(options.map { .object(["id": .string($0.id), "label": .text($0.label), "enabled": .bool(!$0.disabled)]) })
            ])) { _, value in
                guard case .string(let id) = value, options.contains(where: { $0.id == id && !$0.disabled }) else {
                    throw NativeSettingsControlError("invalid_request", "Choose an available option")
                }
                selection = id.string
            })
            .nativeSettingsControl(id)
            .help(value)
        }
    }
}

private struct HarnessSeat: View {
    let harness: AnyHarnessPlugin
    let selected: Bool

    var body: some View {
        VStack(spacing: 9) {
            harness.logo(size: 26).frame(height: 28)
            Text(verbatim: harness.descriptor.displayName.string).font(.system(size: 12, weight: .medium))
        }
        .frame(maxWidth: .infinity).frame(height: 72)
        .modifier(RoleGlass(cornerRadius: 14, interactive: true, tint: selected ? .accentColor.opacity(0.3) : nil))
        .contentShape(.rect(cornerRadius: 14))
    }
}
