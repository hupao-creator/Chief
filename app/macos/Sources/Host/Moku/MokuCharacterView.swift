import ChiefPluginUI
import AppKit
import SwiftUI

/// Retains the Settings character's natural gaze and blink clocks across view updates.
@MainActor public final class MokuCharacterController {
    private var model = MokuCharacterModel(now: MokuCharacterController.now)
    fileprivate private(set) var eyeMotion: MokuEyeMotion?
    private var suspendedAt: Double?
    private weak var canvas: MokuCharacterCanvas?

    public init() {}

    fileprivate static var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }
    fileprivate func attach(_ view: MokuCharacterCanvas) { canvas = view }
    fileprivate func detach(_ view: MokuCharacterCanvas) { if canvas === view { canvas = nil } }

    fileprivate func configure(eyeMotion: MokuEyeMotion?) {
        guard self.eyeMotion != eyeMotion else { return }
        self.eyeMotion = eyeMotion
        canvas?.updateEyeTrack()
    }

    fileprivate func suspend() {
        if suspendedAt == nil { suspendedAt = Self.now }
    }

    fileprivate func resume() {
        if let pause = suspendedAt { model.shiftClock(by: Self.now - pause) }
        suspendedAt = nil
    }

    fileprivate func eyes(at now: Double) -> (MokuEye, MokuEye) {
        model.advance(now: suspendedAt == nil ? now : model.lastFrameAt)
        return model.eyeShapes
    }

    fileprivate func nextWake(now: Double) -> Double {
        guard suspendedAt == nil else { return .infinity }
        return model.nextWake(now: now)
    }
}

/// CoreGraphics surface with a one-shot wake timer. Hidden and occluded surfaces
/// stop drawing. Settled eyes wake for the next blink or gaze change.
@MainActor public final class MokuCharacterCanvas: NativePlatformView {
    fileprivate var controller: MokuCharacterController
    private let glass = MokuGlassBodyView()
    private let foreground = MokuCharacterForeground()
    private let gaze = CALayer()
    private let left = CAShapeLayer(), right = CAShapeLayer()
    private var eyeTrack: MokuEyeMotion?
    private var eyeScale: CGFloat = 0
    private var timer: Timer?
    private var observerTokens: [NSObjectProtocol] = []
    fileprivate var motionActive = true
    public override var isFlipped: Bool { true }
    public override var isOpaque: Bool { false }

