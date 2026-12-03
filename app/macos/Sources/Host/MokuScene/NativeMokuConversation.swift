import ChiefCore
import ChiefPluginUI
import Foundation
import SwiftUI

/// The Dock fits the scroll document and its bottom spacing before clipping the list above the editor.
struct NativeMokuConversationHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

/// The live page and local sends can change text without changing the last row ID or its height.
struct NativeMokuConversationRevision: Hashable {
    let content: UUID
    let pending: JSONText?
    let accepted: JSONText?
    let typing: Bool
}

struct NativeMokuConversationFit: PreferenceKey {
    static let defaultValue: NativeMokuConversationRevision? = nil
    static func reduce(value: inout NativeMokuConversationRevision?, nextValue: () -> NativeMokuConversationRevision?) {
        value = nextValue() ?? value
    }
}

extension View {
    func reportMokuConversationHeight() -> some View {
        background {
            GeometryReader { bounds in
                Color.clear.preference(key: NativeMokuConversationHeightKey.self, value: bounds.size.height)
            }
        }
    }
}

struct NativeMokuConversationPage: Sendable {
    struct Message: Identifiable, Sendable {
        let id: JSONText
        let fromUser: Bool
        let date: Date
        let text: String
        let attachments: [String]
        let receipts: [NativeMokuTargetReceipt]
        let dispatch: NativeMokuDispatch?
        let failure: NativeMokuFailure?
        let content: NativeMessageText

        init(id: JSONText, fromUser: Bool, date: Date, text: String, attachments: [String], failure: NativeMokuFailure? = nil,
             dispatch: NativeMokuDispatch? = nil, receipts: [NativeMokuTargetReceipt] = []) {
            self.id = id; self.fromUser = fromUser; self.date = date
            self.text = text; self.attachments = attachments
            self.dispatch = dispatch
            self.receipts = receipts
            self.failure = failure; content = NativeMessageText(text)
        }
    }
    var messages: [Message]
    let before: JSONText?

    // Older live services and offline pages use independent audit identities.
    let commandRowIDs: Bool

    init() { messages = []; before = nil; commandRowIDs = true }

    @concurrent static func decode(_ value: JSONValue) async throws -> Self {
        try Task.checkCancellation()
        return try Self(value)
    }

    init(_ value: JSONValue) throws {
        commandRowIDs = value["commandRowIds"] == .bool(true)
        let invalid = RuntimeError("INVALID_RESPONSE", "Invalid Chief conversation page")
        guard let rows = value["messages"]?.arrayValue else { throw invalid }
        messages = try rows.map { row in
            try Task.checkCancellation()
            guard case .string(let id) = row["id"], let role = row["role"]?.stringValue,
                  role == "user" || role == "chief", let ms = row["createdAt"]?.intValue,
                  let text = row["text"]?.stringValue else { throw invalid }
            let files = try (row["attachments"]?.arrayValue ?? []).map {
                guard let name = $0.stringValue else { throw invalid }
                return name
            }
            let receipts = (row["targetReceipts"]?.arrayValue ?? []).compactMap(NativeMokuTargetReceipt.init)
            return Message(id: id, fromUser: role == "user", date: Date(timeIntervalSince1970: Double(ms) / 1000),
                           text: text, attachments: files, failure: NativeMokuFailure(row),
                           dispatch: row["dispatch"].flatMap { NativeMokuDispatch(conversation: $0, receipt: receipts.first) }, receipts: receipts)
        }
        if case .string(let cursor) = value["before"] { before = cursor } else { before = nil }
    }
}

struct NativeMokuConversationSend {
    let owner: JSONText
    let message: NativeMokuConversationPage.Message

    init(owner: JSONText, submission: NativeComposerSubmission, input: JSONValue) {
        self.owner = owner
        let parts = input["parts"]?.arrayValue ?? []
        let text = parts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        let mentions = parts.compactMap { part -> String? in
            guard let path = part["path"], let quoted = try? path.encodedData() else { return nil }
            return "@" + String(decoding: quoted, as: UTF8.self)
        }
        message = .init(id: JSONText(owner.string + "/steer:" + submission.commandID), fromUser: true,
                        date: Date(), text: text + mentions.joined(separator: " "),
                        attachments: submission.attachments.map { $0.name.string })
    }
}

/// The page is a live, profile-owned reading resource. The Dock owns the glass
/// and the single native editor below it, including while earlier pages are read.
struct NativeMokuConversation: View {
    let presentation: NativeMokuWorkspacePresentation
    let owner: JSONText
    let readingSize: CGSize
    let maximumHeight: CGFloat
    let interactive: Bool
    @State private var cursors: [JSONText] = []
    @Environment(\.locale) private var locale

    var body: some View {
        Color.clear.overlay(alignment: .bottom) {
            VStack(spacing: 0) {
                ConversationMessages(presentation: presentation, owner: owner, before: cursors.last, chinese: chinese,
                                     maximumHeight: maximumHeight, interactive: interactive,
                                     showEarlier: { cursors.append($0) }, showNewer: { _ = cursors.popLast() })
                    .id(cursors.last)
                // Keep the native seam's height in the capped scroll viewport.
                Divider().hidden().reportMokuConversationHeight()
            }
            .frame(width: readingSize.width, height: readingSize.height)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(chinese ? "与 Chief 的对话" : "Conversation with Chief")
        .accessibilityIdentifier("moku-conversation")
    }

    private var chinese: Bool { locale.language.languageCode?.identifier == "zh" }
}

private struct ConversationMessages: View {
    let presentation: NativeMokuWorkspacePresentation
    private var client: RuntimeClient { presentation.workspace.client }
    let owner: JSONText
    let before: JSONText?
    let chinese: Bool
    let maximumHeight: CGFloat
    let interactive: Bool
    let showEarlier: (JSONText) -> Void
    let showNewer: () -> Void
    @State private var page: NativeMokuConversationPage?
    // Only the mounted latest page bridges an accepted send to its content revision.
    @State private var awaitingPublication: [NativeMokuConversationPage.Message] = []
    @State private var failure: String?
    @State private var disconnected = false
    @State private var receivedContentState = false
    @State private var loading = true
    @State private var contentRevision = UUID()
    @State private var retry = 0

