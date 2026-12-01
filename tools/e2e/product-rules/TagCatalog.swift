import Foundation
import ChiefComposition
import ChiefCore
import ChiefPluginAPI
@testable import ChiefUI

@main struct TagCatalogReplay {
    @MainActor static func main() async throws {
        try prepareIsolatedNativeReplay()
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        func workspace() throws -> NativeWorkspaceModel {
            NativeWorkspaceModel(client: RuntimeClient(profile: try RuntimeProfile(dataDirectory: root)),
                                 preferences: DesktopPreferences(directory: root), plugins: try NativePlugins.make())
        }
        func row(_ id: String, names: [JSONText]) throws -> JSONValue {
            try HarnessThread(id: JSONText(id), harnessID: "codex", revision: 1, sessionState: .null,
                              observation: .init(), cwd: JSONText(root.path), settings: .object([:]),
                              createdAt: 1, updatedAt: 1, title: JSONText(id), tags: names,
                              tagEmojis: Dictionary(uniqueKeysWithValues: names.map { ($0, "📌") }),
                              directoryTag: "Review", directoryScope: JSONText(root.path)).json
        }
        func snapshot(_ revision: Int, _ rows: [JSONValue], documents: [JSONValue] = []) -> JSONValue {
            .object(["revision": .integer(revision), "settingsRevision": .integer(0), "settings": .object([:]),
                     "defaultCwd": .text(root.path), "threads": .array(rows),
                     "executions": .array([]), "applicationThreads": .array(documents)])
        }

        let normal = try row("normal", names: ["API"])
        let historical = try row("legacy", names: ["API\u{FEFF}", "\u{200B}", "\u{200B}📌X", "\u{FEFF}"])
        var wire = historical.objectValue!
        wire["tagEmojis"] = .object(["API\u{FEFF}": .text("📌"), "\u{200B}": .integer(1), "orphan": .text("old")])
        wire["tags"] = .array(wire["tags"]!.arrayValue! + [.integer(42)])
        let legacy = JSONValue.object(wire)
        let ref = ApplicationThreadRef(threadID: "report", typeID: "report.document")
        let document = JSONValue.object([
            "id": .string(ref.threadID), "ref": ref.json, "revision": .integer(1), "createdAt": .integer(1),
            "updatedAt": .integer(1), "title": .text("Report"), "archived": .bool(false), "scope": .text(root.path),
            "tags": .object(["tags": .array([.text("Review"), .text("Docs")]), "semanticTags": .array([.text("Docs")]),
                             "directoryTags": .array([.text("Review")])]),
            "presentations": .array([]), "view": .object(["coverRevision": .text("cover"), "contentRevision": .text("body"),
                "emoji": .text("📌"), "shortDescription": .text("Notes"), "previewText": .text("Preview"),
                "readingSeconds": .integer(20), "relatedExecutions": .array([])])
        ])
        let update = snapshot(2, [normal, legacy], documents: [document])
        let live = try workspace(), cold = try workspace(), authority = UUID()
        let before = snapshot(1, [normal])
        await live.installPrepared(before, event: .snapshot(before, authority: authority))
        precondition(live.state?["revision"]?.intValue == 1)
        let mutation = JSONValue.object(["type": .text("state-patched"), "baseRevision": .integer(1), "revision": .integer(2),
                                        "threads": .object(["upserts": .array([legacy]), "removedIds": .array([])]),
                                        "applicationThreads": .object(["upserts": .array([document]), "removedIds": .array([])])])
        let patched = try RuntimeState.applying(mutation, to: before)
        precondition(patched == update)
        await live.installPrepared(patched, event: .mutation(mutation, state: patched, authority: authority))
        precondition(!live.catalog.changes.reset && live.catalog.changes.threadIDs == ["legacy"] &&
                     live.catalog.changes.applicationIDs == [ref.threadID])
        await cold.installPrepared(update, event: .snapshot(update, authority: UUID()))
        precondition(cold.catalog.changes.reset)
        for model in [live, cold] {
            precondition(model.state?["revision"]?.intValue == 2 && model.connectionError == nil)
            precondition(model.catalog.threads.count == 2 && model.catalog.thread("normal")?.json == normal)
            let retained = model.catalog.thread("legacy")!
            precondition(retained.json == legacy && retained.tags == ["API\u{FEFF}", "\u{200B}", "\u{200B}📌X", "\u{FEFF}"])
            precondition(retained.tagEmojis == ["API\u{FEFF}": "📌", "\u{200B}": "🏷️", "\u{200B}📌X": "🏷️", "\u{FEFF}": "🏷️"])
            let report = try model.catalog.applicationEntry(ref)
            precondition(report.tags.semanticTags == ["Docs"] && report.tags.tagEmojis == ["Docs": "🏷️"])
            let overview = NativeWorkspacePresentation(workspace: model).overview
            overview.refresh()
            let children = overview.visibleFilters.flatMap(\.children)
            let api = children.filter { NativeOverviewSelection.key($0.tag) == "api" }
            precondition(api.count == 1 && api[0].count == 2)
            precondition(!children.contains(where: { NativeOverviewSelection.key($0.tag).isEmpty }))
        }
        let saved = NativeOverviewTagSelection(tag: "API\u{FEFF}", kind: .semantic, scope: root.path)
        let archive = try row("renamed", names: ["Archive"])
        for (rows, expected) in [([normal, archive], "archive"), ([normal, legacy, archive], "api")] {
            let restore = try workspace()
            try restore.preferences.selectOverviewSpace(saved)
            var catalog = snapshot(3, rows).objectValue!
            catalog["tagRedirects"] = .object([JSONText(root.path + "\u{0}api\u{FEFF}"): .text("Archive")])
            let state = JSONValue.object(catalog)
            await restore.installPrepared(state, event: .snapshot(state, authority: UUID()))
            let overview = NativeWorkspacePresentation(workspace: restore).overview
            overview.refresh()
            precondition(NativeOverviewSelection.key(overview.selectedTag) == expected, overview.selectedTag)
        }
        let separated = JSONValue.object([JSONText(root.path + "\u{0}net ops"): .text("Archive"),
                                          JSONText(root.path + "\u{0}net\u{85}ops"): .text("Fresh")])
        for (name, expected) in [("Net Ops", "Archive"), ("Net\u{85}Ops", "Fresh")] {
            let selection = NativeOverviewTagSelection(tag: name, kind: .semantic, scope: root.path)
            let resolved = NativeOverviewSelection.resolve(selection, redirects: separated, hasExactMember: { _ in false })
            precondition(resolved?.tag == expected)
        }
        precondition(NativeOverviewSelection.key(" ＡＰＩ\u{FEFF}") == "api")
        precondition(NativeOverviewSelection.key("A\u{85}B") == "a\u{85}b")
        precondition(NativeOverviewSelection.key("Iİ ΣΟΣ") == "ii\u{307} σος")
        print("Cold snapshot and live mutation loaded both tasks, preserved raw tags and counted both API members.")
    }
}
