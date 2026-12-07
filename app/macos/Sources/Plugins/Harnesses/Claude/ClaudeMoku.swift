import Foundation
import ChiefCore
import ChiefPluginAPI

func claudeMoku(_ state: ClaudeState) -> HarnessMokuPresentation {
    var activity: HarnessActivity?
    if let turn = state.turns.last, turn.status == "running", let foreground = turn.raw["foreground"], let sequence = foreground["sequence"]?.intValue {
        let body: HarnessActivityBody?
        switch foreground.claudeKind {
        case "reasoning": body = .reasoning(text: foreground.claudeID("text"), textOffset: foreground["textOffset"]?.intValue)
        case "assistant-text": body = .assistantText
        case "tool-call": body = .toolCall(callID: foreground.claudeID("callId"), toolName: foreground.claudeID("toolName"))
        default: body = nil
        }
        activity = body.map { HarnessActivity(executionID: turn.id, sequence: sequence, body: $0) }
    }
    var reply: HarnessMokuReply?
    for turn in state.turns.reversed() where turn.status == "completed" {
        guard let message = turn.timeline.last(where: { $0.claudeKind == "assistant" && !claudeTrim($0["content"]).isEmpty }) else { continue }
        let identity = message["messageId"] ?? message["id"]!
        let content: JSONText
        if message["messageId"] != nil {
            content = JSONText(codeUnits: turn.timeline.filter { $0.claudeKind == "assistant" && $0["messageId"] == identity }.flatMap { $0.claudeID("content").codeUnits })
        } else { content = message.claudeID("content") }
        reply = HarnessMokuReply(id: JSONText(claudeJSONString(.array([.string(turn.id),identity]))), executionID: turn.id,
            excerpt: content.trimmed().prefix(codePoints: HarnessMokuPresentation.maximumReplyExcerptPoints),
            target: claudeObject(["executionId": .string(turn.id),"messageId": identity]))
        break
    }
    return HarnessMokuPresentation(activity: activity, reply: reply)
}
func claudeReplyAnchor(_ state: ClaudeState, message: JSONValue?) -> JSONText? {
    guard let message, message.objectValue != nil,
          case .string(let execution)? = message["executionId"], case .string(let identity)? = message["messageId"],
          let turn = state.turns.first(where: { $0.id == execution }) else { return nil }
    return turn.timeline.last { $0.claudeKind == "assistant" && ($0["messageId"] ?? $0["id"]) == .string(identity) }?.claudeID("id")
}
