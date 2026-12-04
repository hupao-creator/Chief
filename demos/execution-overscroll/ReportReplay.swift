import AppKit
@testable import ChiefApplications
import ChiefCore
import ChiefPluginAPI
@testable import ChiefPluginUI
import ChiefUI
import SwiftUI

private struct RelatedSource {
    let thread: ApplicationThreadRef
    let citation: ApplicationExecutionRef
    let current: Execution?

    init(_ threadID: JSONText, cited: Execution, current: Execution?) {
        thread = .init(threadID: threadID, typeID: "agent")
        citation = .init(thread: thread, executionID: cited.id)
        self.current = current
    }

    var relation: JSONValue {
        func facts(_ id: JSONText) -> JSONValue {
            .object(["executionId": .string(id), "status": .text("completed"),
                     "startedAt": .integer(1), "finishedAt": .integer(2)])
        }
        return .object(["reference": citationJSON,
            "thread": current.map { .object(["title": .text($0.title), "archived": .bool(false),
                "backgroundRunning": .bool(false), "currentExecution": facts($0.id)]) } ?? .null,
            "execution": current == nil ? .null : facts(citation.executionID),
            "bindingCount": .integer(1), "unavailable": current == nil ? .text("thread-missing") : .text("")])
    }

    var citationJSON: JSONValue {
        .object(["thread": thread.json, "executionId": .string(citation.executionID)])
    }
}

private struct RelatedReader: NativeThreadReadingHost {
    let reader: Reader
    let rows: [Execution]
    let requests: ReadingRequests
    var draftStorageDirectory: URL? { nil }
    func readingActions(for thread: HarnessThread, routes: NativeHarnessThreadRoutes) -> HarnessThreadActions {
        fatalError("This fixture only renders the conversation")
    }
    func conversation(input: HarnessThreadInput, presentation: HarnessConversationPresentation,
                      routes: NativeHarnessThreadRoutes, onIndexChange: @escaping (ThreadConversationIndex) -> Void) -> AnyView {
        let thread = input.thread
        if let request = input.readingTarget { requests.received.append(request) }
        let target = input.readingTarget.map {
            ThreadConversationReadingTarget(requestId: $0.requestID, mode: .history,
                executionId: $0.executionID, position: $0.position)
        }
        return AnyView(ThreadConversation(threadId: thread.id, title: thread.title.string, icon: "🧾",
            rows: rows.map { $0.row(reader: reader, rowID: JSONText("turn-" + $0.id.string)) }, readingTarget: target)
            .environment(\.threadAgentDetail, true))
    }
}

@MainActor private final class ReadingRequests {
    var received: [HarnessReadingTarget] = []
}

@MainActor private final class DocumentProbe {
    var mounts = 0
    weak var view: NSView?
}

private struct ReportDocument: NSViewRepresentable {
    let probe: DocumentProbe
    func makeNSView(context: Context) -> NSTextField {
        let view = NSTextField(wrappingLabelWithString: "Super Thread document")
        probe.view = view
        probe.mounts += 1
        return view
    }
    func updateNSView(_ nsView: NSTextField, context: Context) {}
}

