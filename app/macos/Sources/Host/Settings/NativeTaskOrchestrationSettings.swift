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
    private var identities: TaskRoleCreation { model.roleCreation }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var roles: [JSONValue] { model.draft.value["moku"]?["taskRoles"]?.arrayValue ?? [] }
    private var available: [AnyHarnessPlugin] { harnesses.filter { model.supports($0, role: .agentThread) } }
    private var phase: CreationPhase {
        if let request = identities.pending { return .generating(request.uuidString) }
        if let editor { return .editing(editor.id, editor.step) }
        return .compact
    }

    var body: some View {
        VStack(spacing: 18) {
            if let catalogError {
                SettingsNotice(catalogError, error: true) {
                    Button(locale.text("重试", "Retry")) { retry += 1 }.buttonStyle(.glass)
                }
            }
            roster
            // Keep both native animation layers mounted when the form changes branches.
            ZStack { creation }
                .frame(maxWidth: .infinity)
                .mask { RoleInkReveal(phase: phase) }
                .background { RolePanelBackdrop(compact: phase == .compact).allowsHitTesting(false).accessibilityHidden(true) }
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
        } else if let editor {
            RoleEditor(draft: editor, harnesses: available, catalog: catalog, locale: locale, loading: loading,
                       targets: model.draft.value["moku"]?["targetHarnessIds"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                       failure: identities.failure, cancel: { identities.edit(nil) }, remove: { remove(editor.id) }, save: save)
                .id(editor.id)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if height > 0 { editorHeight = height }
                }
        } else {
            Button(action: add) {
                Label(locale.text("添加角色", "Add Role"), systemImage: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 112, height: 39)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("roles.add")
            .nativeSettingsAction("role.add", label: locale.text("添加角色", "Add Role"), action: add)
            .disabled(roles.count >= 64 || available.isEmpty)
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
            guard identities.pending == nil else { return }
            identities.edit(editor?.id == role.roleID ? nil : RoleDraft(role: role))
        }
        return Button(action: edit) {
            RoleTile(role: role,
                     name: role.roleName, selected: editor?.id == role.roleID)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(identities.pending == nil)
        .accessibilityRespondsToUserInteraction(identities.pending == nil)
        .accessibilityLabel(role.roleName)
        .accessibilityHint(locale.text("查看或修改角色配置", "View or edit role settings"))
        .nativeSettingsAction("role.edit." + role.roleID, label: role.roleName, selected: editor?.id == role.roleID, action: edit)
        .disabled(identities.pending != nil)
        .id("role." + role.roleID)
        .accessibilityIdentifier("roles.member." + role.roleID)
        .help(role.roleName)
    }

    private var generating: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(locale.text("添加角色", "Add Role")).font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                GlassEffectContainer {
                    Button(locale.text("取消", "Cancel"), action: identities.cancelGeneration)
                        .nativeSettingsAction("role.cancelGeneration", label: locale.text("取消", "Cancel"), action: identities.cancelGeneration)
                        .buttonStyle(.glass).buttonBorderShape(.capsule).tint(nil)
                        .accessibilityIdentifier("roles.cancelGeneration")
                }
            }
            VStack(spacing: 10) {
                if reduceMotion {
                    Image(systemName: "hourglass").frame(width: 24, height: 24).accessibilityHidden(true)
                } else {
                    NativeStatusSpinner(size: 24, lineWidth: 2.5).padding(.bottom, 4)
                }
                Text(locale.text("正在生成头像和名称", "Generating avatar and name")).font(.system(size: 15, weight: .medium))
                    .accessibilityIdentifier("roles.generating")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(locale.text("添加角色", "Add Role")).accessibilityIdentifier("roles.creationPanel")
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
