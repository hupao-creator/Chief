import ChiefCore
import ChiefPluginAPI
import Observation
import SwiftUI

/// Destination geometry and the exact execution shown by the Report reader.
/// The host owns the resident composer; the application contributes no input.
public struct NativeReportExecutionInput: Equatable, Sendable {
    public let reference: ApplicationExecutionRef
    public let frame: CGRect
    public let ready: Bool
    public init(reference: ApplicationExecutionRef, frame: CGRect, ready: Bool = true) {
        self.reference = reference; self.frame = frame; self.ready = ready
    }
}

public struct NativeReportExecutionInputKey: PreferenceKey {
    public static let defaultValue: NativeReportExecutionInput? = nil
    public static func reduce(value: inout NativeReportExecutionInput?, nextValue: () -> NativeReportExecutionInput?) {
        if let next = nextValue() { value = next }
    }
}

/// A document observation, scoped to the current HTML read/retry and WebKit view.
public struct NativeApplicationHTMLReadiness: Equatable, Sendable {
    public let source: ApplicationHTMLSource
    public let thread: ApplicationThreadRef
    public let generation: UUID
    public let ready: Bool

    public init(source: ApplicationHTMLSource, thread: ApplicationThreadRef, generation: UUID, ready: Bool) {
        self.source = source; self.thread = thread; self.generation = generation; self.ready = ready
    }
}

public struct NativeApplicationHTMLReadinessKey: PreferenceKey {
    public static let defaultValue: NativeApplicationHTMLReadiness? = nil
    public static func reduce(value: inout NativeApplicationHTMLReadiness?, nextValue: () -> NativeApplicationHTMLReadiness?) {
        if let next = nextValue() { value = next }
    }
}

public extension EnvironmentValues {
    @Entry var nativeReportSidecards: NativeReportSidecardPresentation? = nil
    @Entry var nativeReportReaderVisit: NativeReportSidecardPresentation.ReaderVisit? = nil
}

/// Report and its linked Browser share one selection. The admission task never
/// captures a card: the latest user choice (including closing) wins at completion.
@MainActor @Observable
public final class NativeReportSidecardPresentation {
    public struct ReaderVisit: Equatable, Sendable {
        public let id: UUID
        public let position: HarnessReadingTarget.Position
    }

    struct SendTitle {
        let text: String?
        let emoji: String
    }
    public struct Connection {
        let request: UUID
        let selection: UUID
        public let source: ApplicationExecutionRef
        let harness: String
        let title: SendTitle
        public fileprivate(set) var destination: ApplicationExecutionRef?
    }
    public private(set) var connection: Connection?
    // The submitted page and its accepted reader share one native scroll seat.
    // The previous execution still owns its draft until the new input is admitted.
    public private(set) var pageVisit = UUID()
    public private(set) var edgeDirection: NativeReportExecutionDirection?
    public var composerExecution: ApplicationExecutionRef? {
        // Reserve the selected column while its new reader is preparing.
        // A settled reader owns its exact input, including an unavailable run.
        connection?.source ?? (executionReady ? inputExecution : selectedExecution)
    }

    public func beginConnection(request: UUID, from source: ApplicationExecutionRef, harness: String, text: String) {
        guard inputExecution == source, inputReady, executionReady, active == .relatedExecutions,
              !retainingForReturn, connection == nil else { return }
        connection = Connection(request: request, selection: selectionID, source: source,
            harness: harness, title: sendTitle(text))
        pageVisit = request
    }

    public func endConnection(request: UUID) {
        guard let connection, connection.request == request, connection.destination == nil else { return }
        // A rejected historical follow-up returns to the exact run that owned the draft.
        self.connection = nil
        selectedExecution = connection.source
        executionVisit = UUID(); pageVisit = executionVisit
        continuedExecution = false; edgeDirection = nil
    }

    public enum Card { case relatedExecutions, browser }
    public private(set) var active: Card?
    public private(set) var pending: Card? = .relatedExecutions
    public private(set) var admitted = false
    public private(set) var selectionID = UUID()
    public private(set) var selectedExecution: ApplicationExecutionRef?
    // The entry stays mounted as the TOC changes the execution that owns input.
    public private(set) var inputExecution: ApplicationExecutionRef?
    public private(set) var inputReady = false
    public private(set) var displayedExecutionID: JSONText?
    public private(set) var entryPosition: HarnessReadingTarget.Position = .start
    public private(set) var executionVisit = UUID()
    public var readerVisit: ReaderVisit { ReaderVisit(id: executionVisit, position: entryPosition) }
    public private(set) var continuedExecution = false
    public private(set) var executionReady = false
    private(set) var sendTitles: [ApplicationExecutionRef: SendTitle] = [:]
    @ObservationIgnored private var document: NativeApplicationHTMLReadiness?
    @ObservationIgnored private var layoutReady = false
    @ObservationIgnored private var suppressed = false
    @ObservationIgnored public private(set) var retainingForReturn = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var admission: Task<Void, Never>?

    public init() {}

