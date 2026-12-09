import AppKit
import ChiefComposition
import ChiefCore
import ChiefPluginAPI
import ScreenCaptureKit
@testable import ChiefPluginUI
@testable import ChiefUI

/// Mount the actual Report and Harness renderers through the Overview catalog.
@MainActor func overviewBadgeEntriesVisit() async throws {
    try checkOfflineBadgeReplay()
    let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let workspace = NativeWorkspaceModel(client: RuntimeClient(profile: try RuntimeProfile(dataDirectory: directory)),
        preferences: DesktopPreferences(directory: directory), plugins: try NativePlugins.make())
    let presentation = NativeWorkspacePresentation(workspace: workspace)
    defer { withExtendedLifetime(presentation) {} }
    let model = presentation.overview
    let panel = try Panel(size: .init(width: 920, height: 600), offscreen: false)
    defer { panel.close() }
    panel.mount(NativeOverviewWorkspaceView(model: model, callbacks: .init(
        openThread: { _, _ in }, openApplication: { _, _ in }, onSettings: {})))

    let tags: JSONValue = .object(["tags": .array([.text("Work")]), "semanticTags": .array([.text("Work")]),
        "directoryTags": .array([]), "tagEmojis": .object([:])])
    let report: JSONValue = .object(["id": .text("palette"), "ref": .object(["typeId": .text("report.document"), "threadId": .text("palette")]),
        "revision": .integer(1), "createdAt": .integer(1), "updatedAt": .integer(2), "title": .text("Palette report"),
        "archived": .bool(false), "tags": tags, "presentations": .array([]), "view": .object(["emoji": .text("🎨"),
            "coverRevision": .text("cover"), "shortDescription": .text("Palette"), "readingSeconds": .integer(1),
            "previewText": .text("Palette"), "contentRevision": .text("version"), "relatedExecutions": .array([])])])
    let examples: [(id: String, emoji: String, status: PublicExecution.Status?)] = [
        ("palette", "🎨", nil), ("package", "📦", .completed), ("stopwatch", "⏱️", .interrupted)]
    for (index, example) in examples.enumerated() {
        let revision = index + 1
        var threads: [JSONValue] = []
        if let status = example.status {
            let execution = try PublicExecution(executionID: JSONText(example.id), status: status, startedAt: 1, finishedAt: 2)
            threads.append(try HarnessThread(id: JSONText(example.id), harnessID: "codex", revision: revision, sessionState: .null,
                observation: .init(latestExecution: execution), cwd: "/fixture", settings: .object([:]), createdAt: 1, updatedAt: 2,
                title: JSONText(example.id), tags: ["Work"], metadataState: .object(["kind": .text("generated-thread-metadata"),
                    "emoji": .text(example.emoji)])).json)
        }
        try workspace.catalog.install(.object(["revision": .integer(revision), "settingsRevision": .integer(0),
            "defaultCwd": .text("/fixture"), "settings": .object([:]), "threads": .array(threads),
            "executions": .array([]), "applicationThreads": .array(example.status == nil ? [report] : [])]))
        model.refresh()
        let filters = model.visibleFilters.flatMap { [$0] + $0.children }
        guard let work = filters.first(where: { $0.tag == "Work" }) else {
            throw ReplayFailure("Missing Work filter for " + example.id + ": " + (model.error ?? "no catalog error"))
        }
        model.selectTag(work)
        var drawn: CGImage?
        do {
            try await until("Visible resting Noto foreground for " + example.id) {
                guard model.canvasState.mountedCardIDs.contains(example.id), !model.canvasState.isLayingOut,
                      let surface = panel.contentView?.descendants(NSView.self).first(where: { $0.identifier?.rawValue == "NotoRestingBadge" }),
                      surface.window === panel, !surface.isHiddenOrHasHiddenAncestor, surface.bounds.size == CGSize(width: 44, height: 44),
                      let ink = surface.layer?.sublayers?.first, ink.animationKeys()?.isEmpty != false,
                      let contents = ink.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return false }
                drawn = (contents as! CGImage)
                return true
            }
        } catch {
            let surfaces = panel.contentView?.descendants(NSView.self).compactMap { $0.identifier?.rawValue }
            try save(["mounted": model.canvasState.mountedCardIDs.sorted(), "views": surfaces ?? [],
                      "catalogError": model.error ?? ""], example.id + "-failure.json")
            throw error
        }
        guard let drawn else { throw ReplayFailure("Missing resting bitmap for " + example.id) }
        // Resolve the expected slice only after the mounted surface loaded its
        // own artwork, so this replay cannot prewarm the UI lookup it exercises.
        guard let expected = await NotoBadgeCatalog.shared.still(for: example.emoji) else {
            throw ReplayFailure("Missing packaged Noto still for " + example.id)
        }
        guard drawn.width == expected.width, drawn.height == expected.height,
              let pixels = drawn.dataProvider?.data, let reference = expected.dataProvider?.data,
              CFEqual(pixels, reference) else {
            throw ReplayFailure("Drawn Noto still differs for " + example.id)
        }
        try savePNG(drawn, example.id + "-resting.png")
        let filter = try await panel.filter()
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: panel.configuration())
        try savePNG(image, example.id + "-overview.png")
    }
}
