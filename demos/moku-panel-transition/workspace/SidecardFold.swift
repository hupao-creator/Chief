import AppKit
import ChiefPluginAPI
@testable import ChiefPluginUI
import WebKit
@testable import ChiefUI

extension ReportFollowup {
    static func recordSidecardFold(window: NSWindow, host: NativeWorkspacePresentation,
                                   report: ApplicationThreadRef, source: ApplicationExecutionRef) async throws {
        guard let root = window.contentView else { throw PluginContractError("Missing workspace window") }
        func find(_ node: NSView, matching: (NSView) -> Bool) -> NSView? {
            if matching(node) { return node }
            for child in node.subviews {
                if let found = find(child, matching: matching) { return found }
            }
            return nil
        }
        func aperture(_ identifier: String) -> CGRect? {
            let view = find(root, matching: { $0.identifier?.rawValue == identifier })
            return (view as? NativeReadingPresentedFrame)?.presentedFrame(in: nil)
        }
        let related = "report-executions-sidecard-frame"
        let browser = "report-link-card-frame"
        let cardID = report.threadID.string
        try await wait("Report card never became interactive") {
            host.interactionActions.contains("thread.open") && host.canvas.visibleFrame(for: cardID) != nil
                && host.canvas.allowsActivation(cardID: cardID)
        }
        guard let card = host.canvas.visibleFrame(for: cardID) else { throw PluginContractError("Missing Report card") }
        let center = CGPoint(x: card.midX, y: root.bounds.height - card.midY)
        var hit = root.hitTest(root.superview?.convert(center, from: nil) ?? center)
        var responderViews = [String]()
        while let view = hit {
            responderViews.append(String(describing: type(of: view)))
            hit = view.superview
        }
        // A projected card can intersect the viewport with its center outside it.
        // The normal semantic action resolves this Report in the current Overview.
        try host.performInteraction(.openThread(report))
        try await wait("The Overview Report action did not open its selected card") { host.selected == report }
        let cards = host.reportSidecards
        try await wait("Related executions never admitted") { cards.active == .relatedExecutions }
        try await Task.sleep(for: .milliseconds(500))
        guard let full = aperture(related), full.width > 42,
              let document = find(root, matching: { ($0 as? WKWebView)?.url?.scheme == "chief-html" }) as? WKWebView
        else { throw PluginContractError("Missing admitted Report or related list") }

        let referenceDocumentWidth = document.bounds.width
        let movie = try await DockMovieCapture(window: window, folder: "sidecard-fold")
        let entry: [String: Any] = ["action": "thread.open", "cardID": cardID, "projectedFrame": NSStringFromRect(card),
            "centerInWindow": NSStringFromPoint(center), "windowBounds": NSStringFromRect(root.bounds),
            "centerHitViewChain": responderViews]
        try JSONSerialization.data(withJSONObject: entry, options: [.prettyPrinted, .sortedKeys])
            .write(to: movie.directory.appendingPathComponent("entry.json"))
        let started = CACurrentMediaTime()
        var events = [[String: Any]]()
        func record(_ name: String) {
            let rect = aperture(related)
            events.append(["action": name, "seconds": CACurrentMediaTime() - started,
                           "documentWidth": document.bounds.width,
                           "relatedWidth": rect?.width ?? -1, "relatedX": rect?.minX ?? -1,
                           "scanY": window.frame.height - (rect?.midY ?? 0),
                           "browserWidth": aperture(browser)?.width ?? -1])
        }
        var failure: Error?
        do {
            record("switch to Browser through Report link")
            _ = try await document.evaluateJavaScript("document.getElementById('fold-source').click(); true")
            try await wait("Report link did not select Browser") { cards.active == .browser }
            let dragged = try await dragMovingDivider(in: window, root: root, document: document,
                startingX: full.minX - 8, browserMarker: { find(root, matching: { $0.identifier?.rawValue == browser }) })
            events.append(["action": "drag moving Browser divider", "seconds": CACurrentMediaTime() - started,
                           "pressX": dragged.press, "settledX": dragged.settled, "originalDestinationX": dragged.destination])
            try await wait("Report link did not open Browser") {
                cards.active == .browser && (aperture(browser)?.width ?? 0) >= 320
            }
            try await Task.sleep(for: .milliseconds(500))
            guard let folded = aperture(related), abs(folded.width - 42) <= 1 else {
                throw PluginContractError("Switching to Browser did not fold the related list to its launcher")
            }
            guard document.window === window, document.bounds.width < referenceDocumentWidth - 1 else {
                throw PluginContractError("Switching from references to Browser did not narrow the mounted Report document")
            }
            // The folded marker is the measured, on-screen launcher, including the
            // vertical move that makes room for the newly available Browser button.
            let launcher = CGPoint(x: folded.midX, y: folded.midY)
            record("switch back to related executions")
            clickReplayWindow(window, at: launcher)
            try await wait("Switching cards skipped the related list expansion") {
                guard let width = aperture(related)?.width else { return false }
                return cards.active == .relatedExecutions && width > folded.width + 1 && width < full.width - 1
            }
            record("expand related executions")
            try await wait("The related list did not recover its original aperture") {
                cards.active == .relatedExecutions && abs((aperture(related)?.width ?? 0) - full.width) <= 1
            }
            try await Task.sleep(for: .milliseconds(450))
            record("close related executions")
            clickReplayWindow(window, at: launcher)
            try await wait("Sidecard did not start folding") {
                guard let width = aperture(related)?.width else { return false }
                return width < full.width - 3 && width > folded.width + 3
            }
            guard let beforeHold = aperture(related)?.width else { throw PluginContractError("Missing moving sidecard") }
            record("hold main during fold")
            usleep(80_000)
            // AppKit may cache this transaction's presentation tree until the
            // event loop resumes. The recorded WindowServer pixels measure this hold.
            record("reverse fold")
            clickReplayWindow(window, at: launcher)
            try await wait("Reversal skipped the visible expansion") {
                guard let width = aperture(related)?.width else { return false }
                return cards.active == .relatedExecutions && width > beforeHold + 1 && width < full.width - 1
            }
            record("reopened from interrupted fold")
            try await wait("Reversal failed to restore the original aperture") {
                cards.active == .relatedExecutions && abs((aperture(related)?.width ?? 0) - full.width) <= 1
            }
            try await wait("Related executions did not restore the mounted Report document width") {
                document.window === window && abs(document.bounds.width - referenceDocumentWidth) <= 1
            }
            record("select original source")
            cards.selectExecution(source)
            try await wait("Reopened sidecard lost the selected execution or its editor") {
                host.dockExecution == source && host.dockInputAvailable && host.scene.inputOpen && editor(in: root) != nil
            }
            record("close Report with sidecard open")
            try pressReadingPanelClose(in: window, identifier: "report-reading-panel-frame")
            try await wait("Report failed to return to Overview") { host.selected == nil && host.scene.overviewVisible }
            record("Overview restored")
        } catch {
            failure = error
            record("failed: " + String(describing: error))
        }
        try JSONSerialization.data(withJSONObject: events, options: [.prettyPrinted, .sortedKeys])
            .write(to: movie.directory.appendingPathComponent("events.json"))
        do {
            try await movie.finish()
        } catch {
            if let failure {
                throw PluginContractError("\(failure) (recording also failed: \(error))")
            }
            throw error
        }
        if let failure { throw failure }
    }

