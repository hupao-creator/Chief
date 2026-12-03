import AppKit
import QuartzCore
import SwiftUI

/// Each extension owns one native host for its visit, including interruptions.
struct ThreadCardExtensionPlanes: NSViewRepresentable {
    struct Cell {
        let kind: ThreadCardExtensionKind
        let frame: CGRect
        let insertion: CGPoint
        let content: AnyView
    }
    let initialStructure: String
    let structure: String
    let cells: [Cell]
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.threadCardAnimationVisibility) private var visibility

    init(initialStructure: String, structure: String, cells: [Cell]) {
        self.initialStructure = initialStructure
        self.structure = structure
        self.cells = cells
    }

    func makeNSView(context: Context) -> Area { Area(initialStructure) }
    func updateNSView(_ view: Area, context: Context) {
        let visible = scenePhase != .background && visibility?.isVisible != false
        view.present(cells, structure: structure, environment: context.environment, visible: visible)
    }
    static func dismantleNSView(_ view: Area, coordinator: ()) { view.clear() }

    final class Area: NSView {
        private var carriers: [ThreadCardExtensionKind: Carrier] = [:]
        private var structure: String

        init(_ initialStructure: String) {
            structure = initialStructure
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            // The extension plane also spans the identity area and empty cells.
            return hit === self ? nil : hit
        }

        func present(_ cells: [Cell], structure: String, environment: EnvironmentValues, visible: Bool) {
            let changed = self.structure != structure
            let animated = changed && visible
            self.structure = structure
            let present = Set(cells.map(\.kind))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            for cell in cells {
                let existing = carriers[cell.kind]
                let carrier = existing ?? Carrier()
                let wasRetiring = carrier.retiring
                carrier.retirement = nil
                carrier.setAccessibilityHidden(false)
                if existing == nil {
                    carriers[cell.kind] = carrier
                    addSubview(carrier)
                }
                carrier.host.rootView = AnyView(cell.content.transformEnvironment(\.self) { values in
                    let accessible = values.accessibilityEnabled
                    values = environment
                    values.accessibilityEnabled = accessible || values.accessibilityEnabled
                })
                let old = carrier.frame
                let changesFrame = old != cell.frame
                let layer = carrier.layer!
                let opacity = carrier.current("opacity")
                // Plain width/layout updates keep an existing entrance or retirement.
                if changesFrame {
                    carrier.frame = cell.frame
                    carrier.host.frame = carrier.bounds
                }
                if !visible {
                    layer.removeAllAnimations()
                    layer.opacity = 1
                } else if animated && (existing == nil || wasRetiring || changesFrame) {
                    let dx = existing == nil ? cell.insertion.x : old.minX - cell.frame.minX + carrier.current("transform.translation.x")
                    let dy = existing == nil ? cell.insertion.y : old.minY - cell.frame.minY + carrier.current("transform.translation.y")
                    carrier.animate("transform.translation.x", from: dx, to: 0)
                    carrier.animate("transform.translation.y", from: dy, to: 0)
                    carrier.animate("opacity", from: existing == nil ? 0 : opacity, to: 1)
                } else if wasRetiring {
                    layer.removeAllAnimations()
                    layer.opacity = 1
                }
            }
            for (kind, carrier) in carriers where !present.contains(kind) {
                if !visible || window == nil {
                    carrier.removeFromSuperview()
                    carriers.removeValue(forKey: kind)
                } else if !carrier.retiring {
                    let retirement = UUID()
                    carrier.retirement = retirement
                    carrier.setAccessibilityHidden(true)
                    CATransaction.begin()
                    CATransaction.setCompletionBlock { [weak self, weak carrier] in
                        Task { @MainActor in
                            guard let self, let carrier, carrier.retirement == retirement,
                                  self.carriers[kind] === carrier else { return }
                            carrier.removeFromSuperview()
                            self.carriers.removeValue(forKey: kind)
                        }
                    }
                    carrier.animate("opacity", from: carrier.current("opacity"), to: 0)
                    CATransaction.commit()
                }
            }
        }

        func clear() {
            for carrier in carriers.values { carrier.removeFromSuperview() }
            carriers.removeAll()
        }
    }

    private final class Carrier: NSView {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        var retirement: UUID?
        var retiring: Bool { retirement != nil }

        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            host.sizingOptions = []
            host.safeAreaRegions = []
            addSubview(host)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { retiring ? nil : super.hitTest(point) }

        func current(_ property: String) -> CGFloat {
            guard let layer else { return 0 }
            if let animation = layer.animation(forKey: property) as? CABasicAnimation {
                return (layer.presentation()?.value(forKeyPath: property) as? NSNumber)?.doubleValue
                    ?? (animation.fromValue as? NSNumber)?.doubleValue ?? 0
            }
            return (layer.value(forKeyPath: property) as? NSNumber)?.doubleValue ?? 0
        }

        func animate(_ property: String, from: CGFloat, to: CGFloat) {
            guard let layer else { return }
            layer.removeAnimation(forKey: property)
            layer.setValue(to, forKeyPath: property)
            guard from != to else { return }
            let track = CABasicAnimation(keyPath: property)
            track.fromValue = from
            track.toValue = to
            track.duration = 0.22
            track.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(track, forKey: property)
        }
    }
}
