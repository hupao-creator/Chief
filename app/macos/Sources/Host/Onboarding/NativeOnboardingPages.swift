import AppKit
import QuartzCore
import SwiftUI

/// Both forms stay at their measured size until the outgoing page clears the
/// viewport. Their SwiftUI controls and the native text clients keep their identity.
struct NativeOnboardingPages<Content: View>: NSViewRepresentable {
    let step: NativeOnboardingStep
    let travel: CGFloat
    let completed: (NativeOnboardingStep) -> Void
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> OnboardingPagesView { OnboardingPagesView() }
    func updateNSView(_ view: OnboardingPagesView, context: Context) {
        view.show(step, content: AnyView(content.nativeMokuHostEnvironment(context.environment)),
                  travel: travel, completed: completed)
    }
    static func dismantleNSView(_ view: OnboardingPagesView, coordinator: ()) { view.retire() }
}

@MainActor final class OnboardingPagesView: NSView {
    private typealias Page = NSHostingView<AnyView>
    private var pages: [NativeOnboardingStep: Page] = [:]
    private var selected: NativeOnboardingStep?
    private var outgoing: NativeOnboardingStep?
    private var submitted: NativeOnboardingStep?
    private var travel: CGFloat = 0
    private var completed: ((NativeOnboardingStep) -> Void)?
    private var visit = 0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var intrinsicContentSize: NSSize { .init(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { nil }

    func show(_ step: NativeOnboardingStep, content: AnyView, travel: CGFloat,
              completed: @escaping (NativeOnboardingStep) -> Void) {
        self.completed = completed
        self.travel = travel
        if let page = pages[step] { page.rootView = content }
        else {
            let page = Page(rootView: content)
            page.sizingOptions = []
            page.safeAreaRegions = []
            page.wantsLayer = true
            pages[step] = page
            addSubview(page)
        }
        guard step != selected else { return }
        visit += 1
        if let outgoing, outgoing != step { remove(outgoing) }
        outgoing = selected
        selected = step
        submitted = nil
        if let outgoing, let page = pages[outgoing] {
            page.setAccessibilityHidden(true)
            if let responder = window?.firstResponder as? NSView,
               responder.isDescendant(of: page) ||
               ((responder as? NSTextView)?.delegate as? NSView)?.isDescendant(of: page) == true {
                window?.makeFirstResponder(nil)
            }
        }
        pages[step]?.setAccessibilityHidden(outgoing != nil)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let selected, let next = pages[selected] else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for page in pages.values where page.frame != bounds { page.frame = bounds }
        guard submitted != selected, window != nil, !bounds.isEmpty, let incoming = next.layer else { return }
        submitted = selected
        let token = visit
        let prior = outgoing.flatMap { pages[$0] }
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                guard let self, self.window != nil, self.visit == token, self.selected == selected else { return }
                if let outgoing = self.outgoing { self.remove(outgoing) }
                self.outgoing = nil
                next.setAccessibilityHidden(false)
                self.completed?(selected)
            }
        }
        guard let prior, let retiring = prior.layer else { return }
        if let source = pageScrollView(in: prior), let nextScroll = pageScrollView(in: next) {
            // The step body changes under one logical scroll viewport. Carry its
            // offset across the two native hosts and clamp to the new document.
            next.layoutSubtreeIfNeeded()
            let clip = nextScroll.contentView
            var visible = clip.bounds
            visible.origin.y = source.contentView.bounds.origin.y
            clip.scroll(to: clip.constrainBoundsRect(visible).origin)
            nextScroll.reflectScrolledClipView(clip)
        }
        let distance = convertToLayer(CGPoint(x: 0, y: travel)).y - convertToLayer(CGPoint.zero).y
        let reversing = incoming.animation(forKey: "onboarding.page.opacity") != nil
        let start = incoming.presentation()
        move(incoming, key: "opacity", from: reversing ? Double(start?.opacity ?? 0) : 0, to: 1)
        move(incoming, key: "transform.translation.y",
             from: reversing ? (start?.affineTransform().ty ?? distance) : distance, to: 0)
        let departure = retiring.presentation() ?? retiring
        move(retiring, key: "opacity", from: Double(departure.opacity), to: 0)
        move(retiring, key: "transform.translation.y", from: departure.affineTransform().ty, to: distance)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { visit += 1; submitted = nil }
        needsLayout = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { outgoing == nil ? super.hitTest(point) : nil }

    override func accessibilityChildren() -> [Any]? {
        guard outgoing == nil, let selected, let page = pages[selected] else { return [] }
        return [page]
    }

    private func pageScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = pageScrollView(in: child) { return scroll }
        }
        return nil
    }

    private func move(_ layer: CALayer, key: String, from: CGFloat, to: CGFloat) {
        layer.setValue(to, forKeyPath: key)
        let motion = CABasicAnimation(keyPath: key)
        motion.fromValue = from
        motion.toValue = to
        motion.duration = OnboardingPanelStage.form.duration
        motion.timingFunction = OnboardingPanelStage.form.timing
        layer.add(motion, forKey: "onboarding.page." + key)
    }

    private func remove(_ step: NativeOnboardingStep) {
        guard let page = pages.removeValue(forKey: step) else { return }
        page.layer?.removeAnimation(forKey: "onboarding.page.opacity")
        page.layer?.removeAnimation(forKey: "onboarding.page.transform.translation.y")
        page.removeFromSuperview()
    }

    func retire() {
        visit += 1
        completed = nil
        for step in Array(pages.keys) { remove(step) }
    }
}
