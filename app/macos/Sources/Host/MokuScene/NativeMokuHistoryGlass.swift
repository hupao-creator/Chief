import AppKit
import QuartzCore
import SwiftUI

/// A window-sized plane keeps the travelling material independent of SwiftUI's
/// per-frame size proposals. Only one material is visible at a time.
struct NativeMokuHistoryGlass: NSViewRepresentable {
    let surface: CGRect
    let canvas: CGSize
    let envelope: CGSize
    let animates: Bool
    let regions: NativeOverviewSwipeRegions
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.nativeMokuHorizontalTravel) private var travel

    func makeNSView(context: Context) -> MaterialView { MaterialView() }
    func updateNSView(_ view: MaterialView, context: Context) {
        view.attach(to: travel?.view)
        view.setOpaque(opaque)
        view.present(surface, in: canvas, envelope: envelope, animates: animates)
        if let host = travel?.view { regions.historyHost = host }
    }
    static func dismantleNSView(_ view: MaterialView, coordinator: ()) { view.detach() }

    @MainActor final class MaterialView: NSView {
        private let carrier = NSView()
        private let glass = NSHostingView(rootView: NativeMokuCapsuleGlass<EmptyView>(drawsRim: false))
        private let aperture = CALayer()
        private let rim = CAGradientLayer()
        private let rimStroke = CALayer()
        private let spring = Spring(duration: NativeMokuCapsuleLayout.overviewExpansionDuration, bounce: 0)
        private weak var travel: MokuHorizontalTravelView?
        private var destination = CGRect.null
        private var travelling = false
        private var windowSize = CGSize.zero
        private var revision = 0
        private var forceOpaque = false
        private var previousEnvelope = CGSize.zero

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            carrier.wantsLayer = true
            glass.sizingOptions = []
            glass.safeAreaRegions = []
            addSubview(carrier)
            carrier.addSubview(glass)
            aperture.backgroundColor = NSColor.black.cgColor
            aperture.cornerRadius = NativeMokuCapsuleLayout.cornerRadius
            aperture.cornerCurve = .continuous
            aperture.anchorPoint = CGPoint(x: 0.5, y: 1) // The shared Dock surface is flipped.
            // Scaling a 648pt host down to 44pt also shrinks its 0.8pt
            // stroke. Give the original lower highlight its own bounds so
            // its thickness stays in window points throughout the trip.
            rim.anchorPoint = CGPoint(x: 0.5, y: 0)
            rim.startPoint = CGPoint(x: 0.5, y: 1)
            rim.endPoint = CGPoint(x: 0.5, y: 0)
            rim.colors = [NSColor.white.withAlphaComponent(0).cgColor,
                          NSColor.white.withAlphaComponent(NativeMokuCapsuleLayout.Rim.opacity).cgColor]
            rim.locations = [NSNumber(value: NativeMokuCapsuleLayout.Rim.start), 1]
            rimStroke.anchorPoint = .zero
            rimStroke.cornerRadius = aperture.cornerRadius
            rimStroke.cornerCurve = .continuous
            rimStroke.borderWidth = NativeMokuCapsuleLayout.Rim.width
            rimStroke.borderColor = NSColor.white.cgColor
            rim.mask = rimStroke
            rim.zPosition = 1
            layer?.addSublayer(rim)
            carrier.isHidden = true
            rim.isHidden = true
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func attach(to host: MokuHorizontalTravelView?) {
            guard host !== travel else { return }
            detach()
            travel = host
            destination = .null
        }

        func detach() {
            revision += 1
            travel?.endHistoryFlight(aperture: aperture)
            travelling = false
            carrier.isHidden = true
            rim.isHidden = true
            travel = nil
        }

        func setOpaque(_ opaque: Bool) {
            guard forceOpaque != opaque else { return }
            forceOpaque = opaque
            glass.rootView = NativeMokuCapsuleGlass(forceOpaque: opaque, drawsRim: false)
        }

        func present(_ rect: CGRect, in canvas: CGSize, envelope: CGSize, animates: Bool) {
            guard !rect.isEmpty, envelope.width > 0, envelope.height > 0 else {
                if !destination.isNull {
                    detach()
                    destination = .null
                }
                return
            }
            guard rect != destination || canvas != windowSize || envelope != previousEnvelope,
                  let material = carrier.layer else { return }
            let placed = !destination.isNull && canvas == windowSize && envelope == previousEnvelope &&
                destination.midX == rect.midX && destination.maxY == rect.maxY
            var old = destination.size
            let pivot = CGPoint(x: rect.midX, y: canvas.height - rect.maxY)
            destination = rect
            windowSize = canvas
            previousEnvelope = envelope
            revision += 1
            let token = revision
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            aperture.position = CGPoint(x: rect.midX, y: rect.maxY)
            rim.position = pivot
            rim.contentsScale = window?.backingScaleFactor ?? 2
            rimStroke.contentsScale = rim.contentsScale
            guard placed, animates, let travel, let seat = travel.historySeat, seat.window === window else {
                settle(rect.size, at: pivot)
                return
            }
            if !travelling {
                // A right-click can interrupt the ordinary editor's SwiftUI fold.
                if let size = seat.layer?.presentation()?.bounds.size, size.width > 0, size.height > 0 {
                    old = size
                }
                for layer in [aperture, rim, rimStroke] { layer.bounds = CGRect(origin: .zero, size: old) }
                travelling = true
                travel.beginHistoryFlight(aperture: aperture)
                carrier.isHidden = false
                rim.isHidden = false
                fit(envelope, at: pivot)
                material.transform = CATransform3DMakeScale(old.width / envelope.width, old.height / envelope.height, 1)
            }
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor in
                    guard let self, self.revision == token else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.settle(rect.size, at: pivot)
                    CATransaction.commit()
                }
            }
            // Keep one positive model pose throughout a flight. Each new
            // displacement starts at zero on the render server and carries the
            // old motion through a delayed commit. Rebase only after settling.
            for (dimension, scale, delta, span) in [
                ("bounds.size.width", "transform.scale.x", rect.width - old.width, envelope.width),
                ("bounds.size.height", "transform.scale.y", rect.height - old.height, envelope.height)
            ] where delta != 0 {
                for layer in [aperture, rim, rimStroke] { offset(layer, dimension, by: delta) }
                offset(material, scale, by: delta / span)
            }
        }

        private func settle(_ size: CGSize, at pivot: CGPoint) {
            travelling = false
            for layer in [aperture, rim, rimStroke] {
                layer.bounds = CGRect(origin: .zero, size: size)
                layer.removeAllAnimations()
            }
            carrier.layer?.removeAllAnimations()
            fit(size, at: pivot)
            // The ordinary shadow and pointer margins extend past the settled
            // material. Only an in-flight shell needs to clip the live controls.
            travel?.endHistoryFlight(aperture: aperture)
            carrier.isHidden = true
            rim.isHidden = true
        }

        private func fit(_ size: CGSize, at pivot: CGPoint) {
            guard let material = carrier.layer else { return }
            material.transform = CATransform3DIdentity
            carrier.frame = CGRect(x: pivot.x - size.width / 2, y: pivot.y, width: size.width, height: size.height)
            material.anchorPoint = CGPoint(x: 0.5, y: 0)
            material.position = pivot
            glass.frame = CGRect(origin: .zero, size: size)
        }

        private func offset(_ layer: CALayer, _ key: String, by delta: CGFloat) {
            let animation = CASpringAnimation(keyPath: key)
            animation.mass = spring.mass
            animation.stiffness = spring.stiffness
            animation.damping = spring.damping
            animation.duration = spring.settlingDuration
            animation.fromValue = 0
            animation.toValue = delta
            animation.isAdditive = true
            animation.isRemovedOnCompletion = false
            animation.fillMode = .both
            layer.add(animation, forKey: nil)
        }
    }

    /// Resting glass follows the Bar's actual SwiftUI bounds and draws its
    /// original rim, including during ordinary composer-only transitions.
    struct RestingSeat: NSViewRepresentable {
        @Environment(\.nativeMokuHorizontalTravel) private var travel
        @Environment(\.accessibilityReduceTransparency) private var opaque

        func makeNSView(context: Context) -> SeatView { SeatView() }
        func updateNSView(_ seat: SeatView, context: Context) {
            if let host = travel?.view, host.historySeat !== seat { host.historySeat = seat }
            if seat.material.rootView.forceOpaque != opaque {
                seat.material.rootView = NativeMokuCapsuleGlass(forceOpaque: opaque)
            }
        }
    }

    final class SeatView: NSView {
        let material = NSHostingView(rootView: NativeMokuCapsuleGlass<EmptyView>())
        override init(frame: NSRect) {
            super.init(frame: frame)
            material.sizingOptions = []
            material.safeAreaRegions = []
            addSubview(material)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            if material.frame != bounds { material.frame = bounds }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
