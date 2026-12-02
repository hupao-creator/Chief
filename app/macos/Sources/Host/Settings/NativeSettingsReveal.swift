import AppKit
import QuartzCore
import SwiftUI

/// All seats are expressed in the resident hosting view's flipped coordinate
/// space. An open page stays at its full measured layout throughout the return.
struct NativeSettingsSeat: Equatable {
    struct Pose: Equatable {
        let shell: CGRect
        let face: CGPoint
    }
    let pose: Pose
    let bar: Pose
    let viewport: CGSize
    let mounted: Bool
    let fitted: Bool
    let expanded: Bool
    let closing: Bool
    let request: Int
    let animated: Bool
}

@MainActor final class NativeSettingsReveal {
    private let clip = CALayer()
    private let aperture = CALayer()
    private let material: NativeMokuBarMaterial
    private weak var content: CALayer?
    private weak var face: CALayer?
    weak var page: NativeSettingsPageView?
    private var previous: NativeSettingsSeat?
    private var destination: NativeSettingsSeat?
    private var sequence = 0
    private let key = "chief.settings.reveal"
    private(set) var active = false

    init(material: NativeMokuBarMaterial) {
        self.material = material
        clip.addSublayer(aperture)
        aperture.backgroundColor = CGColor(gray: 0, alpha: 1)
        aperture.cornerCurve = .continuous
    }

    func update(_ next: NativeSettingsSeat, hosting: NSView, state: NativeMokuSceneState, openingFrom departure: NativeSettingsSeat.Pose?) {
        let old = previous
        guard old != next else { return }
        previous = next
        if !next.mounted {
            stop()
            destination = nil
            return
        }
        guard next.fitted, !next.pose.shell.isEmpty, let rendered = hosting.layer else {
            if next.closing { complete(state, request: next.request) }
            return
        }
        // The next transaction fits the real page. Hold through preparation on
        // close and on a reversing open until its owner changes the target.
        guard next.expanded != next.closing else { return }
        let target = next.expanded ? next.pose : next.bar
        let resizing = old?.viewport != next.viewport || (old?.fitted == true && old?.pose.shell != next.pose.shell)
        guard next.animated, !resizing, state.settingsTransitioning else {
            stop()
            destination = next
            page?.settle(expanded: next.expanded)
            if state.settingsTransitioning { complete(state, request: next.request) }
            return
        }
        if let old, old.fitted, old.expanded == next.expanded, old.request == next.request,
           next.expanded || old.bar == next.bar { return }
        let oldLayout = destination ?? next
        let displayed = active ? displayedPose(in: oldLayout) : nil
        let source = displayed ?? departure ?? old?.pose ?? next.bar
        let ink = page?.ink?.presentation()?.opacity ?? (next.expanded ? 0 : 1)
        let fill = page?.fill.presentation()?.opacity ?? (next.expanded ? 0 : 1)
        stop()
        destination = next
        content = rendered
        let eye = eyeSeat(in: hosting)
        face = eye?.layer
        active = true
        let ticket = sequence
        let spring = Spring.smooth(duration: NativeMokuCapsuleLayout.overviewExpansionDuration)
        let duration = max(NativeMokuCapsuleLayout.overviewExpansionDuration, spring.settlingDuration)
        let intervals = Int(ceil(duration * 120))
        let progress = (0...intervals).map { sample in
            sample == intervals ? 1.0 : spring.value(target: 1.0, time: duration * Double(sample) / Double(intervals))
        }
        func between(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat { a + (b - a) * t }
        let frames = progress.map { t in
            CGRect(x: between(source.shell.minX, target.shell.minX, t), y: between(source.shell.minY, target.shell.minY, t),
                   width: between(source.shell.width, target.shell.width, t), height: between(source.shell.height, target.shell.height, t))
        }
        let eyes = progress.map { t in
            CGPoint(x: between(source.face.x, target.face.x, t), y: between(source.face.y, target.face.y, t))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak state] in
            Task { @MainActor in
                guard let self, let state, self.sequence == ticket, state.settingsTransitionRequest == next.request else { return }
                // The closed model still has the full page until the owner
                // releases it. Retain the final aperture through that handoff.
                if next.expanded { self.stop() }
                self.complete(state, request: next.request)
            }
        }
        let offsets = frames.map { CGPoint(x: $0.midX - next.pose.shell.midX, y: $0.minY - next.pose.shell.minY) }
        let local = zip(frames, offsets).map { $0.offsetBy(dx: -$1.x, dy: -$1.y) }
        // Keep the live page at its measured size. Its mask and the separate
        // resident material reach the same endpoint before the page is retired.
        let animation = NativeMokuShellAnimation(key: key, duration: duration, holdsEndpoint: true)
        material.animate(frames: frames, fittedTo: next.pose.shell, hosting: hosting, animation: animation)
        clip.frame = rendered.bounds
        rendered.mask = clip
        aperture.frame = local.last!
        aperture.cornerRadius = radius(local.last!)
        animation.apply(aperture, [("bounds.size", local.map(\.size)),
            ("position", local.map { CGPoint(x: $0.midX, y: $0.midY) }), ("cornerRadius", local.map(radius))])
        animation.apply(rendered, [("transform.translation.x", offsets.map(\.x)),
                                   ("transform.translation.y", offsets.map(\.y))], additive: true)
        if let eye, let face {
            // The native identity seat can have its y-axis flipped relative to the Dock.
            let end = eye.convertToLayer(eye.convert(next.pose.face, from: hosting))
            let shifts = zip(eyes, offsets).map { point, offset in
                let local = CGPoint(x: point.x - offset.x, y: point.y - offset.y)
                let sample = eye.convertToLayer(eye.convert(local, from: hosting))
                return CGPoint(x: sample.x - end.x, y: sample.y - end.y)
            }
            animation.apply(face, [("transform.translation.x", shifts.map(\.x)),
                                   ("transform.translation.y", shifts.map(\.y))], additive: true)
        }
        page?.settle(expanded: next.expanded)
        if let page {
            let end: CGFloat = next.expanded ? 1 : 0
            animation.apply(page.fill, [("opacity", progress.map { between(CGFloat(fill), end, $0) })])
            let alpha = CABasicAnimation(keyPath: "opacity")
            alpha.fromValue = ink
            alpha.toValue = end
            alpha.duration = next.expanded ? 0.22 : 0.12
            alpha.timingFunction = CAMediaTimingFunction(name: .easeOut)
            page.ink?.add(alpha, forKey: key)
        }
        CATransaction.commit()
    }

