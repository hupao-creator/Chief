import Combine
import Foundation
import Observation
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI

/// The production MokuDock projection boundary. Receive every installed runtime
/// transaction synchronously, after the overview has projected its operations.
/// The host decodes Harness state. The Dock follows the current execution
/// and its audited operations.
@MainActor @Observable
public final class NativeMokuWorkspacePresentation {
    private(set) var pendingConversationSend: NativeMokuConversationSend?
    let acceptedConversationSends = PassthroughSubject<NativeMokuConversationSend, Never>()

    func showConversationSend(_ submission: NativeComposerSubmission, input: JSONValue,
                              perform: () async throws -> Void) async throws {
        // Admission still owns concurrency and receipt recovery across Chief drafts.
        guard pendingConversationSend == nil, let owner = workspace.catalog.moku?.id else {
            return try await perform()
        }
        let outgoing = NativeMokuConversationSend(owner: owner, submission: submission, input: input)
        pendingConversationSend = outgoing
        defer { pendingConversationSend = nil }
        try await perform()
        acceptedConversationSends.send(outgoing)
    }

    public let workspace: NativeWorkspaceModel
    public let overview: NativeOverviewWorkspaceModel
    public var dockMode: MokuCharacterMode {
        if let activeOperation {
            return .operation(activity: activeOperation.kind.rawValue, phase: activeOperation.phase.rawValue)
        }
        return running ? .running : .idle
    }
    private(set) var executionRunning = false
    public private(set) var running = false
    public private(set) var sessionIdle = true
    public private(set) var landing = false
    public private(set) var talkMessage: NativeMokuTalkMessage?
    public private(set) var replyKey: JSONText?
    private(set) var waitingForUser = false
    public private(set) var activeOperation: NativeOverviewMokuOperation?
    public private(set) var error: String?
    @ObservationIgnored private var previousThread: HarnessThread?
    @ObservationIgnored private var harnessReply: HarnessMokuReply?
    @ObservationIgnored private var landingInitialized = false

    public init(workspace: NativeWorkspaceModel, overview: NativeOverviewWorkspaceModel) {
        self.workspace = workspace; self.overview = overview
        reconcile(refreshHarness: true)
    }

    public func receive(_ event: RuntimeClientEvent) {
        switch event {
        case .snapshot: reconcile(refreshHarness: true)
        case .mutation: reconcile(refreshHarness: false)
        case .connection, .synchronizing, .failure, .overviewFilter, .threadContent: break
        }
    }

    /// Hydration and recovery catch up to the latest snapshot without replaying
    /// events that were never presented by this window.
    public func refresh() { reconcile(refreshHarness: true) }

    private func reconcile(refreshHarness: Bool) {
        let moku = workspace.catalog.moku
        let execution = moku?.observation.latestExecution
        // Unrelated agent transactions do not repeatedly decode Moku history.
        if moku != previousThread || refreshHarness {
            previousThread = moku
            do {
                harnessReply = try moku.flatMap { try workspace.harnessHost.mokuPresentation(input: .init(thread: $0))?.reply }
                error = nil
            } catch {
                harnessReply = nil
                self.error = error.localizedDescription
                workspace.report(error)
            }
        }
        let fallbackRunning = moku.map { thread in
            workspace.catalog.executions.contains { $0["threadId"] == .string(thread.id) }
        } ?? false
        executionRunning = execution.map { $0.status == .running } ?? fallbackRunning
        running = moku?.pendingInput == true || executionRunning
        waitingForUser = execution?.status == .waitingForUser
        sessionIdle = moku?.pendingInput != true && !(execution.map { $0.status == .running || $0.status == .waitingForUser } ?? fallbackRunning)
        let currentTranscript = execution.map { execution in
            (moku?.transcript?.arrayValue ?? []).filter { $0["executionId"] == .string(execution.executionID) }
        } ?? []
        reconcileLanding(transcript: currentTranscript, executionActive: execution?.status == .running || execution?.status == .waitingForUser)
        // The overview also presents completed routes. Only a running route in
        // THIS execution owns the Dock, even when the next activity is delayed.
        activeOperation = overview.featuredOperation.flatMap { operation in
            guard execution?.status == .running || execution?.status == .waitingForUser,
                  operation.phase == .running,
                  currentTranscript.contains(where: { $0["id"]?.stringValue == operation.id }) else { return nil }
            return operation
        }
        talkMessage = NativeMokuTalkMessage.latest(in: moku)
        replyKey = moku.flatMap { thread in harnessReply.flatMap { value in
            let text = value.excerpt.string.replacingOccurrences(of: "[*_~`>#-]+", with: " ", options: .regularExpression)
            guard !Self.normalizeWhitespace(text).isEmpty else { return nil }
            return JSONText(nativeMokuPresentationTuple([.string(thread.id), .string(thread.harnessID), .string(value.id)]))
        } }
    }

