import AppKit
import ChiefComposition
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import OSLog
import ScreenCaptureKit
import SwiftUI
@testable import ChiefUI

@MainActor @Observable private final class SettingsFixture {
    let workspace: NativeWorkspaceModel
    let host: NativeWorkspacePresentation
    var scene: NativeMokuSceneState { host.scene }
    var draft: NativeComposerDraft { host.draft }
    var navigation: NativeSettingsNavigation { host.settingsNavigation }
    let model: NativeSettingsModel

    init() async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let preferences = DesktopPreferences(directory: directory)
        try preferences.setOnboardingCompleted(true)
        let roster = try NativePlugins.make()
        workspace = NativeWorkspaceModel(client: RuntimeClient(profile: try RuntimeProfile(dataDirectory: directory)),
            preferences: preferences, plugins: roster)
        host = NativeWorkspacePresentation(workspace: workspace)
        let ids = roster.harnesses.modules.map { $0.descriptor.id }
        let settings: JSONValue = .object(["moku": .object(["hostHarnessPreference": .text("codex"),
            "targetHarnessIds": .array([.text("codex"),.text("claude")]),
            "taskRoles": .array([.object(["id": .text("review"), "whenToUse": .text("Review changes"),
                "harnessId": .text("codex"), "options": .object(["model": .text("fixture")])])])])])
        let plugins: [JSONValue] = ids.map { id in
            .object(["key": .text("harness:" + id.string), "enabled": .bool(true),
                     "harnessRoles": .array(["agent","moku","tag.settings","report.settings"].map(JSONValue.text))])
        }
        model = NativeSettingsModel(settings: settings, revision: 0,
            save: { value, revision in .saved(settings: value, revision: revision + 1) },
            loadInstallations: { .object(Dictionary(uniqueKeysWithValues: ids.map { ($0, .object(["status": .text("installed")])) })) })
        workspace.settingsModel = model
        let chief = try HarnessThread(id: "chief", harnessID: "codex", revision: 1, sessionState: .null,
            observation: .init(latestExecution: nil), cwd: "/fixture", settings: .object([:]), createdAt: 1,
            updatedAt: 1, title: "Chief", tags: [], moku: true, transcript: .array([]))
        let snapshot: JSONValue = .object(["revision": .integer(1), "settingsRevision": .integer(0),
            "defaultCwd": .text("/fixture"), "settings": settings, "plugins": .array(plugins),
            "threads": .array([chief.json]), "executions": .array([]), "applicationThreads": .array([])])
        await workspace.installPrepared(snapshot, event: .snapshot(snapshot, authority: UUID()))
        model.receive(snapshot: snapshot, runtimeAvailable: true)
        await model.refreshInstallations()
    }

    var gear: CGRect?
    var openedFromGear = false
    var reduced = false
    var fixtureEditorHeight: CGFloat?
}

private struct SettingsPanel: View {
    let fixture: SettingsFixture
    var body: some View {
        NativeMokuScene(state: fixture.scene) {
            Color.white.overlay(alignment: .top) {
                NativeOverviewChrome(filters: [], onTagChange: { _ in },
                    onSettingsWithOrigin: { _ in fixture.openedFromGear = true; fixture.host.openSettings() },
                    onSettingsFrameChange: { fixture.gear = $0 })
            }
        } dock: {
            NativeMokuDock(state: fixture.scene, draft: fixture.draft, cwd: "/fixture", onSend: { _ in }, onCancel: {})
        } onCloseSettings: {
            fixture.navigation.requestClose(model: fixture.model) { _ in fixture.scene.closeSettings() }
        } settings: {
            NativeSettingsPage(model: fixture.model, navigation: fixture.navigation, locale: .english,
                harnesses: fixture.workspace.plugins.harnesses.modules,
                applicationSections: fixture.host.applicationHost.settingsSections(model: fixture.model),
                harnessSettings: { _ in AnyView(Color.clear.frame(height: fixture.fixtureEditorHeight ?? 0)) }, onClose: { _ in fixture.scene.closeSettings() },
                mokuController: fixture.scene.settingsCharacter)
        }
        .coordinateSpace(name: "workspace")
        .environment(\._accessibilityReduceMotion, fixture.reduced)
    }
}

