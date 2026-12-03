import AppKit
import QuartzCore
import SwiftUI

struct OverviewRailSurface: NSViewRepresentable {
    let title: String
    let emoji: String
    let selected: Bool
    let unreadCount: Int
    let fittedWidth: CGFloat
    let maximumWidth: CGFloat
    let expanded: Bool
    let onHover: (Bool) -> Void
    let onCollapsed: () -> Void
    let onClick: () -> Void
    let onHold: (() -> Void)?
    @Environment(\.overviewSwipeActions) private var swipeActions

    func makeNSView(context: Context) -> RailView { RailView(frame: .zero) }

    func updateNSView(_ view: RailView, context: Context) {
        let env = context.environment
        view.swipeRegions = swipeActions?.regions
        view.enabled = env.isEnabled
        view.onClick = onClick
        view.onHold = onHold
        view.onHover = onHover
        if !env.isEnabled { view.cancelPress() }
        view.configure(self, environment: env)
    }

    static func dismantleNSView(_ view: RailView, coordinator: ()) {
        view.retire()
    }

    final class RailView: OverviewTagPointerPress.PressView {
        private let selectedGlass = NSHostingView(rootView: AnyView(EmptyView()))
        private let glass = NSHostingView(rootView: AnyView(EmptyView()))
        private let titleClip = FlippedView()
        private let badgeSeat = FlippedView()
        private let titleHost = NSHostingView(rootView: AnyView(EmptyView()))
        private let badgeHost = NSHostingView(rootView: AnyView(EmptyView()))
        private let aperture = CALayer()
        private let diameter = OverviewTagMetrics.railDiameter
        private let inset = OverviewTagMetrics.railHoverInset
        private var fittedWidth: CGFloat = 0
        private var expanded = false
        private var revision = 0
        private var style: Style?
        private var tracking: NSTrackingArea?
        private var hovering = false
        var onHover: ((Bool) -> Void)?

        private struct Style: Equatable {
            let title: String
            let emoji: String
            let selected: Bool
            let count: Int
            let scheme: ColorScheme
            let contrast: ColorSchemeContrast
            let opaque: Bool
        }

        override var isFlipped: Bool { true }

        override init(frame: CGRect) {
            super.init(frame: frame)
            wantsLayer = true
            clipsToBounds = false
            for host in [glass, selectedGlass, titleHost, badgeHost] {
                host.sizingOptions = []
                host.safeAreaRegions = []
                host.wantsLayer = true
            }
            for seat in [titleClip, badgeSeat] {
                seat.wantsLayer = true
                seat.clipsToBounds = false
            }
            addSubview(glass)
            addSubview(selectedGlass)
            addSubview(titleClip)
            addSubview(badgeSeat)
            titleClip.addSubview(titleHost)
            badgeSeat.addSubview(badgeHost)
            aperture.anchorPoint = .zero
            aperture.backgroundColor = CGColor(gray: 0, alpha: 1)
            titleClip.layer?.mask = aperture
        }

        required init?(coder: NSCoder) { nil }

        func retire() {
            revision += 1
            onHover = nil
            cancelPress()
        }

        override var pressBounds: CGRect {
            let displayed = aperture.presentation() ?? aperture
            return CGRect(x: inset, y: 0, width: diameter + displayed.bounds.width, height: diameter)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp,
                .mouseEnteredAndExited, .mouseMoved], owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { track(event) }
        override func mouseMoved(with event: NSEvent) { track(event) }
        override func mouseExited(with event: NSEvent) { setHover(false) }

        private func track(_ event: NSEvent) {
            setHover(enabled && pressBounds.insetBy(dx: -inset, dy: 0).contains(convert(event.locationInWindow, from: nil)))
        }

        private func setHover(_ inside: Bool) {
            guard hovering != inside else { return }
            hovering = inside
            onHover?(inside)
        }

