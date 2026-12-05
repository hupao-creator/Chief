import AppKit
import ChiefPluginUI
import QuartzCore
import SwiftUI

let rolePanelContentInset: CGFloat = 22

/// The backplate and the ink aperture use the same presented dimensions.
struct RolePanelPresentation: ViewModifier, @preconcurrency Animatable {
    var size: CGSize
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var animatableData: CGSize.AnimatableData {
        get { size.animatableData }
        set { size.animatableData = newValue }
    }

    func body(content: Content) -> some View {
        let size = size
        let compact = compact
        let reduceMotion = reduceMotion
        let width = reduceMotion ? nil : size.width
        let height = reduceMotion ? nil : size.height
        let shape = RoundedRectangle(cornerRadius: reduceMotion ? 26 : min(26, size.height / 2),
                                     style: .continuous)
        return content
            .visualEffect { ink, layout in
                if reduceMotion { return ink.opacity(1) }
                guard size.width > 0, size.height > 0 else { return ink.opacity(0) }
                let target = layout.size
                let progress: CGFloat
                if compact {
                    // Bring the Add Role label back near the end of the fold.
                    let fit = min(target.width / size.width, target.height / size.height)
                    progress = (fit - 0.75) / 0.25
                } else {
                    // Wait until the aperture reaches the controls' inset on both axes.
                    let uncoveredInset = max((target.width - size.width) / 2, target.height - size.height)
                    progress = 1 - uncoveredInset / rolePanelContentInset
                }
                return ink.opacity(min(1, max(0, progress)))
            }
            .mask(alignment: .top) {
                shape.frame(width: width, height: height)
            }
            .background(alignment: .top) {
                Color.clear
                    .frame(width: width, height: height)
                    .nativeRegularCardGlass(in: shape, opaque: Color(nsColor: .windowBackgroundColor))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
            // The size is already interpolated by this modifier. Its children
            // must use that sample directly instead of starting their own tracks.
            .transaction { $0.animation = nil }
    }
}

/// Fade in a newly generated roster member without replacing its control.
struct RoleInkReveal: NSViewRepresentable {
    let arrival: CFTimeInterval
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.update(arrival: arrival, reduced: reduced)
    }

    final class Surface: NSView {
        private let ink = CALayer()
        private var previousArrival: CFTimeInterval?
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
        func update(arrival: CFTimeInterval, reduced: Bool) {
            let changed = previousArrival != arrival
            previousArrival = arrival
            if reduced { ink.removeAnimation(forKey: "role.ink"); return }
            let duration = 0.32
            guard changed, CACurrentMediaTime() - arrival < duration else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = duration
            fade.beginTime = ink.convertTime(arrival, from: nil)
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ink.add(fade, forKey: "role.ink")
        }
    }
}
