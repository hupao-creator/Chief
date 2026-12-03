import Foundation
import ChiefCore
@testable import ChiefPluginUI

private struct DraftReplayFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw DraftReplayFailure(description: message) }
}

/// Exercise the same profile files used by opening, editing, removing chips and
/// moving a continuation. The old v2 record is an independent installed-format fixture.
@MainActor func replayComposerDurability(in workspace: URL) async throws {
    let profile = workspace.appendingPathComponent("draft-recovery-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: profile) }
    let directory = profile.appendingPathComponent("client-drafts")
    let store = RuntimeDraftStore(storageDirectory: profile, scope: "original")
    try store.save(.null)
    let manifest = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .first { $0.pathExtension == "json" }!
    let fileID = UUID().uuidString.lowercased(), revision = UUID().uuidString
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jWZkAAAAASUVORK5CYII=")!
    let chip: [String: Any] = ["id": "local-chip", "name": "one.png", "status": "ready", "preview": png.base64EncodedString(),
        "attachment": ["id": fileID, "name": "one.png", "path": "/fixture/one.png", "mimeType": "image/png", "size": 68, "kind": "image"]]
    let legacy: [String: Any] = ["version": 2, "scope": "original", "attachmentIDs": [fileID], "value": [
        "text": "old", "revision": revision, "directories": [], "attachments": [chip]]]
    try JSONSerialization.data(withJSONObject: legacy).write(to: manifest, options: .atomic)
    func previews() throws -> [URL] {
        let groups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try groups.filter { $0.pathExtension == "previews" }.flatMap { group in
            try FileManager.default.contentsOfDirectory(at: group, includingPropertiesForKeys: nil).filter { $0.pathExtension == "preview" }
        }
    }
    let services = NativeComposerServices(stageFiles: { _, _ in [] }, discardAttachments: { _ in })
    let first = NativeComposerDraftPersistence(storageDirectory: profile, scope: "original")
    let draft = NativeComposerDraft(services: services, persistence: first)
    let stale = NativeComposerDraft(services: services, persistence: first)
    try expect(draft.text == "old" && draft.attachments.first?.preview?.data == png, "Could not open an installed draft")
    for value in ["o", "on", "one"] {
        draft.inputText = value
        let restored = try first.load()
        try expect(draft.error == nil && restored?.text == value && restored?.attachments.first?.preview?.data == png,
                   "An edit did not survive an immediate reopen")
    }
    let preview = try previews()
    try expect(preview.count == 1, "Expected a private preview for the original scope")
    let stamp = try FileManager.default.attributesOfItem(atPath: preview[0].path)[.systemFileNumber] as? NSNumber
    draft.inputText = "winner"
    stale.inputText = "stale"
    try expect(try stale.error != nil && first.load()?.text == "winner", "A stale editor overwrote the winning revision")
    let currentStamp = try FileManager.default.attributesOfItem(atPath: preview[0].path)[.systemFileNumber] as? NSNumber
    try expect(stamp != nil && currentStamp == stamp, "An ordinary edit replaced a preview")
    let saved = try first.load()!
    let second = NativeComposerDraftPersistence(storageDirectory: profile, scope: "second")
    let secondRevision = UUID().uuidString
    let anotherID = UUID().uuidString.lowercased()
    let duplicate = NativeComposerAttachment(id: "other-chip", name: "two.png",
        status: .ready(.init(id: JSONText(anotherID), path: "/fixture/two.png", name: "two.png", mimeType: "image/png", size: png.count, kind: .image)),
        preview: .init(data: png))
    let secondContents = NativeComposerDraftPersistence.Contents(textValue: "two chips", textEditID: UUID(), directories: [],
        attachments: saved.attachments + [duplicate])
    try second.save(secondContents, pending: nil, expectedRevision: nil, revision: secondRevision)
    try expect(try previews().count == 2, "A second draft did not acquire its own preview")

    // A failed rename of a newly staged preview must leave the old manifest and owner intact.
    let replacement = NativeComposerAttachment(id: saved.attachments[0].id, name: saved.attachments[0].name,
        status: saved.attachments[0].status, preview: .init(data: png + Data([1])))
    let changed = NativeComposerDraftPersistence.Contents(textValue: "replaced", textEditID: UUID(), directories: [], attachments: [replacement])
    let probe = NativeComposerDraftPersistence(storageDirectory: profile, scope: "probe")
    try probe.save(changed, pending: nil, expectedRevision: nil, revision: UUID().uuidString)
    let replacementFile = try previews().first { (try? Data(contentsOf: $0)) == replacement.preview?.data }!
    let blocker = preview[0].deletingLastPathComponent().appendingPathComponent(replacementFile.lastPathComponent)
    try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: false)
    let failed = Result { try first.save(changed, pending: nil, expectedRevision: saved.revision, revision: UUID().uuidString) }
    guard case .failure = failed else { throw DraftReplayFailure(description: "A blocked preview rename unexpectedly succeeded") }
    let afterFailure = try first.loadRetainingAttachments()
    try expect(afterFailure.snapshot?.text == "winner" && afterFailure.snapshot?.attachments.first?.preview?.data == png,
               "A failed save damaged the previous draft")
    try FileManager.default.removeItem(at: blocker)
    let retryRevision = UUID().uuidString
    try first.save(changed, pending: nil, expectedRevision: saved.revision, revision: retryRevision)

    let command = RuntimeProtocol.makeCommandID()
    let pending = NativeComposerDraftPersistence.Pending(id: command, original: changed)
    let nextRevision = UUID().uuidString
    try first.save(.empty, pending: pending, expectedRevision: retryRevision, revision: nextRevision)
    try first.saveEditor(text: "next", textEditID: UUID(), directories: nil, expectedRevision: nextRevision, revision: UUID().uuidString)
    let handoff = try first.loadRetainingAttachments()
    try expect(handoff.snapshot?.pending?.original.attachments.first?.preview?.data == replacement.preview?.data,
               "Editing the successor lost the pending send's preview or ownership")
    let recovered = try first.finish(command, restore: true, cleanupReceipt: nil).snapshot
    let target = NativeComposerDraftPersistence(storageDirectory: profile, scope: "destination")
    _ = try first.move(recovered.contents, revision: recovered.revision, to: target)
    let moved = try target.loadRetainingAttachments()
    try expect(try first.load() == nil && moved.snapshot?.text == "replaced\n\nnext" &&
               moved.snapshot?.attachments.first?.preview?.data == replacement.preview?.data, "Continuation lost the merged draft")
    let other = NativeComposerDraft(services: services, persistence: second)
    await other.removeAttachment("local-chip")
    let remaining = try second.loadRetainingAttachments().snapshot?.attachments
    try expect(remaining?.count == 1 && remaining?.first?.preview?.data == png && remaining?.first?.attachment?.id.string == anotherID,
               "Removing one of two identical previews lost the remaining chip")
    await other.removeAttachment("other-chip")
    try expect(try second.loadRetainingAttachments().snapshot?.attachments.isEmpty == true &&
               target.loadRetainingAttachments().snapshot?.attachments.first?.attachment?.id.string == fileID,
               "Removing a chip released another scope's staged file")
    try expect(try previews().count == 2, "Unreferenced previews survived chip removal or move")
    print("Passed installed draft migration, per-edit reopen, stale writer, preview write failure/retry, pending send, scope move and independent removal.")
}
