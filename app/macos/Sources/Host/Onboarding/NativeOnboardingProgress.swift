import AppKit
import QuartzCore
import SwiftUI

struct NativeOnboardingProgress: NSViewRepresentable {
    let step: NativeOnboardingStep
    let active: Color
    let upcoming: Color
    static let width = CGFloat(NativeOnboardingStep.allCases.count * 28 + 4)

    func makeNSView(context: Context) -> OnboardingProgressView { OnboardingProgressView() }
    func updateNSView(_ view: OnboardingProgressView, context: Context) {
        view.select(step, active: NSColor(active), upcoming: NSColor(upcoming))
    }
}

@MainActor final class OnboardingProgressView: NSView {
    private let marks = NativeOnboardingStep.allCases.map { _ in CALayer() }
    private var selected: NativeOnboardingStep?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for mark in marks {
            mark.cornerRadius = 1.5
            layer?.addSublayer(mark)
        }
    }
    required init?(coder: NSCoder) { nil }

    func select(_ step: NativeOnboardingStep, active: NSColor, upcoming: NSColor) {
        let animate = selected != nil && selected != step
        selected = step
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var x: CGFloat = 0
        let appearance = NSAppearance(named: .darkAqua) ?? effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            for (index, mark) in marks.enumerated() {
                let width: CGFloat = index == step.rawValue ? 32 : 20
                let start = mark.presentation() ?? mark
                let oldFrame = start.frame
                let oldColor = start.backgroundColor
                mark.frame = CGRect(x: x, y: 0, width: width, height: 3)
                mark.backgroundColor = (index <= step.rawValue ? active : upcoming).cgColor
                if animate {
                    track(mark, "position.x", from: oldFrame.midX, to: mark.frame.midX)
                    track(mark, "bounds.size.width", from: oldFrame.width, to: width)
                    if let oldColor { track(mark, "backgroundColor", from: oldColor, to: mark.backgroundColor) }
                }
                x += width + 8
            }
        }
        CATransaction.commit()
    }

    private func track(_ mark: CALayer, _ key: String, from: Any, to: Any?) {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = OnboardingPanelStage.form.duration
        animation.timingFunction = OnboardingPanelStage.form.timing
        mark.add(animation, forKey: key)
    }
}
