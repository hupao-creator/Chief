import Foundation
import Observation
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI
import WebKit

@MainActor
public struct NativeBrowserSidecard: SidecardPlugin {
    // Native WebKit belongs to the plugin; no remote desktop scope is required.
    public let descriptor = SidecardPluginDescriptor(id: "iab", displayName: "网页")
    public init() {}
    public var icon: some View { NativeIcon(name: "Globe2", size: 17, strokeWidth: 1.8) }
    public func makePresentation(context: SidecardContext, lifetime: PluginLifetime) -> BrowserSidecardPresentation {
        BrowserSidecardPresentation(context: context, lifetime: lifetime)
    }
    public func updatePresentation(_ presentation: BrowserSidecardPresentation, context: SidecardContext) {
        presentation.update(context)
    }
    public func sidecard(context: SidecardContext, presentation: BrowserSidecardPresentation) throws -> SidecardView<BrowserSidecardPane> {
        try SidecardView(available: presentation.requestedURL != nil, label: JSONText(context.translate("网页")),
                        preferredWidth: 0.5, focusContentOnOpen: false, composer: presentation.composer) {
            BrowserSidecardPane(presentation: presentation)
        }
    }
}

/// Data stores outlive the presentation, just as Electron's in-memory Thread
/// partitions do. Exact UTF-16 Thread identity isolate each store; none
/// writes cookies/local storage to a persistent profile or survives process exit.
@MainActor
enum BrowserRunSessions {
    private static var stores: [JSONText: WKWebsiteDataStore] = [:]
    private static var annotationDrafts: [AnnotationDraftKey: BrowserAnnotationDraft] = [:]
    private struct AnnotationDraftKey: Hashable {
        let profile: URL
        let thread: JSONText
    }
    static func annotationDraft(for context: SidecardContext) -> BrowserAnnotationDraft {
        // A profile owns user input independently of a mounted WebKit session.
        // Contexts without a profile (such as isolated previews) stay ephemeral.
        guard let profile = context.draftStorageDirectory?.standardizedFileURL else { return BrowserAnnotationDraft() }
        let key = AnnotationDraftKey(profile: profile, thread: context.thread.id)
        if let draft = annotationDrafts[key] { return draft }
        let draft = BrowserAnnotationDraft()
        annotationDrafts[key] = draft
        return draft
    }
    private static let zoomMemories = NSMapTable<WKWebsiteDataStore, BrowserDocumentZoomMemory>.weakToStrongObjects()
    static func store(for thread: JSONText) -> WKWebsiteDataStore {
        let key = thread
        if let store = stores[key] { return store }
        let store = WKWebsiteDataStore.nonPersistent()
        stores[key] = store
        return store
    }
    static func documentZoomMemory(for store: WKWebsiteDataStore) -> BrowserDocumentZoomMemory {
        if let memory = zoomMemories.object(forKey: store) { return memory }
        let memory = BrowserDocumentZoomMemory()
        zoomMemories.setObject(memory, forKey: store)
        return memory
    }
}

/// Chromium's default zoom map is keyed by hostname inside its session
/// partition (including across schemes/ports), not by a full URL origin.
@MainActor
final class BrowserDocumentZoomMemory: NSObject {
    var levels: [String: Double] = [:]
}

@MainActor @Observable
final class BrowserAnnotationDraft {
    static let batchLimit = 20
    var requestedURL: URL?
    var pending: [BrowserPendingAnnotation] = []
    var supplementalText = ""
    var sending = false
    var sendError = ""
    @ObservationIgnored private(set) var submitted: [BrowserSubmittedAnnotations] = []
    private(set) var latestExecution: PublicExecution?
    private var observedRevision = -1
    @ObservationIgnored private var receiptOutcomes: [JSONText: PublicExecution.Status]?

    func beginReceipt(in context: SidecardContext) {
        // The receipt's execution is unknown until send returns. Keep terminal
        // observations only across that await, including presentation replacement.
        receiptOutcomes = [:]
        observe(context)
    }

    func outcome(for executionID: JSONText) -> PublicExecution.Status? {
        let latest = latestExecution?.executionID == executionID ? latestExecution?.status : nil
        return receiptOutcomes?[executionID] ?? latest
    }

    func finishReceipt() {
        if let receiptOutcomes { settle(receiptOutcomes) }
        receiptOutcomes = nil
    }

