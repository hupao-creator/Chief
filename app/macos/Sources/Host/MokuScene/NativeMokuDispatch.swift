import Foundation
import ChiefCore
import ChiefPluginAPI

/// Only public create_thread audit facts. Requested options describe the target;
/// a successful result acknowledges a started Thread, never completed work.
public struct NativeMokuDispatch: Equatable, Sendable {
    public enum Phase: Sendable { case dispatching, started, failed }
    public let harnessID: JSONText
    public let prompt: String?
    public let model: String?
    public let thinking: String?
    public let provider: String?
    public let phase: Phase
    public let threadID: String?
    public let error: String?

    init?(operation: JSONValue, executionIsActive: Bool) {
        guard operation["name"]?.stringValue == "create_thread" else { return nil }
        let arguments = operation["arguments"], result = operation["result"]
        let completed = operation["completedAt"]?.numberValue != nil
        let startedID = completed && operation["isError"]?.boolValue != true && result?["ok"]?.boolValue == true
            ? Self.text(result?["threadId"]) : nil
        self.init(target: arguments?["target"], pending: !completed && executionIsActive, startedID: startedID,
                  prompt: arguments?["prompt"]?.stringValue, error: Self.text(result?["error"]))
    }

    init?(conversation value: JSONValue) {
        self.init(target: value["target"], pending: value["pending"] == .bool(true),
                  startedID: Self.text(value["startedThreadId"]))
    }

    private init?(target: JSONValue?, pending: Bool, startedID: String?, prompt: String? = nil, error: String? = nil) {
        guard let target = target?.objectValue, target.count == 1, let selected = target.first,
              selected.value.objectValue != nil, Self.text(.string(selected.key)) != nil else { return nil }
        harnessID = selected.key
        let options = selected.value
        self.prompt = prompt
        // Use the selected target's public fields without inventing defaults.
        model = Self.text(options["model"])
        provider = Self.text(options["provider"])
        if let mode = Self.text(options["thinking"]?["mode"]) {
            thinking = mode == "effort" ? Self.text(options["thinking"]?["effort"]) : mode
        } else { thinking = nil }
        phase = startedID != nil ? .started : pending ? .dispatching : .failed
        threadID = startedID
        self.error = phase == .failed ? error : nil
    }

    public func sentence(chinese: Bool) -> String {
        switch phase {
        case .dispatching: chinese ? "正在派发任务" : "Dispatching task"
        case .started: chinese ? "Thread 已启动" : "Thread started"
        case .failed: chinese ? "派发失败" : "Dispatch failed"
        }
    }

    /// Keep the real identifier; fitting and truncation belong to the view.
    public var configuration: String { [model, thinking].compactMap { $0 }.joined(separator: " · ") }

    private static func text(_ value: JSONValue?) -> String? {
        guard let text = value?.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
