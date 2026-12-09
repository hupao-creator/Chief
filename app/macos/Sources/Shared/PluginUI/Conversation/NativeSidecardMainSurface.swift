import AppKit
import QuartzCore
import SwiftUI

public extension EnvironmentValues {
    @Entry var nativeSidecardDividerEdge: NativeSidecardDividerEdge? = nil
}

extension EnvironmentValues {
    @Entry var nativeAgentReadingPaper: NativeAgentReadingPaper? = nil
}

extension NativeGeometry {
    static let agentReadingCornerRadius = overviewCardRadius
}

/// The settled shell and the moving pages paint the same paper. The shell
/// keeps its aperture when its fill and border pass to the page carriers.
@MainActor final class NativeAgentReadingPaper {
    weak var shell: CALayer?
    private var owner: ObjectIdentifier?
    private var fill: CGColor?
    private var border: CGColor?
    private var glassRim: CGColor?

    func updateAppearance(in environment: EnvironmentValues) {
        fill = environment.nativeAgentReadingUsesGlass
            ? nil : NativePalette.thread.canvas.swiftUI.resolve(in: environment).cgColor
        border = environment.nativeAgentReadingUsesGlass
            ? nil : NativePalette.thread.line.swiftUI.opacity(0.6).resolve(in: environment).cgColor
        glassRim = environment.nativeAgentReadingUsesGlass && !environment.nativeAgentReadingCarrierOwnsGlass
            ? NativeAgentReadingGlass.rim(in: environment.colorScheme) : nil
        if let shell { paint(shell, visible: owner == nil) }
    }

    func setMoving(_ moving: Bool, for source: NSView) {
        let id = ObjectIdentifier(source)
        if moving { owner = id }
        else if owner == id { owner = nil }
        if let shell { paint(shell, visible: owner == nil) }
    }

    func paint(_ layer: CALayer, visible: Bool) {
        layer.backgroundColor = visible ? fill : nil
        // The moving pages may own the opaque fill. The clipped glass and its
        // edge stay on the shell while a Sidecard changes the column width.
        let paperBorder = visible ? border : nil
        layer.borderColor = layer === shell ? glassRim ?? paperBorder : paperBorder
        layer.borderWidth = layer.borderColor == nil ? 0 : 1
    }

    static func shape(_ layer: CALayer) {
        layer.masksToBounds = true
        layer.cornerRadius = NativeGeometry.agentReadingCornerRadius
        layer.cornerCurve = .continuous
    }
}

@MainActor public final class NativeSidecardDividerEdge {
    public let layer = CALayer()
    public var onGeometryChange: (() -> Void)?
    private weak var paper: CALayer?
    private var sizeKey = ""
    private let travelKey = "sidecard.divider.travel"
    private var generation = 0
    private var moving = false

    public init() { layer.anchorPoint = .zero }

    public var presentedWidth: CGFloat? {
        guard let paper else { return nil }
        return NativeSidecardTiming.displayedSize(of: paper, key: sizeKey).width
    }

    func follows(_ shell: CALayer) -> Bool { paper === shell }

    // The paper has installed (or removed) its resize in the same transaction.
    // The handle can run on a sibling layer tree even while neither view lays out.
    func follow(_ shell: CALayer, sizeKey: String, width: CGFloat) {
        let resize = shell.animation(forKey: sizeKey) as? CABasicAnimation
        let start = (resize?.fromValue as? NSValue)?.sizeValue.width
        let travels = start != nil && start != width
        guard paper !== shell || layer.position.x != width || moving || travels else { return }
        paper = shell
        self.sizeKey = sizeKey
        generation += 1
        moving = travels
        layer.removeAnimation(forKey: travelKey)
        layer.position = CGPoint(x: width, y: 0)
        if let resize, let start, travels {
            let ticket = generation
            let travel = CABasicAnimation(keyPath: "position.x")
            travel.fromValue = start
            travel.toValue = width
            travel.beginTime = layer.convertTime(resize.beginTime, from: shell)
            travel.duration = resize.duration
            travel.timingFunction = resize.timingFunction
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == ticket else { return }
                    self.moving = false
                    self.onGeometryChange?()
                }
            }
            layer.add(travel, forKey: travelKey)
            CATransaction.commit()
        }
        onGeometryChange?()
    }

    func disconnect(from shell: CALayer?) {
        guard let shell, paper === shell else { return }
        generation += 1
        moving = false
        paper = nil
        layer.removeAnimation(forKey: travelKey)
        onGeometryChange?()
    }
}

