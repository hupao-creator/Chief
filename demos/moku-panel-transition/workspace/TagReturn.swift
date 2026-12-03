import AppKit
import ChiefPluginAPI
@testable import ChiefUI

extension ReportFollowup {
    static func recordTagReturn(window: NSWindow, host: NativeWorkspacePresentation,
                                report: ApplicationThreadRef, scenario: String) async throws {
        let controls = host.overview.chromeInteractions
        func filtersAvailable() -> Bool {
            !controls.mountedIDs(in: .semantic).isEmpty && Set(controls.mountedIDs(in: .status)) == ["running", "unread", "all", "completed"]
        }
        try await wait("Tagged Overview did not mount") {
            filtersAvailable() && host.canvas.visibleFrame(for: report.threadID.string) != nil
        }
        try await Task.sleep(for: .milliseconds(700))
        guard let root = window.contentView, let card = host.canvas.visibleFrame(for: report.threadID.string) else {
            throw PluginContractError("Missing Report card or workspace content view")
        }
        func statusFrame(in node: NSObject) -> CGRect? {
            func attribute(_ key: String) -> Any? {
                node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
            }
            if attribute("accessibilityIdentifier") as? String == "overview-status-all",
               attribute("accessibilityRole") as? String == NSAccessibility.Role.button.rawValue,
               let rect = attribute("accessibilityFrame") as? NSValue {
                return window.convertFromScreen(rect.rectValue)
            }
            let children = attribute("accessibilityChildren") as? [NSObject] ?? []
            return children.lazy.compactMap { statusFrame(in: $0) }.first
        }
        // The scroll view omits off-display children from its AX list in this
        // nonactivating window. The mounted top tag still has its real pointer view.
        func topTag(in view: NSView) -> CGRect? {
            if view is OverviewTagPointerPress.PressView, !view.isHiddenOrHasHiddenAncestor {
                let frame = view.convert(view.bounds.intersection(view.visibleRect), to: nil)
                if !frame.isEmpty, frame.midY > root.bounds.maxY - 100 { return frame }
            }
            return view.subviews.lazy.compactMap { topTag(in: $0) }.first
        }
        guard let top = topTag(in: root), let frame = statusFrame(in: window) ?? statusFrame(in: root) else {
            throw PluginContractError("Missing top tag pointer view or accessible All statuses button")
        }
        // Start at the window root, as AppKit does for real pointer delivery.
        // This exercises both full-viewport chrome carriers and their blank space.
        func hit(_ point: CGPoint) -> NSView? {
            root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        }
        func chrome(at point: CGPoint) -> OverviewChromeTravelSurface? {
            var view = hit(point)
            while let current = view {
                if let chrome = current as? OverviewChromeTravelSurface { return chrome }
                view = current.superview
            }
            return nil
        }
        let headerPoint = CGPoint(x: top.midX, y: top.midY)
        let railPoint = CGPoint(x: frame.minX + frame.height / 2, y: frame.midY)
        let cardPoint = CGPoint(x: card.midX, y: root.bounds.height - card.midY)
        func controlsOwnInput() -> Bool {
            guard let header = chrome(at: headerPoint), let rail = chrome(at: railPoint) else { return false }
            return header !== rail && hit(cardPoint) != nil && chrome(at: cardPoint) == nil
        }
        guard controlsOwnInput() else {
            let hits = [headerPoint, railPoint, cardPoint].map { point in
                "\(point): \(String(describing: hit(point))) chrome=\(String(describing: chrome(at: point)))"
            }
            throw PluginContractError("Unexpected native hit ownership at rest: \(hits)")
        }
        let movie = try await DockMovieCapture(window: window, folder: scenario)
        let start = CACurrentMediaTime()
        var events = [[String: Any]]()
        func record(_ action: String) {
            events.append(["action": action, "seconds": CACurrentMediaTime() - start])
        }
        func close() throws {
            record("close")
            try pressReadingPanelClose(in: window, identifier: "report-reading-panel-frame")
        }
        for reverse in [false, true] {
            try await Task.sleep(for: .milliseconds(500))
            record("open")
            host.open(report)
            try await wait("Report list did not open") { host.reportSidecards.active == .relatedExecutions }
            try await Task.sleep(for: .milliseconds(450))
            try close()
            try await wait("Missing return travel") { host.messageMotion.parentTravel?.returning == true }
            if reverse {
                try await Task.sleep(for: .milliseconds(220))
                guard host.messageMotion.parentTravel?.returning == true, !controls.hasButtons,
                      chrome(at: headerPoint) == nil, chrome(at: railPoint) == nil else {
                    throw PluginContractError("The moving filters accepted a pointer hit during the interrupted return")
                }
                record("reopen")
                host.open(report)
                try await Task.sleep(for: .milliseconds(60))
                guard let retreat = host.messageMotion.parentTravel, !retreat.returning else {
                    throw PluginContractError("The filter retreat ended before the repeated Open")
                }
                events[events.count - 1]["repeatSeconds"] = CACurrentMediaTime() - start
                host.open(report)
                guard host.messageMotion.parentTravel == retreat else {
                    throw PluginContractError("A repeated Open interrupted or restarted the filter retreat")
                }
                try await Task.sleep(for: .milliseconds(640))
                guard host.selected == report, !host.messageMotion.active,
                      host.messageMotion.parentTravel == nil, !controls.hasButtons else {
                    throw PluginContractError("Interrupted Close released the reader or its input")
                }
                try close()
            }
            try await wait("Overview filters did not regain input") {
                host.selected == nil && filtersAvailable() && controlsOwnInput()
            }
            record("overview")
        }
        try await Task.sleep(for: .milliseconds(650))
        try await movie.finish()
        try JSONSerialization.data(withJSONObject: events, options: [.prettyPrinted, .sortedKeys])
            .write(to: movie.directory.appendingPathComponent("events.json"))
        let geometry = ["statusCenterY": window.frame.height - frame.midY]
        try JSONSerialization.data(withJSONObject: geometry)
            .write(to: movie.directory.appendingPathComponent("filter-geometry.json"))
    }
}
