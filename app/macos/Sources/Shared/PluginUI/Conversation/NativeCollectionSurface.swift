import AppKit
import QuartzCore
import SwiftUI

/// The carrier retains real AppKit controls and glass throughout a collection visit.
public enum NativeCollectionAppearance {
    case overview
    case member

    public static let memberExitDuration: TimeInterval = 0.16

    @MainActor public func setVisible(_ visible: Bool, on layer: CALayer, animated: Bool) {
        let modelOpacity = layer.opacity
        let opacity: Float = visible ? 1 : 0
        guard modelOpacity != opacity else { return }
        let presentation = layer.presentation()
        let startOpacity = presentation?.opacity
            ?? (layer.animation(forKey: "collection.opacity") as? CABasicAnimation)?.fromValue as? Float
            ?? modelOpacity
        let duration = self == .member ? Self.memberExitDuration : NativeReadingPageTiming.duration
        let curve = self == .member ? CAMediaTimingFunction(name: .easeOut) : NativeReadingPageTiming.emphasizedOpening
        func animate(_ key: String, from: Any, to: Any) {
            let name = "collection." + key
            layer.removeAnimation(forKey: name)
            guard animated else { return }
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = duration
            animation.timingFunction = curve
            animation.fillMode = .backwards
            layer.add(animation, forKey: name)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = opacity
        animate("opacity", from: startOpacity, to: opacity)
        if self == .member {
            let key = "transform.scale"
            let model = layer.value(forKeyPath: key) as? CGFloat ?? 1
            let start = presentation?.value(forKeyPath: key) as? CGFloat
                ?? (layer.animation(forKey: "collection." + key) as? CABasicAnimation)?.fromValue as? CGFloat
                ?? model
            let scale: CGFloat = visible ? 1 : 0.98
            layer.setValue(scale, forKeyPath: key)
            animate(key, from: start, to: scale)
        }
        CATransaction.commit()
    }
}

public struct NativeCollectionSurface<Content: View>: NSViewRepresentable {
    let appearance: NativeCollectionAppearance
    let visible: Bool
    let interactive: Bool
    let content: Content

    public init(_ appearance: NativeCollectionAppearance, visible: Bool, interactive: Bool,
                @ViewBuilder content: () -> Content) {
        self.appearance = appearance
        self.visible = visible
        self.interactive = interactive
        self.content = content()
    }

    public func makeNSView(context: Context) -> NativeCollectionSurfaceView { NativeCollectionSurfaceView() }

    public func updateNSView(_ view: NativeCollectionSurfaceView, context: Context) {
        let inherited = context.environment
        let tree = content.transformEnvironment(\.self) { values in
            // A nested host can acquire its own accessibility session after mounting.
            let accessible = values.accessibilityEnabled
            values = inherited
            values.accessibilityEnabled = accessible || values.accessibilityEnabled
        }
        view.update(AnyView(tree), interactive: interactive, transaction: context.transaction)
        if let layer = view.surface.layer {
            appearance.setVisible(visible, on: layer, animated: view.window != nil && view.hasAppearance)
            view.hasAppearance = true
        }
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NativeCollectionSurfaceView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    public static func dismantleNSView(_ view: NativeCollectionSurfaceView, coordinator: ()) { view.retire() }
}

@MainActor public final class NativeCollectionSurfaceView: NSView {
    fileprivate let surface = NSView()
    fileprivate var hasAppearance = false
    private var interactive = true
    private let state = ContentState()
    private lazy var hosting = NSHostingView(rootView: HostedContent(state: state))

    @Observable fileprivate final class ContentState { var tree = AnyView(EmptyView()) }
    private struct HostedContent: View {
        let state: ContentState
        var body: some View { state.tree }
    }

    public override var isFlipped: Bool { true }
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        surface.wantsLayer = true
        // AppKit places layers at their default origin anchor. Center it once so
        // that member removal scales about the card center, including on return.
        surface.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        addSubview(surface)
        surface.addSubview(hosting)
    }
    public required init?(coder: NSCoder) { nil }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if surface.frame != bounds { surface.frame = bounds }
        if hosting.frame != surface.bounds { hosting.frame = surface.bounds }
        CATransaction.commit()
    }

    fileprivate func update(_ tree: AnyView, interactive: Bool, transaction: Transaction) {
        self.interactive = interactive
        withTransaction(transaction) { state.tree = tree }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        interactive ? super.hitTest(point) : nil
    }
    public override func accessibilityChildren() -> [Any]? { interactive ? super.accessibilityChildren() : [] }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { surface.layer?.removeAllAnimations() }
    }

    fileprivate func retire() {
        surface.layer?.removeAllAnimations()
        state.tree = AnyView(EmptyView())
    }
}
