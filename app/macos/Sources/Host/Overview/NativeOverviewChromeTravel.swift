import AppKit
import ChiefPluginUI
import QuartzCore
import SwiftUI

/// The stationary geometry is also the interactive geometry. A reading visit
/// closes input before moving the live glass and reopens it at rest.
struct OverviewChromeTravel<Content: View>: NSViewRepresentable {
    let edge: Edge
    let interactive: Bool
    let travel: NativeReadingPageMotion.ParentTravel?
    let content: Content

    func makeNSView(context: Context) -> OverviewChromeTravelSurface { OverviewChromeTravelSurface() }

    func updateNSView(_ view: OverviewChromeTravelSurface, context: Context) {
        let root = content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .top ? .top : .leading)
            .coordinateSpace(name: "workspace")
            .coordinateSpace(name: OverviewTagActivityIndicator.Space.workspace)
            .environment(\.overviewChromeHitRegions, view.controls)
            .environment(\.self, context.environment)
        view.hosting.rootView = AnyView(root)
        view.present(edge: edge, interactive: interactive, travel: travel)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: OverviewChromeTravelSurface, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class OverviewChromeTravelSurface: NSView {
    let controls = NativeCanvasInputRegions()
    let hosting = NSHostingView(rootView: AnyView(EmptyView()))
    private var interactive: Bool?
    private var submitted: NativeReadingPageMotion.ParentTravel?

    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.wantsLayer = true
        addSubview(hosting)
    }
    required init?(coder: NSCoder) { nil }

    func present(edge: Edge, interactive: Bool, travel: NativeReadingPageMotion.ParentTravel?) {
        guard let layer = hosting.layer else { return }
        let changed = self.interactive != interactive || submitted != travel
        self.interactive = interactive
        guard changed else { return }
        submitted = travel
        let visible = travel?.returning ?? interactive
        let vertical = edge == .top
        let key = vertical ? "transform.translation.y" : "transform.translation.x"
        // Convert the authored top-left offset into the parent layer's coordinates.
        let origin = convertToLayer(CGPoint.zero)
        let covered = convertToLayer(CGPoint(x: vertical ? 0 : -16, y: vertical ? -16 : 0))
        let displacement = vertical ? covered.y - origin.y : covered.x - origin.x
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: key)
        layer.opacity = interactive || travel != nil ? 1 : 0
        layer.setValue(visible ? 0 : displacement, forKeyPath: key)
        travel?.animate(layer, keyPath: key, visible: 0, covered: displacement)
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        hosting.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // NSHostingView accepts even clear space. Pass the gaps between
        // the live controls through to the canvas and window drag region.
        guard interactive == true, let hit = super.hitTest(point) else { return nil }
        // The live capsule decides its own hit at the presented edge, which
        // can lie outside its accessibility button during a width transition.
        if hit is OverviewTagPointerPress.PressView { return hit }
        guard let window, let superview, controls.contains(superview.convert(point, to: nil), in: window)
        else { return nil }
        return hit
    }

    override func accessibilityChildren() -> [Any]? {
        interactive == true ? super.accessibilityChildren() : []
    }
}

extension EnvironmentValues {
    @Entry var overviewChromeHitRegions: NativeCanvasInputRegions?
}

struct OverviewChromeHitRegion: ViewModifier {
    @Environment(\.overviewChromeHitRegions) private var regions

    func body(content: Content) -> some View {
        if let regions { content.nativeCanvasNavigationRegion(in: regions) }
        else { content }
    }
}