extension NativeSidecardTiming {
    @MainActor static func resize(_ layer: CALayer, from start: CGSize, to end: CGSize, key: String, at time: TimeInterval) {
        let motion = CABasicAnimation(keyPath: "bounds.size")
        motion.fromValue = NSValue(size: start)
        motion.toValue = NSValue(size: end)
        motion.beginTime = layer.convertTime(time, from: nil)
        motion.duration = duration
        motion.timingFunction = timingFunction
        layer.add(motion, forKey: key)
    }

    // A stalled main run loop can return the previous presentation tree even
    // after the compositor advances. Retargeting and input need the current pose.
    @MainActor static func displayedSize(of layer: CALayer, key: String, at time: TimeInterval = CACurrentMediaTime()) -> CGSize {
        guard let motion = layer.animation(forKey: key) as? CABasicAnimation,
              let start = (motion.fromValue as? NSValue)?.sizeValue,
              let end = (motion.toValue as? NSValue)?.sizeValue else { return layer.bounds.size }
        let fraction = progress(elapsed: layer.convertTime(time, from: nil) - motion.beginTime)
        return CGSize(width: start.width + (end.width - start.width) * fraction,
                      height: start.height + (end.height - start.height) * fraction)
    }
}

extension View {
    public func nativeSidecardMainSurface(size: CGSize, documentSize: CGSize, workspaceSize: CGSize,
                                          animated: Bool, selection: AnyHashable) -> some View {
        // The Close overlay measures the final shell. The native drawing surface
        // still covers its outgoing edge while a narrower shell is arriving.
        MainColumnSurface(document: self, size: size, documentSize: documentSize,
                          workspaceSize: workspaceSize, animated: animated, selection: selection)
            .frame(width: workspaceSize.width, height: workspaceSize.height)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

private struct MainColumnSurface<Document: View>: NSViewRepresentable {
    let document: Document
    let size: CGSize
    let documentSize: CGSize
    let workspaceSize: CGSize
    let animated: Bool
    let selection: AnyHashable

    func makeNSView(context: Context) -> MainColumnView { MainColumnView() }
    func updateNSView(_ view: MainColumnView, context: Context) {
        var environment = context.environment
        environment.nativeAgentReadingPaper = view.readingPaper
        view.update(size: size, documentSize: documentSize, workspaceSize: workspaceSize,
                    selection: selection, animated: animated, environment: environment,
                    document: AnyView(document.environment(\.self, environment)))
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MainColumnView, context: Context) -> CGSize? {
        workspaceSize
    }
    static func dismantleNSView(_ view: MainColumnView, coordinator: ()) { view.disconnectDivider() }
}

private final class MainColumnView: NSView {
    let readingPaper = NativeAgentReadingPaper()
    private let shell = MainColumnShell()
    private var glass: NSHostingView<AnyView>?
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var selection: AnyHashable?
    private var workspaceSize = CGSize.zero
    private var generation = 0
    private weak var dividerEdge: NativeSidecardDividerEdge?
    private let pointer = NativeSidecardPointerTracking()
    private static let centerKey = "sidecard.main.center"

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shell.wantsLayer = true
        shell.identifier = .init("agent-reading-panel-frame")
        shell.layer?.anchorPoint = .zero
        if let layer = shell.layer {
            NativeAgentReadingPaper.shape(layer)
            readingPaper.shell = layer
        }
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.wantsLayer = true
        addSubview(shell)
        shell.addSubview(host)
    }
    required init?(coder: NSCoder) { nil }

    func disconnectDivider() {
        dividerEdge?.disconnect(from: shell.layer)
        dividerEdge = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { pointer.stop() }
    }

    func update(size: CGSize, documentSize: CGSize, workspaceSize: CGSize,
                selection: AnyHashable, animated: Bool, environment: EnvironmentValues, document: AnyView) {
        guard let paper = shell.layer, let reader = host.layer else { return }
        let changedSelection = self.selection != nil && self.selection != selection
        let fitsImmediately = self.workspaceSize != workspaceSize || !animated || window == nil
        self.selection = selection
        self.workspaceSize = workspaceSize

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if dividerEdge !== environment.nativeSidecardDividerEdge {
            disconnectDivider()
            dividerEdge = environment.nativeSidecardDividerEdge
        }
        if environment.nativeAgentReadingUsesGlass {
            let surface = AnyView(NativeAgentReadingGlass()
                .environment(\.self, environment))
            if let glass { glass.rootView = surface }
            else {
                let view = NSHostingView(rootView: surface)
                view.sizingOptions = []
                view.safeAreaRegions = []
                view.identifier = .init("agent-reading-glass")
                view.setAccessibilityHidden(true)
                shell.addSubview(view, positioned: .below, relativeTo: host)
                glass = view
            }
            // AppKit lays the document out at its final column width before
            // Core Animation moves the shell. The glass covers both widths.
            glass?.frame = NativeAgentReadingGlass.backingFrame(for: workspaceSize)
            glass?.isHidden = environment.nativeAgentReadingCarrierOwnsGlass
        } else {
            glass?.removeFromSuperview()
            glass = nil
        }
        readingPaper.updateAppearance(in: environment)
        if fitsImmediately || size != shell.frame.size || documentSize != host.frame.size {
            let now = CACurrentMediaTime()
            let fromSize = shell.presentedSize(at: now)
            // Pointer events can move the AppKit frame to the visible position.
            // Only the layer translation contributes to the displayed center.
            let fromCenter = host.frame.width / 2 + centerCorrection(at: now)
            generation += 1
            pointer.stop()
            alignInput(to: 0)
            paper.removeAnimation(forKey: MainColumnShell.sizeKey)
            reader.removeAnimation(forKey: Self.centerKey)
            shell.frame = CGRect(origin: .zero, size: size)
            host.frame = CGRect(origin: .zero, size: documentSize)
            if changedSelection && !fitsImmediately {
                if fromSize != size {
                    NativeSidecardTiming.resize(paper, from: fromSize, to: size, key: MainColumnShell.sizeKey, at: now)
                }
                // Admission can shrink only the paper around an already fitted
                // reader. Translate only when the document's own center moves.
                let correction = fromCenter - documentSize.width / 2
                if correction != 0 {
                    let ticket = generation
                    CATransaction.setCompletionBlock { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == ticket else { return }
                            self.pointer.stop()
                            self.alignInput(to: 0)
                        }
                    }
                    animateCenter(reader, from: correction, at: now)
                    alignInput(to: correction)
                    pointer.start(in: self) { [weak self] in
                        guard let self else { return }
                        self.alignInput(to: self.centerCorrection())
                    }
                }
            }
            dividerEdge?.follow(paper, sizeKey: MainColumnShell.sizeKey, width: size.width)
        } else if let dividerEdge, !dividerEdge.follows(paper) {
            dividerEdge.follow(paper, sizeKey: MainColumnShell.sizeKey, width: size.width)
        }
        CATransaction.commit()
        host.rootView = document
    }

