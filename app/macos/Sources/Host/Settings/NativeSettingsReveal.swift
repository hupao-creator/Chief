import AppKit
import QuartzCore
import SwiftUI

/// All seats are expressed in the resident hosting view's flipped coordinate
/// space. An open page stays at its full measured layout throughout the return.
struct NativeSettingsSeat: Equatable {
    let shell: CGRect
    let face: CGPoint
    let viewport: CGSize
    let mounted: Bool
    let fitted: Bool
    let expanded: Bool
    let closing: Bool
    let request: Int
    let animated: Bool
}

@MainActor final class NativeSettingsReveal {
    weak var glass: NSView?
    private let clip = CALayer()
    private let aperture = CALayer()
    private let shadow = CALayer()
    private weak var content: CALayer?
    private weak var material: CALayer?
    private weak var face: CALayer?
    weak var page: NativeSettingsPageView?
    private var previous: NativeSettingsSeat?
    private var origin: NativeSettingsSeat?
    private var destination: NativeSettingsSeat?
    private var sequence = 0
    private let key = "chief.settings.reveal"
    private(set) var active = false

    init() {
        clip.addSublayer(aperture)
        aperture.backgroundColor = CGColor(gray: 0, alpha: 1)
        aperture.cornerCurve = .continuous
        shadow.shadowColor = CGColor(gray: 0, alpha: 1)
        shadow.shadowOpacity = 0.13
        shadow.shadowRadius = 13
        shadow.shadowOffset = CGSize(width: 0, height: 6)
    }

    func update(_ next: NativeSettingsSeat, hosting: NSView, glass: NSView?, state: NativeMokuSceneState) {
        let old = previous
        guard old != next else { return }
        previous = next
        if !next.mounted {
            stop()
            origin = next
            destination = nil
            return
        }
        if origin == nil { origin = old ?? next }
        guard next.fitted, !next.shell.isEmpty, let origin, let rendered = hosting.layer else {
            if next.closing { complete(state, request: next.request) }
            return
        }
        // The next transaction fits the real page. Hold through preparation on
        // close and on a reversing open until its owner changes the target.
        guard next.expanded != next.closing else { return }
        let target = next.expanded ? next : origin
        let resizing = old?.viewport != next.viewport || (old?.fitted == true && old?.shell != next.shell)
        guard next.animated, !resizing, state.settingsTransitioning else {
            stop()
            destination = next
            page?.settle(expanded: next.expanded)
            if state.settingsTransitioning { complete(state, request: next.request) }
            return
        }
        if let old, old.fitted, old.expanded == next.expanded, old.request == next.request { return }
        let oldLayout = destination ?? next
        let displayed = active ? displayedPose(in: oldLayout) : nil
        let prior = old.flatMap { $0.fitted ? $0 : nil } ?? origin
        let source = displayed?.0 ?? prior.shell
        let sourceFace = displayed?.1 ?? prior.face
        let ink = page?.ink?.presentation()?.opacity ?? (next.expanded ? 0 : 1)
        let fill = page?.fill.presentation()?.opacity ?? (next.expanded ? 0 : 1)
        stop()
        destination = next
        content = rendered
        material = glass?.layer
        face = eyeSeat(in: hosting)?.layer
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
            CGRect(x: between(source.minX, target.shell.minX, t), y: between(source.minY, target.shell.minY, t),
                   width: between(source.width, target.shell.width, t), height: between(source.height, target.shell.height, t))
        }
        let eyes = progress.map { t in
            CGPoint(x: between(sourceFace.x, target.face.x, t), y: between(sourceFace.y, target.face.y, t))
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
        let offsets = frames.map { CGPoint(x: $0.midX - next.shell.midX, y: $0.minY - next.shell.minY) }
        let local = zip(frames, offsets).map { $0.offsetBy(dx: -$1.x, dy: -$1.y) }
        // The content mask clips the SwiftUI shadow. Cast the same shadow
        // from the moving contour in the resident viewport while it travels.
        if let parent = rendered.superlayer {
            shadow.frame = rendered.frame
            parent.insertSublayer(shadow, below: rendered)
            let paths = frames.map { NativeMokuCapsuleLayout.shape.path(in: $0).cgPath }
            shadow.shadowPath = paths.last
            track(shadow, "shadowPath", paths, duration)
        }
        clip.frame = rendered.bounds
        rendered.mask = clip
        aperture.frame = local.last!
        aperture.cornerRadius = radius(local.last!)
        track(aperture, "bounds.size", local.map(\.size), duration)
        track(aperture, "position", local.map { CGPoint(x:$0.midX, y:$0.midY) }, duration)
        track(aperture, "cornerRadius", local.map(radius), duration)
        track(rendered, "transform.translation.x", offsets.map(\.x), duration, additive: true)
        track(rendered, "transform.translation.y", offsets.map(\.y), duration, additive: true)
        if let material {
            let anchor = material.anchorPoint
            track(material, "transform", local.map { rect in
                let dx = rect.minX - next.shell.minX + (rect.width - next.shell.width) * anchor.x
                let dy = rect.minY - next.shell.minY + (rect.height - next.shell.height) * anchor.y
                return CATransform3DScale(CATransform3DMakeTranslation(dx,dy,0),
                                          rect.width / next.shell.width, rect.height / next.shell.height, 1)
            }, duration)
        }
        if let face {
            track(face, "transform.translation.x", zip(eyes,offsets).map { $0.x - next.face.x - $1.x }, duration, additive: true)
            track(face, "transform.translation.y", zip(eyes,offsets).map { $0.y - next.face.y - $1.y }, duration, additive: true)
        }
        page?.settle(expanded: next.expanded)
        if let page {
            let end: CGFloat = next.expanded ? 1 : 0
            track(page.fill, "opacity", progress.map { between(CGFloat(fill), end, $0) }, duration)
            let alpha = CABasicAnimation(keyPath: "opacity")
            alpha.fromValue = ink
            alpha.toValue = end
            alpha.duration = next.expanded ? 0.22 : 0.12
            alpha.timingFunction = CAMediaTimingFunction(name: .easeOut)
            page.ink?.add(alpha, forKey: key + ".ink")
        }
        CATransaction.commit()
    }

