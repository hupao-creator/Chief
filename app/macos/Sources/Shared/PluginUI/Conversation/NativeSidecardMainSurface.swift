import AppKit
import QuartzCore
import SwiftUI

public extension EnvironmentValues {
    @Entry var nativeSidecardDividerEdge: NativeSidecardDividerEdge? = nil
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
        guard let size = paper.animation(forKey: sizeKey) as? CABasicAnimation else { return layer.position.x }
        return paper.presentation()?.bounds.width ?? (size.fromValue as? NSValue)?.sizeValue.width ?? layer.position.x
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
    @MainActor static func resize(_ layer: CALayer, from start: CGSize, to end: CGSize, key: String) {
        let motion = CABasicAnimation(keyPath: "bounds.size")
        motion.fromValue = NSValue(size: start)
        motion.toValue = NSValue(size: end)
        motion.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        motion.duration = duration
        motion.timingFunction = timingFunction
        layer.add(motion, forKey: key)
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
        view.update(size: size, documentSize: documentSize, workspaceSize: workspaceSize,
                    selection: selection, animated: animated, environment: context.environment,
                    document: AnyView(document.environment(\.self, context.environment)))
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MainColumnView, context: Context) -> CGSize? {
        workspaceSize
    }
    static func dismantleNSView(_ view: MainColumnView, coordinator: ()) { view.disconnectDivider() }
}

private final class MainColumnView: NSView {
    private let shell = MainColumnShell()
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
        shell.layer?.masksToBounds = true
        shell.layer?.cornerRadius = 22
        shell.layer?.cornerCurve = .continuous
        shell.layer?.borderWidth = 1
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
        paper.backgroundColor = NativePalette.thread.canvas.swiftUI.resolve(in: environment).cgColor
        paper.borderColor = NativePalette.thread.line.swiftUI.opacity(0.6).resolve(in: environment).cgColor
        if fitsImmediately || size != shell.frame.size || documentSize != host.frame.size {
            let fromSize = shell.presentedSize
            // Pointer events can move the AppKit frame to the visible position.
            // Only the layer translation contributes to the displayed center.
            let fromCenter = host.frame.width / 2 + centerCorrection
            generation += 1
            pointer.stop()
            alignInput(to: 0)
            paper.removeAnimation(forKey: MainColumnShell.sizeKey)
            reader.removeAnimation(forKey: Self.centerKey)
            shell.frame = CGRect(origin: .zero, size: size)
            host.frame = CGRect(origin: .zero, size: documentSize)
            if changedSelection && !fitsImmediately {
                if fromSize != size {
                    NativeSidecardTiming.resize(paper, from: fromSize, to: size, key: MainColumnShell.sizeKey)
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
                    animate(reader, property: "transform.translation.x", from: correction,
                            to: 0, key: Self.centerKey)
                    alignInput(to: correction)
                    pointer.start(in: self) { [weak self] in
                        guard let self else { return }
                        self.alignInput(to: self.centerCorrection)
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

    private func animate(_ layer: CALayer, property: String, from: Any, to: Any, key: String) {
        let motion = CABasicAnimation(keyPath: property)
        motion.fromValue = from
        motion.toValue = to
        motion.duration = NativeSidecardTiming.duration
        motion.timingFunction = NativeSidecardTiming.timingFunction
        layer.add(motion, forKey: key)
    }

    private var centerCorrection: CGFloat {
        guard let layer = host.layer, let motion = layer.animation(forKey: Self.centerKey) as? CABasicAnimation else { return 0 }
        return layer.presentation()?.transform.m41 ?? (motion.fromValue as? NSNumber)?.doubleValue ?? 0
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
        let aperture = CGRect(origin: .zero, size: shell.presentedSize)
        let path = CGPath(roundedRect: aperture, cornerWidth: 22, cornerHeight: 22, transform: nil)
        guard path.contains(local) else { return nil }
        alignInput(to: centerCorrection)
        return host.hitTest(local) ?? self
    }
}

private final class MainColumnShell: NSView, NativeReadingPresentedFrame {
    static let sizeKey = "sidecard.main.size"
    override var isFlipped: Bool { true }
    var presentedSize: CGSize {
        guard let layer, let motion = layer.animation(forKey: Self.sizeKey) as? CABasicAnimation else { return bounds.size }
        return layer.presentation()?.bounds.size ?? (motion.fromValue as? NSValue)?.sizeValue ?? bounds.size
    }
    func presentedFrame(in view: NSView?) -> CGRect {
        convert(CGRect(origin: bounds.origin, size: presentedSize), to: view)
    }
}
