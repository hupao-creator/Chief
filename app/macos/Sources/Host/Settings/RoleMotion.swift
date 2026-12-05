import AppKit
import QuartzCore
import SwiftUI

enum CreationPhase: Equatable {
    case compact
    case editing(String, RoleStep)
    case generating(String)
}

/// Only the backplate changes scale. The controls keep their native layout and hit targets.
struct RolePanelBackdrop: NSViewRepresentable {
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.compact = compact
        view.reduced = reduceMotion
        view.glass.isHidden = opaque
        view.flat.isHidden = !opaque
        view.needsLayout = true
    }

    final class Surface: NSView {
        let glass = NSGlassEffectView()
        let flat = NSView()
        var compact = true
        var reduced = false
        private let plate = NSView()
        private var previousSize = CGSize.zero
        private var previousWidth: CGFloat = 0

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            clipsToBounds = false
            plate.wantsLayer = true
            plate.clipsToBounds = false
            flat.wantsLayer = true
            glass.style = .regular
            addSubview(plate)
            plate.addSubview(glass)
            plate.addSubview(flat)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func accessibilityChildren() -> [Any]? { [] }

        override func layout() {
            super.layout()
            guard bounds.width > 0, bounds.height > 0, let layer = plate.layer else { return }
            let width = compact ? min(112, bounds.width) : bounds.width
            let height = compact ? min(39, bounds.height) : bounds.height
            let target = CGSize(width: width, height: height)
            let current = layer.presentation()?.sublayerTransform ?? CATransform3DIdentity
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            plate.frame = CGRect(x: bounds.midX - width / 2, y: bounds.maxY - height, width: width, height: height)
            glass.frame = plate.bounds
            flat.frame = plate.bounds
            glass.cornerRadius = compact ? height / 2 : 26
            flat.layer?.cornerRadius = glass.cornerRadius
            flat.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            if reduced { layer.removeAnimation(forKey: "role.panel.size") }
            guard target != previousSize else { return }
            defer { previousSize = target; previousWidth = bounds.width }
            guard !reduced, previousSize != .zero, previousWidth == bounds.width, window != nil else {
                layer.removeAnimation(forKey: "role.panel.size")
                return
            }
            let sx = previousSize.width * current.m11 / width
            let sy = previousSize.height * current.m22 / height
            let pivot = CGPoint(x: width * (0.5 - layer.anchorPoint.x), y: height * (1 - layer.anchorPoint.y))
            let from = CGAffineTransform(translationX: pivot.x, y: pivot.y)
                .scaledBy(x: sx, y: sy).translatedBy(x: -pivot.x, y: -pivot.y)
            let spring = CASpringAnimation(keyPath: "sublayerTransform")
            spring.mass = 1
            spring.stiffness = 390
            spring.damping = 38
            spring.fromValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(from))
            spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            spring.duration = spring.settlingDuration
            layer.add(spring, forKey: "role.panel.size")
        }
    }
}

/// A compositor-owned opacity mask leaves keyboard focus and editable text in the original view tree.
struct RoleInkReveal: NSViewRepresentable {
    var phase: CreationPhase = .compact
    var arrival: CFTimeInterval? = nil
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.update(phase: phase, arrival: arrival, reduced: reduced)
    }

    final class Surface: NSView {
        private let ink = CALayer()
        private var previous: CreationPhase?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            ink.backgroundColor = CGColor(gray: 1, alpha: 1)
            layer?.addSublayer(ink)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ink.frame = bounds
            CATransaction.commit()
        }
        func update(phase: CreationPhase, arrival: CFTimeInterval?, reduced: Bool) {
            let first = previous == nil
            let changed = previous != phase
            previous = phase
            if reduced { ink.removeAnimation(forKey: "role.ink"); return }
            guard changed else { return }
            let now = CACurrentMediaTime()
            let duration = first ? 0.32 : 0.20
            let start = first ? (arrival ?? now - 1) : now
            guard now - start < duration else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = duration
            fade.beginTime = ink.convertTime(start, from: nil)
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ink.add(fade, forKey: "role.ink")
        }
    }
}
