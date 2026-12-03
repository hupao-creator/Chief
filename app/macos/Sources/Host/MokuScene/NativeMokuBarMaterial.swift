import AppKit
import ChiefPluginUI
import QuartzCore
import SwiftUI

/// Settings, history and input all move the same resident surface. The glass
/// samples the backdrop while the tint, rim and shadow fit each presented size.
@MainActor final class NativeMokuBarMaterial {
    weak var glass: NSView? {
        didSet { glass?.isHidden = materialSeat.superview != nil }
    }
    private let materialHost = NSHostingView(rootView: BarBackdrop())
    private let materialSeat = BarMaterialSeat()
    private let shadow = NativeMokuHoverShadow.Shadow()
    private let paintSeat = BarMaterialSeat()
    private let tint = CAGradientLayer()
    private let rim = CAGradientLayer()
    private let line = CAShapeLayer()
    private let materialClip = CALayer()

    init() {
        materialHost.sizingOptions = []
        materialHost.safeAreaRegions = []
        materialHost.wantsLayer = true
        materialSeat.wantsLayer = true
        paintSeat.wantsLayer = true
        materialSeat.addSubview(materialHost)
        materialSeat.addSubview(paintSeat)
        materialClip.backgroundColor = CGColor(gray: 0, alpha: 1)
        materialClip.cornerCurve = .continuous
        materialSeat.layer?.mask = materialClip
        tint.colors = NativeMokuCapsuleTint.colors.map(\.cgColor)
        tint.locations = [0, 0.48, 1]
        tint.startPoint = CGPoint(x: 0.5, y: 0)
        tint.endPoint = CGPoint(x: 0.5, y: 1)
        tint.cornerCurve = .continuous
        paintSeat.layer?.addSublayer(tint)
        rim.startPoint = tint.startPoint
        rim.endPoint = tint.endPoint
        rim.colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 0.23)]
        rim.locations = [0.65, 1]
        rim.anchorPoint = .zero
        tint.addSublayer(rim)
        line.anchorPoint = .zero
        line.strokeColor = CGColor(gray: 1, alpha: 1)
        line.fillColor = nil
        line.lineWidth = 0.8
        rim.mask = line
    }

    func place(in shell: CGRect, hosting: NSView, enabled: Bool, opaque: Bool, hovered: Bool) {
        guard enabled, !shell.isEmpty,
              let parent = hosting.superview else {
            detach()
            return
        }
        if materialSeat.superview !== parent {
            parent.addSubview(materialSeat, positioned: .below, relativeTo: hosting)
            parent.addSubview(shadow, positioned: .below, relativeTo: materialSeat)
        }
        glass?.isHidden = true
        shadow.frame = hosting.frame
        let shadowRect = shadow.convertToLayer(shadow.convert(shell, from: hosting))
        if shadow.shell != shadowRect {
            shadow.shell = shadowRect
            shadow.needsLayout = true
            shadow.layoutSubtreeIfNeeded()
        }
        shadow.setRadius(hovered ? 17 : 13)
        materialSeat.frame = hosting.frame
        paintSeat.frame = materialSeat.bounds
        let frame = materialSeat.convert(shell, from: hosting)
        if materialHost.frame != frame {
            materialHost.frame = frame
            materialHost.layoutSubtreeIfNeeded()
        }
        let rect = paintSeat.convertToLayer(paintSeat.convert(shell, from: hosting))
        tint.frame = rect
        tint.cornerRadius = radius(rect.size)
        materialHost.isHidden = opaque
        tint.opacity = opaque ? 1 : 0.97
        rim.bounds = CGRect(origin: .zero, size: rect.size)
        line.bounds = rim.bounds
        line.path = outline(rect.size)
        materialClip.frame = rect
        materialClip.cornerRadius = tint.cornerRadius
    }

    private func radius(_ size: CGSize) -> CGFloat {
        min(NativeMokuCapsuleLayout.cornerRadius, size.width / 2, size.height / 2)
    }

    private func outline(_ size: CGSize) -> CGPath {
        Path(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.4, dy: 0.4),
             cornerRadius: max(0, radius(size) - 0.4), style: .continuous).cgPath
    }

    func animate(frames: [CGRect], fittedTo shell: CGRect, hosting: NSView, animation: NativeMokuShellAnimation) {
        if materialSeat.superview != nil {
            // A scale transform would stretch the corner and thicken the rim
            // during a tall panel fold. Fit both paths at each sampled size.
            let poses = frames.map { paintSeat.convertToLayer(paintSeat.convert($0, from: hosting)) }
            let sizes = poses.map(\.size)
            let geometry: [(String, [Any])] = [("bounds.size", sizes), ("cornerRadius", sizes.map(radius)),
                ("position", poses.map { CGPoint(x: $0.midX, y: $0.midY) })]
            let shadowOutline = frames.map { NativeMokuHoverShadow.Shadow.outline(shadow.convertToLayer(shadow.convert($0, from: hosting))) }
            animation.apply(shadow.caster, [("shadowPath", shadowOutline)])
            animation.apply(shadow.outside, [("path", shadowOutline.map(shadow.outsidePath))])
            animation.apply(tint, geometry)
            animation.apply(materialClip, geometry)
            animation.apply(rim, [("bounds.size", sizes)])
            animation.apply(line, [("bounds.size", sizes), ("path", sizes.map(outline))])
        }
        if let glass = materialSeat.superview != nil ? materialHost : glass, let layer = glass.layer {
            let size = glass.convertToLayer(glass.convert(shell, from: hosting)).size
            let pivot = CGPoint(x: size.width * (0.5 - layer.anchorPoint.x),
                                y: size.height * (0.5 - layer.anchorPoint.y))
            func center(_ rect: CGRect) -> CGPoint {
                glass.convertToLayer(glass.convert(CGPoint(x: rect.midX, y: rect.midY), from: hosting))
            }
            let target = center(shell)
            animation.apply(layer, [("transform", frames.map { rect in
                let point = center(rect)
                let sx = rect.width / shell.width
                let sy = rect.height / shell.height
                let dx = point.x - target.x + (1 - sx) * pivot.x
                let dy = point.y - target.y + (1 - sy) * pivot.y
                return CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), sx, sy, 1)
            })])
        }
    }

    func removeAnimations(forKey key: String) {
        for layer in [tint, rim, line, materialClip, shadow.caster, shadow.outside] { layer.removeAnimation(forKey: key) }
        materialHost.layer?.removeAnimation(forKey: key)
        glass?.layer?.removeAnimation(forKey: key)
    }

    func detach() {
        shadow.removeFromSuperview()
        materialSeat.removeFromSuperview()
        glass?.isHidden = false
    }
}