    public func selectExecution(_ reference: ApplicationExecutionRef?, position: HarnessReadingTarget.Position = .start,
                                edgeDirection: NativeReportExecutionDirection? = nil) {
        guard !retainingForReturn else { return }
        connection = nil
        selectionID = UUID(); executionVisit = UUID(); pageVisit = executionVisit
        selectedExecution = reference; inputExecution = nil; inputReady = false; displayedExecutionID = nil; entryPosition = position
        self.edgeDirection = edgeDirection
        continuedExecution = false; executionReady = false
    }

    public func updateInput(_ reference: ApplicationExecutionRef?, ready: Bool, displayedExecutionID: JSONText? = nil, visit: UUID) {
        guard executionVisit == visit, !retainingForReturn else { return }
        if let connection {
            guard let destination = connection.destination, reference == destination else { return }
        }
        self.displayedExecutionID = displayedExecutionID
        if inputReady != ready { inputReady = ready }
        if inputExecution != reference {
            inputExecution = reference
            selectionID = UUID()
        }
        releaseComposerWhenReady()
    }

    public func continueExecution(_ reference: ApplicationExecutionRef, from source: ApplicationExecutionRef, selection: UUID, text: String, request: UUID? = nil) {
        guard !retainingForReturn, !suppressed, active == .relatedExecutions,
              selectionID == selection, inputExecution == source else { return }
        if var connection, connection.request == request, connection.selection == selection, reference != source {
            connection.destination = reference
            self.connection = connection
            sendTitles[reference] = connection.title
            executionVisit = UUID(); selectionID = UUID()
            selectedExecution = reference; inputExecution = nil; inputReady = false
            displayedExecutionID = nil; entryPosition = .start
        } else {
            sendTitles[reference] = sendTitle(text, emoji: sendTitles[reference]?.emoji)
            guard reference != source else { return }
            selectExecution(reference)
        }
        continuedExecution = true; executionReady = false
    }

    private func sendTitle(_ text: String, emoji: String? = nil) -> SendTitle {
        let title = NativeComposerSubmissionPolicy.trimmedText(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return SendTitle(text: title.isEmpty ? nil : title, emoji: emoji
            ?? ["🌿", "🪐", "🧩", "🎨", "🦊", "🌊", "🍋", "🪁", "💡", "🌻", "🐳", "🏕️"].randomElement()!)
    }

    public func admitExecution(visit: UUID) {
        guard executionVisit == visit, selectedExecution != nil else { return }
        executionReady = true
        releaseComposerWhenReady()
    }

    private func releaseComposerWhenReady() {
        if let destination = connection?.destination, executionReady, inputReady, inputExecution == destination {
            connection = nil
        }
    }

    public func updateDocument(_ next: NativeApplicationHTMLReadiness?) {
        guard !retainingForReturn, document != next else { return }
        let previous = document
        document = next
        // A successful in-place refresh keeps the current card and its input owner.
        if admitted, let next, next.ready, next.thread == previous?.thread,
           next.generation == previous?.generation { return }
        invalidateAdmission()
        admitWhenReady()
    }

    public func updateLayout(ready: Bool, suppressed: Bool, retainingForReturn: Bool = false) {
        if retainingForReturn {
            // Close preparation must revoke admission/input without folding the
            // visible selection. Unmounting the completed visit calls cancel().
            connection = nil
            self.retainingForReturn = true
            generation = UUID(); admission?.cancel(); admission = nil
            return
        }
        let wasReturning = self.retainingForReturn
        self.retainingForReturn = false
        guard wasReturning || layoutReady != ready || self.suppressed != suppressed else { return }
        layoutReady = ready; self.suppressed = suppressed
        if suppressed { active = nil; pending = nil }
        if !ready || suppressed { invalidateAdmission() }
        admitWhenReady()
    }

    public func toggle(_ card: Card) {
        guard !suppressed, !retainingForReturn else { return }
        if active == card || pending == card { close(); return }
        open(card)
    }

    public func open(_ card: Card) {
        guard !suppressed, !retainingForReturn else { return }
        if active == card || pending == card { return }
        selectionID = UUID()
        connection = nil
        if admitted { pending = nil; active = card }
        else { active = nil; pending = card }
    }

    public func close() {
        guard !retainingForReturn else { return }
        connection = nil
        selectionID = UUID(); active = nil; pending = nil
    }

    public func cancel() {
        retainingForReturn = false
        sendTitles.removeAll()
        selectExecution(nil)
        close(); invalidateAdmission(); document = nil; layoutReady = false
    }

    private func invalidateAdmission() {
        connection = nil
        generation = UUID(); admission?.cancel(); admission = nil; admitted = false
        selectionID = UUID()
        pending = active ?? pending; active = nil
    }

    private func admitWhenReady() {
        guard document?.ready == true, layoutReady, !suppressed, !admitted, admission == nil else { return }
        let token = generation
        admission = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) }
            catch { return }
            guard let self, !Task.isCancelled, generation == token,
                  document?.ready == true, layoutReady, !suppressed else { return }
            admitted = true; admission = nil
            selectionID = UUID()
            active = pending; pending = nil
        }
    }
}
