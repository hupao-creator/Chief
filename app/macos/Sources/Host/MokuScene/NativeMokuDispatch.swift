import Foundation
import ChiefCore
import ChiefPluginAPI

/// Only public create_thread audit facts. Requested options describe the target;
/// a successful result acknowledges a started Thread, never completed work.
public struct NativeMokuDispatch: Equatable, Sendable {
    public enum Phase: Sendable { case dispatching, started, created, notCalled, uncertain, failed }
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
        let receipt = operation["targetReceipts"]?.arrayValue?.first
        let reason = Self.text(result?["error"])
        let interrupted = operation["interrupted"] == .bool(true) || [
            "Chief runtime restarted before the tool completed", "Chief execution terminated before tool completion",
            "Chief execution was interrupted during restart"
        ].contains(reason ?? "")
        self.init(target: arguments?["target"], pending: !completed && executionIsActive, startedID: startedID,
                  status: receipt?["status"]?.stringValue ?? (interrupted ? "uncertain" : nil), child: Self.text(receipt?["threadId"]),
                  prompt: arguments?["prompt"]?.stringValue, error: reason)
    }

    init?(conversation value: JSONValue, receipt: NativeMokuTargetReceipt?) {
        self.init(target: value["target"], pending: value["pending"] == .bool(true),
                  startedID: Self.text(value["startedThreadId"]), status: value["status"]?.stringValue, child: receipt?.threadID)
    }

    private init?(target: JSONValue?, pending: Bool, startedID: String?, status: String?, child: String?, prompt: String? = nil, error: String? = nil) {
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
        if startedID != nil || status == "accepted" { phase = .started }
        else if pending { phase = .dispatching }
        else if child != nil { phase = .created }
        else if status == "uncertain" { phase = .uncertain }
        else if status == "not-called" { phase = .notCalled }
        else { phase = .failed }
        threadID = startedID ?? child
        self.error = phase == .failed ? error : nil
    }

    public func sentence(chinese: Bool) -> String {
        switch phase {
        case .dispatching: chinese ? "正在派发任务" : "Dispatching task"
        case .started: chinese ? "Thread 已启动" : "Thread started"
        case .created: chinese ? "Thread 已创建" : "Thread created"
        case .uncertain: chinese ? "派发结果未确认" : "Dispatch unconfirmed"
        case .notCalled: chinese ? "任务未派发" : "Task was not dispatched"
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