    private static func dragMovingDivider(in window: NSWindow, root: NSView, document: WKWebView,
                                          startingX: CGFloat, browserMarker: () -> NSView?) async throws
        -> (press: CGFloat, settled: CGFloat, destination: CGFloat) {
        func splitter(in view: NSView) -> NSView? {
            if view.accessibilityRole() == .splitter && view.isAccessibilityElement() { return view }
            for child in view.subviews {
                if let found = splitter(in: child) { return found }
            }
            return nil
        }
        var handle: NSView?
        var strip = CGRect.zero
        var destination = startingX
        try await wait("The Browser divider never exposed its moving hit strip") {
            guard let marker = browserMarker(), let candidate = splitter(in: root) else { return false }
            let end = marker.convert(marker.bounds, to: nil)
            guard end.width >= 320 else { return false }
            destination = end.minX - 8
            strip = window.convertFromScreen(candidate.accessibilityFrame())
            handle = candidate
            let remaining = abs(strip.midX - destination)
            return abs(strip.width - 6) <= 0.5 && remaining > 15 && remaining < abs(startingX - destination) / 4
        }
        guard let handle else { throw PluginContractError("Missing Browser divider") }
        func hit(_ x: CGFloat) -> NSView? {
            let point = CGPoint(x: x, y: strip.midY)
            return root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        }
        func center() -> CGFloat { window.convertFromScreen(handle.accessibilityFrame()).midX }
        // AX and hit testing sample a live edge. Give every input probe its
        // own current reference, including the press after the four root walks.
        let inner = [-2.0, 2.0].map { hit(center() + $0) === handle }
        let outer = [-4.0, 4.0].map { hit(center() + $0) === handle }
        let documentHit = hit(destination)
        guard inner.allSatisfy({ $0 }), !outer.contains(true),
              documentHit === document || documentHit?.isDescendant(of: document) == true else {
            let target = documentHit.map { String(describing: type(of: $0)) } ?? "nil"
            throw PluginContractError("Divider from \(strip.midX) to \(center()) had inner hits \(inner), outer hits \(outer), "
                + "and \(target) at the document point \(destination)")
        }
        func send(_ type: NSEvent.EventType, x: CGFloat) throws {
            guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: strip.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else {
                throw PluginContractError("Could not construct divider drag event")
            }
            window.sendEvent(event)
        }
        let press = center()
        try send(.leftMouseDown, x: press)
        try send(.leftMouseDragged, x: press - 12)
        try send(.leftMouseUp, x: press - 12)
        try await Task.sleep(for: .milliseconds(450))
        let settled = window.convertFromScreen(handle.accessibilityFrame()).midX
        guard abs(settled - (press - 12)) <= 2 else {
            throw PluginContractError("Divider dragged from \(press) to \(settled), expected \(press - 12) (old target \(destination))")
        }
        return (press, settled, destination)
    }

}
