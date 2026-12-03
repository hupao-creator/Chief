import AppKit
import ChiefCore
import ChiefPluginAPI
import SwiftUI

struct NativeMokuTargetReceipt: Identifiable, Sendable {
    let id: String
    let threadID: String?
    let executionID: String?
    let status: String

    init?(_ value: JSONValue) {
        guard let id = value["receiptId"]?.stringValue, !id.isEmpty,
              let status = value["status"]?.stringValue else { return nil }
        self.id = id
        self.status = status
        threadID = value["threadId"]?.stringValue
        executionID = value["executionId"]?.stringValue
    }

    func label(chinese: Bool) -> String {
        switch status {
        case "accepted": chinese ? "已收件" : "Input accepted"
        case "not-called": chinese ? "尚未发送" : "Input not sent"
        case "rejected": chinese ? "未能发送" : "Input rejected"
        default: chinese ? "收件情况未确认" : "Delivery unconfirmed"
        }
    }
}

struct NativeMokuReceiptLine: View {
    let receipt: NativeMokuTargetReceipt
    let workspace: NativeWorkspaceModel?
    let chinese: Bool
    @FocusedValue(\.workspacePresentation) private var presentation
    @Environment(\.openURL) private var openURL

    var body: some View {
        let target = receipt.threadID.flatMap { workspace?.catalog.thread(JSONText($0)) }
        let title = target?.isOrdinaryAgent == true ? target?.title.string : nil
        let name = title.flatMap { $0.isEmpty ? nil : $0 } ?? receipt.threadID
        let label = [name, receipt.label(chinese: chinese)].compactMap { $0 }.joined(separator: " · ")
        let details = [receipt.id, receipt.threadID, receipt.executionID].compactMap { $0 }.joined(separator: "\n")
        Group {
            if target?.isOrdinaryAgent == true, let id = receipt.threadID, receipt.status == "accepted",
               let execution = receipt.executionID {
                Button {
                    var url = URLComponents()
                    url.scheme = "chief"
                    url.host = "execution"
                    url.queryItems = [.init(name: "threadId", value: id), .init(name: "executionId", value: execution)]
                    if let link = url.url { openURL(link) }
                } label: { Text(verbatim: label).underline() }
                    .buttonStyle(.plain)
            } else if target?.isOrdinaryAgent == true, let id = receipt.threadID, let presentation {
                Button { presentation.open(.init(threadID: JSONText(id), typeID: "agent")) } label: { Text(verbatim: label).underline() }
                    .buttonStyle(.plain)
            } else {
                Text(verbatim: label).textSelection(.enabled)
            }
        }
        .font(.callout)
        .help(details)
        .contextMenu {
            Button(chinese ? "复制回执" : "Copy receipt") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(details, forType: .string)
            }
        }
        .accessibilityIdentifier("moku-target-receipt")
    }
}
