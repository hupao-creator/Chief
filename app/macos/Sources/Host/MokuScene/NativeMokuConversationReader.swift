import ChiefCore
import ChiefPluginUI
import SwiftUI

/// One seat owns both the idle latest page and the requested conversation. Only
/// the small entrance stage gets a new identity when a fitted layout changes.
struct NativeMokuConversationReader: View {
    let state: NativeMokuSceneState
    let presentation: NativeMokuWorkspacePresentation
    let source: NativeMokuSceneState.ConversationSource
    let draft: NativeComposerDraft
    let limit: CGSize
    let contentHeight: CGFloat
    let rowHeight: CGFloat
    let scrollerStyle: NSScroller.Style
    let prepareWhileIdle: Bool
    let visible: Bool
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.layoutDirection) private var direction
    @Environment(\.displayScale) private var scale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var legibility
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var scheduled: (layout: Layout, reader: UUID)?
    @State private var preparation: Task<Void, Never>?
    @State private var fitted: FittedPage?

    private struct FittedPage: Equatable {
        let reader: UUID
        let revision: NativeMokuConversationRevision
    }

    private struct Layout: Hashable {
        let source: NativeMokuSceneState.ConversationSource
        let limit: CGSize
        let draft: ObjectIdentifier
        let text: String
        let attachments: [NativeComposerAttachment]
        let directories: [NativeComposerDirectory]
        let draftError: String?
        let locale: Locale
        let calendar: Calendar
        let timeZone: TimeZone
        let direction: LayoutDirection
        let scale: CGFloat
        let typeSize: DynamicTypeSize
        let legibility: LegibilityWeight?
        let increasedContrast: Bool
        let scrollerStyle: NSScroller.Style
    }

    private struct Commit: Hashable {
        let reader: UUID
        let layout: Layout
        let viewport: CGSize
        let page: NativeMokuConversationRevision
    }

    private enum IdleDemand: Equatable {
        case prepare(Layout)
        case retain(Layout, UUID)
    }

    var body: some View {
        let layout = Layout(source: source, limit: limit, draft: ObjectIdentifier(draft), text: draft.inputText,
            attachments: draft.inputAttachments, directories: draft.inputDirectories, draftError: draft.error,
            locale: locale, calendar: calendar, timeZone: timeZone, direction: direction, scale: scale,
            typeSize: typeSize, legibility: legibility, increasedContrast: contrast == .increased, scrollerStyle: scrollerStyle)
        let visit = state.mountedConversation
        let demand: IdleDemand? = {
            guard prepareWhileIdle, limit.width > 0, limit.height > 0, state.conversation == nil else { return nil }
            if let visit, state.anchoredConversationReader == visit.readerID { return .retain(layout, visit.readerID) }
            return state.inputLeaving ? nil : .prepare(layout)
        }()
        let reader = visit?.readerID ?? (demand == .prepare(layout) && scheduled?.layout == layout ? scheduled?.reader : nil)
        let viewport = CGSize(width: limit.width, height: contentHeight > 0 ? min(contentHeight, limit.height) : limit.height)
        ZStack {
            if let reader {
                NativeMokuConversation(presentation: presentation, owner: source.owner, readingSize: viewport,
                                       maximumHeight: limit.height, interactive: visible)
                    .onPreferenceChange(NativeMokuConversationFit.self) { revision in
                        let next = revision.map { FittedPage(reader: reader, revision: $0) }
                        guard next != fitted, next != nil || fitted?.reader == reader else { return }
                        guard next == nil || owns(reader, layout: layout) else { return }
                        if state.idleConversationLayout?.reader == reader { state.idleConversationLayout = nil }
                        fitted = next
                    }
                    .onPreferenceChange(NativeMokuConversationAtLatestEnd.self) { fitted in
                        // Only this mounted reader can release its seat during a fold.
                        if fitted {
                            if owns(reader, layout: layout) { state.anchoredConversationReader = reader }
                        }
                        else if state.anchoredConversationReader == reader { state.anchoredConversationReader = nil }
                    }
                    .onChange(of: visit == nil, initial: true) { _, idle in
                        if idle, owns(reader, layout: layout) { state.idleConversationReader = (source, reader) }
                        else if state.idleConversationReader?.id == reader { state.idleConversationReader = nil }
                    }
                    .onDisappear {
                        if state.idleConversationReader?.id == reader { state.idleConversationReader = nil }
                        if state.anchoredConversationReader == reader { state.anchoredConversationReader = nil }
                        if fitted?.reader == reader { fitted = nil }
                    }
                    .id(source.owner)
                    .id(reader)
                    .transaction { $0.animation = nil }
                    .clipped()
                    .padding(.bottom, rowHeight)
                    .transition(.identity)
            }
        }
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
        .animation(nil, value: visible)
        .background {
            if let reader, let fitted, fitted.reader == reader {
                // Only the native commit stage is replaced when the page or its
                // geometry changes. The reader and its accessibility tree stay mounted.
                ConversationEntrance(state: state, source: source, reader: reader, ownsReader: { owns(reader, layout: layout) })
                    .id(Commit(reader: reader, layout: layout, viewport: viewport, page: fitted.revision))
            }
        }
        .onChange(of: demand, initial: true) { _, next in
            preparation?.cancel()
            preparation = nil
            switch next {
            case .retain(let layout, let reader):
                // A stationary latest page can remain in this seat across the
                // completed fold. The compact shell then earns a new commit.
                scheduled = (layout, reader)
            case .prepare(let layout):
                guard scheduled?.layout != layout else { return }
                scheduled = nil
                preparation = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    guard !Task.isCancelled else { return }
                    scheduled = (layout, UUID())
                    preparation = nil
                }
            case nil: scheduled = nil
            }
        }
        .onDisappear {
            preparation?.cancel()
            preparation = nil
            scheduled = nil
            if let visit { state.cancelConversationPreparation(for: visit.id) }
        }
    }

    // SwiftUI may deliver a retiring reader's preferences after a new visit
    // has taken the seat. Only its current owner can publish a fit or receipt.
    private func owns(_ reader: UUID, layout: Layout) -> Bool {
        if let visit = state.mountedConversation { return visit.readerID == reader }
        return scheduled?.reader == reader && scheduled?.layout == layout
    }
}

