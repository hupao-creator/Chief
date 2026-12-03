import AppKit
import QuartzCore
import SwiftUI

/// A composited alpha mask keeps the original editor, its native responder,
/// coordinate spaces and accessibility children in their SwiftUI hierarchy.
struct NativeMokuInkMask: NSViewRepresentable {
    let opacity: CGFloat
    var duration = 0.12
    var delay = 0.0
    var easeOut = false
    var appearsFromClear = false
    var overviewEditor = false
    var onFadeOut: (@MainActor () -> Void)?
    @Environment(\.nativeMokuHorizontalTravel) private var travel

    final class Surface: NSView {
        let fill = CALayer()
        private var target: Float?
        private var generation = 0

        override init(frame: NSRect) {
            super.init(frame: frame)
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

        func update(_ mask: NativeMokuInkMask) {
            let value = Float(mask.opacity)
            guard target != value else { return }
            let start = target == nil ? (mask.appearsFromClear ? 0 : value) : fill.presentation()?.opacity ?? target ?? value
            target = value
            generation += 1
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if value == 0, let onFadeOut = mask.onFadeOut {
                let token = generation
                CATransaction.setCompletionBlock { [weak self] in
                    Task { @MainActor in
                        if self?.generation == token { onFadeOut() }
                    }
                }
            }
            fill.removeAnimation(forKey: "chief.ink")
            fill.opacity = value
            if start != value, mask.duration > 0 {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = start
                fade.toValue = value
                // Mounting the next page can delay the display transaction. Start
                // both the wait and fade when this animation reaches the compositor.
                fade.beginTime = mask.delay
                fade.fillMode = .backwards
                fade.duration = mask.duration
                fade.timingFunction = CAMediaTimingFunction(name: mask.easeOut ? .easeOut : .easeInEaseOut)
                let sequence = CAAnimationGroup()
                sequence.duration = mask.delay + mask.duration
                sequence.animations = [fade]
                fill.add(sequence, forKey: "chief.ink")
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.update(self)
        if overviewEditor { travel?.view?.historyReveal.editorInk = view }
    }
}

struct NativeMokuLayerInk<Artwork: View>: View {
    let opacity: CGFloat
    var duration = 0.12
    var delay = 0.0
    var easeOut = false
    var overviewEditor = false
    @ViewBuilder var artwork: Artwork

    var body: some View {
        artwork.mask {
            NativeMokuInkMask(opacity: opacity, duration: duration, delay: delay, easeOut: easeOut,
                              overviewEditor: overviewEditor)
        }
    }
}

/// The retiring message keeps its identity only until its ink clears. Only the
/// incoming message accepts input or appears in the accessibility tree.
struct NativeMokuMessageInk<Artwork: View>: View {
    let message: NativeMokuTalkMessage?
    let size: CGSize
    @ViewBuilder var artwork: (NativeMokuTalkMessage, CGSize) -> Artwork
    private struct Entry: Identifiable {
        let id: UUID
        var message: NativeMokuTalkMessage
        var size: CGSize

        // Consecutive dispatch notices exchange their glyphs inside one mounted capsule.
        func presents(_ next: NativeMokuTalkMessage?) -> Bool {
            message == next || (message.dispatch != nil && next?.dispatch != nil)
        }
    }
    @State private var entries: [Entry] = []

    var body: some View {
        ZStack(alignment: .bottom) {
            ForEach(entries) { entry in
                let visible = entry.presents(message)
                artwork(visible ? message ?? entry.message : entry.message, entry.size)
                    .frame(width: entry.size.width, height: entry.size.height, alignment: .leading)
                    .mask {
                        NativeMokuInkMask(opacity: visible ? 1 : 0,
                            duration: visible && entry.message.dispatch == nil ? 0.11 : 0.060,
                            delay: visible ? 0.060 : 0, appearsFromClear: true,
                            onFadeOut: { entries.removeAll { $0.id == entry.id } })
                    }
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
                    .transition(.identity)
            }
        }
        .onChange(of: message, initial: true) { _, next in
            guard let next else { return }
            if let index = entries.firstIndex(where: { $0.presents(next) }) {
                entries[index].message = next
            } else {
                entries.append(Entry(id: UUID(), message: next, size: size))
            }
        }
        .onChange(of: size) { _, size in
            if let index = entries.firstIndex(where: { $0.presents(message) }) { entries[index].size = size }
        }
    }
}

struct NativeMokuHoverShadow: NSViewRepresentable {
    let hovered: Bool

    final class Shadow: NSView {
        let caster = CALayer()
        let outside = CAShapeLayer()
        var shell: CGRect?
        private var target: CGFloat?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            caster.shadowColor = CGColor(gray: 0, alpha: 1)
            caster.shadowOpacity = 0.13
            caster.shadowOffset = CGSize(width: 0, height: -6)
            outside.fillRule = .evenOdd
            caster.mask = outside
            layer?.masksToBounds = false
            layer?.addSublayer(caster)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            caster.frame = bounds
            let rect = shell ?? caster.bounds
            let outline = Self.outline(rect)
            caster.shadowPath = outline
            outside.frame = caster.bounds
            outside.path = outsidePath(outline)
            CATransaction.commit()
        }
        static func outline(_ rect: CGRect) -> CGPath {
            Path(roundedRect: rect, cornerRadius: NativeMokuCapsuleLayout.cornerRadius, style: .continuous).cgPath
        }
        func outsidePath(_ outline: CGPath) -> CGPath {
            // The material and its highlight own every pixel inside the shell.
            let path = CGMutablePath()
            path.addRect(bounds.insetBy(dx: -64, dy: -64))
            path.addPath(outline)
            return path
        }
        func setRadius(_ radius: CGFloat) {
            guard target != radius else { return }
            let start = caster.presentation()?.shadowRadius ?? target
            target = radius
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            caster.removeAnimation(forKey: "chief.hover")
            caster.shadowRadius = radius
            if let start, start != radius {
                let fade = CABasicAnimation(keyPath: "shadowRadius")
                fade.fromValue = start
                fade.toValue = radius
                fade.duration = 0.12
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                caster.add(fade, forKey: "chief.hover")
            }
            CATransaction.commit()
        }
    }
    func makeNSView(context: Context) -> Shadow { Shadow() }
    func updateNSView(_ view: Shadow, context: Context) {
        view.setRadius(hovered ? 17 : 13)
    }
}