    private func radius(_ rect: CGRect) -> CGFloat {
        min(NativeMokuCapsuleLayout.cornerRadius, rect.width / 2, rect.height / 2)
    }
    private func displayedPose(in layout: NativeSettingsSeat) -> NativeSettingsSeat.Pose? {
        guard let aperture = aperture.presentation(), let root = content?.presentation() else { return nil }
        let rootShift = root.affineTransform()
        let eye = face?.presentation().map { root.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), from: $0) }
            ?? layout.pose.face
        return NativeSettingsSeat.Pose(shell: aperture.frame.offsetBy(dx: rootShift.tx, dy: rootShift.ty),
                                       face: CGPoint(x: eye.x + rootShift.tx, y: eye.y + rootShift.ty))
    }
    func coversDuringTravel(_ point: CGPoint) -> Bool? {
        guard active, let destination else { return nil }
        return (displayedPose(in: destination)?.shell ?? destination.pose.shell).contains(point)
    }
    private func eyeSeat(in view: NSView) -> NSView? {
        if view is NativeMokuFlipSeat { return view }
        if let canvas = view as? NativeMokuCharacterCanvas, canvas.seat == .face { return canvas }
        for child in view.subviews { if let seat = eyeSeat(in: child) { return seat } }
        return nil
    }
    private func complete(_ state: NativeMokuSceneState, request: Int) {
        Task { @MainActor [weak state] in
            guard let state, state.settingsTransitionRequest == request, state.settingsTransitioning else { return }
            state.finishSettingsTransition()
        }
    }
    func stop() {
        sequence &+= 1
        guard active else { return }
        active = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if content?.mask === clip { content?.mask = nil }
        material.removeAnimations(forKey: key)
        for layer in [content, face, aperture, page?.fill, page?.ink].compactMap({ $0 }) {
            layer.removeAnimation(forKey: key)
        }
        CATransaction.commit()
    }
    func retire() { stop(); previous = nil; destination = nil }
}
