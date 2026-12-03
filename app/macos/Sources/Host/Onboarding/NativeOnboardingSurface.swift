import SwiftUI
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI

struct NativeOnboardingSurface: View {
    @Bindable var state: NativeOnboardingState
    let scene: NativeMokuSceneState
    let applicationSections: [NativeApplicationSettingsSection]
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var mapMotion = NativeMokuSettingsAnimationState()
    @State private var panelStep = NativeOnboardingStep.discovery
    @State private var presentedStep = NativeOnboardingStep.discovery
    @State private var stage = OnboardingPanelStage.form
    private let ink = NativePalette.settings.text.swiftUI
    private let secondary = NativePalette.settings.muted.swiftUI
    private var motion: Animation { .easeInOut(duration: 0.32) }
    private var locale: DesktopLocale { state.locale }
    private var pageReady: Bool { presentedStep == state.step && panelStep == state.step }

    var body: some View {
        GeometryReader { geometry in
            let panelSize = size(in: geometry.size)
            let fallback = NativeMokuCapsuleLayout.surface(in: NativeMokuCapsuleLayout.frame(
                in: CGRect(origin: .zero, size: geometry.size), landing: true), expanded: true, height: 76, centered: true)
            let destination = scene.capsuleFrame.width > 0 ? scene.capsuleFrame : fallback
            NativeOnboardingPanel(panelSize: panelSize, destination: destination, stage: stage,
                fillOpacity: reduceTransparency || contrast == .increased ? 1 : 0.96,
                completed: handoffCompleted) {
                    panel
                        .environment(\.colorScheme, .dark)
                        .environment(\.nativeSettingsCompactPresentation, true)
                        .environment(\.nativeSettingsInteractions, state.interactions)
                        .environment(\.nativeSettingsInteractionContext, state.context)
                        .environment(\.nativeSettingsInteractionRefresh, state.interactions.refresh)
                        .environment(\.nativeOnboardingHarnessIDs, Set(state.installed.map(\.descriptor.id)))
                        .nativeSettingsTextEditing(onComposition: { state.settings.draft.composing = $0 }, onBlur: { state.settings.draft.flushText() })
                }
                .allowsHitTesting(state.step != .landing)
                .accessibilityHidden(state.step == .landing)
        }
        .ignoresSafeArea()
        .onAppear { state.mounted = true; state.admitIfNeeded() }
        .onDisappear { state.mounted = false }
        .onChange(of: state.step, initial: true) { _, step in transition(to: step) }
    }

    private func size(in viewport: CGSize) -> CGSize {
        let height: CGFloat
        switch panelStep {
        case .discovery: height = 430
        case .moku: height = 650
        case .tag, .report: height = state.settings.draft.value["pluginSettings"]?.arrayValue?
            .first(where: { $0["id"] == panelStep.settingID.map(JSONValue.text) })?["value"]?["mode"] == .text("override") ? 740 : 640
        case .landing: height = 640
        }
        return .init(width: max(0, min(680, viewport.width - 64)), height: max(0, min(height, viewport.height - 136)))
    }

    private var panel: some View {
        let isBackgroundRole = panelStep == .tag || panelStep == .report
        let navigationTopInset: CGFloat = 8
        return VStack(spacing: 0) {
            NativeOnboardingProgress(step: panelStep, active: ink, upcoming: secondary.opacity(0.2))
                .frame(width: NativeOnboardingProgress.width, height: 3)
                .frame(height: 28).padding(.top, 16).padding(.bottom, 10)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(locale.text("第 \(panelStep.rawValue + 1) 步，共 5 步", "Step \(panelStep.rawValue + 1) of 5"))
            GeometryReader { viewport in
                // Balance the space below the picker with the insets above the buttons.
                let step = panelStep
                NativeOnboardingPages(step: step, travel: 10, completed: { page in
                    if state.step == page { presentedStep = page }
                }) {
                    ScrollViewReader { scroll in
                        scrollContent(step: step, minHeight: isBackgroundRole ? viewport.size.height : nil,
                                      bottomInset: isBackgroundRole
                                        ? NativeApplicationBackgroundEditor.agentPickerBottomInset - navigationTopInset : 20)
                            .onPreferenceChange(NativeSettingsEditableModelAnchor.self) { id in
                                guard let id, let role = step.settingID, id.hasPrefix(role + ".") else { return }
                                scroll.scrollTo(id)
                            }
                    }
                }
            }
            HStack {
                if panelStep != .discovery {
                    Button(action: state.back) { Label(locale.text("返回", "Back"), systemImage: "chevron.left") }
                        .buttonStyle(.glass)
                        .nativeSettingsAction("back", label: "Back") { state.back() }.disabled(!pageReady || state.busy)
                }
                Spacer()
                if panelStep == .discovery, state.installed.isEmpty, !state.detecting, !discoveryHasFailures, discoveryError == nil {
                    Button(locale.text("重新检测", "Check again"), action: state.scan)
                        .buttonStyle(.glass)
                        .nativeSettingsAction("scan", label: "Check for Agents", action: state.scan)
                        .disabled(state.settings.probing || !state.workspace.runtimeAvailable)
                } else {
                    Button { Task { await state.advance() } } label: {
                        HStack(spacing: 15) {
                            if state.busy { ProgressView().controlSize(.small) }
                            Text(panelStep == .report ? locale.text("开始使用 Chief", "Start using Chief") : locale.text("继续", "Continue"))
                            Image(systemName: "arrow.right")
                        }.font(.system(size: 12, weight: .medium)).frame(minWidth: 116, minHeight: 24)
                    }.buttonStyle(.glass).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("onboarding-confirm-\(panelStep)")
                        .nativeSettingsAction("next", label: "Continue") { Task { await state.advance() } }
                        .disabled(!pageReady || !state.canAdvance)
                }
            }.frame(maxWidth: 560).padding(.horizontal, 30).padding(.bottom, 22).padding(.top, navigationTopInset)
        }.foregroundStyle(ink)
    }