    private func reconcileLanding(transcript: [JSONValue], executionActive: Bool) {
        guard workspace.catalog.moku != nil, let count = overview.globalConversationCount else {
            landing = false; landingInitialized = false
            return
        }
        if count == 0 {
            landing = true; landingInitialized = true
            return
        }
        if landingInitialized && !landing { return }
        let dispatches = transcript.filter { $0["type"]?.stringValue == "tool-operation" }
            .compactMap { NativeMokuDispatch(operation: $0, executionIsActive: executionActive) }
        let pending = dispatches.contains { $0.phase == .dispatching }
        let started = dispatches.contains { dispatch in
            dispatch.phase == .started && dispatch.threadID.map { overview.containsGlobalThread(JSONText($0)) } == true
        }
        if !landingInitialized {
            landing = pending && !overview.hasEstablishedConversation
            landingInitialized = true
        } else if landing {
            // CreateThread publishes a durable shell before native admission.
            // Keep that first shell behind landing until its public success, or
            // another admitted conversation arrives. A failed empty shell is
            // not proof that the first task was accepted.
            if started || (!pending && (dispatches.isEmpty || overview.hasEstablishedConversation)) {
                landing = false
            }
        }
    }

    private static func normalizeWhitespace(_ text: String) -> String {
        // ECMAScript \s includes FEFF, but excludes Foundation's NEL (0085).
        var result = "", pendingSpace = false
        for scalar in text.unicodeScalars {
            let whitespace: Bool
            switch scalar.value {
            case 0x0009...0x000D, 0x0020, 0x00A0, 0x1680, 0x2000...0x200A,
                 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: whitespace = true
            default: whitespace = false
            }
            if whitespace { pendingSpace = !result.isEmpty }
            else { if pendingSpace { result.append(" "); pendingSpace = false }; result.unicodeScalars.append(scalar) }
        }
        return result
    }
}

/// JSON.stringify tuples, including short control escapes and isolated UTF-16
/// surrogates, for parity with persisted reply keys.
private func nativeMokuPresentationTuple(_ values: [JSONValue]) -> String {
    func encode(_ value: JSONValue) -> String {
        if let integer = value.intValue { return String(integer) }
        guard case .string(let text) = value else {
            return (try? value.encodedData()).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        }
        var output = "\"", index = 0
        while index < text.codeUnits.count {
            let unit = text.codeUnits[index]; index += 1
            switch unit {
            case 0x22: output += "\\\""
            case 0x5C: output += "\\\\"
            case 0x08: output += "\\b"
            case 0x0C: output += "\\f"
            case 0x0A: output += "\\n"
            case 0x0D: output += "\\r"
            case 0x09: output += "\\t"
            case 0x00...0x1F: output += String(format: "\\u%04x", unit)
            case 0xD800...0xDBFF:
                if index < text.codeUnits.count, (0xDC00...0xDFFF).contains(text.codeUnits[index]) {
                    output += String(decoding: [unit, text.codeUnits[index]], as: UTF16.self); index += 1
                } else { output += String(format: "\\u%04x", unit) }
            case 0xDC00...0xDFFF: output += String(format: "\\u%04x", unit)
            default: output.unicodeScalars.append(UnicodeScalar(unit)!)
            }
        }
        return output + "\""
    }
    return "[" + values.map(encode).joined(separator: ",") + "]"
}
