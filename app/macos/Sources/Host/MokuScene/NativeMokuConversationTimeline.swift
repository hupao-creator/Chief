import ChiefCore
import SwiftUI

struct NativeMokuConversationAtLatestEnd: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct NativeMokuConversationTimeline: View {
    static let messageFontSize: CGFloat = 15
    static let bubbleVerticalInset: CGFloat = 7
    let page: NativeMokuConversationPage
    let showsTyping: Bool
    var workspace: NativeWorkspaceModel?
    let maximumHeight: CGFloat
    let revision: NativeMokuConversationRevision?
    let interactive: Bool
    let showEarlier: (JSONText) -> Void
    let showNewer: (() -> Void)?
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    // Target the inset below the last bubble when the timeline first mounts.
    @State private var position = ScrollPosition(id: TimelineEnd.bottom, anchor: .bottomLeading)
    @State private var atBottom = true
    @State private var viewport: ReadingViewport?
    @State private var scrolling = false

    private struct ReadingViewport: Equatable {
        let size: CGSize
        let documentHeight: CGFloat
        let nearEnd: Bool
        let atEnd: Bool

        func fitted(width: CGFloat, maximumHeight: CGFloat) -> Bool {
            width > 0 && abs(size.width - width) <= 1 && documentHeight > 0 && atEnd
                && abs(size.height - min(maximumHeight, documentHeight)) <= 1
        }
    }
    private enum TimelineEnd: Hashable { case bottom }

    private var chinese: Bool { locale.language.languageCode?.identifier == "zh" }