@MainActor private func reportProps(sources: [RelatedSource], reader: Reader, probe: DocumentProbe, requests: ReadingRequests)
    throws -> ApplicationThreadProps<NativeReportView> {
    let report = ApplicationThreadRef(threadID: "receipts-report", typeID: "report.document")
    let documentVisit = UUID()
    let capabilities = try ApplicationCapabilityAccess<ApplicationRendererPhase>(scope: .init(pluginID: "report", thread: report),
        requires: [ApplicationCapabilities.isolatedHTML.requirement, ApplicationCapabilities.executionReferencesUI.requirement],
        registrations: [
            .init(ApplicationCapabilities.isolatedHTML, value: ApplicationIsolatedHTML { source, _ in
                ReportDocument(probe: probe).preference(key: NativeApplicationHTMLReadinessKey.self,
                    value: .init(source: source, thread: report, generation: documentVisit, ready: true))
            }),
            .init(ApplicationCapabilities.executionReferencesUI, value: ApplicationExecutionReferencesUI(read: { refs in
                try refs.compactMap { ref in
                    guard let source = sources.first(where: { $0.thread == ref.thread }),
                          let run = Execution.history.first(where: { $0.id == ref.executionID }) else { return nil }
                    let preview = try source.current.map { _ in
                        try HarnessExecutionPreview(startedAt: run.time, finishedAt: run.time + 42_000,
                            running: false, excerpt: JSONText(run.reply))
                    }
                    return .init(reference: ref, title: JSONText(run.title), emoji: "🧾", missing: source.current == nil,
                                 running: false, harness: nil, preview: preview)
                }
            }, subscribe: { _, _ in {} }, logo: { _, _ in AnyView(EmptyView()) }, execution: { ref in
                guard let source = sources.first(where: { $0.thread == ref.thread }), let current = source.current else {
                    throw ReplayError(description: "Opened an unavailable related source")
                }
                let cited = Execution.history.first { $0.id == source.citation.executionID }
                let rows = (cited?.id == current.id ? [] : [cited].compactMap { $0 }) + [current]
                let thread = try HarnessThread(id: source.thread.threadID, harnessID: "codex", revision: 1,
                    sessionState: .object([:]), observation: .init(),
                    cwd: "/fixture", settings: .object([:]), createdAt: 1, updatedAt: 2, title: JSONText(current.title), tags: [])
                return AnyView(NativeReferencedExecutionReader(host: RelatedReader(reader: reader, rows: rows, requests: requests),
                    thread: thread, reference: ref))
            }))
        ])
    let view = try NativeReportView(json: .object(["emoji": .text("🧾"), "shortDescription": .text("Report"),
        "previewText": .text("Report"), "readingSeconds": .integer(1), "contentRevision": .text("1"),
        "relatedExecutions": .array(sources.map(\.citationJSON))]))
    let response: JSONValue = .object(["reportId": .string(report.threadID), "revision": .integer(1),
                                       "items": .array(sources.map(\.relation))])
    return .init(entry: .init(ref: report, revision: 1, createdAt: 1, updatedAt: 1, title: "Report", archived: false,
        tags: .init(tags: [], semanticTags: [], directoryTags: [], tagEmojis: [:]), presentations: [], view: view),
        context: .init(theme: .light, locale: "en-US", lifetime: PluginLifetime(),
            domain: .init(pluginID: "report", invoke: { _, _, _, _, _ in response }),
            capabilities: capabilities, openThread: { _, _ in }, openExecution: { _ in }))
}

