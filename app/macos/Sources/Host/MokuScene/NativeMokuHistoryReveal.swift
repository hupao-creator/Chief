import AppKit
import ChiefPluginUI
import QuartzCore
import SwiftUI

/// All frames use the Dock host's flipped coordinate space. The reader and
/// composer already have their measured destination layout when a visit opens.
struct NativeMokuHistorySeat: Equatable {
    var visit: UUID?
    var inputExpanded: Bool
    var reading: Bool
    var shell: CGRect
    var face: CGPoint
    var viewport: CGSize
    var accessory: CGRect?
    var available: Bool
    var opaque: Bool
    var hovered: Bool
}

@MainActor final class NativeMokuHistoryReveal {
    weak var glass: NSView? {
        didSet { glass?.isHidden = materialSeat.superview != nil }
    }
    private let materialHost = NSHostingView(rootView: HistoryBackdrop())
    private let materialSeat = HistoryMaterialSeat()
    private let shadow = NativeMokuHoverShadow.Shadow()
    private let paintSeat = HistoryMaterialSeat()
    private let tint = CAGradientLayer()
    private let rim = CAGradientLayer()
    private let line = CAShapeLayer()
    private let materialClip = CALayer()
    private let aperture = CALayer()
    private let opening = CALayer()
    private let accessory = CALayer()
    private weak var content: CALayer?
    private weak var face: CALayer?
    weak var editorInk: NativeMokuInkMask.Surface?
    private weak var editorLayer: CALayer?
    private let editorAperture = CALayer()
    private var departure: (shell: CGRect, face: CGPoint)?
    private var previous: NativeMokuHistorySeat?
    private var sequence = 0
    private(set) var active = false
    private let key = "chief.history.reveal"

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
        aperture.addSublayer(opening)
        aperture.addSublayer(accessory)
        for layer in [opening, accessory] {
            layer.backgroundColor = CGColor(gray: 0, alpha: 1)
            layer.cornerCurve = .continuous
        }
    }

    private func placeMaterial(_ seat: NativeMokuHistorySeat, hosting: NSView) {
        guard seat.available, seat.accessory == nil, !seat.shell.isEmpty,
              let parent = hosting.superview else {
            shadow.removeFromSuperview()
            materialSeat.removeFromSuperview()
            glass?.isHidden = false
            return
        }
        if materialSeat.superview !== parent {
            parent.addSubview(materialSeat, positioned: .below, relativeTo: hosting)
            parent.addSubview(shadow, positioned: .below, relativeTo: materialSeat)
        }
        glass?.isHidden = true
        shadow.frame = hosting.frame
        let shadowRect = shadow.convertToLayer(shadow.convert(seat.shell, from: hosting))
        if shadow.shell != shadowRect {
            shadow.shell = shadowRect
            shadow.needsLayout = true
            shadow.layoutSubtreeIfNeeded()
        }
        shadow.setRadius(seat.hovered ? 17 : 13)
        materialSeat.frame = hosting.frame
        paintSeat.frame = materialSeat.bounds
        let frame = materialSeat.convert(seat.shell, from: hosting)
        if materialHost.frame != frame {
            materialHost.frame = frame
            materialHost.layoutSubtreeIfNeeded()
        }
        let rect = paintSeat.convertToLayer(paintSeat.convert(seat.shell, from: hosting))
        tint.frame = rect
        tint.cornerRadius = radius(rect.size)
        materialHost.isHidden = seat.opaque
        tint.opacity = seat.opaque ? 1 : 0.97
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

    func update(_ next: NativeMokuHistorySeat, hosting: NSView) {
        guard previous != next, let rendered = hosting.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        placeMaterial(next, hosting: hosting)
        let old = previous
        previous = next
        guard let old, old.available && next.available, old.viewport == next.viewport,
              !old.shell.isEmpty, !next.shell.isEmpty, old.visit != next.visit || old.inputExpanded != next.inputExpanded || active && old.shell != next.shell else {
            if active && (old?.viewport != next.viewport || !next.available) { stop() }
            return
        }
        // The previous track can still be on screen when Escape or another
        // secondary press arrives. Start the next leg at its displayed bounds.
        let source = active ? opening.presentation()?.frame ?? old.shell : old.shell
        var sourceFace = old.face
        if active, let departure {
            let width = old.shell.width - departure.shell.width
            let height = old.shell.height - departure.shell.height
            let t = abs(width) >= abs(height) && width != 0 ? (source.width - departure.shell.width) / width
                : height != 0 ? (source.height - departure.shell.height) / height : 1
            sourceFace = CGPoint(x: departure.face.x + (old.face.x - departure.face.x) * t,
                                 y: departure.face.y + (old.face.y - departure.face.y) * t)
        }
        stop()
        guard source != next.shell else { return }

        departure = (source, sourceFace)
        let token = sequence
        let spring = Spring.smooth(duration: NativeMokuCapsuleLayout.overviewExpansionDuration)
        let duration = next.reading ? NativeReadingPageTiming.duration : max(NativeMokuCapsuleLayout.overviewExpansionDuration, spring.settlingDuration)
        let intervals = Int(ceil(duration * 120))
        let progress = (0...intervals).map { index in
            next.reading ? Double(index) / Double(intervals) : index == intervals ? 1 : spring.value(target: 1.0, time: duration * Double(index) / Double(intervals))
        }
        func interpolate(_ a: CGFloat, _ b: CGFloat, _ p: Double) -> CGFloat { a + (b - a) * p }
        let frames = progress.map { p in
            CGRect(x: interpolate(source.minX, next.shell.minX, p), y: interpolate(source.minY, next.shell.minY, p),
                   width: interpolate(source.width, next.shell.width, p), height: interpolate(source.height, next.shell.height, p))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.sequence == token else { return }
                self.stop()
            }
        }
        func animate(_ layer: CALayer, _ tracks: [(String, [Any])], additive: Bool = false) {
            let group = CAAnimationGroup()
            group.animations = tracks.map { property, values in
                let track = CAKeyframeAnimation(keyPath: property)
                track.values = values
                track.duration = duration
                track.isAdditive = additive
                return track
            }
            group.duration = duration
            if next.reading { group.timingFunction = NativeReadingPageTiming.emphasizedOpening }
            group.fillMode = .backwards
            layer.add(group, forKey: key)
        }

        content = rendered
        active = true
        aperture.frame = rendered.bounds
        opening.frame = next.shell
        opening.cornerRadius = min(NativeMokuCapsuleLayout.cornerRadius, next.shell.height / 2, next.shell.width / 2)
        animate(opening, [
            ("bounds.size", frames.map(\.size)),
            ("position", frames.map { CGPoint(x: $0.midX, y: $0.midY) }),
            ("cornerRadius", frames.map { min(NativeMokuCapsuleLayout.cornerRadius, $0.height / 2, $0.width / 2) })
        ])
        if let orb = next.accessory {
            accessory.frame = orb
            accessory.cornerRadius = orb.height / 2
            accessory.isHidden = false
        } else { accessory.isHidden = true }
        rendered.mask = aperture
        if materialSeat.superview != nil {
            // A scale transform would stretch the corner and thicken the rim
            // during a tall history fold. Fit both paths at each sampled size.
            let poses = frames.map { paintSeat.convertToLayer(paintSeat.convert($0, from: hosting)) }
            let sizes = poses.map(\.size)
            let geometry: [(String, [Any])] = [("bounds.size", sizes), ("cornerRadius", sizes.map(radius)),
                ("position", poses.map { CGPoint(x: $0.midX, y: $0.midY) })]
            let shadowOutline = frames.map { NativeMokuHoverShadow.Shadow.outline(shadow.convertToLayer(shadow.convert($0, from: hosting))) }
            animate(shadow.caster, [("shadowPath", shadowOutline)])
            animate(shadow.outside, [("path", shadowOutline.map(shadow.outsidePath))])
            animate(tint, geometry)
            animate(materialClip, geometry)
            animate(rim, [("bounds.size", sizes)])
            animate(line, [("bounds.size", sizes), ("path", sizes.map(outline))])
        }
        if let glass = materialSeat.superview != nil ? materialHost : glass, let layer = glass.layer {
            let size = glass.convertToLayer(glass.convert(next.shell, from: hosting)).size
            let pivot = CGPoint(x: size.width * (0.5 - layer.anchorPoint.x),
                                y: size.height * (0.5 - layer.anchorPoint.y))
            func center(_ rect: CGRect) -> CGPoint {
                glass.convertToLayer(glass.convert(CGPoint(x: rect.midX, y: rect.midY), from: hosting))
            }
            let target = center(next.shell)
            animate(layer, [("transform", frames.map { rect in
                let point = center(rect)
                let sx = rect.width / next.shell.width
                let sy = rect.height / next.shell.height
                let dx = point.x - target.x + (1 - sx) * pivot.x
                let dy = point.y - target.y + (1 - sy) * pivot.y
                return CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), sx, sy, 1)
            })])
        }
        // The eyes cross the attachment seat while the editor is already legible.
        // Reveal artwork to their right without delaying the text or the Send seat.
        if next.inputExpanded, next.visit == nil, !next.reading,
           let editor = editorInk {
            let layer = editor.fill
            let width = max(editor.bounds.width, next.shell.width)
            editorAperture.anchorPoint = CGPoint(x: 0, y: 0)
            editorAperture.bounds = CGRect(x: 0, y: 0, width: width, height: editor.bounds.height)
            editorAperture.backgroundColor = CGColor(gray: 1, alpha: 1)
            let positions = progress.map { p in
                let x = interpolate(sourceFace.x, next.face.x, p) + 14
                return CGPoint(x: x - next.shell.minX, y: 0)
            }
            editorAperture.position = positions.last ?? .zero
            layer.mask = editorAperture
            editorLayer = layer
            animate(editorAperture, [("position", positions)])
        }
        if let view = characterFace(in: hosting), let eye = view.layer {
            face = eye
            let a = view.convertToLayer(view.convert(sourceFace, from: hosting))
            let b = view.convertToLayer(view.convert(next.face, from: hosting))
            animate(eye, [
                ("transform.translation.x", progress.map { (a.x - b.x) * (1 - $0) }),
                ("transform.translation.y", progress.map { (a.y - b.y) * (1 - $0) })
            ], additive: true)
        }
        CATransaction.commit()
    }

    private func characterFace(in view: NSView) -> NSView? {
        if let flip = view as? NativeMokuFlipSeat { return flip }
        if let seat = view as? NativeMokuCharacterCanvas, seat.seat == .face { return seat }
        for child in view.subviews {
            if let result = characterFace(in: child) { return result }
        }
        return nil
    }

    func stop() {
        sequence &+= 1
        guard active else { return }
        active = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [tint, rim, line, materialClip, shadow.caster, shadow.outside] { layer.removeAnimation(forKey: key) }
        materialHost.layer?.removeAnimation(forKey: key)
        if editorLayer?.mask === editorAperture { editorLayer?.mask = nil }
        editorAperture.removeAnimation(forKey: key)
        if content?.mask === aperture { content?.mask = nil }
        opening.removeAnimation(forKey: key)
        glass?.layer?.removeAnimation(forKey: key)
        face?.removeAnimation(forKey: key)
        CATransaction.commit()
    }

    func retire() {
        stop()
        shadow.removeFromSuperview()
        materialSeat.removeFromSuperview()
        glass?.isHidden = false
        previous = nil
    }
}

/// The backing material travels separately from the already fitted native
/// document. The root remains the same between presses, including Voice ink.
struct NativeMokuHistoryGlass<Content: View>: NSViewRepresentable {
    let reveal: NativeMokuHistoryReveal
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


private final class HistoryMaterialSeat: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: CGPoint) -> NSView? { nil }
}

private struct HistoryBackdrop: View {
    var body: some View {
        Color.clear.glassEffect(.regular.interactive(), in: NativeMokuCapsuleLayout.shape)
            .environment(\.colorScheme, .dark)
    }
}