    var body: some View {
        GeometryReader { bounds in
            let width = bounds.size.width
            let fittedLatest = showNewer == nil && !scrolling && viewport?.fitted(width: width, maximumHeight: maximumHeight) == true
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        if let cursor = page.before {
                            pageButton(chinese ? "较早消息" : "Earlier messages", width: width) { showEarlier(cursor) }
                                .accessibilityIdentifier("moku-conversation-earlier")
                        }
                        ForEach(page.messages.enumerated(), id: \.element.id) { index, message in
                            row(message, at: index, width: width)
                        }
                        if showsTyping {
                            ConversationTypingBubble(chinese: chinese)
                                .padding(.leading, 14)
                                .padding(.top, page.messages.last.map { $0.fromUser ? 14 : 7 } ?? 0)
                        }
                        if let showNewer {
                            pageButton(chinese ? "较新消息" : "Newer messages", width: width, action: showNewer)
                                .accessibilityIdentifier("moku-conversation-newer")
                        }
                        Color.clear.frame(height: 12).id(TimelineEnd.bottom)
                    }
                    // Keep the scroll container mounted while its document controls are inactive.
                    .disabled(!interactive)
                    .scrollTargetLayout()
                    .frame(width: width, alignment: .leading)
                    .padding(.top, 12)
                    .reportMokuConversationHeight()
                }
                .defaultScrollAnchor(.bottomLeading, for: .initialOffset)
                .defaultScrollAnchor(atBottom ? .bottomLeading : nil, for: .sizeChanges)
                .defaultScrollAnchor(.topLeading, for: .alignment)
                .scrollPosition($position)
                .onScrollGeometryChange(for: ReadingViewport.self) { geometry in
                    let gap = geometry.contentSize.height - geometry.visibleRect.maxY
                    return ReadingViewport(size: geometry.containerSize, documentHeight: geometry.contentSize.height,
                                           nearEnd: gap < 24, atEnd: gap <= 1)
                } action: { before, after in
                    // The scroll view must have fitted the actual document and placed
                    // its end before the Dock reveals this same mounted reader.
                    viewport = after
                    let resized = before.size != after.size || before.documentHeight != after.documentHeight
                    // Layout can change the gap before the native offset settles. Only a reader
                    // moving through the document gives up following the latest reply.
                    if !scrolling, before.nearEnd, after.size.height < before.size.height {
                        position.scrollTo(edge: .bottom)
                    } else if scrolling || (!resized && position.isPositionedByUser) {
                        atBottom = after.nearEnd
                    } else if resized, atBottom, !after.atEnd {
                        position.scrollTo(edge: .bottom)
                    }
                }
                .onScrollPhaseChange { _, phase in
                    scrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                }
                .preference(key: NativeMokuConversationAtLatestEnd.self, value: fittedLatest)
                .preference(key: NativeMokuConversationFit.self, value: fittedLatest ? revision : nil)
                .onChange(of: page.messages.last?.id) { _, last in
                    if atBottom, last != nil { proxy.scrollTo(TimelineEnd.bottom, anchor: .bottomLeading) }
                }
            }
        }
    }

    private func row(_ message: NativeMokuConversationPage.Message, at index: Int, width: CGFloat) -> some View {
        let previous = index > 0 ? page.messages[index - 1] : nil
        let starts = previous.map { startsPeriod(message, after: $0) } ?? true
        let bubbleSpacing: CGFloat = previous?.fromUser == message.fromUser ? 7 : 14
        let next = index + 1
        let tail = next == page.messages.count || page.messages[next].fromUser != message.fromUser
            || startsPeriod(page.messages[next], after: message)
        return VStack(alignment: .leading, spacing: 0) {
            if starts {
                separator(message.date)
                    .frame(width: width)
                    .padding(.top, index == 0 ? 2 : 20).padding(.bottom, 8)
            }
            ConversationBubble(message: message, tail: tail, chinese: chinese, workspace: workspace)
                .frame(maxWidth: max(1, (width - 28) * 0.76),
                       alignment: message.fromUser ? .trailing : .leading)
                .padding(.horizontal, 14)
                .frame(width: width, alignment: message.fromUser ? .trailing : .leading)
        }
        .padding(.top, starts ? 0 : bubbleSpacing)
        .id(message.id)
    }

    private func startsPeriod(_ message: NativeMokuConversationPage.Message, after previous: NativeMokuConversationPage.Message) -> Bool {
        !calendar.isDate(message.date, inSameDayAs: previous.date) || message.date.timeIntervalSince(previous.date) >= 15 * 60
    }

    private func pageButton(_ title: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            .padding(.vertical, 6).frame(width: width)
    }

    private func separator(_ date: Date) -> some View {
        TimelineView(.everyMinute) { clock in
            let day = dayLabel(for: date, relativeTo: clock.date)
            Text("\(day.fontWeight(.semibold)) \(Text(date, format: .dateTime.hour().minute()))")
                .font(.system(size: 12))
                .foregroundStyle(Color(white: 0.88))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                // Regular glass samples the workspace. Give small text a stable contrast pair.
                .background(Color(white: 0.18), in: .capsule)
                .accessibilityIdentifier("moku-conversation-period")
        }
    }

    private func dayLabel(for date: Date, relativeTo now: Date) -> Text {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day
        return switch days ?? Int.max {
        case 0: Text(verbatim: chinese ? "今天" : "Today")
        case 1: Text(verbatim: chinese ? "昨天" : "Yesterday")
        case 2...6: Text(date, format: .dateTime.weekday(.wide))
        default: Text(date, format: .dateTime.year().month(.abbreviated).day())
        }
    }
}

private struct ConversationBubble: View {
    let message: NativeMokuConversationPage.Message
    let tail: Bool
    let chinese: Bool
    let workspace: NativeWorkspaceModel?
    @Environment(\.colorSchemeContrast) private var contrast

    private var outgoingColor: Color {
        contrast == .increased ? Color(red: 0, green: 0.27, blue: 0.67) : Color(red: 0.02, green: 0.42, blue: 0.84)
    }