    private func radius(_ rect: CGRect) -> CGFloat {
        min(NativeMokuCapsuleLayout.cornerRadius, rect.width / 2, rect.height / 2)
    }
    private func track(_ layer: CALayer, _ path: String, _ values: [Any], _ duration: Double, additive: Bool = false) {
        let a = CAKeyframeAnimation(keyPath: path)
        a.values = values
        a.duration = duration
        a.isAdditive = additive
        // On return the model must keep its complete live document. Hold the
        // compositor endpoint until the modal owner retires the page.
        a.isRemovedOnCompletion = false
        a.fillMode = .both
        layer.add(a, forKey: key + "." + path)
    }
    private func displayedPose(in layout: NativeSettingsSeat) -> (CGRect, CGPoint)? {
        guard let aperture = aperture.presentation(), let root = content?.presentation() else { return nil }
        let rootShift = root.affineTransform()
        let eyeShift = face?.presentation()?.affineTransform() ?? .identity
        return (aperture.frame.offsetBy(dx: rootShift.tx, dy: rootShift.ty),
                CGPoint(x: layout.face.x + rootShift.tx + eyeShift.tx, y: layout.face.y + rootShift.ty + eyeShift.ty))
    }
    func coversDuringTravel(_ point: CGPoint) -> Bool? {
        guard active, let destination else { return nil }
        return (displayedPose(in: destination)?.0 ?? destination.shell).contains(point)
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
        shadow.removeFromSuperlayer()
        for layer in [content, material, face, aperture, shadow, page?.fill, page?.ink].compactMap({ $0 }) {
            for name in layer.animationKeys() ?? [] where name.hasPrefix(key + ".") { layer.removeAnimation(forKey: name) }
        }
        CATransaction.commit()
    }
    func retire() { stop(); previous = nil; origin = nil; destination = nil }
}

struct NativeSettingsGlass<Content: View>: NSViewRepresentable {
    let reveal: NativeSettingsReveal
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.wantsLayer = true
        reveal.glass = host
        return host
    }
    func updateNSView(_ view: NSHostingView<Content>, context: Context) {
        view.rootView = content
    }
}