    func hold(_ batch: [BrowserPendingAnnotation], text: String, for executionID: JSONText) {
        guard !batch.isEmpty || !text.isEmpty else { return }
        submitted.append(BrowserSubmittedAnnotations(executionID: executionID, batch: batch, text: text))
    }

    func observe(_ context: SidecardContext) {
        let thread = context.thread
        if thread.revision >= observedRevision {
            observedRevision = thread.revision
            latestExecution = thread.observation.latestExecution
        }
        guard receiptOutcomes != nil || !submitted.isEmpty else { return }
        // The manifest still identifies the original execution after a
        // successor has replaced it in the catalog.
        let index = context.conversationIndex
        var statuses = index?.threadID == thread.id ? index?.executionStatuses ?? [:] : [:]
        if let latestExecution, latestExecution.status.isTerminal, statuses[latestExecution.id] != latestExecution.status {
            statuses[latestExecution.id] = latestExecution.status
        }
        if receiptOutcomes != nil {
            // The in-flight send may share an execution with an earlier batch.
            // Settle only after the send consumes its exact editable input.
            for (id, status) in statuses where status.isTerminal { receiptOutcomes?[id] = status }
        } else { settle(statuses) }
    }

    private func settle(_ outcomes: [JSONText: PublicExecution.Status]) {
        guard !submitted.isEmpty else { return }
        var restored: [BrowserSubmittedAnnotations] = []
        var lastFailure: PublicExecution.Status?
        submitted.removeAll { delivery in
            guard let status = outcomes[delivery.executionID], status.isTerminal else { return false }
            if status != .completed { restored.append(delivery); lastFailure = status }
            return true
        }
        guard let lastFailure else { return }
        var ids = Set(pending.map(\.id))
        pending = restored.flatMap(\.batch).filter { ids.insert($0.id).inserted } + pending
        supplementalText = (restored.map(\.text) + [supplementalText]).filter { !$0.isEmpty }.joined(separator: " ")
        sendError = lastFailure == .failed ? "执行失败，批注已恢复。可以重试，或仅发送文字。" : "执行已停止，批注已恢复。"
    }
}

@MainActor @Observable
public final class BrowserSidecardPresentation {
    var context: SidecardContext
    var session: BrowserWebSession?
    private var draft: BrowserAnnotationDraft
    var requestedURL: URL? {
        get { draft.requestedURL }
        set { draft.requestedURL = newValue }
    }
    var pending: [BrowserPendingAnnotation] {
        get { draft.pending }
        set { draft.pending = newValue }
    }
    var supplementalText: String {
        get { draft.supplementalText }
        set { draft.supplementalText = newValue }
    }
    var sending: Bool {
        get { draft.sending }
        set { draft.sending = newValue }
    }
    var sendError: String {
        get { draft.sendError }
        set { draft.sendError = newValue }
    }
    var detailsExpanded = false
    var selectedAnnotationID: UUID?
    var preview = false
    var annotationError = ""
    var released = false
    @ObservationIgnored private var contextGeneration = 0

    init(context: SidecardContext, lifetime: PluginLifetime) {
        self.context = context
        draft = BrowserRunSessions.annotationDraft(for: context)
        draft.observe(context)
        context.onIntent(lifetime: lifetime) { [weak self] intent in
            guard let self, case let .openURL(raw) = intent.kind,
                  let url = BrowserURL.destination(raw.string) else { return false }
            self.open(url)
            _ = self.context.open()
            return true
        }
        lifetime.onCancel { [weak self] in self?.release() }
    }

