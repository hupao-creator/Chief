import AppKit
import QuartzCore
import SwiftUI

/// The row reserves its measured seat while its live, selectable content moves.
struct ThreadSteerRowSurface<Content: View>: NSViewControllerRepresentable {
    let content: Content
    let capturedAt: TimeInterval?
    let expanded: Bool

    private func root(in environment: EnvironmentValues) -> AnyView {
        AnyView(content.fixedSize(horizontal: false, vertical: true).transformEnvironment(\.self) { values in
            let accessible = values.accessibilityEnabled
            values = environment
            values.accessibilityEnabled = accessible || values.accessibilityEnabled
        })
    }

    func makeNSViewController(context: Context) -> ThreadSteerRowController {
        let controller = ThreadSteerRowController(rootView: root(in: context.environment))
        controller.safeAreaRegions = []
        controller.capturedAt = capturedAt
        controller.expanded = expanded
        return controller
    }

    func updateNSViewController(_ controller: ThreadSteerRowController, context: Context) {
        controller.capturedAt = capturedAt
        controller.applyEntrance()
        if controller.expanded != expanded, controller.view.window != nil, let layer = controller.view.layer {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.18
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(transition, forKey: "chief.reading.row.disclosure")
        }
        controller.expanded = expanded
        controller.rootView = root(in: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: ThreadSteerRowController,
                      context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? NativeGeometry.readingWidth
        let size = nsViewController.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: size.height)
    }
}

final class ThreadSteerRowController: NSHostingController<AnyView> {
    var capturedAt: TimeInterval?
    var expanded = false
    private var appliedCapture: TimeInterval?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.wantsLayer = true
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        applyEntrance()
    }

    func applyEntrance() {
        guard view.window != nil, appliedCapture != capturedAt, let layer = view.layer else { return }
        appliedCapture = capturedAt
        let key = "chief.reading.row.entrance"
        layer.removeAnimation(forKey: key)
        let duration = NativeReadingPageTiming.duration
        // A receipt can remount the same row part-way through its entrance.
        guard let capturedAt, CACurrentMediaTime() < capturedAt + duration else { return }
        let travel = CABasicAnimation(keyPath: "transform.translation.y")
        let distance = NativeStreamingPageMetrics.entranceTravel
        travel.fromValue = view.superview?.isFlipped == false ? -distance : distance
        travel.toValue = 0
        travel.duration = duration
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration
        let entrance = CAAnimationGroup()
        entrance.animations = [travel, fade]
        entrance.beginTime = layer.convertTime(capturedAt, from: nil)
        entrance.duration = duration
        entrance.fillMode = .backwards
        entrance.timingFunction = NativeReadingPageTiming.replacementTimingFunction
        layer.add(entrance, forKey: key)
    }
}