    var body: some View {
        let showsTyping = before == nil && presentation.workspace.runtimeAvailable && presentation.executionRunning
        let pageResolved = page != nil || (disconnected && receivedContentState)
        let statusResolved = failure != nil || pageResolved
        let revision = before == nil && (!loading || disconnected && receivedContentState && page == nil)
            ? NativeMokuConversationRevision(content: contentRevision, pending: presentation.pendingConversationSend?.message.id,
                                             accepted: awaitingPublication.last?.id, typing: showsTyping) : nil
        VStack(spacing: 0) {
            if failure == nil, pageResolved,
               let page = displayedPage, !page.messages.isEmpty || showsTyping {
                NativeMokuConversationTimeline(page: page, showsTyping: showsTyping, workspace: presentation.workspace,
                                               maximumHeight: maximumHeight, revision: revision, interactive: interactive,
                                               showEarlier: showEarlier, showNewer: before == nil ? nil : showNewer)
            } else {
                VStack(spacing: 0) {
                    status
                    if before != nil {
                        // An earlier page can fail independently. Keep the return path available.
                        Button(chinese ? "较新消息" : "Newer messages", action: showNewer)
                            .buttonStyle(.plain).font(.caption).padding(8)
                    }
                }
                .disabled(!interactive)
                .padding(.vertical, 12)
                .fixedSize(horizontal: false, vertical: true)
                .reportMokuConversationHeight()
                .background {
                    GeometryReader { bounds in
                        Color.clear.preference(key: NativeMokuConversationFit.self,
                            value: statusResolved && bounds.size.width > 0 && bounds.size.height > 0 ? revision : nil)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onReceive(presentation.acceptedConversationSends) { send in
            guard before == nil, send.owner == owner, page?.commandRowIDs != false,
                  page?.messages.contains(where: { $0.id == send.message.id }) != true else { return }
            awaitingPublication.append(send.message)
        }
        .task(id: retry) { await read() }
    }

    private var displayedPage: NativeMokuConversationPage? {
        guard before == nil, page?.commandRowIDs != false else { return page }
        var local = awaitingPublication
        if let send = presentation.pendingConversationSend, send.owner == owner { local.append(send.message) }
        guard !local.isEmpty else { return page }
        var result = page ?? NativeMokuConversationPage()
        var seen = Set(result.messages.map(\.id))
        result.messages.append(contentsOf: local.filter { seen.insert($0.id).inserted })
        return result
    }

    @ViewBuilder private var status: some View {
        if let failure {
            VStack(spacing: 8) {
                Text(chinese ? "无法读取消息" : "Couldn’t load messages").help(failure)
                Button(chinese ? "重试" : "Try again") { retry += 1 }
            }
        } else if page?.messages.isEmpty == true {
            Text(chinese ? "还没有消息" : "No messages yet")
                .font(.callout).foregroundStyle(.secondary)
        } else if disconnected, page == nil {
            Text(chinese ? "重新连接以读取消息" : "Reconnect to load messages")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func read() async {
        let id = UUID().uuidString
        var events = await client.events(contentSubscription: id)
        var decodedValue: JSONValue?
        failure = nil
        loading = true
        do {
            try await client.subscribeThreadContent(threadId: owner, scope: .mokuConversation(before: before), subscriptionId: id)
            // A slow observer may be retired. Reattaching replays this live
            // resource from the client without starting a second subscription.
            while !Task.isCancelled {
                var overflow = false
                for await event in events {
                    guard !Task.isCancelled else { break }
                    switch event {
                    case .threadContent(let received, let state) where received == id:
                        receivedContentState = true
                        switch state {
                        case .ready(let value):
                            // A replay can deliver this reader's current page again.
                            if decodedValue == value {
                                loading = false
                                continue
                            }
                            // Revoke the old fit before decoding. A same-ID correction
                            // can arrive while its old reader is waiting for a press.
                            loading = true
                            let received = try await NativeMokuConversationPage.decode(value)
                            try Task.checkCancellation()
                            let ids = Set(received.messages.map(\.id))
                            if let last = awaitingPublication.lastIndex(where: { ids.contains($0.id) }) {
                                awaitingPublication.removeFirst(last + 1)
                            }
                            page = received
                            decodedValue = value
                            failure = nil
                            contentRevision = UUID()
                            loading = false
                        case .error(let description):
                            decodedValue = nil
                            failure = description
                            contentRevision = UUID()
                            loading = false
                        case .loading: loading = true
                        }
                    case .connection(let status): disconnected = status == .disconnected || status == .stopped
                    case .failure(let error) where error.code == "CONSUMER_OVERFLOW":
                        overflow = true
                        loading = true
                    default: break
                    }
                }
                guard overflow, !Task.isCancelled else { break }
                events = await client.events(contentSubscription: id)
            }
        } catch {
            if !Task.isCancelled { loading = false; contentRevision = UUID(); failure = error.localizedDescription }
        }
        await client.releaseThreadContent(id)
    }
}
