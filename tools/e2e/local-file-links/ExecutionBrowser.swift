import AppKit
@testable import ChiefPluginUI
import ChiefUI
import SwiftUI
import WebKit

extension Replay {
    func checkExecutionBrowser() async throws -> [String] {
        let reader = NativeAgentThreadWorkspace(harnessHost: host, thread: thread, registry: workspace.plugins.sidecards,
            services: .init(send: { _, _ in throw Failure(description: "Unexpected send") },
                stageAttachments: { _ in [] }, discardAttachments: { _ in },
                openExternal: { _ in throw Failure(description: "Web link escaped the Browser") }), onBack: {})
        let root = NSHostingView(rootView: reader.environment(\.scenePhase, .active)
            .environment(\.locale, Locale(identifier: "en")))
        window.setContentSize(CGSize(width: 1324, height: 907))
        window.contentView = root
        try await focusWindow()

        func find(in view: NSView, _ matches: (NSView) -> Bool) -> NSView? {
            if matches(view) { return view }
            for child in view.subviews {
                if let found = find(in: child, matches) { return found }
            }
            return nil
        }
        func marker(_ id: String) -> (NSView & NativeReadingPresentedFrame)? {
            find(in: root) { $0.identifier?.rawValue == id } as? (NSView & NativeReadingPresentedFrame)
        }
        func hit(at point: CGPoint) -> NSView? {
            root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        }
        func click(at point: CGPoint) throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)
                else { throw Failure(description: "Could not post the window click") }
                NSApp.postEvent(event, atStart: false)
            }
        }

        var linkTarget: (point: CGPoint, url: URL)?
        try await wait("Clickable web link in the expanded Execution") {
            guard self.window.isKeyWindow, let execution = marker("sidecard-aperture-conversation-frame"),
                  let fold = execution.superview, let (text, range, url) = self.link("Open preview", from: fold),
                  let layout = text.layoutManager, let container = text.textContainer else { return false }
            let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
                                           in: container)
            let point = text.convert(CGPoint(x: text.textContainerOrigin.x + rect.midX,
                                             y: text.textContainerOrigin.y + rect.midY), to: nil)
            let aperture = execution.presentedFrame(in: nil)
            guard abs(aperture.width - execution.frame.width) < 0.5, aperture.contains(point),
                  hit(at: point) === text else { return false }
            linkTarget = (point, url)
            return true
        }
        guard let linkTarget else { throw Failure(description: "Missing Execution link") }
        try click(at: linkTarget.point)

        func probe(_ container: NSView, at point: CGPoint, label: String) throws -> Bool {
            let frames = container.subviews.map(\.frame)
            guard hit(at: point)?.isDescendant(of: container) == true else { return false }
            for _ in 0..<16 { _ = hit(at: point) }
            guard frames == container.subviews.map(\.frame) else {
                throw Failure(description: "A passive hit test moved the \(label)")
            }
            return true
        }

        var probedWidth: CGFloat = 0
        try await wait("Browser opening under the pointer") {
            guard let browser = marker("sidecard-aperture-iab-frame"),
                  let fold = browser.superview, let main = marker("agent-reading-panel-frame") else { return false }
            let aperture = browser.presentedFrame(in: nil)
            guard aperture.width > 55, aperture.width < browser.frame.width - 1 else { return false }
            let paper = main.presentedFrame(in: nil)
            guard try probe(fold, at: CGPoint(x: aperture.midX, y: aperture.midY), label: "opening Browser"),
                  try probe(main, at: CGPoint(x: paper.midX, y: paper.midY), label: "main reader") else { return false }
            probedWidth = aperture.width
            return true
        }
        var loadedPage: WKWebView?
        try await wait("Linked page loaded and interactive in Browser") {
            guard let page = find(in: root, { $0 is WKWebView }) as? WKWebView,
                  page.url == linkTarget.url, page.title == "Execution link opened", !page.isLoading else { return false }
            let point = page.convert(CGPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil)
            guard hit(at: point)?.isDescendant(of: page) == true else { return false }
            loadedPage = page
            try click(at: point)
            return true
        }
        try await wait("Click inside the loaded page") { loadedPage?.title == "Preview confirmed" }
        return ["Clicked the running execution's web link", "Passive hits kept both documents in place (Browser aperture \(probedWidth) pt)",
                "WebKit loaded \(linkTarget.url.absoluteString) and handled a second click inside the page"]
    }
}
