import AppKit
import QuartzCore
import SwiftUI

/// One 200 ms entrance shared by live HTML, timeline ink and execution-list ink.
@MainActor
public final class NativeReadingEntranceOpacity {
    private var target: Float?
    private let key = "chief.reading.entrance"

    public init() {}

    public func apply(to layer: CALayer, visible: Bool, animated: Bool) {
        let next: Float = visible ? 1 : 0
        guard target != next || (!animated && layer.animation(forKey: key) != nil) else { return }
        let previous = target
        target = next

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: key)
        layer.opacity = next
        // A newly mounted, already readable document and a hidden or
        // interrupted visit settle immediately. Only first admission fades.
        if previous == 0 && visible && animated {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.2
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: key)
        }
        CATransaction.commit()
    }
}

private struct NativeReadingEntranceMask: NSViewRepresentable {
    let visible: Bool
    @Environment(\.scenePhase) private var scenePhase

    final class Surface: NSView {
        let fill = CALayer()
        let entrance = NativeReadingEntranceOpacity()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            fill.backgroundColor = CGColor(gray: 1, alpha: 1)
            layer?.addSublayer(fill)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fill.frame = bounds
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.entrance.apply(to: view.fill, visible: visible, animated: scenePhase == .active)
    }
}

extension View {
    /// Keep row IDs, preferences, focus and accessibility in the original tree.
    public func nativeReadingEntranceOpacity(visible: Bool) -> some View {
        mask { NativeReadingEntranceMask(visible: visible) }
    }
}
