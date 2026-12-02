import AppKit
import ChiefPluginAPI
@testable import ChiefUI

extension ReportFollowup {
    static func recordSwitches(window: NSWindow, host: NativeWorkspacePresentation, report: ApplicationThreadRef,
                               previous: ApplicationExecutionRef, current: ApplicationExecutionRef,
                               neighbor: ApplicationExecutionRef) async throws {
        host.open(report)
        let cards = host.reportSidecards
        func waitForInput(_ target: ApplicationExecutionRef) async throws {
            try await wait("Missing related execution \(target.executionID)") {
                host.selected == report && cards.selectedExecution == target && host.dockExecution == target
                    && host.dockInputAvailable && host.scene.inputOpen && host.scene.capsuleFrame.midX > window.frame.width / 2
            }
        }
        try await wait("Missing related list") { cards.active == .relatedExecutions }
        cards.selectExecution(current)
        try await waitForInput(current)
        try await Task.sleep(for: .milliseconds(700))
        guard let content = window.contentView, let field = editor(in: content), window.makeFirstResponder(field) else {
            throw PluginContractError("Missing native Report editor")
        }
        let draft = "Draft for the current run"
        field.insertText(draft, replacementRange: field.selectedRange())
        try await wait("Draft did not reach the current run") { host.dockDraft.text == draft }

        let movie = try await DockMovieCapture(window: window, folder: "report-switch", continuousSamples: true)
        let start = ContinuousClock.now
        var visits = [[String: String]]()
        let point = CGPoint(x: host.scene.capsuleFrame.midX, y: content.bounds.midY)
        for (direction, target) in [(1, previous), (-1, current), (-1, neighbor), (1, current)] {
            // Both fixture replies fit in the reading viewport. Start a fresh
            // contact at rest, arm the production edge preview, then release.
            try await Task.sleep(for: .milliseconds(500))
            try await postWheel(in: window, at: point, dy: 0, phase: .began)
            try await postWheel(in: window, at: point, dy: 160 * direction, phase: .changed)
            try await postWheel(in: window, at: point, dy: 0, phase: .ended)
            try await waitForInput(target)
            let expected = target == current ? draft : ""
            try await wait("The selected execution did not display its own draft") {
                host.dockDraft.text == expected && editor(in: content)?.string == expected
            }
            visits.append(["thread": target.thread.threadID.string, "execution": target.executionID.string,
                           "elapsed": String(describing: start.duration(to: .now))])
        }
        try await Task.sleep(for: .milliseconds(500))
        try await movie.finish()
        try JSONSerialization.data(withJSONObject: visits, options: [.prettyPrinted, .sortedKeys])
            .write(to: movie.directory.appendingPathComponent("visits.json"))
    }
}
