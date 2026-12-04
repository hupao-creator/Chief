import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

@MainActor struct NativeMokuSettings: View {
    let model: NativeSettingsModel
    let harnesses: [AnyHarnessPlugin]
    let locale: DesktopLocale
    let focusRequest: Int
    let motion: NativeMokuSettingsAnimationState
    let harnessSettings: (NativeHarnessSettingsRequest) -> AnyView
    var controller: MokuCharacterController?
    var onCloseRequest: () -> Void = {}
    var showsRoutingGuidance = false
    var illustrationWidth: CGFloat? = nil
    @State private var presentedInstallations: [String: NativeHarnessInstallation] = [:]
    private struct MapSize: Equatable {
        let width: CGFloat
        let screenWidth: CGFloat
    }
    @State private var mapSize = MapSize(width: 0, screenWidth: 0)
    @Environment(\.nativeSettingsInteractionScope) private var interactionScope
    @FocusState private var focusedHost: String?

    private var formWidth: CGFloat? { illustrationWidth.map { _ in NativeSettingsContentLayout.formWidth } }
    private var moku: JSONValue { model.draft.value["moku"] ?? .object([:]) }
    private var selectedHost: String? {
        let preference = moku["hostHarnessPreference"]?.stringValue
        return preference == "auto" ? model.activeHostHarnessID : preference
    }
    private var enabledHarnesses: [AnyHarnessPlugin] {
        harnesses.filter { harness in
            let id = harness.descriptor.id.string
            let plugin = model.plugins.first { $0.key == "harness:\(id)" }
            return plugin?.enabled != false && plugin?.unavailableReason == nil
        }
    }
    private var pickable: [AnyHarnessPlugin] {
        enabledHarnesses.filter { harness in
            guard let state = presentedInstallations[harness.descriptor.id.string]?.status else { return false }
            return state == .installed || state == .installing
        }
    }
    private var hosts: [AnyHarnessPlugin] { pickable.filter { model.supports($0, role: .chiefHost) } }
    private var dispatchTargets: [AnyHarnessPlugin] { pickable.filter { model.supports($0, role: .agentThread) } }
    private var host: AnyHarnessPlugin? { hosts.first { $0.descriptor.id.string == selectedHost } }
    private var targets: [String] { moku["targetHarnessIds"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
    private var visibleTargets: [String] { dispatchTargets.map { $0.descriptor.id.string }.filter { targets.contains($0) } }
    private var rosterReady: Bool { model.installationLoadState == .loaded }
    private var rosterPending: Bool {
        model.installationLoadState == .notLoaded || model.installationLoadState == .loading
            || (rosterReady && pickable.isEmpty && enabledHarnesses.contains { model.installations[$0.descriptor.id.string]?.status == .checking })
    }
    private var rosterError: String? {
        if case .failed(let message) = model.installationLoadState { return message }
        let errors = enabledHarnesses.compactMap { harness -> String? in
            let id = harness.descriptor.id.string
            guard let installation = model.installations[id], installation.status == .error else { return nil }
            return harness.descriptor.displayName.string + ": " + (installation.message ?? locale.text("检测失败", "Detection failed"))
        }.joined(separator: "\n")
        return errors.isEmpty ? nil : errors
    }

    var body: some View {
        VStack(alignment: illustrationWidth == nil ? .leading : .center, spacing: 0) {
            coordinationContent.padding(.bottom, 20)
            configuration.frame(maxWidth: formWidth, alignment: .leading)
        }
        .environment(\.nativeSettingsGroupBottomSpacing, 8)
        .environment(\.nativeSettingsRowVerticalPadding, showsRoutingGuidance ? 12 : 15)
        .background(NativeSettingsWindowVisibility { motion.setVisible($0) })
        .onDisappear { motion.setVisible(false) }
        .onAppear {
            motion.setVisible(true)
            presentedInstallations = model.installations
            motion.configure(hostID: host?.descriptor.id.string)
        }
        .onChange(of: model.installations) { _, value in presentedInstallations = value }
        .onChange(of: host?.descriptor.id) { _, hostID in
            motion.configure(hostID: hostID?.string)
        }
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.mokuRunning {
                SettingsNotice(locale.text("当前运行使用启动时的配置，修改将在下次运行生效。", "The current run uses the configuration captured at startup. Changes take effect on the next run."))
            }
            if rosterReady, !rosterPending, let host {
                harnessSettings(NativeHarnessSettingsRequest(harnessID: host.descriptor.id, section: .thread,
                    executionSnapshot: true, scopeID: nil, refreshSequence: 0,
                    savedValue: model.savedSettings["moku"]?["executionHarnesses"]?[host.descriptor.id.string] ?? .null,
                    value: model.harnessValueBinding(host.descriptor.id.string, execution: true)))
                    .environment(\.nativeSettingsInteractionScope, "moku." + host.descriptor.id.string)
                    .environment(\.nativeSettingsBeforeAdvanced, showsRoutingGuidance ? AnyView(routingGuidance.environment(\.nativeSettingsInteractionScope, interactionScope)) : nil)
            } else if rosterReady, !rosterPending, selectedHost.flatMap({ model.installations[$0]?.status }) == .checking {
                NativeSettingsNotice(message: locale.text("正在读取所选 Agent 配置…", "Loading the selected Agent configuration…"))
            } else if rosterReady, !rosterPending, !pickable.isEmpty,
                      selectedHost.flatMap({ model.installations[$0]?.status }) != .error {
                SettingsNotice(selectedHost == nil
                    ? locale.text("当前值不可用，请选择", "The current value is unavailable. Please choose one.")
                    : locale.text("当前 Chief provider 值不可用，请重新选择。", "The selected Chief provider is unavailable. Please choose another."), error: selectedHost != nil)
            }
            if showsRoutingGuidance, !(rosterReady && !rosterPending && host != nil) {
                routingGuidance
            }
        }
    }

    private var routingGuidance: some View {
        SettingsGroup {
            NativeModelRoutingPreferences(value: Binding(get: { model.draft.value["moku"] ?? .object([:]) }, set: { next in
                model.draft.change(settingsReplacing(model.draft.value, path: ["moku"], value: next))
            }), locale: locale)
            if NativeModelRoutingPreferences.selectedPreset(in: moku) == "custom" {
                VStack(alignment: .leading, spacing: 12) {
                    textArea(field: "routingGuidance", label: locale.text(
                        "告诉 Chief 如何为委派的任务选择模型。例如，简单任务优先速度，复杂任务优先推理能力。",
                        "Tell Chief how to choose models when delegating tasks. For example, favor speed for simple tasks and reasoning ability for complex tasks."), height: 112)
                    if let error = model.draft.validationError("routingGuidance", locale: locale) {
                        SettingsNotice(error, error: true)
                    }
                }.padding(.bottom, 12).id("routingGuidance")
            }
        }
    }

    @ViewBuilder private var coordinationContent: some View {
        if rosterPending {
            rosterStatus {
                NativeSettingsNotice.loading(locale.text("正在读取 Agent 配置…", "Loading Agent configuration…"))
            }.frame(maxWidth: formWidth, alignment: .leading)
        } else if !rosterReady || pickable.isEmpty {
            rosterStatus {
                SettingsNotice(rosterError == nil
                    ? locale.text("暂无可用的 Agent。请在此 Mac 上安装受支持的 Agent 后重试。", "No Agents are available. Install a supported Agent on this Mac, then retry.")
                    : locale.text("无法读取 Agent 配置，请重试。", "Unable to load Agent configuration. Please retry."), error: rosterError != nil) { retryDiscovery }
                if let rosterError { SettingsNotice(rosterError, error: true) }
            }.frame(maxWidth: formWidth, alignment: .leading)
        } else {
            if let illustrationWidth {
                NativeSettingsIllustrationPanel(width: illustrationWidth) { dispatchMap }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(locale.text("协调与派发", "Coordination and dispatch"))
            } else {
                dispatchMap
            }
            if let rosterError {
                SettingsNotice(locale.text("部分 Agent 检测失败：", "Some Agents could not be detected: ") + rosterError, error: true) { retryDiscovery }
                    .frame(maxWidth: formWidth, alignment: .leading)
            }
        }
    }

    private func rosterStatus<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(NativePalette.settings.inputBorder.swiftUI))
    }

    private var retryDiscovery: some View {
        Button(locale.text("重试", "Retry")) { Task { await model.refreshInstallations() } }
            .buttonStyle(.bordered).disabled(model.probing || !model.runtimeAvailable)
            .nativeSettingsAction("retryDiscovery", label: "Retry Agent discovery") { Task { await model.refreshInstallations() } }
    }

    private var dispatchMap: some View {
        GeometryReader { geometry in
            let hosts = self.hosts
            let dispatchTargets = self.dispatchTargets
            let selectedTargets = Set(targets)
            let visibleCount = dispatchTargets.filter { selectedTargets.contains($0.descriptor.id.string) }.count
            let hostIndex = hosts.firstIndex { $0.descriptor.id.string == selectedHost }
            let host = hostIndex.map { hosts[$0] }
            let sourceX = hostIndex.map { hostX($0, count: hosts.count, width: geometry.size.width) }
            let source = sourceX.map { CGPoint(x: $0, y: 111.8) }
            let connected = dispatchTargets.enumerated().compactMap { index, harness -> NativeSettingsDispatchPaths.Connection? in
                guard selectedTargets.contains(harness.descriptor.id.string) else { return nil }
                let accent = NativePalette.settings.accent.swiftUI
                return .init(id: harness.descriptor.id.string,
                    end: CGPoint(x: targetX(index, count: dispatchTargets.count, width: geometry.size.width), y: 179),
                    color: illustrationWidth != nil ? (harness.themeColor ?? accent) : accent.opacity(0.7))
            }
            ZStack(alignment: .topLeading) {
                NativeSettingsDispatchPaths(source: source, move: motion.dispatchMove, connections: connected, visible: motion.visible)
                    .accessibilityHidden(true).allowsHitTesting(false)
                ForEach(Array(hosts.enumerated()), id: \.element.descriptor.id) { index, harness in
                    let id = harness.descriptor.id.string
                    let x = hostX(index, count: hosts.count, width: geometry.size.width)
                    let selected = host?.descriptor.id == harness.descriptor.id
                    NativeHarnessSettingsIcon(harness: harness,
                                              hostSlot: true, hideLogo: selected, centerX: x) { selectHost(harness) }
                        .accessibilityIdentifier("moku-host-" + id)
                        .nativeSettingsAction("host." + id, label: harness.descriptor.displayName.string, selected: selected) { selectHost(harness) }
                        .position(x: x, y: 71)
                        .focusable(selected || (host == nil && hosts.first?.descriptor.id == harness.descriptor.id))
                        .focused($focusedHost, equals: id)
                        .accessibilityLabel(harness.descriptor.displayName.string + " · " + hostStatusText(id))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end]) { event in
                            navigateHost(current: id, key: event.key); return .handled
                        }
                }
                ForEach(Array(dispatchTargets.enumerated()), id: \.element.descriptor.id) { index, harness in
                    let id = harness.descriptor.id.string
                    let feedback = motion.feedback.flatMap { $0.request.targetID == id && motion.visible ? $0 : nil }
                    NativeHarnessSettingsIcon(harness: harness, preservesDisabledOpacity: true,
                        logoClip: feedback.map { .feedback($0, .target) }) { toggleTarget(id) }
                        .nativeSettingsAction("target." + id, label: harness.descriptor.displayName.string, selected: selectedTargets.contains(id)) { toggleTarget(id) }
                        .overlay(alignment: .bottom) {
                            NativeSettingsMapArt(scale: selectedTargets.contains(id) ? 1 : 0.5,
                                alpha: selectedTargets.contains(id) ? 0.6 : 0, changeDuration: 0.18, horizontalScaleOnly: true) {
                                Capsule().fill(NativePalette.settings.accent.swiftUI)
                            }.frame(width: 13, height: 2).offset(y: -2).allowsHitTesting(false).accessibilityHidden(true)
                        }.position(x: targetX(index, count: dispatchTargets.count, width: geometry.size.width), y: 203)
                        .disabled(selectedTargets.contains(id) && visibleCount == 1)
                        .help(selectedTargets.contains(id) && visibleCount == 1 ? locale.text("至少保留一个可派发的 provider", "Keep at least one dispatch target") : "")
                        .accessibilityLabel(harness.descriptor.displayName.string + " · " + hostStatusText(id))
                        .accessibilityAddTraits(selectedTargets.contains(id) ? .isSelected : [])
                }
                if let host, let sourceX { coordinator(host, sourceX: sourceX) }
            }.frame(width: geometry.size.width, height: geometry.size.height)
            .onChange(of: source, initial: true) { _, point in motion.configureDispatch(source: point, hasTargets: visibleCount > 0) }
            .onChange(of: visibleCount) { _, _ in motion.configureDispatch(source: source, hasTargets: visibleCount > 0) }
            .onGeometryChange(for: MapSize.self) {
                MapSize(width: $0.size.width, screenWidth: $0.frame(in: .global).width)
            } action: { mapSize = $0 }
        }.frame(height: 246)
    }

    private func coordinator(_ host: AnyHarnessPlugin, sourceX: CGFloat) -> some View {
        let handoff = motion.visible ? motion.handoff : nil
        let feedback = motion.visible ? motion.feedback : nil
        let bodyClip = handoff.map { SettingsMapClip.handoff($0, .body) }
            ?? feedback.map { .feedback($0, .body) } ?? motion.idleStartedAt.map { .idle($0) }
        let previous = handoff?.previousID.flatMap { id in harnesses.first { $0.descriptor.id.string == id } }
        return NativeSettingsMapArt(clip: bodyClip, travel: motion.visible ? motion.dispatchMove : nil, pivotY: 0.7) {
            ZStack {
                MokuCharacterView(controller: controller, eyeMotion: handoff?.eyeMotion ?? feedback?.eyeMotion)
                    .frame(width: 122.4, height: 122.4)
                NativeSettingsMapArt(clip: feedback.map { .feedback($0, .confirmation) }) {
                    ZStack {
                        if let handoff, let previous, previous.descriptor.id != host.descriptor.id {
                            NativeSettingsMapArt(clip: .handoff(handoff, .departing)) { previous.logo(size: 12) }
                        }
                        let arriving = previous?.descriptor.id != host.descriptor.id ? handoff : nil
                        NativeSettingsMapArt(clip: arriving.map { .handoff($0, .arriving) }) { host.logo(size: 12) }
                    }.environment(\.colorScheme, .dark)
                }.frame(width: 12, height: 12).scaleEffect(1.7).offset(y: 18.7)
            }
        }
        .frame(width: 122.4, height: 122.4).position(x: sourceX, y: 71)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func hostX(_ index: Int, count: Int, width: CGFloat) -> CGFloat {
        19 + max(0, width - 38) * (CGFloat(index) + 0.5) / CGFloat(max(1, count))
    }
    private func targetX(_ index: Int, count: Int, width: CGFloat) -> CGFloat {
        guard count > 1 else { return width / 2 }
        return 43 + max(0, width - 86) * CGFloat(index) / CGFloat(count - 1)
    }

    private func textArea(field: String, label: String, height: CGFloat) -> some View {
        let error = model.draft.validationError(field, locale: locale)
        return SettingsTextArea(text: Binding(get: { moku[field]?.stringValue ?? "" }, set: { text in
            changeMoku(field, .text(text), textEdit: true)
        }), accessibilityLabel: label, placeholder: label, invalid: error != nil,
           focusRequest: model.draft.firstInvalidField == field ? focusRequest : 0,
           onEscape: onCloseRequest)
            .nativeSettingsControl(field)
            .frame(height: height)
            .background {
                Color.clear.nativeRegularCardGlass(
                    in: RoundedRectangle(cornerRadius: SettingsTextArea.cornerRadius),
                    opaque: NativePalette.settings.hintSurface.swiftUI)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private func changeMoku(_ field: String, _ value: JSONValue?, textEdit: Bool = false) {
        model.draft.change(settingsReplacing(model.draft.value, path: ["moku", field], value: value), textEdit: textEdit)
    }
    private func hostStatusText(_ id: String) -> String {
        switch model.installationState(id) {
        case .checking: locale.text("正在检测…", "Checking…")
        case .installed: locale.text("已安装", "Installed")
        case .missing: locale.text("未安装", "Not installed")
        case .installing: locale.text("正在安装…", "Installing…")
        case .error: locale.text("检测失败", "Detection failed")
        }
    }
    private func selectHost(_ harness: AnyHarnessPlugin) {
        guard host?.descriptor.id != harness.descriptor.id else { return }
        if let source = motion.dispatchPosition(at: NativeMokuSettingsAnimationState.now),
           let index = hosts.firstIndex(where: { $0.descriptor.id == harness.descriptor.id }) {
            let destination = hostX(index, count: hosts.count, width: mapSize.width)
            motion.beginHandoff(to: harness.descriptor.id.string, direction: destination - source.x)
        }
        changeMoku("hostHarnessPreference", .string(harness.descriptor.id))
    }
    private func toggleTarget(_ id: String) {
        let selected = targets.contains(id)
        guard !selected || visibleTargets.count > 1 else { return }
        let index = dispatchTargets.firstIndex { $0.descriptor.id.string == id }
        let source = motion.dispatchPosition(at: NativeMokuSettingsAnimationState.now)
        let screenScale = mapSize.screenWidth / max(1, mapSize.width)
        let gaze = index.flatMap { index in
            source.map { (targetX(index, count: dispatchTargets.count, width: mapSize.width) - $0.x) * screenScale / 4 }
        } ?? 0
        motion.requestFeedback(targetID: id, enabled: !selected, gazeX: gaze)
        changeMoku("targetHarnessIds", .array((selected ? targets.filter { $0 != id } : targets + [id]).map(JSONValue.text)))
    }
    private func navigateHost(current: String, key: KeyEquivalent) {
        let supported = hosts
        guard !supported.isEmpty else { return }
        let index = supported.firstIndex { $0.descriptor.id.string == current } ?? 0
        let next = key == .home ? 0 : key == .end ? supported.count - 1 : (index + (key == .leftArrow || key == .upArrow ? -1 : 1) + supported.count) % supported.count
        selectHost(supported[next]); focusedHost = supported[next].descriptor.id.string
    }
}