    var annotationDisabled: Bool {
        sending || pending.count >= BrowserAnnotationDraft.batchLimit || context.executionDisabled
            || BrowserURL.absolute(session?.url ?? "") == nil
    }
    var canSend: Bool {
        !context.executionDisabled && !sending && session?.annotating != true && (!supplementalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty)
            && pending.prefix(BrowserAnnotationDraft.batchLimit).allSatisfy { !$0.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    var nativeHidden: Bool { released || context.suppressed || context.transitioning || !context.expanded || session?.error != nil }

    func update(_ next: SidecardContext) {
        guard !released else { return }
        if context.thread.id != next.thread.id || context.draftStorageDirectory?.standardizedFileURL != next.draftStorageDirectory?.standardizedFileURL {
            // A retained presentation must never deliver an old page callback or
            // screenshot into another host even when thread identifiers collide.
            contextGeneration += 1
            session?.release(); session = nil
            draft = BrowserRunSessions.annotationDraft(for: next)
            annotationError = ""
            selectedAnnotationID = nil; preview = false; detailsExpanded = false
        }
        context = next
        if next.expanded, session == nil, let requestedURL { open(requestedURL) }
        if !next.expanded || next.suppressed || next.executionDisabled {
            session?.cancelAnnotation()
            annotationError = ""
        }
        // Immediate native visibility is also applied before SwiftUI reconciliation.
        session?.setSuppressed(nativeHidden)
        draft.observe(next)
    }

    func open(_ url: URL) {
        requestedURL = url
        annotationError = ""
        if session == nil || session?.terminated == true {
            session?.release()
            let next = BrowserWebSession(store: BrowserRunSessions.store(for: context.thread.id))
            next.backToOverview = { [weak self] in self?.context.backToOverview() }
            next.translate = { [weak self] in self?.context.translate($0) ?? $0 }
            next.onAnnotation = { [weak self] annotation in
                guard let self, !self.released else { throw CancellationError() }
                guard self.pending.count < BrowserAnnotationDraft.batchLimit else { throw PluginContractError("批注数量不能超过 20 条") }
                self.pending.append(annotation)
            }
            session = next
        }
        session?.navigate(url)
        session?.setSuppressed(nativeHidden)
    }

    func retry() {
        guard let session else { if let requestedURL { open(requestedURL) }; return }
        if session.terminated { if let url = session.pendingURL ?? session.webView.url ?? requestedURL { open(url) } }
        else { session.retry() }
    }

    func annotate() {
        guard let session else { return }
        if session.annotating { session.cancelAnnotation() }
        else if !annotationDisabled { session.beginAnnotation() }
    }

    var composer: SidecardComposerRequest? {
        guard let session, session.annotating else { return nil }
        let id = session.annotationID, owner = contextGeneration
        return SidecardComposerRequest(id: id,
            placeholder: context.translate(session.selection == nil ? "请先在网页中选择标注区域…" : "描述要修改的内容…"),
            ready: session.selection != nil && !session.capturing && !sending,
            submit: { [weak self, weak session] text in
                guard let self, let session, !released, contextGeneration == owner,
                      self.session === session, session.annotationID == id, session.annotating,
                      context.expanded, !context.suppressed, !context.executionDisabled else { throw CancellationError() }
                try await session.captureAnnotation(comment: text)
                // Capture has already transferred this exact selection and text
                // into the recoverable batch. Submission retains that draft.
                try await self.submitAnnotations()
            }, cancel: { [weak session] in
                guard session?.annotationID == id, session?.annotating == true else { return }
                session?.cancelAnnotation()
            })
    }

    func remove(_ id: UUID) {
        guard !sending else { return }
        pending.removeAll { $0.id == id }
        if selectedAnnotationID == id { selectedAnnotationID = nil; preview = false }
        if pending.isEmpty { sendError = ""; detailsExpanded = false }
    }

    func send(textOnly: Bool = false) {
        guard canSend, !released else { return }
        Task { [weak self] in try? await self?.submitAnnotations(textOnly: textOnly) }
    }

    private func submitAnnotations(textOnly: Bool = false) async throws {
        guard canSend, !released else { throw CancellationError() }
        if context.thread.observation.latestExecution?.status == .waitingForUser {
            sendError = "请先处理此 Thread 等待中的交互，再发送批注。"; throw PluginContractError(sendError)
        }
        let draft = self.draft
        let batch = Array(pending.prefix(BrowserAnnotationDraft.batchLimit)), text = supplementalText
        let boundContext = context
        let owner = contextGeneration
        sending = true; sendError = ""
        draft.beginReceipt(in: boundContext)
        defer { draft.finishReceipt(); draft.sending = false }
        var submissionError: Error?
        var staged: [JSONText] = []
        var directory: URL?
        do {
            var attachments: [SidecardStagedAttachment] = []
            if !textOnly && !batch.isEmpty {
                let prepared = try await BrowserAnnotationFiles.shared.write(batch.map(\.png))
                directory = prepared.directory
                try Task.checkCancellation()
                guard !self.released, self.contextGeneration == owner else { throw CancellationError() }
                let files = prepared.files
                attachments = try await boundContext.stageAttachments(files)
                staged = attachments.map(\.id)
                guard attachments.count == batch.count else { throw PluginContractError("批注截图数量不匹配") }
            }
            guard !self.released, self.contextGeneration == owner else { throw CancellationError() }
            var parts: [JSONValue] = []
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(.object(["kind": .text("text"), "text": .text(trimmed)])) }
            let annotations = try batch.enumerated().map { index, annotation in
                let attachment = index < attachments.count ? attachments[index].id : nil
                parts.append(.object(["kind": .text("text"), "text": .text(try annotation.modelContext(screenshotID: attachment)), "annotationId": .text(annotation.id.uuidString.lowercased())]))
                if let attachment { parts.append(.object(["kind": .text("image"), "file": .object(["id": .string(attachment)])])) }
                return annotation.json(screenshotID: attachment)
            }
            var input: [JSONText: JSONValue] = ["parts": .array(parts)]
            if !annotations.isEmpty { input["annotations"] = .array(annotations) }
            let receipt = try await boundContext.send(.object(input))
            let outcome = draft.outcome(for: receipt.executionID)
            // An accepted receipt consumes its exact batch even if navigation
            // released the presentation while the runtime admitted the send.
            if outcome == .failed { throw PluginContractError("执行失败，批注仍保留。详情见线程记录。") }
            if outcome == .interrupted { throw PluginContractError("执行已停止，批注仍保留。") }
            // A different receipt can restore input while this one is in flight.
            // Consume only the comments and note that this send actually moved.
            let comments = Dictionary(uniqueKeysWithValues: batch.map { ($0.id, $0.comment) })
            let consumed = draft.pending.filter { annotation in
                comments[annotation.id]?.utf16.elementsEqual(annotation.comment.utf16) == true
            }
            let consumedIDs = Set(consumed.map(\.id))
            draft.pending.removeAll { consumedIDs.contains($0.id) }
            let consumedText = draft.supplementalText.utf16.elementsEqual(text.utf16) ? text : ""
            if !consumedText.isEmpty { draft.supplementalText = "" }
            if outcome != .completed { draft.hold(consumed, text: consumedText, for: receipt.executionID) }
            if self.contextGeneration == owner { self.preview = false; self.selectedAnnotationID = nil; self.detailsExpanded = false }
        } catch {
            if !(error is CancellationError) { draft.sendError = error.localizedDescription }
            submissionError = error
        }
        // Runtime retention protects attachments referenced by accepted input.
        if !staged.isEmpty { try? await boundContext.discardAttachments(staged) }
        if let directory { await BrowserAnnotationFiles.shared.remove(directory) }
        if let submissionError { throw submissionError }
    }

    func release() {
        guard !released else { return }
        released = true
        contextGeneration += 1
        session?.release(); session = nil
        // An accepted command owns its runtime lifetime. Leave the send cleanup
        // task alive so staged files are discarded even when the view disappears.
        // The profile/thread draft retains unsent input and screenshots.
    }
}

private extension PublicExecution.Status {
    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .interrupted: true
        case .running, .waitingForUser: false
        }
    }
}

struct BrowserSubmittedAnnotations { let executionID: JSONText; let batch: [BrowserPendingAnnotation]; let text: String }

enum BrowserURL {
    static func isLoopback(_ url: URL) -> Bool {
        ClientWebNavigation.isLoopback(url)
    }
    static func absolute(_ raw: String) -> URL? {
        guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
    static func destination(_ raw: String) -> URL? {
        absolute(raw) ?? ClientLocalHTMLDocument(raw)?.url
    }
    static func address(_ raw: String) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let destination = destination(value) { return destination }
        if value.hasPrefix("/") { return nil }
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let hostPort = value.range(of: #"^[\w.-]+:\d+(?:[/?#]|$)"#, options: .regularExpression) != nil
        if !hostPort && value.range(of: #"^[a-z][a-z\d+.-]*:"#, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        guard let parsed = absolute("https://" + value), var components = URLComponents(url: parsed, resolvingAgainstBaseURL: false) else { return nil }
        if isLoopback(parsed) { components.scheme = "http" }
        return components.url
    }
}