    public init(controller: MokuCharacterController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true; layer?.backgroundColor = NSColor.clear.cgColor
        clipsToBounds = false; layer?.masksToBounds = false
        for view in [glass as NativePlatformView, foreground] {
            view.frame = bounds; view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        foreground.canvas = self
        gaze.anchorPoint = .zero
        foreground.layer?.addSublayer(gaze)
        for shape in [left, right] {
            shape.fillColor = MokuGeometry.eyeColor.cgColor
            gaze.addSublayer(shape)
        }
        setAccessibilityElement(false)
        controller.attach(self)
    }
    required init?(coder: NSCoder) { nil }
    isolated deinit {
        timer?.invalidate()
        for token in observerTokens { NotificationCenter.default.removeObserver(token) }
    }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for token in observerTokens { NotificationCenter.default.removeObserver(token) }
        observerTokens = []
        if let window {
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                observerTokens.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.visibilityChanged() }
                })
            }
        }
        visibilityChanged()
    }
    public override func viewDidHide() { super.viewDidHide(); visibilityChanged() }
    public override func viewDidUnhide() { super.viewDidUnhide(); visibilityChanged() }
    public override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); requestFrame() }

    fileprivate func setController(_ value: MokuCharacterController) {
        guard value !== controller else { return }
        controller.suspend(); controller.detach(self)
        controller = value; controller.attach(self); visibilityChanged()
    }
    fileprivate func visibilityChanged() {
        timer?.invalidate(); timer = nil
        if visible { controller.resume(); requestFrame() }
        else { controller.suspend() }
        updateEyeTrack()
    }
    public override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        gaze.bounds = bounds
        gaze.position = .zero
        left.frame = bounds; right.frame = bounds
        CATransaction.commit()
        updateEyeTrack()
    }

    fileprivate func updateEyeTrack() {
        let scale = min(bounds.width, bounds.height) / 640
        let motion = visible ? controller.eyeMotion : nil
        guard eyeScale != scale || eyeTrack != motion else { return }
        eyeScale = scale; eyeTrack = motion
        gaze.removeAnimation(forKey: "settings.gaze")
        guard let motion, scale > 0, motion.points.count > 1, motion.durationMilliseconds > 0,
              motion.isActive(nowMilliseconds: MokuCharacterController.now) else { return }
        let animation = CAKeyframeAnimation(keyPath: "position")
        animation.values = motion.points.map { NSValue(point: CGPoint(x: $0.offset.x * scale, y: $0.offset.y * scale)) }
        animation.keyTimes = motion.points.map { NSNumber(value: $0.atMilliseconds / motion.durationMilliseconds) }
        // Linear time on the x axis with zero endpoint slopes exactly reproduces smoothstep.
        let smooth = CAMediaTimingFunction(controlPoints: 1/3, 0, 2/3, 1)
        animation.timingFunctions = Array(repeating: smooth, count: motion.points.count - 1)
        animation.duration = motion.durationMilliseconds / 1000
        animation.beginTime = gaze.convertTime(CACurrentMediaTime(), from: nil)
            - max(0, MokuCharacterController.now - motion.startedAtMilliseconds) / 1000
        gaze.add(animation, forKey: "settings.gaze")
    }
    private var visible: Bool {
        motionActive && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty && window != nil
        && !(window?.isMiniaturized ?? true) && (window?.occlusionState.contains(.visible) ?? false)
    }
    fileprivate func requestFrame() {
        timer?.invalidate(); timer = nil
        foreground.requestFrame()
    }
    fileprivate func paint(in context: CGContext) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        timer?.invalidate(); timer = nil
        let now = MokuCharacterController.now
        if !visible { controller.suspend() }
        let material = MokuBodyMaterial(in: context)
        context.saveGState()
        let side = min(bounds.width, bounds.height)
        context.translateBy(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2)
        context.scaleBy(x: side / 640, y: side / 640)
        MokuBodyMaterial.fill(MokuGeometry.bodyPath, in: context, material: material)
        context.restoreGState()
        glass.update(material)
        let shapes = controller.eyes(at: now)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (layer, eye) in [(left, shapes.0), (right, shapes.1)] {
            let w = max(0.2, eye.w), h = max(0.2, eye.h), radius = max(0, min(eye.radius, w / 2, h / 2))
            let scale = side / 640
            var transform = CGAffineTransform(translationX: (bounds.width - side) / 2 + (320 + eye.x) * scale,
                                              y: (bounds.height - side) / 2 + (300 + eye.y) * scale)
                .scaledBy(x: scale, y: scale).rotated(by: eye.rotation * .pi / 180)
            layer.path = CGPath(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h),
                                cornerWidth: radius, cornerHeight: radius, transform: &transform)
            layer.opacity = Float(eye.opacity)
        }
        CATransaction.commit()
        guard visible else { return }
        let deadline = controller.nextWake(now: now)
        guard deadline.isFinite else { return }
        let delay = max(NativeFrameRate.interval, (deadline - now) / 1000)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.visible else { return }
                self.timer = nil; self.foreground.requestFrame()
            }
        }
        timer.tolerance = deadline > now ? min(0.02, delay * 0.05) : 0.001
        self.timer = timer; RunLoop.main.add(timer, forMode: .common)
    }
}

/// Keep the eyes and decorations above the native glass compositing layer.
@MainActor private final class MokuCharacterForeground: NativePlatformView {
    weak var canvas: MokuCharacterCanvas?
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.backgroundColor = NSColor.clear.cgColor
        setAccessibilityElement(false)
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    func requestFrame() {
        needsDisplay = true
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        canvas?.paint(in: context)
    }
}

struct MokuCharacterView: NSViewRepresentable {
    var controller: MokuCharacterController?
    var eyeMotion: MokuEyeMotion?

    @MainActor final class Coordinator { let defaultController = MokuCharacterController() }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MokuCharacterCanvas {
        let view = MokuCharacterCanvas(controller: controller ?? context.coordinator.defaultController)
        view.controller.configure(eyeMotion: eyeMotion)
        view.requestFrame()
        return view
    }

    func updateNSView(_ view: MokuCharacterCanvas, context: Context) {
        view.setController(controller ?? context.coordinator.defaultController)
        view.controller.configure(eyeMotion: eyeMotion)
    }

    static func dismantleNSView(_ view: MokuCharacterCanvas, coordinator: Coordinator) {
        view.motionActive = false; view.visibilityChanged(); view.controller.detach(view)
    }
}
