import AppKit
import QuartzCore
import SwiftUI

struct NativeSettingsTabIndicator: NSViewRepresentable {
    let section: String
    let targetX: CGFloat?

    func makeNSView(context: Context) -> IndicatorView { IndicatorView(frame: .zero) }

    func updateNSView(_ view: IndicatorView, context: Context) {
        view.move(to: targetX, section: section, reduceMotion: context.environment.accessibilityReduceMotion,
                  color: Color.primary.opacity(0.8).resolve(in: context.environment).cgColor)
    }

    final class IndicatorView: NSView {
        private let underline = CALayer()
        private var selected: String?
        private let animationKey = "settings.underline.travel"

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            underline.bounds = CGRect(x: 0, y: 0, width: 18, height: 2)
            underline.cornerRadius = 1
            underline.isHidden = true
            layer?.addSublayer(underline)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func move(to target: CGFloat?, section: String, reduceMotion: Bool, color: CGColor) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            underline.backgroundColor = color
            guard let target else { return }
            let oldSelection = selected
            selected = section
            underline.isHidden = false
            if reduceMotion { underline.removeAnimation(forKey: animationKey) }
            guard underline.position.x != target || underline.position.y != 1 else { return }

            // Both the AX frames and this layer use the button's local anchor.
            // The horizontal scroller therefore carries the underline with its tab.
            let start = underline.presentation()?.position.x ?? underline.position.x
            let traveling = underline.animation(forKey: animationKey) != nil
            underline.position = CGPoint(x: target, y: 1)
            guard oldSelection != nil, oldSelection != section || traveling,
                  !reduceMotion, window != nil, start != target else { return }

            let spring = CASpringAnimation(perceptualDuration: 0.22, bounce: 0)
            spring.keyPath = "position.x"
            spring.fromValue = start
            spring.toValue = target
            spring.duration = spring.settlingDuration
            underline.add(spring, forKey: animationKey)
        }
    }
}