    var body: some View {
        let user = message.fromUser
        let shape = ConversationBalloon(outgoing: user, tail: tail)
        let speaker = user ? (chinese ? "你" : "You") : "Chief"
        let content = message.content
        let status = message.dispatch.map { [$0.sentence(chinese: chinese), $0.configuration].filter { !$0.isEmpty }.joined(separator: ", ") }
        let hasControls = content.hasLinks || message.failure != nil || !message.receipts.isEmpty
        let spoken = ([speaker, status ?? (hasControls ? "" : message.text)] + message.attachments).filter { !$0.isEmpty }.joined(separator: ", ")
        VStack(alignment: .leading, spacing: 4) {
            if let dispatch = message.dispatch {
                NativeMokuDispatchContent(dispatch: dispatch, harness: try? workspace?.plugins.harnesses.require(dispatch.harnessID))
            } else if let failure = message.failure {
                NativeMokuFailureContent(failure: failure, workspace: workspace, chinese: chinese)
            } else if !message.text.isEmpty && message.receipts.isEmpty {
                if content.hasLinks {
                    NativeMokuTalkLinks(content: content, workspace: workspace, compact: false)
                }
                else { Text(verbatim: message.text).textSelection(.enabled) }
            }
            ForEach(message.receipts) { receipt in
                NativeMokuReceiptLine(receipt: receipt, workspace: workspace, chinese: chinese)
            }
            ForEach(message.attachments.indices, id: \.self) { i in
                Label(message.attachments[i], systemImage: "paperclip").font(.callout).lineLimit(2)
            }
        }
        .font(.system(size: NativeMokuConversationTimeline.messageFontSize))
        .foregroundStyle(Color.white)
        .padding(.horizontal, 13).padding(.vertical, NativeMokuConversationTimeline.bubbleVerticalInset)
        .padding(.bottom, tail ? ConversationBalloon.tailHeight : 0)
        .background(shape.fill(user ? outgoingColor : ConversationBalloon.incomingColor))
        .help(Text(message.date, format: .dateTime))
        .accessibilityElement(children: hasControls ? .contain : .ignore)
        .accessibilityAddTraits(hasControls ? [] : .isStaticText)
        .accessibilityLabel(Text("\(Text(verbatim: spoken)) — \(Text(message.date, format: .dateTime))"))
        .accessibilityIdentifier("moku-conversation-message")
    }
}

private struct ConversationTypingBubble: View {
    let chinese: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { clock in
            dots(time: clock.date.timeIntervalSinceReferenceDate)
        }
        .frame(width: 49, height: 28)
        .padding(.bottom, ConversationBalloon.tailHeight)
        .background(ConversationBalloon(outgoing: false, tail: true).fill(ConversationBalloon.incomingColor))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chinese ? "Chief 正在处理" : "Chief is working")
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier("moku-conversation-typing")
    }

    private func dots(time: TimeInterval) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { index in
                let phase = (time - Double(index) * 0.14).truncatingRemainder(dividingBy: 1.45)
                let lift = phase > 0 && phase < 0.64 ? (1 - cos(2 * .pi * phase / 0.64)) / 2 : 0
                Circle().fill(.white.opacity(0.58 + 0.30 * lift))
                    .frame(width: 6, height: 6)
                    .offset(y: -2.5 * lift)
            }
        }
    }
}

/// The terminal tail turns down from inside the lower corner and stays within the balloon's width.
private struct ConversationBalloon: Shape {
    static let incomingColor = Color(red: 0.25, green: 0.25, blue: 0.27)
    static let tailHeight: CGFloat = 5.5
    let outgoing: Bool
    let tail: Bool

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height - (tail ? Self.tailHeight : 0)
        let r = min(19, w / 2, h / 2)
        guard tail else { return RoundedRectangle(cornerRadius: r, style: .continuous).path(in: rect) }
        var p = Path()
        p.move(to: .init(x: r, y: 0))
        p.addArc(tangent1End: .init(x: w, y: 0), tangent2End: .init(x: w, y: r), radius: r)
        p.addLine(to: .init(x: w, y: h - r))
        p.addCurve(to: .init(x: w - 5.6, y: h - 4.8), control1: .init(x: w, y: h - r * 0.56),
                   control2: .init(x: w - 2.3, y: h - 7.7))
        p.addCurve(to: .init(x: w - 7.1, y: h + Self.tailHeight), control1: .init(x: w - 10.5, y: h - 0.7),
                   control2: .init(x: w - 9.8, y: h + 2.2))
        p.addCurve(to: .init(x: w - r - 1, y: h), control1: .init(x: w - 12.8, y: h + 4.7),
                   control2: .init(x: w - 15.9, y: h))
        p.addArc(tangent1End: .init(x: 0, y: h), tangent2End: .init(x: 0, y: h - r), radius: r)
        p.addArc(tangent1End: .zero, tangent2End: .init(x: r, y: 0), radius: r)
        p.closeSubpath()
        return p.applying(CGAffineTransform(translationX: outgoing ? rect.minX : rect.maxX, y: rect.minY)
            .scaledBy(x: outgoing ? 1 : -1, y: 1))
    }
}