    private func scrollContent(step: NativeOnboardingStep, minHeight: CGFloat?, bottomInset: CGFloat) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    if let error = state.error ?? state.settings.draft.error ?? discoveryError {
                        NativeSettingsNotice(message: error, kind: .error, action: AnyView(
                            HStack {
                                Button(locale.text("重试", "Retry"), action: state.retry)
                                    .nativeSettingsAction("retry", label: "Retry onboarding") { state.retry() }
                                if state.settings.draft.conflicted {
                                    Button(locale.text("使用已保存的配置", "Use saved settings")) { state.settings.draft.discardConflict() }
                                }
                            }.buttonStyle(.borderless))).padding(.bottom, 12)
                    }
                    if state.admitted && step == .discovery { discovery.padding(.top, 22) }
                    else if state.admitted {
                        NativeRoleConfigurationPanel(role: step == .moku ? .moku : step == .tag ? .tag : .report,
                            harnesses: state.installed.filter { harness in
                                step.settingID.map { state.settings.supports(harness, role: .application(JSONText($0))) } ?? true
                            }, locale: locale, showsHeading: true) {
                            configurationForStep(step).disabled(state.busy)
                        }
                    }
                }
                .id(step)
                .disabled(!pageReady || step != state.step)
                .allowsHitTesting(pageReady)
                .accessibilityHidden(!pageReady)
                .frame(maxWidth: 560).padding(.horizontal, 30).padding(.bottom, bottomInset)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: minHeight, alignment: .top)
            }
        }.scrollIndicators(.never)
        .overlay {
            if !state.admitted && state.error == nil && state.settings.draft.error == nil && discoveryError == nil {
                NativeSurfaceLoading()
            }
        }
    }

    private var discoveryError: String? {
        guard panelStep == .discovery else { return nil }
        if case .failed(let message) = state.settings.installationLoadState { return message }
        return nil
    }
    private var discoveryHasFailures: Bool {
        state.harnesses.contains { if case .failed = state.discoveryState($0) { return true }; return false }
    }
    private var pendingDiscoveryDescription: String {
        state.harnesses.compactMap { harness in
            let name = harness.descriptor.displayName.string
            switch state.discoveryState(harness) {
            case .checking: return name + " " + locale.text("检测中", "Checking")
            case .loading: return name + " " + locale.text("读取配置中", "Loading settings")
            default: return nil
            }
        }.joined(separator: ", ")
    }

    private var discovery: some View {
        let ready = state.installed
        let missing = state.harnesses.filter { state.discoveryState($0) == .missing }
        let needsInstall = ready.isEmpty && !state.detecting && !discoveryHasFailures && discoveryError == nil
        return VStack(spacing: 44) {
            HStack(spacing: 10) {
                if state.detecting { ProgressView().controlSize(.small) }
                Text(state.detecting ? locale.text("正在发现 Agent", "Discovering Agents")
                     : needsInstall ? locale.text("安装一个 Agent", "Install an Agent")
                     : ready.isEmpty ? locale.text("暂时无法发现 Agent", "Unable to discover Agents")
                     : locale.text("发现 \(ready.count) 个 Agent", ready.count == 1 ? "Found 1 Agent" : "Found \(ready.count) Agents"))
                    .font(.system(size: 16, weight: .medium)).contentTransition(.numericText())
                    .accessibilityValue(pendingDiscoveryDescription)
            }
            if !ready.isEmpty || state.detecting {
                HStack(spacing: 28) {
                    ForEach(ready, id: \.descriptor.id) { harness in
                        VStack(spacing: 26) {
                            harness.logo(size: 72).frame(width: 86, height: 90).accessibilityHidden(true)
                            Text(harness.descriptor.displayName.string).font(.system(size: 16, weight: .medium))
                        }.frame(maxWidth: .infinity, minHeight: 168)
                            .accessibilityElement(children: .combine)
                            .accessibilityValue(locale.text("已就绪", "Ready"))
                            .accessibilityIdentifier("onboarding-ready-" + harness.descriptor.id.string)
                            .transition(.opacity.combined(with: .offset(y: 18)))
                    }
                }.frame(height: 190)
            }
            if !missing.isEmpty {
                HStack(spacing: 24) {
                    ForEach(missing, id: \.descriptor.id) { harness in
                        VStack(spacing: 16) {
                            if needsInstall { harness.logo(size: 50).frame(height: 64).accessibilityHidden(true) }
                            if let guide = harness.descriptor.installationGuide {
                                Button { open(guide) } label: {
                                    Label(harness.descriptor.displayName.string, systemImage: "arrow.up.right")
                                }.buttonStyle(.plain)
                                    .accessibilityLabel(locale.text("安装 ", "Install ") + harness.descriptor.displayName.string)
                            } else if needsInstall { Text(harness.descriptor.displayName.string) }
                        }.font(.system(size: 12)).frame(maxWidth: .infinity)
                    }
                }
            }
            ForEach(state.harnesses, id: \.descriptor.id) { harness in
                if case .failed(let message) = state.discoveryState(harness) {
                    NativeSettingsNotice(message: harness.descriptor.displayName.string + ": " + message, kind: .error,
                        action: AnyView(Button(locale.text("重试", "Retry")) { state.retryDiscovery(harness) }
                            .buttonStyle(.borderless).disabled(!state.workspace.runtimeAvailable)
                            .nativeSettingsAction("retry." + harness.descriptor.id.string, label: "Retry " + harness.descriptor.displayName.string) {
                                state.retryDiscovery(harness)
                            }))
                }
            }
            if needsInstall {
                Text(locale.text("安装并登录后，重新检测。", "Install and sign in, then check again."))
                    .font(.system(size: 12)).foregroundStyle(secondary)
            }
        }.animation(motion, value: ready.map(\.descriptor.id))
    }

    private func configurationForStep(_ step: NativeOnboardingStep) -> some View {
        configuration(for: step).environment(\.nativeSettingsReadiness, state.editors[step])
    }

    @ViewBuilder private func configuration(for step: NativeOnboardingStep) -> some View {
        if step == .moku {
            NativeMokuSettings(model: state.settings, harnesses: state.installed, locale: locale, focusRequest: 0, motion: mapMotion,
                harnessSettings: { $0.editor(in: state.workspace) })
        } else if let id = step.settingID, let section = applicationSections.first(where: { $0.id == id }) {
            section.content(state.settings.applicationValueBinding(id))
                .environment(\.nativeSettingsInteractionScope, id)
        } else {
            NativeSettingsNotice(message: locale.text("正在读取配置…", "Loading configuration…"))
                .nativeSettingsEditorReady(false)
        }
    }

    private func open(_ url: URL) {
        Task { do { try await state.workspace.services.openExternal(JSONText(url.absoluteString)) }
            catch { state.error = error.localizedDescription } }
    }

    private func transition(to step: NativeOnboardingStep) {
        if step == .landing { beginLandingHandoff() }
        else { panelStep = step }
    }

    private func beginLandingHandoff() {
        guard stage == .form else { return }
        // Remounting after the final save retires the last form at its real size.
        panelStep = .report
        // Prepare the hidden Dock while the form fades. Its actual geometry is
        // then available for the contraction to the existing composer seat.
        scene.disabled = !state.workspace.runtimeAvailable
        state.mountDock = true
        scene.setInputOpen(true)
        state.markHandoff(.fade)
        stage = .fadingForm
    }

    private func handoffCompleted(_ completed: OnboardingPanelStage) {
        guard state.step == .landing, stage == completed, state.mounted else { return }
        switch completed {
        case .form: break
        case .fadingForm:
            state.markHandoff(.contract)
            stage = .contracting
        case .contracting:
            // The real editor is mounted at its measured seat behind the cover.
            state.markHandoff(.reveal)
            state.dockVisible = true
            if scene.windowVisible {
                scene.dockCharacter?.scheduleOnboardingBlink(at: .now.addingTimeInterval(OnboardingPanelStage.revealing.duration))
            }
            stage = .revealing
        case .revealing:
            state.markHandoff(.finished)
            state.finishHandoff()
            if scene.windowVisible && NSApp.isActive { scene.focusOpenComposer() }
        }
    }

}