        func configure(_ control: OverviewRailSurface, environment: EnvironmentValues) {
            let width = control.fittedWidth
            let nextStyle = Style(title: control.title, emoji: control.emoji, selected: control.selected,
                count: control.unreadCount, scheme: environment.colorScheme, contrast: environment.colorSchemeContrast,
                opaque: environment.accessibilityReduceTransparency)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if style?.emoji != nextStyle.emoji || style?.scheme != nextStyle.scheme ||
                style?.contrast != nextStyle.contrast || style?.opaque != nextStyle.opaque {
                // Switching native tint may replace the material's backing layers. Give each
                // appearance a stable host so selection preserves the submitted edge animations.
                for (host, tinted) in [(glass, false), (selectedGlass, true)] {
                    host.rootView = AnyView(GlassEffectContainer {
                        Color.clear.modifier(OverviewTagGlass(glass: .clear, selected: tinted, emoji: control.emoji))
                    }.environment(\.self, environment))
                }
            }
            glass.alphaValue = control.selected ? 0 : 1
            selectedGlass.alphaValue = control.selected ? 1 : 0
            if style != nextStyle {
                titleHost.rootView = AnyView(OverviewTagTitle(title: control.title)
                    .modifier(OverviewCanvasLabelEdge()).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .environment(\.self, environment))
                badgeHost.isHidden = control.unreadCount == 0
                badgeHost.rootView = AnyView(Color.clear.overlay(alignment: .topTrailing) {
                    OverviewTagUnreadBadge(count: control.unreadCount)
                }.padding(.vertical, inset).environment(\.self, environment))
                style = nextStyle
            }
            // Give short titles their full single-line proposal. Rounding the fitted capsule to
            // a backing pixel can otherwise make SwiftUI truncate the last glyph before the inset.
            titleClip.frame = CGRect(x: inset + diameter, y: 0,
                width: max(0, control.maximumWidth - diameter - OverviewTagMetrics.labelInset * OverviewTagMetrics.tagScale),
                height: diameter)
            titleHost.frame = titleClip.bounds
            let resized = fittedWidth != width
            guard resized || expanded != control.expanded else { return }
            let wasPlaced = fittedWidth > 0
            let animate = wasPlaced && window != nil && expanded != control.expanded
            fittedWidth = width
            expanded = control.expanded
            revision += 1
            let ticket = revision
            let collapsed = control.onCollapsed
            if animate {
                // Fitting the native glass needs its final layer geometry. SwiftUI is
                // still rendering its parent here; lay it out after this update.
                DispatchQueue.main.async { [weak self] in
                    guard let self, revision == ticket else { return }
                    place(animated: true, onCollapsed: collapsed)
                }
            } else {
                place(animated: false, onCollapsed: wasPlaced ? collapsed : nil)
            }
        }

        private func place(animated: Bool, onCollapsed: (() -> Void)?) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let from = pressBounds.width
            let fromOpacity = (aperture.presentation() ?? aperture).opacity
            let width = fittedWidth
            let didCollapse = expanded ? nil : onCollapsed
            clipGlassDuringMotion(animated)
            if animated || didCollapse != nil {
                let ticket = revision
                CATransaction.setCompletionBlock { [weak self] in
                    Task { @MainActor in
                        guard let self, self.revision == ticket else { return }
                        self.clipGlassDuringMotion(false)
                        // Keep the scroll viewport wide enough until its retreating corner settles.
                        didCollapse?()
                    }
                }
            }
            let target = expanded ? width : diameter

            fitGlass(glass, to: target, animated: animated)
            fitGlass(selectedGlass, to: target, animated: animated)
            badgeSeat.frame = CGRect(x: inset, y: -inset, width: width, height: diameter + 2 * inset)
            badgeHost.frame = badgeSeat.bounds

            let offset = target - width
            let badge = badgeSeat.layer!
            badge.sublayerTransform = CATransform3DMakeTranslation(offset, 0, 0)
            transition(badge, "sublayerTransform.translation.x", from: from - width, to: offset, animated: animated)
            aperture.bounds.size = CGSize(width: target - diameter, height: diameter)
            transition(aperture, "bounds.size.width", from: from - diameter, to: target - diameter, animated: animated)
            aperture.opacity = expanded ? 1 : 0
            transition(aperture, "opacity", from: CGFloat(fromOpacity), to: CGFloat(aperture.opacity), animated: animated)
        }

        private func clipGlassDuringMotion(_ moving: Bool) {
            // AppKit can install a hover highlight at its final width after the material
            // was fitted. Clip it to the moving face, then restore the native rim at rest.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for face in [glass, selectedGlass] {
                face.layer?.cornerRadius = moving ? diameter / 2 : 0
                face.clipsToBounds = moving
            }
            CATransaction.commit()
        }

        private func fitGlass(_ host: NSView, to target: CGFloat, animated: Bool) {
            var previous = [ObjectIdentifier: (width: CGFloat, x: CGFloat)]()
            if animated {
                visitGlass(host) { layer in
                    let displayed = layer.presentation() ?? layer
                    previous[ObjectIdentifier(layer)] = (displayed.bounds.width, displayed.position.x)
                }
            }
            host.frame = CGRect(x: inset, y: 0, width: target, height: diameter)
            if animated {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
            }
            // AppKit owns the material layout. Animate only
            // public layer geometry that actually moved, including the native rim and backdrop.
            visitGlass(host) { layer in
                let endWidth = layer.bounds.width, endX = layer.position.x
                let old = previous[ObjectIdentifier(layer)]
                transition(layer, "bounds.size.width", from: old?.width ?? endWidth, to: endWidth, animated: animated)
                transition(layer, "position.x", from: old?.x ?? endX, to: endX, animated: animated)
            }
        }

        private func visitGlass(_ host: NSView, _ body: (CALayer) -> Void) {
            func visit(_ layer: CALayer) {
                body(layer)
                for child in layer.sublayers ?? [] { visit(child) }
            }
            if let layer = host.layer { visit(layer) }
        }

        private func transition(_ layer: CALayer, _ property: String, from: CGFloat, to: CGFloat, animated: Bool) {
            let key = "overview.rail." + property
            guard animated, from != to else { layer.removeAnimation(forKey: key); return }
            let spring = CASpringAnimation(perceptualDuration: NativeMokuCapsuleLayout.overviewExpansionDuration, bounce: 0)
            spring.keyPath = property
            spring.fromValue = from
            spring.toValue = to
            spring.duration = spring.settlingDuration
            layer.add(spring, forKey: key)
        }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