    private func animateCenter(_ layer: CALayer, from offset: CGFloat, at time: TimeInterval) {
        let motion = CABasicAnimation(keyPath: "transform.translation.x")
        motion.fromValue = offset
        motion.toValue = 0
        motion.beginTime = layer.convertTime(time, from: nil)
        motion.duration = NativeSidecardTiming.duration
        motion.timingFunction = NativeSidecardTiming.timingFunction
        layer.add(motion, forKey: Self.centerKey)
    }

    private func centerCorrection(at time: TimeInterval = CACurrentMediaTime()) -> CGFloat {
        guard let layer = host.layer, let motion = layer.animation(forKey: Self.centerKey) as? CABasicAnimation,
              let start = (motion.fromValue as? NSNumber)?.doubleValue,
              let end = (motion.toValue as? NSNumber)?.doubleValue else { return 0 }
        let fraction = NativeSidecardTiming.progress(elapsed: layer.convertTime(time, from: nil) - motion.beginTime)
        return start + (end - start) * fraction
    }

    private func alignInput(to correction: CGFloat) {
        guard host.frame.origin.x != correction, let reader = host.layer else { return }
        // AppKit converts the original window event again inside the responder.
        // Move its real frame, leaving the visible layer on its authored track.
        let target = reader.position
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.setFrameOrigin(CGPoint(x: correction, y: 0))
        reader.position = target
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let now = CACurrentMediaTime()
        let aperture = CGRect(origin: .zero, size: shell.presentedSize(at: now))
        let radius = NativeGeometry.agentReadingCornerRadius
        let path = CGPath(roundedRect: aperture, cornerWidth: radius, cornerHeight: radius, transform: nil)
        guard path.contains(local) else { return nil }
        let origin = CGPoint(x: centerCorrection(at: now), y: 0)
        return host.hitTest(local, displayedOrigin: origin) ?? self
    }
}

private final class MainColumnShell: NSView, NativeReadingPresentedFrame {
    static let sizeKey = "sidecard.main.size"
    override var isFlipped: Bool { true }
    func presentedSize(at time: TimeInterval = CACurrentMediaTime()) -> CGSize {
        guard let layer else { return bounds.size }
        return NativeSidecardTiming.displayedSize(of: layer, key: Self.sizeKey, at: time)
    }
    func presentedFrame(in view: NSView?) -> CGRect {
        convert(CGRect(origin: bounds.origin, size: presentedSize()), to: view)
    }
}