@MainActor func replayRelatedExecutions(in window: ReaderWindow, singleSource: Bool = false) async {
    let evidence = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("evidence")
    let reader = window.reader
    let cards = NativeReportSidecardPresentation()
    let probe = DocumentProbe()
    let requests = ReadingRequests()
    let runs = Execution.history
    let firstSource = RelatedSource("export", cited: runs[0], current: runs[3])
    let sources = singleSource ? [firstSource] : [
        firstSource,
        RelatedSource("deleted", cited: runs[2], current: nil),
        RelatedSource("review", cited: runs[4], current: runs[4]),
        RelatedSource("reconcile", cited: runs[1], current: runs[1]),
    ]
    var observations: [[String: Any]] = []
    var mountedInput: NativeReportExecutionInput?
    func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw ReplayError(description: message) }
    }
    func waitFor(_ condition: () -> Bool, _ message: String) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() {
            try require(ContinuousClock.now < deadline, message)
            try await Task.sleep(for: .milliseconds(25))
        }
    }
    func viewport(_ index: Int) -> NSScrollView? {
        reader.markers.allObjects.first {
            $0.active && $0.id == runs[index].id && $0.window === window
        }?.enclosingScrollView
    }
    func arrival(_ source: Int, _ run: Int) async throws -> NSScrollView {
        let expected = ApplicationExecutionRef(thread: sources[source].thread, executionID: runs[run].id)
        try await waitFor({ cards.selectedExecution == expected && cards.inputExecution == expected
            && cards.executionReady && cards.inputReady && viewport(run) != nil
            && mountedInput?.reference == expected && mountedInput?.ready == true },
            "Expected mounted \(expected.thread.threadID)/\(expected.executionID), got \(String(describing: cards.selectedExecution))")
        guard let scroll = viewport(run) else { throw ReplayError(description: "Missing timeline") }
        let clip = scroll.contentView
        let edges = Reader.limits(of: clip)
        try require(abs(clip.bounds.minY - edges.lowerBound) < 2,
                    "Expected the destination heading for \(expected.executionID), offset \(clip.bounds.minY), top \(edges.lowerBound)")
        try require(probe.mounts == 1 && probe.view?.window === window, "Report document remounted or detached")
        observations.append(["scenario": "heading and retained report", "thread": expected.thread.threadID.string,
                             "execution": expected.executionID.string, "offset": clip.bounds.minY,
                             "top": edges.lowerBound, "bottom": edges.upperBound])
        return scroll
    }
    func click(x: CGFloat, fromTop: CGFloat) async throws {
        let point = CGPoint(x: x, y: window.contentLayoutRect.maxY - fromTop)
        for phase in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: phase, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: phase == .leftMouseDown ? 1 : 0) else {
                throw ReplayError(description: "Missing click")
            }
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(35))
        }
    }
    func mountedFrame(_ measure: (NSView) -> CGRect?) -> CGRect? {
        func search(_ view: NSView) -> CGRect? {
            if let frame = measure(view) { return frame }
            for child in view.subviews {
                if let frame = search(child) { return frame }
            }
            return nil
        }
        return window.contentView.flatMap(search)
    }
    func clickCard(_ source: RelatedSource) async throws {
        // Use the mounted card's number-target frame only to aim the mouse.
        let frame = mountedFrame { view in
            guard let region = view as? NativeVimRegion, region.key?.id == AnyHashable(source.citation),
                  region.available() else { return nil }
            return region.visibleFrame(in: window)
        }
        guard let frame else { throw ReplayError(description: "Missing related card: \(source.thread.threadID)") }
        try await click(x: frame.midX, fromTop: window.contentLayoutRect.maxY - frame.midY)
    }
    func backToList() async throws {
        let leftEdge = (window.contentLayoutRect.width + 16) / 2
        // Reader readiness can precede the end of its horizontal expansion.
        try await waitFor({
            let frame = mountedFrame { view in
                guard view.identifier?.rawValue == "report-executions-sidecard-frame" else { return nil }
                return (view as? NativeReadingPresentedFrame)?.presentedFrame(in: nil)
            }
            return frame.map { abs($0.minX - leftEdge) < 1 } == true
        }, "Selected reader did not reach the Back button's pointer position")
        try await click(x: leftEdge + 30, fromTop: 30)
        try await waitFor({ cards.selectedExecution == nil && cards.active == .relatedExecutions },
                          "Back did not return to related executions")
        try require(probe.mounts == 1 && probe.view?.window === window, "Back replaced the Report document")
        try await Task.sleep(for: .milliseconds(550))
    }
    func wheel(_ delta: Int, _ phase: NSEvent.Phase, momentum: Int64 = 0, left: Bool = false) async throws {
        let rect = window.contentLayoutRect
        let point = CGPoint(x: rect.width * (left ? 0.25 : 0.75), y: rect.midY)
        try await postWheel(in: window, at: point, dy: delta, phase: phase, momentum: momentum)
    }
    func arm(_ delta: Int, target: Int, from source: Int) async throws {
        guard let scroll = viewport(source) else { throw ReplayError(description: "Missing source viewport") }
        try await waitForRest(scroll.contentView, top: delta > 0)
        try await wheel(0, .began)
        try await wheel(60 * delta, .changed)
        try require(reader.pull?.index == target && reader.pull?.distance == 60 && reader.pull?.armed == false,
                    "Expected neighbor \(target) at 60 points, got \(String(describing: reader.pull))")
        try await wheel(83 * delta, .changed)
        try require(reader.pull?.distance == 143 && reader.pull?.armed == false,
                    "Expected an unarmed preview at 143 points, got \(String(describing: reader.pull))")
        try await wheel(delta, .changed)
        try require(reader.pull?.armed == true && cards.selectedExecution?.executionID == runs[source].id,
                    "Expected armed neighbor before release, got \(String(describing: reader.pull)) from \(String(describing: cards.selectedExecution))")
        observations.append(["scenario": "armed at 144", "source": runs[source].id.string, "target": runs[target].id.string])
    }
    func turnWithinThread(from source: Int, to target: Int, capture: String? = nil) async throws -> NSScrollView {
        let sourceID = runs[source].id
        guard let original = requests.received.last(where: { $0.executionID == sourceID }) else {
            throw ReplayError(description: "Missing outgoing reading request for \(sourceID)")
        }
        let start = requests.received.count
        try await wheel(0, .ended)
        if let capture {
            try await captureWindow(window, to: evidence.appendingPathComponent(capture + ".png"))
        }
        let scroll = try await arrival(0, target)
        let sourceRequests = requests.received.dropFirst(start).filter { $0.executionID == sourceID }
        try require(sourceRequests.allSatisfy { $0 == original },
                    "Outgoing execution \(sourceID) received a new reading request during the turn: \(sourceRequests)")
        observations.append(["scenario": "outgoing reading request retained during history turn",
                             "source": sourceID.string, "target": runs[target].id.string])
        return scroll
    }

    do {
        let props = try reportProps(sources: sources, reader: reader, probe: probe, requests: requests)
        window.setContentSize(CGSize(width: 1180, height: 650))
        window.contentView = NSHostingView(rootView: NativeReportDetail(props: props)
            .onPreferenceChange(NativeReportExecutionInputKey.self) { mountedInput = $0 }
            .environment(\.nativeReportSidecards, cards)
            .environment(\.nativeVimNavigation, NativeVimNavigation())
            .environment(\.nativeReadingInteractions, reader.controls)
            .environment(\.nativeReadingInteractionVisit, reader.visit)
            .environment(\.scenePhase, .active))
        try await waitFor({ cards.active == .relatedExecutions }, "Related list did not mount")
        try await Task.sleep(for: .milliseconds(550))
        try await clickCard(sources[0])
        let long = try await arrival(0, 3)
        try require(Reader.limits(of: long.contentView).upperBound > 100, "Expected a scrollable source")

        try await wheel(0, .began, left: true)
        try await wheel(-160, .changed, left: true)
        try require(reader.pull == nil, "A gesture outside the right reader offered a neighbor")
        try await wheel(0, .ended, left: true)
        for top in [false, true] {
            try await checkEdgeDwell(in: window, scroll: long, top: top)
            observations.append(["scenario": "\(top ? "top" : "bottom") dwell rejects arrival, inertia and an early fresh contact"])
            if !top && !singleSource {
                guard let row = reader.markers.allObjects.first(where: {
                    $0.id == runs[3].id && $0.enclosingScrollView === long
                }) else { throw ReplayError(description: "Missing final row layout") }
                let clip = long.contentView
                let gap = row.convert(row.bounds, to: nil).minY - clip.convert(clip.bounds, to: nil).minY
                observations.append(["scenario": "related execution bottom clearance", "gapPt": gap,
                                     "offset": clip.bounds.minY, "bottom": Reader.limits(of: clip).upperBound])
                try await captureWindow(window, to: evidence.appendingPathComponent("report-bottom.png"))
                try require(abs(gap - 34) <= 1, "Expected 34pt after the final execution row, measured \(gap)pt")
            }
        }
        try await armRapidPull(in: window, scroll: long, top: true, target: 0)
        observations.append(["scenario": "rapid outward pull at the top opens the previous run in this Thread"])
        let first = try await turnWithinThread(from: 3, to: 0, capture: singleSource ? "history-previous" : nil)
        try await waitForRest(first.contentView, top: true)
        try await wheel(0, .began)
        try await wheel(160, .changed)
        try require(reader.pull == nil, "First openable source offered a previous execution")
        try await wheel(0, .ended)

        let firstClip = first.contentView
        firstClip.scroll(to: CGPoint(x: 0, y: Reader.limits(of: firstClip).upperBound))
        try await arm(-1, target: 3, from: 0)
        let clip = try await turnWithinThread(from: 0, to: 3, capture: singleSource ? "history-next" : nil).contentView
        observations.append(["scenario": "both edges follow the linked Thread’s execution history"])
        if singleSource {
            try await arm(1, target: 0, from: 3)
            let earlier = try await turnWithinThread(from: 3, to: 0).contentView
            earlier.scroll(to: CGPoint(x: 0, y: Reader.limits(of: earlier).upperBound))
            try await arm(-1, target: 3, from: 0)
            let latest = try await turnWithinThread(from: 0, to: 3).contentView
            latest.scroll(to: CGPoint(x: 0, y: Reader.limits(of: latest).upperBound))
            try await waitForRest(latest, top: false)
            try await wheel(0, .began)
            try await wheel(-160, .changed)
            try require(reader.pull == nil, "Single linked Thread offered a newer run beyond its latest")
            try await wheel(0, .ended)
            try JSONSerialization.data(withJSONObject: observations, options: [.prettyPrinted, .sortedKeys])
                .write(to: evidence.appendingPathComponent("single-source-replay.json"))
            return
        }
        let bottom = Reader.limits(of: clip).upperBound
        try await wheel(0, .began)
        for _ in 0..<80 {
            let remaining = bottom - clip.bounds.minY
            if remaining < 1 { break }
            try await wheel(-Int(min(45, max(1, remaining.rounded()))), .changed)
        }
        try require(abs(bottom - clip.bounds.minY) < 1 && reader.pull == nil, "Ordinary scroll must reach the bottom before preview")
        try await wheel(0, .ended)
        guard let scroll = viewport(3) else { throw ReplayError(description: "Missing linked Thread timeline") }
        try await armRapidPull(in: window, scroll: scroll, top: false, target: 4)
        observations.append(["scenario": "rapid outward pull at the bottom opens the next available linked Thread"])
        try await wheel(0, .ended)
        let short = try await arrival(2, 4)
        let shortRange = Reader.limits(of: short.contentView)
        try require(shortRange.upperBound - shortRange.lowerBound < 1, "Expected a short execution")

        try await wheel(0, .began)
        try await wheel(144, .changed)
        try require(reader.pull == nil, "The newly opened short page inherited top dwell")
        try await wheel(0, .cancelled)
        try await waitFor({ abs(short.contentView.bounds.minY - shortRange.lowerBound) < 0.5 },
                          "Early short-page pull did not settle")

        try await arm(1, target: 3, from: 4)
        try await captureWindow(window, to: evidence.appendingPathComponent("report-previous.png"))
        try await wheel(-33, .changed)
        try require(reader.pull?.armed == false, "Related pull did not disarm on reversal")
        try await wheel(0, .ended)
        try await waitFor({ reader.pull == nil && abs(short.contentView.bounds.minY - shortRange.lowerBound) < 0.5 },
                          "Reversed short page did not settle")
        _ = try await arrival(2, 4)
        try await arm(1, target: 3, from: 4)
        try await wheel(0, .ended)
        _ = try await arrival(0, 3)
        observations.append(["scenario": "short page to previous, skipping a deleted source"])

        // The previous landing remounted this timeline. Move the live clip to
        // the bottom for the second short-page visit.
        guard let current = viewport(3) else { throw ReplayError(description: "Missing previous timeline") }
        current.contentView.scroll(to: CGPoint(x: 0, y: Reader.limits(of: current.contentView).upperBound))
        try await arm(-1, target: 4, from: 3)
        try await wheel(0, .ended)
        let shortAgain = try await arrival(2, 4)
        try await wheel(0, .began)
        try await wheel(-144, .changed)
        try require(reader.pull == nil, "The reopened short page inherited bottom dwell")
        try await wheel(0, .cancelled)
        try await arm(-1, target: 1, from: 4)
        try await wheel(0, .cancelled)
        try await waitFor({ reader.pull == nil && abs(shortAgain.contentView.bounds.minY - shortRange.lowerBound) < 0.5 },
                          "System-cancelled short page did not settle")
        _ = try await arrival(2, 4)
        try await arm(-1, target: 1, from: 4)
        try await wheel(0, .ended, momentum: 1)
        try await wheel(-80, [], momentum: 2)
        _ = try await arrival(3, 1)
        try await wheel(-80, [], momentum: 2)
        try await wheel(0, [], momentum: 3)
        let last = try await arrival(3, 1)
        last.contentView.scroll(to: CGPoint(x: 0, y: Reader.limits(of: last.contentView).upperBound))
        try await waitForRest(last.contentView, top: false)
        try await wheel(0, .began)
        try await wheel(-160, .changed)
        try require(reader.pull == nil, "Last openable source offered a next execution")
        try await wheel(0, .ended)
        try require(cards.selectedExecution?.thread == sources[3].thread, "Endpoint changed selection")
        observations.append(["scenario": "short page to next, momentum isolation and endpoint"])

        try await backToList()
        try await clickCard(sources[2])
        _ = try await arrival(2, 4)
        try await backToList()
        try await clickCard(sources[0])
        _ = try await arrival(0, 3)
        try await wheel(150, .changed)
        try require(reader.pull == nil, "A continued gesture previewed a run in the reopened panel")
        try await wheel(0, .ended)
        try await arm(1, target: 0, from: 3)
        try await wheel(0, .cancelled)
        observations.append(["scenario": "Back and mouse selection open each linked Thread with its matching input"])
        try JSONSerialization.data(withJSONObject: observations, options: [.prettyPrinted, .sortedKeys])
            .write(to: evidence.appendingPathComponent("report-replay.json"))
    } catch {
        try? "\(error)\n\(observations)\n".write(to: evidence.appendingPathComponent("report-failure.txt"),
                                                atomically: true, encoding: .utf8)
    }
}
