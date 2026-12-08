import AppKit
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

/// Holding a decode lets the replay observe a replacement request before the
/// old worker returns. The bounded wait only protects a failed replay.
private final class RowDecoder: @unchecked Sendable {
    let releaseOld = DispatchSemaphore(value: 0)
    let releaseNewest = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var built: [String] = []
    var builds: [String] { lock.withLock { built } }

    func decode(_ raw: JSONValue) throws -> String {
        guard let value = raw.stringValue else { throw Mismatch("Unexpected row payload") }
        lock.withLock { built.append(value) }
        let gate = value == "held" ? releaseOld : value == "newest" ? releaseNewest : nil
        if let gate, gate.wait(timeout: .now() + 10) == .timedOut { throw Mismatch("Timed out decoding " + value) }
        return value
    }
}

@MainActor @Observable private final class RowVisit {
    let reader: HarnessReadingState<String>
    var input: HarnessThreadInput
    var raw: JSONValue = .text("ready")
    var step = "open"
    @ObservationIgnored var rendered = ""
    @ObservationIgnored var starts: [String] = []
    @ObservationIgnored var finishes: [String] = []
    @ObservationIgnored var cancellations: [String] = []

    init(_ input: HarnessThreadInput, decoder: RowDecoder) {
        self.input = input
        reader = HarnessReadingState(decode: decoder.decode)
    }

    var value: String? { try? reader.snapshot(input: input)?.1.get() }
}

private struct RowTaskSurface: View {
    let visit: RowVisit
    var body: some View {
        let step = visit.step, input = visit.input, raw = visit.raw
        Color.clear.taskForHarnessRow(key: "turn", input: input, raw: raw, presence: .init(), hasLoader: false) {
            visit.starts.append(step)
            await visit.reader.load(input: input, raw: raw)
            visit.finishes.append(step)
            if Task.isCancelled { visit.cancellations.append(step) }
        }
        .onChange(of: step, initial: true) { _, step in visit.rendered = step }
    }
}

@MainActor func replayRowTask() async throws -> [String: Any] {
    func input(manifest: Int, revision: Int, target: HarnessReadingTarget? = nil) throws -> HarnessThreadInput {
        let thread = try HarnessThread(id: "thread", harnessID: "claude", revision: revision,
            sessionState: .object(["manifest": .integer(manifest)]), observation: .init(),
            cwd: "/fixture", settings: .object([:]), createdAt: 1, updatedAt: 1, title: "Row task", tags: [])
        return HarnessThreadInput(thread: thread, readingTarget: target)
    }
    let decoder = RowDecoder()
    let visit = try RowVisit(input(manifest: 0, revision: 1), decoder: decoder)
    let window = NSPanel(contentRect: .init(x: -4000, y: -4000, width: 50, height: 50),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: RowTaskSurface(visit: visit))
    window.orderBack(nil)
    defer {
        decoder.releaseOld.signal()
        decoder.releaseNewest.signal()
        window.orderOut(nil)
        window.contentView = nil
    }
    func wait(_ label: String, _ check: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !check() {
            guard ContinuousClock.now < deadline else {
                throw Mismatch("Row task \(label): starts \(visit.starts), finishes \(visit.finishes), builds \(decoder.builds)")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    try await wait("initial publication") { visit.value == "ready" }
    visit.step = "changed row"
    visit.raw = .text("held")
    try await wait("in-flight decode") { decoder.builds.contains("held") }

    visit.step = "changed manifest"
    visit.input = try input(manifest: 1, revision: 1)
    try await wait("mounted manifest update") { visit.rendered == "changed manifest" }
    visit.step = "replacement row"
    visit.raw = .text("newest")
    try await wait("replacement task") { visit.starts.contains("replacement row") }
    decoder.releaseOld.signal()
    try await wait("cancelled worker returned") { visit.finishes.contains("changed row") && decoder.builds.contains("newest") }
    guard visit.value == "ready" else { throw Mismatch("A superseded row replaced the last published result") }
    decoder.releaseNewest.signal()
    try await wait("replacement publication") { visit.value == "newest" }

    visit.step = "changed revision"
    visit.input = try input(manifest: 1, revision: 2)
    try await wait("catalog revision") { visit.reader.snapshot(input: visit.input)?.0.thread.revision == 2 }
    let target = HarnessReadingTarget(executionID: "turn", requestID: "visit", mode: .current)
    visit.step = "changed target"
    visit.input = try input(manifest: 1, revision: 2, target: target)
    try await wait("reading target") { visit.reader.snapshot(input: visit.input)?.0.readingTarget == target }

    let expected = ["open", "changed row", "replacement row", "changed revision", "changed target"]
    guard visit.starts == expected, visit.cancellations == ["changed row"], decoder.builds == ["ready", "held", "newest"] else {
        throw Mismatch("Row task lifecycle: starts \(visit.starts), cancellations \(visit.cancellations), builds \(decoder.builds)")
    }
    return ["stage": "deferred row task", "taskStarts": visit.starts, "cancelledTasks": visit.cancellations,
            "decoderBuilds": decoder.builds, "retainedWhileLoading": "ready", "published": visit.value ?? ""]
}
