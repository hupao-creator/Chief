import Foundation
import ChiefCore
@testable import ChiefPluginUI

@MainActor func replayComposerTextLimits(in directory: URL) async throws {
    let services = NativeComposerServices(stageFiles: { _, _ in [] }, discardAttachments: { _ in })
    let limit = 1_000_000
    let emoji = String(repeating: "🙂", count: limit / 2)
    let folder = NativeComposerDirectory(name: "w", path: "/w")
    func check(_ condition: Bool, _ detail: String) throws {
        if !condition { throw NSError(domain: "ComposerTextLimitReplay", code: 1, userInfo: [NSLocalizedDescriptionKey: detail]) }
    }
    for destination: NativeComposerSubmissionPolicy.Destination in [.agent, .chief] {
        let storage = NativeComposerDraftPersistence(storageDirectory: directory, scope: JSONText("text-boundary-" + UUID().uuidString))
        let draft = NativeComposerDraft(services: services, persistence: storage, destination: destination)
        draft.inputText = " " + emoji + "\n"
        try check(draft.canSubmit, "Trimmed exact UTF-16 limit should send")
        draft.inputText = emoji + "x"
        var sends = 0
        await draft.submit { _ in sends += 1 }
        let reopened = NativeComposerDraft(services: services, persistence: storage, destination: destination)
        try check(sends == 0 && !draft.canSubmit && reopened.exceedsTextLimit && reopened.text == emoji + "x", "Rejected input was lost")
        reopened.inputText = String(emoji.dropLast(2)) + "x"
        try check(reopened.insertDirectory(folder) && reopened.canSubmit, "Folder plus text at or below the boundary")
        reopened.inputText += "y"
        let chief = destination == .chief
        try check(reopened.canSubmit == !chief, "Only a Chief catalog path shares the text part")
        let input = NativeComposerSubmission(text: reopened.text, directories: [folder], attachments: [])
        let parts = input.input(knownDirectoryReferencesAsText: chief)["parts"]?.arrayValue
        guard case let .string(wire) = parts?.first?["text"] else { throw NSError(domain: "Missing wire text", code: 1) }
        try check(wire.codeUnits.count == (chief ? limit + 1 : limit - 2) && parts?.count == (chief ? 1 : 2), "Unexpected serialized text-part boundary")
        reopened.inputText = "shorter"
        try check(reopened.canSubmit, "Shortening a rejected draft did not enable Send")
        await reopened.submit { _ in sends += 1 }
        try check(sends == 1, "Edited input did not send exactly once")
    }
    print("Passed Agent and Chief UTF-16 limits, supplementary characters, trimming, multi-part directory input and durable correction.")
}
