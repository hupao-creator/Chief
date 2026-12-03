import AppKit
import ChiefCore
import ChiefHarnessAgy
import ChiefPluginAPI
@testable import ChiefSidecardBrowser
import SwiftUI

struct ReplayFailure: Error, CustomStringConvertible { let description: String }

func check(_ condition: Bool, _ description: String) throws {
    if !condition { throw ReplayFailure(description: description) }
}

@MainActor
func waitFor(_ description: String, _ ready: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !(await ready()) {
        try check(ContinuousClock.now < deadline, description)
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
private final class BrowserVisit {
    let profile: URL
    let plugin = NativeBrowserSidecard()
    let actions = HarnessThreadActions(interrupt: {}, respond: { _ in }, invokeHarnessExtension: { _, _ in .null },
        forkThread: { _ in "unused" }, openExternal: { _ in }, openFollowUp: { _ in })
    var inputs: [JSONValue] = []
    var screenshots: [Data] = []
    var delayed = false
    var receipt: CheckedContinuation<Void, Never>?

    init(_ directory: URL) { profile = directory }

    func thread(_ id: JSONText = "T", latest: String = "B", history: JSONValue = .null) throws -> HarnessThread {
        try HarnessThread(id: id, harnessID: "agy", revision: latest == "A" ? 1 : 2, sessionState: history,
            observation: .init(latestExecution: .init(executionID: JSONText(latest), status: .running, startedAt: 1)),
            cwd: "/fixture", settings: .object([:]), createdAt: 1, updatedAt: 3, title: "Annotations", tags: [])
    }

    func context(_ thread: HarnessThread, _ index: ThreadConversationIndex? = nil) -> SidecardContext {
        SidecardContext(thread: thread, conversationIndex: index, actions: actions, readingTarget: nil,
            executionDisabled: false, expanded: false, transitioning: false, suppressed: false,
            conversation: { _, _ in AnyView(EmptyView()) }, open: { 0 }, close: {}, selectionRevision: { 0 },
            onIntent: { _ in {} }, send: { [self] input in
                inputs.append(input)
                if delayed { await withCheckedContinuation { receipt = $0 } }
                return SidecardSendReceipt(executionID: ["A", "B", "C"][inputs.count - 1])
            }, stageAttachments: { [self] files in
                screenshots += try files.map { try Data(contentsOf: $0) }
                return files.indices.map { SidecardStagedAttachment(id: JSONText("attachment-\($0)")) }
            }, discardAttachments: { _ in }, backToOverview: {}, draftStorageDirectory: profile)
    }

    // Read the index emitted by a mounted production Harness view. The test
    // supplies its manifest just as the content subscription would.
    func mountedIndex(_ outcome: String?, successor: String = "running", owner: JSONText = "T") async throws -> ThreadConversationIndex {
        func row(_ id: String, _ status: String) -> JSONValue {
            .object(["executionId": .text(id), "status": .text(status), "startedAt": .integer(1),
                "prompt": .text("inspect"), "summary": .text("result")])
        }
        let turns = (outcome.map { [row("A", $0)] } ?? []) + [row("B", successor)]
        let history = JSONValue.object(["turns": .array(turns)])
        let thread = try thread(owner, history: history)
        var received: ThreadConversationIndex?
        let context = HarnessRenderContext(content: .manifest, presentation: .main(excludedExecutionIDs: []),
            contentResource: { _ in HarnessContentResource(state: .ready(history), retry: {}, release: {}) },
            onIndexChange: { received = $0 })
        let reader = AgyHarnessPlugin().threadView(input: .init(thread: thread, readingTarget: nil), actions: actions, context: context)
        let panel = NSPanel(contentRect: .init(x: 20, y: 20, width: 740, height: 520), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.contentView = NSHostingView(rootView: reader)
        panel.orderBack(nil)
        defer { panel.close() }
        try await waitFor("main reader did not publish B") { received?.executionIDs.last == "B" }
        return try ThreadConversationIndex(json: received!.json)
    }
}

@MainActor
private func annotation(_ comment: String) throws -> BrowserPendingAnnotation {
    let rect: JSONValue = .object(["x": .integer(0), "y": .integer(0), "width": .integer(8), "height": .integer(8)])
    let viewport: JSONValue = .object(["width": .integer(100), "height": .integer(100), "scrollX": .integer(0), "scrollY": .integer(0)])
    let selection = try BrowserSelection(.object(["kind": .text("region"), "rect": rect, "viewport": viewport]))
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAOonTc4AAAAASUVORK5CYII=")!
    return BrowserPendingAnnotation(id: UUID(), comment: comment, url: "https://example.invalid", title: "Fixture", selection: selection, png: png)
}

@MainActor
func replayBrowser(in root: URL) async throws {
    for outcome in ["failed", "interrupted", "completed"] {
        let visit = BrowserVisit(root.appendingPathComponent(outcome))
        let initial = visit.context(try visit.thread(latest: "A"))
        let life = PluginLifetime()
        let first = visit.plugin.makePresentation(context: initial, lifetime: life)
        let original = try annotation("Original comment")
        first.pending = [original]; first.supplementalText = "Original note"
        first.send()
        let draft = BrowserRunSessions.annotationDraft(for: initial)
        try await waitFor("A admission") { !first.sending && draft.submitted.contains { $0.executionID == "A" } }
        try check(first.pending.isEmpty && visit.screenshots == [original.png], "A did not consume its screenshot")
        life.cancel()
        let otherThread = visit.context(try visit.thread("other", latest: "A"))
        let reopened = visit.plugin.makePresentation(context: otherThread, lifetime: PluginLifetime())
        try check(reopened.pending.isEmpty && reopened.supplementalText.isEmpty, "A leaked into another Thread")
        let other = try annotation("Other Thread comment")
        reopened.pending = [other]; reopened.supplementalText = "Other Thread note"
        let successor = try visit.thread()
        visit.plugin.updatePresentation(reopened, context: visit.context(successor))
        let later = try annotation("New comment")
        reopened.pending = [later]; reopened.supplementalText = "New note"
        for index in [try await visit.mountedIndex(nil), try await visit.mountedIndex("running"),
                      try await visit.mountedIndex("completed", owner: "another")] {
            visit.plugin.updatePresentation(reopened, context: visit.context(successor, index))
            try check(reopened.pending.map(\.id) == [later.id] && draft.submitted.contains { $0.executionID == "A" }, "unconfirmed/wrong-thread result consumed A")
        }
        let index = try await visit.mountedIndex(outcome)
        let settled = visit.context(successor, index)
        visit.plugin.updatePresentation(reopened, context: settled)
        try check(draft.submitted.isEmpty, "A recovery payload was retained")
        if outcome == "completed" {
            try check(reopened.pending.map(\.id) == [later.id] && reopened.supplementalText == "New note", "completed A changed the new draft")
        } else {
            try check(reopened.pending.map(\.id) == [original.id, later.id] && reopened.pending[0].png == original.png &&
                reopened.pending[0].comment == original.comment && reopened.canSend && reopened.supplementalText == "Original note New note", "failed A did not restore its exact inputs")
            reopened.pending[0].comment = "Edited before retry"; reopened.supplementalText = "Edited note"
            reopened.remove(later.id)
            visit.plugin.updatePresentation(reopened, context: settled)
            reopened.send()
            try await waitFor("edited retry") { visit.inputs.count == 2 && !reopened.sending }
            try check(visit.inputs[1]["annotations"]?.arrayValue?.first?["comment"] == .text("Edited before retry") &&
                visit.inputs[1]["parts"]?.arrayValue?.first?["text"] == .text("Edited note") &&
                visit.screenshots == [original.png, original.png] && reopened.pending.isEmpty, "retry lost edits or restored twice")
        }
        visit.plugin.updatePresentation(reopened, context: otherThread)
        try check(reopened.pending.map(\.id) == [other.id] && reopened.supplementalText == "Other Thread note",
                  "returning to the other Thread lost its draft")
        print("Browser A=\(outcome), switch Threads, B, reopen: PASS")
    }

    let visit = BrowserVisit(root.appendingPathComponent("receipt"))
    let context = visit.context(try visit.thread(latest: "A"))
    let life = PluginLifetime()
    let sending = visit.plugin.makePresentation(context: context, lifetime: life)
    let original = try annotation("Original")
    sending.pending = [original]; sending.supplementalText = "Note"
    visit.delayed = true
    sending.send()
    try await waitFor("send in flight") { visit.receipt != nil }
    life.cancel()
    let next = visit.context(try visit.thread(), try await visit.mountedIndex("interrupted"))
    let reopened = visit.plugin.makePresentation(context: next, lifetime: PluginLifetime())
    visit.receipt?.resume(); visit.receipt = nil; visit.delayed = false
    try await waitFor("late receipt") { !reopened.sending }
    try check(reopened.canSend && reopened.pending.map(\.id) == [original.id] && reopened.supplementalText == "Note", "terminal before receipt consumed the draft")
    print("Browser terminal before receipt across presentation replacement: PASS")

    let batches = BrowserVisit(root.appendingPathComponent("batches"))
    let a = batches.context(try batches.thread(latest: "A"))
    let lifetime = PluginLifetime()
    let browser = batches.plugin.makePresentation(context: a, lifetime: lifetime)
    let originals = try (0..<20).map { try annotation("A \($0)") }
    browser.pending = originals; browser.send()
    try await waitFor("first batch") { batches.inputs.count == 1 && !browser.sending }
    let b = try batches.thread()
    batches.plugin.updatePresentation(browser, context: batches.context(b))
    let extra = try annotation("B")
    browser.pending = [extra]; browser.send()
    try await waitFor("second batch") { batches.inputs.count == 2 && !browser.sending }
    lifetime.cancel()
    let statuses = try await batches.mountedIndex("failed", successor: "interrupted")
    let otherProfile = BrowserVisit(root.appendingPathComponent("other-profile"))
    let other = otherProfile.plugin.makePresentation(context: otherProfile.context(b, statuses), lifetime: PluginLifetime())
    try check(other.pending.isEmpty, "another profile restored this profile's drafts")
    let recovered = batches.plugin.makePresentation(context: batches.context(b, statuses), lifetime: PluginLifetime())
    try check(recovered.pending.map(\.id) == (originals + [extra]).map(\.id), "overlapping failures lost a screenshot")
    recovered.send()
    try await waitFor("bounded retry") { batches.inputs.count == 3 && !recovered.sending }
    try check(batches.inputs.last?["annotations"]?.arrayValue?.count == 20 && recovered.pending.map(\.id) == [extra.id],
              "retry exceeded the attachment limit or consumed the remainder")
    print("Browser multiple submissions, profile isolation and 20-attachment retry: PASS")
}
