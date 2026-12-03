import AppKit
import CoreImage
import Observation
import QuartzCore
import SwiftUI

/// Retain the parent's state without drawing its cards behind a settled panel.
/// The window's existing material supplies the backdrop; return preparation
/// resumes this same native host with the latest layout.
struct NativeReadingParentSurface<Content: View>: NSViewRepresentable {
    let frozen: Bool
    let motion: NativeReadingPageMotion
    let visibility: CGFloat
    let travel: NativeReadingPageMotion.ParentTravel?
    let finished: @MainActor (NativeReadingPageMotion.ParentTravel) -> Void
    let content: Content

    func makeNSView(context: Context) -> NativeReadingParentView { NativeReadingParentView() }
    func updateNSView(_ view: NativeReadingParentView, context: Context) {
        motion.backdropLayer = travel == nil ? nil : view.surface.layer
        view.present(visibility: visibility, travel: travel, finished: finished)
        view.update(content: AnyView(content.environment(\.self, context.environment)), frozen: frozen, transaction: context.transaction)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NativeReadingParentView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
    static func dismantleNSView(_ view: NativeReadingParentView, coordinator: ()) { view.retire() }
}

@MainActor final class NativeReadingParentView: NSView, CAAnimationDelegate {
    fileprivate let surface = NSView()
    private let shade = CALayer()
    private let blur = CIFilter(name: "CIGaussianBlur")!
    private let radiusKey = "filters.readingBlur.inputRadius"
    private var lastVisibility: CGFloat?
    private var submitted: NativeReadingPageMotion.ParentTravel?
    private var finished: (@MainActor (NativeReadingPageMotion.ParentTravel) -> Void)?

    // Keep AppKit’s host root stable across filter and card updates so events
    // continue into the live Overview controls after navigation.
    @Observable fileprivate final class Document { var content = AnyView(EmptyView()) }
    private struct Root: View {
        let document: Document
        var body: some View { document.content }
    }
    private let document = Document()
    private lazy var hosting = NSHostingView(rootView: Root(document: document))
    private var freezeRequested = false
    private var hideScheduled = false
    private var retired = false

    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hosting.sizingOptions = []
        // The workspace already supplies full-content bounds. A nested host
        // must not inset and clip its canvas again below the window titlebar.
        hosting.safeAreaRegions = []
        surface.wantsLayer = true
        surface.layerUsesCoreImageFilters = true
        addSubview(surface)
        surface.addSubview(hosting)
        shade.backgroundColor = CGColor(gray: 0, alpha: 1)
        shade.opacity = 0
        shade.zPosition = 1
        surface.layer?.addSublayer(shade)
        blur.name = "readingBlur"
    }
    required init?(coder: NSCoder) { nil }

    func present(visibility restingVisibility: CGFloat, travel: NativeReadingPageMotion.ParentTravel?,
                 finished: @escaping @MainActor (NativeReadingPageMotion.ParentTravel) -> Void) {
        // SwiftUI can publish a new travel before its resting progress update.
        // The command owns its model endpoint for the entire leg.
        let visibility = travel.map { $0.returning ? CGFloat(1) : 0 } ?? restingVisibility
        guard visibility != lastVisibility || travel != submitted, let layer = surface.layer else { return }
        lastVisibility = visibility
        submitted = travel
        self.finished = travel == nil ? nil : finished
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.removeAnimation(forKey: "opacity")
        shade.removeAnimation(forKey: "opacity")
        layer.removeAnimation(forKey: radiusKey)
        layer.opacity = Float(visibility)
        shade.opacity = Float(0.14 * (1 - visibility))
        // Keep the expensive group filter off the live, interactive Overview.
        guard let travel else { layer.filters = nil; return }
        blur.setValue(5 * (1 - visibility), forKey: kCIInputRadiusKey)
        layer.filters = [blur]
        travel.animate(layer, keyPath: "opacity", visible: 1, covered: 0, delegate: self)
        travel.animate(layer, keyPath: radiusKey, visible: 0, covered: 5)
        travel.animate(shade, keyPath: "opacity", visible: 0, covered: 0.14)
    }

    // A cancelled animation can complete its transaction as soon as its
    // replacement is installed. Only a finished opacity leg may freeze the tree.
    nonisolated func animationDidStop(_ animation: CAAnimation, finished flag: Bool) {
        guard flag, let start = animation.value(forKey: "readingTravelStart") as? TimeInterval else { return }
        Task { @MainActor [weak self] in
            guard let self, !retired, let command = submitted, command.start == start else { return }
            finished?(command)
        }
    }

    func update(content: AnyView, frozen: Bool, transaction: Transaction) {
        freezeRequested = frozen
        if frozen {
            guard !hosting.isHidden, !hideScheduled else { return }
            hideScheduled = true
            // Hiding a focused host synchronously asks AppKit for its next key
            // view. That traversal reads SwiftUI geometry and would re-enter
            // the graph currently evaluating this representable. Input and AX
            // close immediately; the already-transparent host hides afterward.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.hideScheduled = false
                guard !self.retired, self.freezeRequested else { return }
                self.hosting.isHidden = true
            }
        } else {
            withTransaction(transaction) { document.content = content }
            fitContent()
            hosting.isHidden = false
        }
    }

    override func layout() {
        super.layout()
        // The hidden tree keeps its last viewport until return preparation.
        if !freezeRequested && !hosting.isHidden {
            fitContent()
        }
    }
    private func fitContent() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.frame = bounds
        hosting.frame = surface.bounds
        shade.frame = surface.bounds
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !freezeRequested else { return nil }
        return super.hitTest(point)
    }
    override func accessibilityChildren() -> [Any]? {
        freezeRequested ? [] : super.accessibilityChildren()
    }
    func retire() {
        retired = true
        document.content = AnyView(EmptyView())
    }
}
