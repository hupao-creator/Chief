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
    private var editor: RoleDraft? { identities.editor }
    @State private var editorHeight: CGFloat = 232
    @State private var panelSize: CGSize = .zero
    @State private var panelGlassOpacity: CGFloat = 0
    private var identities: TaskRoleCreation { model.roleCreation }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var roles: [JSONValue] { model.draft.value["moku"]?["taskRoles"]?.arrayValue ?? [] }
    private var available: [AnyHarnessPlugin] { harnesses.filter { model.supports($0, role: .agentThread) } }
    private var reviewingTeam: Bool { identities.teamResult != nil || identities.teamFailure != nil }
    private var canBuildTeam: Bool { !loading && roles.count < 64 && model.runtimeAvailable }
    private var canEditRole: Bool { identities.pending == nil && !reviewingTeam }
    private var compact: Bool { editor == nil && identities.pending == nil && !reviewingTeam }
    private var targetIDs: [String] {
        model.draft.value["moku"]?["targetHarnessIds"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }
    private var teamTargets: [JSONValue] {
        available.flatMap { harness in
            let id = harness.descriptor.id.string
            guard targetIDs.contains(id) else { return [JSONValue]() }
            var models = catalog[JSONText(id)] ?? []
            let configured = TaskDispatchModel(model.draft.value["harnesses"]?[id]?["threadSettings"])
            if let index = models.firstIndex(where: { $0.id == configured && $0.startingOptions != nil }) {
                let preferred = models.remove(at: index)
                models.insert(preferred, at: 0)
            }
            return models.compactMap(\.startingOptions).prefix(4).map {
                .object(["harnessId": .text(id), "options": $0])
            }
        }
    }

    var body: some View {
        VStack(spacing: 18) {
            if let catalogError {
                SettingsNotice(catalogError, error: true) {
                    RoleGlassButton(title: locale.text("重试", "Retry")) { retry += 1 }
                }
            }
            roster
            creation
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    let animation: Animation? = reduceMotion || panelSize == .zero
                        ? nil : .easeOut(duration: 0.36)
                    withAnimation(animation) { panelSize = size }
                }
                .onChange(of: compact, initial: true) { _, isCompact in
                    let animation: Animation? = reduceMotion || panelSize == .zero
                        ? nil : .easeOut(duration: 0.36)
                    withAnimation(animation) { panelGlassOpacity = isCompact ? 0 : 1 }
                }
                .modifier(RolePanelPresentation(size: panelSize, compact: compact, glassOpacity: panelGlassOpacity))
        }
        .frame(maxWidth: NativeSettingsContentLayout.illustrationWidth)
        .environment(\.nativeSettingsInteractionScope, "orchestration")
        .task(id: [model.dispatchPresentationVersions, .integer(retry), .text(locale.rawValue)]) {
            loading = true
            do {
                let snapshot = try await model.loadDispatchOptions()
                try Task.checkCancellation()
                catalog = (snapshot.objectValue ?? [:]).reduce(into: [:]) { result, entry in
                    result[entry.key] = entry.value.arrayValue?.compactMap {
                        TaskCatalogModel($0, harness: entry.key.string, locale: locale)
                    } ?? []
                }
                catalogError = nil
            } catch {
                guard !Task.isCancelled else { return }
                catalogError = error.localizedDescription
            }
            loading = false
        }
        .onChange(of: focusRequest, initial: true) { _, _ in
            if let field = model.draft.firstInvalidField, field.hasPrefix("role."),
               let role = roles.first(where: { "role." + $0.roleID == field }) { identities.edit(RoleDraft(role: role)) }
        }
    }

    @ViewBuilder private var creation: some View {
        if identities.pending != nil {
            generating.frame(height: editorHeight)
        } else if reviewingTeam {
            teamReview.padding(rolePanelContentInset)
        } else if let editor {
            RoleEditor(draft: editor, harnesses: available, catalog: catalog, locale: locale, loading: loading,
                       targets: model.draft.value["moku"]?["targetHarnessIds"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                       failure: identities.failure, cancel: { identities.edit(nil) }, remove: { remove(editor.id) }, save: save)
                .id(editor.id)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if height > 0 { editorHeight = height }
                }
        } else {
            creationActions
        }
    }

    private var creationActions: some View {
        RoleCreationActionRow {
            creationButton(locale.text("添加角色", "Add Role"), symbol: "plus", id: "add",
                           enabled: roles.count < 64 && !available.isEmpty, action: add)
            creationButton(locale.text("从历史搭建团队", "Build Team from History"), symbol: "clock.arrow.circlepath",
                           id: "team.build", detail: locale.text(
                            "使用你在其他 Harness 中直接完成的会话。少量任务原文节选会发给当前的 Chief 模型。",
                            "Use sessions you started directly in other harnesses. Short excerpts of your tasks are sent to the current Chief model."),
                           enabled: canBuildTeam, action: buildTeam)
        }
    }

    private func creationButton(_ title: String, symbol: String, id: String, detail: String? = nil,
                                enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Label(title, systemImage: symbol)
                    .font(.system(size: 13, weight: .semibold))
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(RoleInk.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 64, maxHeight: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .modifier(RoleGlass(cornerRadius: 26, interactive: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(detail ?? "")
        .accessibilityIdentifier("roles." + id)
        .nativeSettingsAction("role." + id, label: title, enabled: enabled, action: action)
        .disabled(!enabled)
    }

    private func buildTeam() {
        guard canBuildTeam else { return }
        identities.buildTeam(targets: teamTargets, model: model, locale: locale)
    }

    private func harnessName(_ id: String) -> String {
        harnesses.first { $0.descriptor.id.string == id }?.descriptor.displayName.string ?? id
    }

    private func canAdd(_ suggestion: JSONValue) -> Bool {
        guard let id = suggestion["harnessId"]?.stringValue, targetIDs.contains(id),
              let destination = TaskDispatchModel(suggestion["options"]),
              catalog[JSONText(id)]?.contains(where: { $0.id == destination && $0.startingOptions != nil }) == true,
              let name = suggestion["name"]?.stringValue, let purpose = suggestion["whenToUse"]?.stringValue,
              !roles.contains(where: {
                  $0.roleName.lowercased() == name.lowercased() ||
                  $0["whenToUse"]?.stringValue?.lowercased() == purpose.lowercased()
              }) else { return false }
        return true
    }

    private var teamReview: some View {
        let result = identities.teamResult
        let suggestions = result?["roles"]?.arrayValue ?? []
        let selected = suggestions.enumerated().compactMap { index, suggestion in
            identities.selectedSuggestions.contains(index) && canAdd(suggestion) ? suggestion : nil
        }
        let failed = (result?["failedSources"]?.arrayValue ?? []).compactMap(\.stringValue).map(harnessName)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(locale.text("团队建议", "Team Preview"))
                    .font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                RoleGlassButton(title: locale.text("关闭", "Dismiss"), symbol: "xmark", action: identities.discardTeam)
                    .nativeSettingsAction("role.team.dismiss", label: locale.text("关闭", "Dismiss"), action: identities.discardTeam)
            }
            if let failure = identities.teamFailure {
                SettingsNotice(failure, error: true)
            } else if suggestions.isEmpty {
                SettingsNotice(teamStatus(result?["status"]?.stringValue))
            }
            if !failed.isEmpty {
                let sources = failed.joined(separator: ", ")
                SettingsNotice(locale.text("部分历史无法读取（\(sources)）。", "Some history could not be read (\(sources))."))
            }
            ForEach(suggestions.indices, id: \.self) { index in
                teamRow(suggestions[index], index: index)
            }
            HStack {
                let retryTitle = locale.text("重试", "Retry")
                RoleGlassButton(title: retryTitle, action: buildTeam)
                    .nativeSettingsAction("role.team.retry", label: retryTitle, enabled: canBuildTeam, action: buildTeam)
                    .disabled(!canBuildTeam)
                if !suggestions.isEmpty {
                    let title = locale.text("添加所选角色", "Add Selected Roles")
                    let enabled = !selected.isEmpty && roles.count + selected.count <= 64
                    let add = { identities.addTeam(selected, model: model, locale: locale) }
                    RoleGlassButton(title: title, action: add)
                        .nativeSettingsAction("role.team.add", label: title, enabled: enabled, action: add)
                        .disabled(!enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func teamRow(_ suggestion: JSONValue, index: Int) -> some View {
        let name = suggestion["name"]?.stringValue ?? ""
        let destination = TaskDispatchModel(suggestion["options"])?.label ?? ""
        let target = harnessName(suggestion["harnessId"]?.stringValue ?? "")
        let sources = (suggestion["sources"]?.arrayValue ?? []).compactMap(\.stringValue).map(harnessName).joined(separator: ", ")
        let selectable = canAdd(suggestion)
        let active = selectable && identities.selectedSuggestions.contains(index)
        let select = {
            guard selectable else { return }
            if identities.selectedSuggestions.contains(index) {
                identities.selectedSuggestions.remove(index)
            } else {
                identities.selectedSuggestions.insert(index)
            }
        }
        return HStack(alignment: .top, spacing: 10) {
            Button(action: select) {
                Image(systemName: active ? "checkmark.square.fill" : "square")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityAddTraits(active ? .isSelected : [])
            .nativeSettingsAction("role.team.select.\(index)", label: name, selected: active, enabled: selectable, action: select)
            .disabled(!selectable)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 14, weight: .semibold))
                Text(suggestion["whenToUse"]?.stringValue ?? "")
                Text(target + " · " + destination).foregroundStyle(RoleInk.secondary)
                Text(locale.text("参考历史（\(sources)）", "Based on \(sources) history")).foregroundStyle(RoleInk.secondary)
                if !selectable {
                    Text(locale.text("角色已存在或目标不可用。", "A matching role exists or this target is unavailable."))
                        .foregroundStyle(RoleInk.secondary)
                }
            }
            .font(.system(size: 12))
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func teamStatus(_ status: String?) -> String {
        switch status {
        case "noTargets": locale.text("请在首席智能体页底栏启用至少一个有可用模型的 Harness。", "Enable at least one harness with an available model in the bottom row on Chief Agent.")
        case "noSuggestions": locale.text("示例不足以建议可复用的任务角色。", "These examples did not support reusable task roles.")
        default: locale.text("没有找到符合条件的外部会话任务。", "No eligible tasks were found in external sessions.")
        }
    }

    private var roster: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(alignment: .firstTextBaseline) {
                Text(locale.text("任务角色", "Task Roles")).font(.system(size: 21, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(locale.text("\(roles.count) 位成员", "\(roles.count) " + (roles.count == 1 ? "member" : "members"))).font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(RoleInk.secondary)
                    .accessibilityIdentifier("roles.count")
            }
            if roles.isEmpty {
                Text(locale.text("还没有任务角色", "No task roles yet")).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 110)
            } else {
                LazyVGrid(columns: [.init(.adaptive(minimum: 110), spacing: 12)], spacing: 12) {
                    ForEach(roles, id: \.roleID) { role in
                        if let arrival = identities.arrivals[role.roleID] {
                            member(role).mask { RoleInkReveal(arrival: arrival) }
                        } else {
                            member(role)
                        }
                    }
                }
            }
        }
        .padding(22)
        .modifier(RoleGlass(cornerRadius: 27))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(locale.text("任务角色", "Task Roles")).accessibilityIdentifier("roles.roster")
    }

    private func member(_ role: JSONValue) -> some View {
        let edit = {
            guard canEditRole else { return }
            identities.edit(editor?.id == role.roleID ? nil : RoleDraft(role: role))
        }
        return Button(action: edit) {
            RoleTile(role: role,
                     name: role.roleName, selected: editor?.id == role.roleID)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(canEditRole)
        .accessibilityRespondsToUserInteraction(canEditRole)
        .accessibilityLabel(role.roleName)
        .accessibilityHint(locale.text("查看或修改角色配置", "View or edit role settings"))
        .nativeSettingsAction("role.edit." + role.roleID, label: role.roleName,
                              selected: editor?.id == role.roleID, enabled: canEditRole, action: edit)
        .disabled(!canEditRole)
        .id("role." + role.roleID)
        .accessibilityIdentifier("roles.member." + role.roleID)
        .help(role.roleName)
    }

    private var generating: some View {
        let heading = identities.isBuildingTeam
            ? locale.text("从历史搭建团队", "Build Team from History")
            : locale.text("添加角色", "Add Role")
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(heading).font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                GlassEffectContainer {
                    RoleGlassButton(title: locale.text("取消", "Cancel"), action: identities.cancelGeneration)
                        .nativeSettingsAction("role.cancelGeneration", label: locale.text("取消", "Cancel"), action: identities.cancelGeneration)
                        .buttonBorderShape(.capsule)
                        .accessibilityIdentifier("roles.cancelGeneration")
                }
            }
            VStack(spacing: 10) {
                if reduceMotion {
                    Image(systemName: "hourglass").frame(width: 24, height: 24).accessibilityHidden(true)
                } else {
                    NativeStatusSpinner(size: 24, lineWidth: 2.5).padding(.bottom, 4)
                }
                Text(identities.isBuildingTeam
                     ? locale.text("正在准备团队建议", "Preparing team suggestions")
                     : locale.text("正在生成头像和名称", "Generating avatar and name")).font(.system(size: 15, weight: .medium))
                    .accessibilityIdentifier("roles.generating")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(rolePanelContentInset)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(heading).accessibilityIdentifier("roles.creationPanel")
    }

    private func add() {
        guard roles.count < 64, !available.isEmpty else { return }
        identities.edit(RoleDraft())
    }

    private func remove(_ id: String) {
        model.draft.change(settingsReplacing(model.draft.value, path: ["moku", "taskRoles"], value: .array(roles.filter { $0.roleID != id })))
        identities.edit(nil)
    }

    private func save(_ draft: RoleDraft) {
        guard taskRoleIssue(draft.value, locale: locale) == nil else { return }
        if let original = draft.original {
            if let index = roles.firstIndex(where: { $0.roleID == draft.id }) {
                var next = roles
                for key in ["whenToUse", "harnessId", "options"] where draft.value[key] != original[key] {
                    next[index] = settingsReplacing(next[index], path: [key], value: draft.value[key])
                }
                model.draft.change(settingsReplacing(model.draft.value, path: ["moku", "taskRoles"], value: .array(next)))
            }
            identities.edit(nil)
        } else if roles.count < 64 {
            identities.generate(draft, model: model, locale: locale)
        }
    }
}

/// Let the disclosure wrap at its final column width and give both controls that height.
private struct RoleCreationActionRow: Layout {
    private let spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let idealWidth = proposal.width ?? ((subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0) * 2 + spacing)
        let width = max(idealWidth, spacing)
        let column = ProposedViewSize(width: (width - spacing) / 2, height: nil)
        let height = subviews.map { $0.sizeThatFits(column).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = (bounds.width - spacing) / 2
        let column = ProposedViewSize(width: width, height: bounds.height)
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + CGFloat(index) * (width + spacing), y: bounds.minY),
                       anchor: .topLeading, proposal: column)
        }
    }
}

extension JSONValue {
    fileprivate var roleID: String { self["id"]?.stringValue ?? "" }
    fileprivate var roleName: String {
        let alias = self["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let alias, !alias.isEmpty { return alias }
        return self["whenToUse"]?.stringValue ?? ""
    }
}

private struct RoleTile: View {
    let role: JSONValue
    let name: String
    let selected: Bool
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let available = min(98, proxy.size.width * 0.7)
                    let side = max(1, floor(available * displayScale / 32)) * 32 / displayScale
                    VStack(spacing: 8) {
                        NativeRolePortrait(role: role).frame(width: side, height: side)
                        Text(verbatim: name).font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(selected ? NativePalette.settings.accent.swiftUI : Color.primary)
                            .multilineTextAlignment(.center).lineLimit(2)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .contentShape(.rect)
    }
}

struct RoleGlass: ViewModifier {
    let cornerRadius: CGFloat
    var interactive = false
    var tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .nativeRegularCardGlass(in: shape, opaque: NativePalette.settings.hintSurface.swiftUI,
                                    tint: tint, interactive: interactive)
            .overlay { if opaque { shape.strokeBorder(.white.opacity(0.23)).allowsHitTesting(false) } }
    }
}