struct NativeMokuShellAnimation {
    let key: String
    let duration: TimeInterval
    var timingFunction: CAMediaTimingFunction?
    var holdsEndpoint = false

    func apply(_ layer: CALayer, _ tracks: [(String, [Any])], additive: Bool = false) {
        let group = CAAnimationGroup()
        group.animations = tracks.map { property, values in
            let track = CAKeyframeAnimation(keyPath: property)
            track.values = values
            track.duration = duration
            track.isAdditive = additive
            return track
        }
        group.duration = duration
        group.timingFunction = timingFunction
        group.isRemovedOnCompletion = !holdsEndpoint
        group.fillMode = holdsEndpoint ? .both : .backwards
        layer.add(group, forKey: key)
    }
}

/// The backing material travels separately from the already fitted native
/// document. The root remains the same between presses, including Voice ink.
struct NativeMokuBarGlass<Content: View>: NSViewRepresentable {
    let material: NativeMokuBarMaterial
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.wantsLayer = true
        material.glass = host
        return host
    }
    func updateNSView(_ view: NSHostingView<Content>, context: Context) {
        view.rootView = content
    }
}

private final class BarMaterialSeat: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: CGPoint) -> NSView? { nil }
}

private struct BarBackdrop: View {
    var body: some View {
        Color.clear.glassEffect(.regular.interactive(), in: NativeMokuCapsuleLayout.shape)
            .environment(\.colorScheme, .dark)
    }
}
