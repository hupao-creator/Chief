import Foundation
import ChiefCore

/// Codex owns this occurrence model. The host sees opaque row keys, never a
/// second interpretation of Codex's native events. Raw values retain transport
/// identity and distinguish omitted fields from explicit nulls.
struct CodexState: Sendable, Hashable {
    let raw: JSONValue
    let turns: [CodexTurn]
    let forkHistory: [CodexTurn]
    let initialResponseScope: Bool

    init(_ value: JSONValue, createdAt: Double = 0) throws {
        if value == .null {
            raw = codexObject(["schema": .text("mokusei.harness.codex.thread.v1"),
                               "updatedAt": .number(createdAt), "turns": .array([]),
                               "backgroundTerminals": .array([])])
            turns = []; forkHistory = []; initialResponseScope = true; return
        }
        try codexValidateState(value)
        initialResponseScope = value["initialResponseScope"]?.boolValue ?? false
        raw = value
        turns = value["turns"]!.arrayValue!.map(CodexTurn.init(validated:))
        forkHistory = (value["forkHistory"]?.arrayValue ?? []).map(CodexTurn.init(validated:))
    }

    var updatedAt: Double { raw["updatedAt"]?.numberValue ?? 0 }
    var backgroundTerminals: [JSONValue] { raw["backgroundTerminals"]?.arrayValue ?? [] }
    var nativeActivity: JSONValue? { raw["nativeActivity"] }
}

struct CodexTurn: Sendable, Hashable, Identifiable {
    let raw: JSONValue
    let executionId: JSONText
    let messages: [CodexMessage]
    let timeline: [CodexTimelineItem]
    let activities: [CodexActivity]
    let interactions: [CodexInteraction]

    // CodexState has admitted the full tree, including fork history.
    fileprivate init(validated value: JSONValue) {
        raw = value
        executionId = value.codexIdentity("executionId")
        messages = value["messages"]!.arrayValue!.map(CodexMessage.init(validated:))
        timeline = value["timeline"]!.arrayValue!.map(CodexTimelineItem.init(validated:))
        activities = value["activities"]!.arrayValue!.map(CodexActivity.init(validated:))
        interactions = value["interactions"]!.arrayValue!.map(CodexInteraction.init(validated:))
    }
    var id: JSONText { executionId }
    var rowID: JSONText { JSONText(codeUnits: Array("turn:".utf16) + executionId.codeUnits) }
    var createdAt: Double { raw["createdAt"]!.numberValue! }
    var updatedAt: Double { raw["updatedAt"]!.numberValue! }
    var finishedAt: Double? { raw["finishedAt"]?.numberValue }
    var status: String { raw["status"]!.stringValue! }
    var statusLabel: String? { raw["statusLabel"]?.stringValue }
    var answer: String { raw["answer"]!.stringValue! }
    var lastReaderReply: CodexTimelineItem? {
        timeline.last { $0.kind == "assistant" && $0.status != "streaming" && $0.status != "failed" && !codexTrim($0.raw["content"]).codeUnits.isEmpty }
    }
    var plan: [JSONValue] { raw["plan"]!.arrayValue! }
    var notices: [JSONValue] { raw["notices"]!.arrayValue! }
    var usage: JSONValue? { raw["usage"] }
    var author: JSONValue? { raw["author"] }
    var runtimeModel: String? { raw["runtimeModel"]?.stringValue }
    var review: String? { raw["review"]?.stringValue }
    var error: String? { raw["error"]?.stringValue }
    var active: Bool { status == "running" || status == "waiting-input" }
}

struct CodexMessage: Sendable, Hashable, Identifiable {
    let raw: JSONValue
    fileprivate init(validated value: JSONValue) { raw = value }
    var id: JSONText { raw.codexIdentity("id") }
    var role: String { raw["role"]!.stringValue! }
    var kind: String { raw["kind"]!.stringValue! }
    var content: String { raw["content"]!.stringValue! }
    var isInternal: Bool { raw["internal"]?.boolValue == true }
    var annotations: [JSONValue] { raw["annotations"]?.arrayValue ?? [] }
    var attachments: [JSONValue] { raw["attachments"]!.arrayValue! }
}

struct CodexTimelineItem: Sendable, Hashable, Identifiable {
    let raw: JSONValue
    fileprivate init(validated value: JSONValue) { raw = value }
    var id: JSONText { raw.codexIdentity("id") }
    var kind: String { raw["kind"]!.stringValue! }
    var content: String { raw["content"]?.stringValue ?? "" }
    var status: String? { raw["status"]?.stringValue }
}

struct CodexActivity: Sendable, Hashable, Identifiable {
    let raw: JSONValue
    fileprivate init(validated value: JSONValue) { raw = value }
    var id: JSONText { raw.codexIdentity("id") }
    var kind: String { raw["kind"]!.stringValue! }
    var label: String { raw["label"]!.stringValue! }
    var status: String { raw["status"]!.stringValue! }
    var detail: String? { raw["detail"]?.stringValue }
    var toolCall: Bool { raw["toolCall"]?.boolValue == true }
    var filePaths: [JSONText]? { raw["filePaths"]?.arrayValue?.compactMap { if case .string(let text) = $0 { return text }; return nil } }
}

struct CodexInteraction: Sendable, Hashable, Identifiable {
    let raw: JSONValue
    fileprivate init(validated value: JSONValue) { raw = value }
    var id: JSONText { raw.codexIdentity("id") }
    var title: String { raw["title"]!.stringValue! }
    var detail: String? { raw["detail"]?.stringValue }
    var kind: String { raw["kind"]!.stringValue! }
    var status: String { raw["status"]!.stringValue! }
    var blocksTurn: Bool { raw["blocksTurn"]!.boolValue! }
    var actions: [JSONValue] { raw["actions"]!.arrayValue! }
    var questions: [JSONValue] { raw["questions"]!.arrayValue! }
    var elicitation: JSONValue? { raw["elicitation"] }
}

enum CodexPresentationError: LocalizedError {
    case invalidState
    case expiredInteraction
    var errorDescription: String? {
        switch self {
        case .invalidState: "Codex sessionState 无效"
        case .expiredInteraction: "该 Codex 请求已失效。"
        }
    }
}

func codexObject(_ values: [String: JSONValue]) -> JSONValue {
    .object(Dictionary(uniqueKeysWithValues: values.map { (JSONText($0.key), $0.value) }))
}

extension JSONValue {
    func codexIdentity(_ key: String) -> JSONText {
        if case let .string(text)? = self[key] { return text }
        return JSONText("")
    }
}
