import AppKit
import QuartzCore
import SwiftUI

/// AppKit owns the clip view's real offset, scroller, text layout and selection
/// throughout a jump. Its boundsOrigin animator is backed by CABasicAnimation.
@MainActor final class TimelineJumpScroll {
    static let duration = 0.35
    private weak var scrollView: NSScrollView?
    private weak var attachment: NSView?
    private var active: UUID?
    private var finishWhenReplaced: (@MainActor () -> Void)?

    func attach(to scroll: NSScrollView?, from attachment: NSView) {
        // A replaced SwiftUI anchor can detach after its successor has mounted.
        if scroll != nil { self.attachment = attachment }
        else if self.attachment !== attachment { return }
        else { self.attachment = nil }
        guard scrollView !== scroll else { return }
        let finish = finishWhenReplaced
        cancel()
        scrollView = scroll
        // The timeline may temporarily rebuild its clip view without leaving
        // the visit. Let its current owner resolve the new live bottom.
        if let finish { Task { @MainActor in finish() } }
    }

    func start(distance: CGFloat, completion: @escaping @MainActor () -> Void) -> Bool {
        cancel()
        guard distance > 0, let scrollView, scrollView.window != nil else { return false }
        let clip = scrollView.contentView
        var target = clip.bounds
        target.origin.y += clip.isFlipped ? distance : -distance
        let endpoint = clip.constrainBoundsRect(target).origin
        guard abs(endpoint.y - clip.bounds.minY) > 0.5 else { return false }
        let visit = UUID()
        active = visit
        finishWhenReplaced = completion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clip.animator().setBoundsOrigin(endpoint)
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.active == visit else { return }
                self.active = nil
                self.finishWhenReplaced = nil
                completion()
            }
        }
        return true
    }

    func cancel() {
        guard active != nil else { return }
        active = nil
        finishWhenReplaced = nil
        guard let scrollView else { return }
        let clip = scrollView.contentView
        var origin = clip.bounds.origin
        if let layer = clip.layer, let shown = layer.presentation() {
            // A layer-backed clip can commit its destination ahead of its ink.
            // Resolve the displayed displacement in the clip's flipped coordinates.
            let model = clip.convertFromLayer(layer.bounds.origin)
            let presented = clip.convertFromLayer(shown.bounds.origin)
            origin.y += presented.y - model.y
        }
        let stopped = clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            clip.animator().setBoundsOrigin(stopped)
        }
        clip.scroll(to: stopped)
        scrollView.reflectScrolledClipView(clip)
    }
}

struct TimelineJumpButton<Content: View>: NSViewRepresentable {
    let retiring: Bool
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.clipsToBounds = false
        host.wantsLayer = true
        return host
    }

    func updateNSView(_ host: NSHostingView<AnyView>, context: Context) {
        host.rootView = AnyView(content.environment(\.self, context.environment))
        guard let layer = host.layer else { return }
        let opacity: Float = retiring ? 0 : 1
        guard layer.opacity != opacity else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let displayed = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAnimation(forKey: "timeline.jump.button")
        layer.opacity = opacity
        if retiring {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = displayed
            fade.toValue = opacity
            fade.duration = TimelineJumpScroll.duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(fade, forKey: "timeline.jump.button")
        }
        CATransaction.commit()
    }
}
