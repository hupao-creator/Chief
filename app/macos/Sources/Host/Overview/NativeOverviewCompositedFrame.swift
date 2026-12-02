import AppKit
import QuartzCore
import SwiftUI

/// The SwiftUI wrapper occupies the union of the endpoints. Its live card is laid out
/// once at its real size, including when a delayed entry starts out transparent.
struct OverviewCompositedFrame<Content: View>: View {
    let pose: OverviewCardPose
    let motion: OverviewCardMotion?
    let visible: Bool
    let content: Content

    var body: some View {
        let envelope = motion.map { $0.from.frame.union($0.to.frame) } ?? pose.frame
        OverviewCardLayerHost(pose: pose, motion: motion, visible: visible, envelope: envelope, content: content)
            .frame(width: max(1, envelope.width), height: max(1, envelope.height))
            .offset(x: envelope.minX, y: envelope.minY)
    }
}

private struct OverviewCardLayerHost<Content: View>: NSViewRepresentable {
    let pose: OverviewCardPose
    let motion: OverviewCardMotion?
    let visible: Bool
    let envelope: CGRect
    let content: Content

    func makeNSView(context: Context) -> OverviewCardLayerView { OverviewCardLayerView(frame: .zero) }

    func updateNSView(_ view: OverviewCardLayerView, context: Context) {
        view.show(AnyView(content.environment(\.self, context.environment)), pose: pose, motion: motion,
                  visible: visible, envelope: envelope)
    }
}

private final class OverviewFlippedSurface: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
}

private final class OverviewCardLayerView: NSView {
    private let surface = OverviewFlippedSurface()
    private var hosting: NSHostingView<AnyView>?
    private var last: Command?
    private var accessibilityTimer: Task<Void, Never>?

    private struct Command: Equatable {
        let pose: OverviewCardPose
        let motion: OverviewCardMotion?
        let visible: Bool
        let envelope: CGRect
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        surface.wantsLayer = true
        surface.layer!.anchorPoint = .zero
        addSubview(surface)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: AnyView, pose: OverviewCardPose, motion: OverviewCardMotion?, visible: Bool, envelope: CGRect) {
        if let hosting { hosting.rootView = content }
        else {
            let view = NSHostingView(rootView: content)
            view.sizingOptions = []
            view.safeAreaRegions = []
            view.wantsLayer = true
            surface.addSubview(view)
            hosting = view
        }
        let command = Command(pose: pose, motion: motion, visible: visible, envelope: envelope)
        guard last != command, let layer = surface.layer else { return }
        last = command
        accessibilityTimer?.cancel()
        let size = motion?.layoutSize ?? pose.frame.size
        func transform(_ value: OverviewCardPose) -> CATransform3D {
            var t = CATransform3DMakeScale(value.frame.width / max(1, size.width), value.frame.height / max(1, size.height), 1)
            t.m41 = value.frame.minX - envelope.minX
            t.m42 = value.frame.minY - envelope.minY
            return t
        }
        let frozen = motion?.start.isFinite == false
        let displayed = frozen ? motion!.from : pose
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.removeAnimation(forKey: "overview.card")
        let bounds = CGRect(origin: .zero, size: size)
        if surface.frame.size != size { surface.frame = bounds }
        if hosting?.frame != bounds { hosting?.frame = bounds }
        layer.transform = transform(displayed)
        layer.opacity = Float(displayed.opacity)

        guard visible, let motion, !frozen, motion.from != motion.to else {
            setAccessibilityHidden(!visible || displayed.opacity < 0.01)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let remainingDelay = motion.start + motion.delay - now
        guard remainingDelay + motion.duration > 0 else {
            setAccessibilityHidden(pose.opacity < 0.01)
            return
        }
        // Both camera planes use the canvas's start instant. A host installed a
        // little later joins the animation at the corresponding presentation time.
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = NSValue(caTransform3D: transform(motion.from))
        move.toValue = NSValue(caTransform3D: transform(motion.to))
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = motion.from.opacity
        fade.toValue = motion.to.opacity
        move.duration = motion.duration
        fade.duration = motion.duration
        let (x1, y1, x2, y2) = motion.curve.controls
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.timingFunction = CAMediaTimingFunction(controlPoints: Float(x1), Float(y1), Float(x2), Float(y2))
        group.duration = motion.duration
        group.beginTime = layer.convertTime(CACurrentMediaTime() + remainingDelay, from: nil)
        group.fillMode = .backwards
        layer.add(group, forKey: "overview.card")

        let hidden = motion.sample(at: now).opacity < 0.01
        let endsHidden = motion.to.opacity < 0.01
        setAccessibilityHidden(hidden)
        if hidden != endsHidden {
            // Accessibility only needs the one threshold crossing, not display ticks.
            var low = max(now, motion.start + motion.delay)
            var high = motion.start + motion.delay + motion.duration
            for _ in 0..<12 {
                let mid = (low + high) / 2
                if (motion.sample(at: mid).opacity < 0.01) == hidden { low = mid }
                else { high = mid }
            }
            accessibilityTimer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(max(0, high - now)))
                guard !Task.isCancelled else { return }
                self?.setAccessibilityHidden(endsHidden)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard last?.visible == true, last?.motion == nil, let result = super.hitTest(point),
              result !== self, result !== surface else { return nil }
        return result
    }
}
