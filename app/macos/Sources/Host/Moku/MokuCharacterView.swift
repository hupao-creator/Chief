import ChiefPluginUI
import AppKit
import SwiftUI

/// Retains the Settings character's natural gaze and blink clocks across view updates.
@MainActor public final class MokuCharacterController {
    private var model = MokuCharacterModel(now: MokuCharacterController.now)
    private var eyeMotion: MokuEyeMotion?
    private var suspendedAt: Double?
    private weak var canvas: MokuCharacterCanvas?

    public init() {}

    fileprivate static var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }
    fileprivate func attach(_ view: MokuCharacterCanvas) { canvas = view }
    fileprivate func detach(_ view: MokuCharacterCanvas) { if canvas === view { canvas = nil } }

    fileprivate func configure(eyeMotion: MokuEyeMotion?) {
        guard self.eyeMotion != eyeMotion else { return }
        self.eyeMotion = eyeMotion
        canvas?.requestFrame()
    }

    fileprivate func suspend() {
        if suspendedAt == nil { suspendedAt = Self.now }
    }

    fileprivate func resume() {
        if let pause = suspendedAt { model.shiftClock(by: Self.now - pause) }
        suspendedAt = nil
    }

    fileprivate func paint(in context: CGContext, now: Double, material: MokuBodyMaterial) {
        model.advance(now: suspendedAt == nil ? now : model.lastFrameAt)
        model.paint(in: context, eyeOffset: eyeMotion?.sample(nowMilliseconds: now) ?? .zero, material: material)
    }

    fileprivate func nextWake(now: Double) -> Double {
        guard suspendedAt == nil else { return .infinity }
        if eyeMotion?.isActive(nowMilliseconds: now) == true { return now }
        return model.nextWake(now: now)
    }
}

/// CoreGraphics surface with a one-shot wake timer. Hidden and occluded surfaces
/// stop drawing. Settled eyes wake for the next blink or gaze change.
@MainActor public final class MokuCharacterCanvas: NativePlatformView {
    fileprivate var controller: MokuCharacterController
    private let glass = MokuGlassBodyView()
    private let foreground = MokuCharacterForeground()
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
        controller.paint(in: context, now: now, material: material)
        context.restoreGState()
        glass.update(material)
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