private struct SettingsHandoffMark: View {
    let scene: NativeMokuSceneState
    var body: some View {
        (scene.settingsOpen ? Color.green : Color.blue)
            .frame(width: 6, height: 6).padding(8).allowsHitTesting(false).accessibilityHidden(true)
    }
}

@MainActor func settingsRevealVisit(recordReturn: Bool = false) async throws {
    let log = Logger(subsystem: "dev.chief.settings-layout-replay", category: "sizing")
    if !recordReturn { log.notice("settings-reveal begin") }
    let model = try await SettingsFixture(), scene = model.scene
    scene.setComposerContext(model.draft, opensInput: false, autofocus: false)
    let panel = try Panel(size: CGSize(width: 820, height: 640))
    defer { panel.close() }
    if recordReturn {
        panel.mount(SettingsPanel(fixture: model).overlay(alignment: .topLeading) {
            // Record modal retirement on the same display frame as the visible Bar.
            SettingsHandoffMark(scene: scene)
        })
    } else {
        panel.mount(SettingsPanel(fixture: model))
    }
    let root = panel.contentView!
    try await until("Settings gear laid out") { model.gear != nil && scene.dockCharacter != nil }
    func click(_ rect: CGRect) async throws {
        let point = CGPoint(x: rect.midX, y: root.bounds.height - rect.midY)
        for kind: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { throw ReplayFailure("Missing Settings mouse event") }
            NSApp.postEvent(event, atStart: false)
            try await pause(25)
        }
    }
    if recordReturn {
        for (name, size) in [("short", CGSize(width: 820, height: 640)), ("tall", CGSize(width: 1280, height: 1060))] {
            panel.setContentSize(size)
            try await pause(400)
            try await betweenBlinks()
            let filter = try await panel.filter(), config = panel.configuration()
            config.ignoreGlobalClipSingleWindow = true
            try await savePNG(SCScreenshotManager.captureImage(contentFilter: filter, configuration: config), name + "-bar.png")
            if name == "tall" {
                panel.setContentSize(CGSize(width: 820, height: 640))
                try await pause(200)
            }
            try await click(model.gear!)
            try await until("Fully opened Settings") { scene.settingsExpanded && !scene.settingsTransitioning }
            if name == "tall" {
                panel.setContentSize(size)
                try await until("Settings fitted the resized window") { scene.capsuleFrame.height >= 900 }
            }
            let movie = try await DockMovieCapture(window: panel, folder: name)
            try await pause(180)
            // Keep the character's normal blink out of this measurement of clipping.
            try await betweenBlinks()
            try await click(model.navigation.returnRect)
            try await until("Returning Settings retired") { !scene.settingsOpen && !model.navigation.mounted }
            try await pause(180)
            try await movie.finish()
            try FileManager.default.moveItem(at: movie.directory.appendingPathComponent("window.mp4"),
                                             to: evidence.appendingPathComponent(name + "-return.mp4"))
        }
        return
    }
    let filter = try await panel.filter()
    let config = panel.configuration()
    config.ignoreGlobalClipSingleWindow = true
    let stream = SCStream(filter: filter, configuration: config, delegate: nil)
    // The outer thirds cross the shell edges. The header, clock and resident
    // eyes lie outside these samples. White Overview and dark Settings provide
    // a directional reference even while the backdrop's shade is moving.
    let sink = LaneStream(region: CGRect(x: 0.12, y: 0.64, width: 0.76, height: 0.04), darkPixelThreshold: 128)
    try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
    try await stream.startCapture()
    var visits = [[String: Any]]()
    func hold(_ label: String, expanding: Bool) async throws {
        try await until("Installed " + label) { scene.settingsReveal?.active == true }
        try await pause(35)
        let start = CACurrentMediaTime()
        usleep(310_000)
        let end = CACurrentMediaTime()
        try await pause(65)
        let rows = sink.queue.sync { sink.frames.filter { $0[0] >= start + 0.025 && $0[1] <= end } }
        let sums = rows.map { $0[2] + $0[4] }
        visits.append(["visit": label, "mainHoldMS": (end-start)*1000, "samples": rows,
                       "columns": ["windowDisplaySeconds", "backgroundReceiptSeconds", "leadingDarkPixels", "centerDarkPixels", "trailingDarkPixels"],
                       "distinctFlanks": Set(sums).count])
        try save(visits, "settings-holds.json")
        let delta = (sums.last ?? 0) - (sums.first ?? 0)
        try check(rows.count >= 3 && Set(sums).count >= 3 && (expanding ? delta : -delta) > 200,
                  "WindowServer shell flanks did not travel through \(label): frames=\(sums.count), delta=\(delta)")
    }
    try await pause(420)
    try await click(model.gear!)
    try await until("Mounted Overview gear opened Settings") { model.openedFromGear && scene.settingsOpen }
    try await hold("open", expanding: true)
    try await until("Settings completed opening") { scene.settingsExpanded && !scene.settingsTransitioning }
    let page = root.descendants(NativeSettingsPageView.self).first
    try check(page != nil && model.navigation.mounted, "Missing mounted form")
    try await savePNG(SCScreenshotManager.captureImage(contentFilter: filter, configuration: config), "settings-open.png")
    model.navigation.section = "general"
    for appearance in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
        panel.appearance = NSAppearance(named: appearance)
        try await until("Dark Settings controls in " + appearance.rawValue) {
            let schemes: [NSAppearance.Name] = [.aqua, .darkAqua]
            guard let popup = page?.descendants(NSPopUpButton.self).first(where: {
                $0.accessibilityIdentifier() == "general.theme"
            }) else { return false }
            return panel.effectiveAppearance.bestMatch(from: schemes) == appearance
                && page?.effectiveAppearance.bestMatch(from: schemes) == .darkAqua
                && popup.effectiveAppearance.bestMatch(from: schemes) == .darkAqua
                && popup.menu?.appearance?.bestMatch(from: schemes) == .darkAqua
        }
    }
    model.navigation.section = "orchestration"
    let closeRect = model.navigation.returnRect
    try check(closeRect.width > 5 && scene.capsuleFrame.contains(CGPoint(x: closeRect.midX, y: closeRect.midY)),
              "Close button did not report workspace coordinates")
    let ax = try await button("settings-close")
    try check(ax.count == 1 && ax[0]["enabled"] == "true", "Live Settings close button unavailable through AX")
    let context = model.navigation.interactionContext(section: "orchestration")
    func perform(_ field: String, _ operation: String, _ value: JSONValue = .null) async throws {
        let id = "orchestration." + field
        func control() -> JSONValue? {
            model.navigation.interactions.snapshot(context: context).first { $0["id"] == .text(id) && $0["pending"] == .bool(false) }
        }
        do { try await until("Mounted Settings control " + id) { control() != nil } }
        catch {
            let entries = model.navigation.interactions.snapshot(context: context).compactMap { $0["id"]?.stringValue }
            try save(["requested": id, "mounted": entries], "settings-form-failure.json")
            throw error
        }
        guard let handle = control()?["handle"]?.stringValue else { throw ReplayFailure("Missing control handle") }
        try model.navigation.interactions.perform(id: id, handle: handle, operation: operation, value: value, context: context)
    }
    try await perform("role.edit.review", "activate")
    try await perform("role.whenToUse", "compose", .text("設定"))
    try await until("The role editor reported marked text") { model.model.draft.composing }
    try check((panel.firstResponder as? NSTextView)?.hasMarkedText() == true && model.model.draft.composing,
              "The live native editor did not receive focus and marked text")
    try await click(closeRect)
    try check(scene.settingsOpen && !scene.settingsClosing, "IME composition lost the Settings page")
    try await perform("role.whenToUse", "commit", .text("verification draft"))
    try await until("Committed text is in the role editor") {
        model.model.roleCreation.editor?.purpose == "verification draft" && !model.model.draft.composing
    }
    try check(model.model.draft.value["moku"]?["taskRoles"]?.arrayValue?.first?["whenToUse"] == .text("Review changes"),
              "Unfinished role edit changed the Settings draft")
    try await perform("role.finish", "activate")
    try await until("Settings model adopted the committed text") {
        model.model.draft.value["moku"]?["taskRoles"]?.arrayValue?.first?["whenToUse"] == .text("verification draft")
    }
    try await click(closeRect)
    try await until("Mounted close started returning") { scene.settingsClosing }
    try await hold("close", expanding: false)
    try await until("Modal and form retired") { !scene.settingsOpen && !model.navigation.mounted }
    try await until("Validated settings saved when the live form closed") {
        model.model.draft.saved["moku"]?["taskRoles"]?.arrayValue?.first?["whenToUse"] == .text("verification draft")
    }
    try await click(model.gear!)
    try await until("Settings began reversal visit") { scene.settingsReveal?.active == true }
    let retained = root.descendants(NativeSettingsPageView.self).first
    let visit = model.navigation.visit
    let editingSession = model.model.draft.editorDrafts.generation
    model.navigation.section = "tag.settings"
    _ = model.navigation.requestClose(model: model.model) { _ in scene.closeSettings() }
    try await until("Return target before reversal") { !scene.settingsExpanded }
    try await pause(65)
    model.host.openSettings()
    try await until("Reopened from the presented return") { scene.settingsExpanded && !scene.settingsTransitioning }
    let retainedSection = model.navigation.section
    try check(model.navigation.visit == visit && retainedSection == "tag.settings",
              "Reversal reset the current settings tab or visit")
    try check(retained === root.descendants(NativeSettingsPageView.self).first &&
              model.model.draft.editorDrafts.generation == editingSession,
              "Reversal replaced the live Settings form or editing session")
    scene.closeSettings()
    try await until("Return began before resizing") { !scene.settingsExpanded && scene.settingsClosing }
    panel.setContentSize(CGSize(width: 620, height: 260))
    try await until("Resize released the modal") { !scene.settingsOpen && !scene.settingsTransitioning }
    model.reduced = true
    try await pause(90)
    model.host.openSettings()
    try await until("Reduced Motion retained a fitted reachable page") {
        scene.settingsExpanded && !scene.settingsTransitioning && model.navigation.mounted && scene.capsuleFrame.width <= 620
    }
    try check(scene.settingsReveal?.active != true && model.navigation.section == "moku" && model.navigation.visit != visit,
              "Reduced-motion fresh visit reused a previous section or spatial track")
    try await until("Close button fitted the short viewport") {
        let frame = model.navigation.returnRect
        return frame.width > 0 && scene.capsuleFrame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }
    try await click(model.navigation.returnRect)
    try await until("Reduced Motion released Settings") { !scene.settingsOpen && !model.navigation.mounted }
    try await stream.stopCapture()
    panel.setContentSize(CGSize(width: 1050, height: 1400))
    model.fixtureEditorHeight = 1480
    model.host.openSettings()
    try await until("Long Harness form filled the tall workspace within its margins") {
        scene.settingsExpanded && !scene.settingsTransitioning && root.bounds.height == 1400
            && scene.capsuleFrame.height == root.bounds.height - 48
    }
    let tallHeight = scene.capsuleFrame.height
    model.navigation.section = "general"
    try await until("Short General form restored the default Settings height") { scene.capsuleFrame.height == 900 }
    try save(["long": tallHeight, "short": scene.capsuleFrame.height, "viewport": root.bounds.height], "settings-heights.json")
    try save(["gear": model.openedFromGear, "closeRect": NSStringFromRect(closeRect), "reversalRetainedPage": true, "reversalRetainedSection": retainedSection,
              "nativeCompositionAndFocus": true, "savedDraft": model.model.draft.saved["moku"]?["taskRoles"]?.arrayValue?.first?["whenToUse"]?.stringValue ?? "", "closeAX": ax,
              "resizeReleasedModal": true, "shortViewport": [620,260], "reducedMotion": true], "settings-interaction.json")
    log.notice("settings-reveal end")
}
