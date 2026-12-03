import AppKit
import ChiefPluginUI
import SwiftUI

/// Mount the production execution timeline without Runtime or a user's profile.
@MainActor final class Reader {
    let window: NSWindow
    let host = NSHostingView(rootView: AnyView(EmptyView()))

    init() {
        window = NSWindow(contentRect: NSRect(x: -16000, y: -16000, width: 640, height: 560),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -16000, y: -16000))
        window.contentView = host
        window.orderBack(nil)
    }

    func clear(width: CGFloat = 640) {
        host.rootView = AnyView(EmptyView())
        window.setContentSize(CGSize(width: width, height: 560))
        pump(0.04)
    }

    func mount(_ source: String) {
        let row = ThreadTimelineRow(id: "message", createdAt: 1, node: AnyView(NativeMarkdownView(text: source)))
        host.rootView = AnyView(HarnessMessageTimeline(timelineKey: "execution", rows: [row]))
    }

    func pump(_ seconds: Double) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        host.layoutSubtreeIfNeeded()
    }

    func wait(_ condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        repeat {
            pump(0.003)
            if condition() { return true }
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private func descendants<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        (root as? T).map { [$0] } ?? root.subviews.flatMap { descendants(type, in: $0) }
    }

    var texts: [NSTextView] { descendants(NSTextView.self, in: host) }
    func text(_ value: String) -> NSTextView? { texts.first { $0.string == value } }
    func visible(_ view: NSTextView?) -> Bool {
        guard let view, !view.visibleRect.isEmpty else { return false }
        return host.bounds.intersects(host.convert(view.bounds, from: view))
    }

    func viewports(of view: NSView) -> [NSScrollView] {
        var scrolls: [NSScrollView] = []
        var parent = view.superview
        while let current = parent {
            if let scroll = current as? NSScrollView { scrolls.append(scroll) }
            parent = current.superview
        }
        return scrolls
    }

    func scroll(_ viewport: NSScrollView, x: CGFloat? = nil, y: CGFloat? = nil) {
        let clip = viewport.contentView
        let bounds = clip.constrainBoundsRect(CGRect(
            origin: CGPoint(x: x ?? clip.bounds.minX, y: y ?? clip.bounds.minY), size: clip.bounds.size))
        clip.scroll(to: bounds.origin)
        viewport.reflectScrolledClipView(clip)
    }

    /// Repeat the end-position input as newly admitted rows refine the extent.
    func visit(_ scroll: NSScrollView, value: String, atEnd: Bool) -> Bool {
        wait {
            let clip = scroll.contentView
            let edge = atEnd ? max(0, clip.documentRect.height - clip.bounds.height) : 0
            self.scroll(scroll, y: edge)
            return visible(text(value))
        }
    }

    func clickFootnote(in text: NSTextView, returning: Bool) -> Bool {
        guard let storage = text.textStorage else { return false }
        var followed = false
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard let value else { return }
            let address = String(describing: value)
            guard address.contains("chief-footnote-"),
                  address.contains("footnote-reference-") == returning else { return }
            followed = text.delegate?.textView?(text, clickedOnLink: value, at: range.location) == true
            stop.pointee = true
        }
        return followed
    }
}