private struct ConversationEntrance: View {
    let state: NativeMokuSceneState
    let source: NativeMokuSceneState.ConversationSource
    let reader: UUID
    let ownsReader: () -> Bool
    @State private var committed: NativeMokuSceneState.IdleConversationLayout?

    var body: some View {
        // Observe visits in the mounted stage. A press can leave every layout
        // preference unchanged, including on the first visit after a long idle.
        let folded = state.mountedConversation?.presented != true
        let request = state.conversation?.readerID == reader ? state.conversation?.id : nil
        NativeReadingEntranceStage(enabled: folded) {
            guard ownsReader(), state.mountedConversation?.presented != true else { return }
            let receipt = NativeMokuSceneState.IdleConversationLayout(source: source, reader: reader)
            committed = receipt
            if let visit = state.conversation {
                if visit.readerID == reader { state.presentConversation(visit.id, commit: receipt.commit) }
            } else { state.idleConversationLayout = receipt }
        }
        .onChange(of: request, initial: true) { _, visit in
            if let visit, let committed, state.idleConversationLayout == committed {
                state.presentConversation(visit, commit: committed.commit)
            }
        }
        .onChange(of: folded) { _, folded in
            if !folded { revokeCommit() }
        }
        .onDisappear(perform: revokeCommit)
    }

    private func revokeCommit() {
        if let committed, state.idleConversationLayout == committed { state.idleConversationLayout = nil }
        committed = nil
    }
}
