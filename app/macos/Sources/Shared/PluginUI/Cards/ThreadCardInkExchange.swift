import AppKit
import CoreImage
import QuartzCore
import SwiftUI

/// The semantic text remains the layout strut. These two display-only hosts
/// reuse its SwiftUI glyphs, line limits, raster tier and final size proposal.
struct ThreadCardInkExchange<Ink: View>: NSViewRepresentable {
    enum Effect { case title, excerpt }

    let effect: Effect
    let start: CFTimeInterval
    let previous: Ink
    let incoming: Ink

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        let environment = context.environment
        func hosted(_ ink: Ink) -> AnyView {
            AnyView(ink.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .environment(\.self, environment))
        }
        view.previous.host.rootView = hosted(previous)
        view.incoming.host.rootView = hosted(incoming)
        view.effect = effect
        view.start = start
        view.needsLayout = true
    }

    final class InkPlane: NSView {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.autoresizingMask = [.width, .height]
            addSubview(host)
        }
        required init?(coder: NSCoder) { nil }
    }

    final class Surface: NSView {
        let previous = InkPlane()
        let incoming = InkPlane()
        var effect: Effect = .excerpt
        var start: CFTimeInterval = 0
        private var submittedStart: CFTimeInterval?
        private var submittedSize: CGSize?

        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            addSubview(incoming)
            addSubview(previous)
            setAccessibilityHidden(true)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            guard bounds.width > 0, bounds.height > 0, start > 0,
                  submittedStart != start || submittedSize != bounds.size else { return }
            submittedStart = start
            submittedSize = bounds.size
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            for plane in [incoming, previous] {
                let outgoing = plane === previous
                plane.frame = bounds
                guard let layer = plane.layer else { continue }
                switch effect {
                case .excerpt:
                    let move = CABasicAnimation()
                    move.duration = 0.28
                    move.beginTime = layer.convertTime(start, from: nil)
                    move.timingFunction = CAMediaTimingFunction(name: .linear)
                    move.fillMode = .backwards
                    layer.mask = ThreadCardInkMask.layer(in: layer.bounds, outgoing: outgoing,
                                                        mirrored: false, animation: move)
                case .title:
                    plane.layerUsesCoreImageFilters = true
                    animateTitle(layer, outgoing: outgoing)
                }
            }
        }

        private func animateTitle(_ layer: CALayer, outgoing: Bool) {
            let begin = start + (outgoing ? 0 : 0.15 + NativeFrameRate.interval)
            let radius = "filters.cardTitleBlur.inputRadius"
            let blur = CIFilter(name: "CIGaussianBlur")!
            blur.name = "cardTitleBlur"
            blur.setValue(outgoing ? 2 : 0, forKey: kCIInputRadiusKey)
            layer.filters = [blur]
            func track(_ path: String, _ from: CGFloat, _ to: CGFloat) {
                layer.setValue(to, forKeyPath: path)
                let animation = CABasicAnimation(keyPath: path)
                animation.fromValue = from
                animation.toValue = to
                animation.duration = 0.15
                animation.beginTime = layer.convertTime(begin, from: nil)
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animation.fillMode = .backwards
                layer.add(animation, forKey: path)
            }
            track("opacity", outgoing ? 1 : 0, outgoing ? 0 : 1)
            track("transform.translation.y", outgoing ? 0 : 4, outgoing ? -4 : 0)
            track(radius, outgoing ? 0 : 2, outgoing ? 2 : 0)
        }
    }
}
