import AppKit
import QuartzCore
import SwiftUI

enum OnboardingPanelStage: Equatable {
    case form, fadingForm, contracting, revealing

    var duration: TimeInterval {
        switch self {
        case .form: 0.32
        case .fadingForm: 0.14
        case .contracting: 0.78
        case .revealing: 0.18
        }
    }

    var timing: CAMediaTimingFunction {
        switch self {
        case .form, .revealing: CAMediaTimingFunction(name: .easeInEaseOut)
        case .fadingForm: CAMediaTimingFunction(name: .easeOut)
        case .contracting: CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        }
    }
}

struct NativeOnboardingPanel<Content: View>: NSViewRepresentable {
    let panelSize: CGSize
    let destination: CGRect
    let stage: OnboardingPanelStage
    let fillOpacity: CGFloat
    let completed: (OnboardingPanelStage) -> Void
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> OnboardingPanelView { OnboardingPanelView() }
    func updateNSView(_ view: OnboardingPanelView, context: Context) {
        // Give the form its native hosting window's accessibility environment.
        // Workspace locale and activation still drive the controls and illustrations.
        let form = content.environment(\.locale, context.environment.locale)
            .environment(\.scenePhase, context.environment.scenePhase)
        view.update(form: AnyView(form),
                    size: panelSize, destination: destination, stage: stage,
                    fillOpacity: fillOpacity, completed: completed)
    }
    static func dismantleNSView(_ view: OnboardingPanelView, coordinator: ()) { view.retire() }
}

@MainActor @Observable private final class OnboardingFormContent {
    var content: AnyView
    init(_ content: AnyView) { self.content = content }
}

private struct OnboardingFormRoot: View {
    let model: OnboardingFormContent
    var body: some View { model.content }
}

@MainActor final class OnboardingPanelView: NSView {
    private struct Seat: Equatable {
        let form: CGRect
        let shell: CGRect
        let stage: OnboardingPanelStage
        let opacity: CGFloat
    }

    private let shell = CALayer()
    private let formClip = NSView()
    private let model = OnboardingFormContent(AnyView(EmptyView()))
    private lazy var form = NSHostingView(rootView: OnboardingFormRoot(model: model))
    private var size: CGSize = .zero
    private var destination: CGRect = .zero
    private var stage = OnboardingPanelStage.form
    private var fillOpacity: CGFloat = 0.96
    private var completed: ((OnboardingPanelStage) -> Void)?
    private var submitted: Seat?
    private var deadline: CFTimeInterval = 0
    private var generation = 0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var intrinsicContentSize: NSSize { .init(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.allowsGroupOpacity = true
        shell.cornerCurve = .continuous
        shell.borderWidth = 0.8
        shell.shadowColor = NSColor.black.cgColor
        shell.shadowOpacity = 0.13
        layer?.addSublayer(shell)
        formClip.wantsLayer = true
        formClip.layer?.cornerCurve = .continuous
        formClip.layer?.masksToBounds = true
        form.sizingOptions = []
        form.safeAreaRegions = []
        form.wantsLayer = true
        formClip.addSubview(form)
        addSubview(formClip)
    }
    required init?(coder: NSCoder) { nil }

    func update(form: AnyView, size: CGSize, destination: CGRect, stage: OnboardingPanelStage,
                fillOpacity: CGFloat, completed: @escaping (OnboardingPanelStage) -> Void) {
        model.content = form
        self.size = size
        self.destination = destination
        self.stage = stage
        self.fillOpacity = fillOpacity
        self.completed = completed
        present()
    }

    override func layout() {
        super.layout()
        present()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { present() }
        else {
            generation += 1
            submitted = nil
        }
    }

    private func present() {
        guard window != nil, !bounds.isEmpty, size.width > 0, size.height > 0, let group = layer else { return }
        let expanded = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                              width: size.width, height: size.height)
        let contracted = stage == .contracting || stage == .revealing
        let seat = Seat(form: expanded, shell: contracted ? destination : expanded, stage: stage, opacity: fillOpacity)
        guard !seat.shell.isEmpty, seat != submitted else { return }
        let previous = submitted
        submitted = seat
        let now = CACurrentMediaTime()
        if previous?.stage != stage || stage == .form { deadline = now + stage.duration }
        let duration = previous == nil && stage == .form ? 0 : max(0, deadline - now)
        generation += 1
        let visit = generation

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if stage != .form {
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor in
                    guard let self, self.window != nil, self.generation == visit else { return }
                    self.completed?(seat.stage)
                }
            }
        }
        let timing = stage.timing
        let frame = convertToLayer(seat.shell)
        let radius = min(NativeMokuCapsuleLayout.cornerRadius, min(frame.width, frame.height) / 2)
        let shadow = convertToLayer(CGPoint(x: 0, y: contracted ? 6 : 16)).y - convertToLayer(.zero as CGPoint).y
        let appearance = NSAppearance(named: .darkAqua) ?? effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            let color = contracted ? NSColor(white: 0.10, alpha: seat.opacity)
                : NSColor.windowBackgroundColor.withAlphaComponent(seat.opacity)
            let rim = NSColor.labelColor.withAlphaComponent(contracted ? 0 : 0.12)
            move(shell, "backgroundColor", to: color.cgColor, duration: duration, timing: timing)
            move(shell, "borderColor", to: rim.cgColor, duration: duration, timing: timing)
        }
        move(shell, "position", to: CGPoint(x: frame.midX, y: frame.midY), duration: duration, timing: timing)
        move(shell, "bounds.size", to: frame.size, duration: duration, timing: timing, carryCompletion: stage == .contracting)
        move(shell, "cornerRadius", to: radius, duration: duration, timing: timing)
        move(shell, "shadowRadius", to: contracted ? 13.0 : 30.0, duration: duration, timing: timing)
        move(shell, "shadowOffset", to: CGSize(width: 0, height: shadow), duration: duration, timing: timing)

        // The form keeps its text layout under the shrinking aperture. Fading the
        // whole cover at the end carries the rim and shadow in the same opacity group.
        let clipLayer = formClip.layer!
        let oldClip = clipLayer.presentation() ?? clipLayer
        let startPosition = oldClip.position
        let startSize = oldClip.bounds.size
        formClip.frame = seat.shell
        form.frame = CGRect(origin: .zero, size: size)
        clipLayer.cornerRadius = radius
        if duration > 0, previous?.shell != seat.shell {
            track(clipLayer, "position", from: startPosition, to: clipLayer.position, duration: duration, timing: timing)
            track(clipLayer, "bounds.size", from: startSize, to: clipLayer.bounds.size, duration: duration, timing: timing)
        }
        move(clipLayer, "opacity", to: stage == .form ? 1.0 : 0.0, duration: duration, timing: timing,
             carryCompletion: stage == .fadingForm)
        move(group, "opacity", to: stage == .revealing ? 0.0 : 1.0, duration: duration, timing: timing,
             carryCompletion: stage == .revealing)
        CATransaction.commit()
    }

    private func move(_ layer: CALayer, _ key: String, to value: Any, duration: TimeInterval,
                      timing: CAMediaTimingFunction, carryCompletion: Bool = false) {
        let previous = layer.value(forKeyPath: key) as? NSObject
        // A resize may leave the phase's final value unchanged. Keep a track in
        // this transaction so its completion still waits for the visible motion.
        if !carryCompletion, let previous, previous.isEqual(value) { return }
        let start = (layer.presentation() ?? layer).value(forKeyPath: key)
        layer.setValue(value, forKeyPath: key)
        if let start, duration > 0 { track(layer, key, from: start, to: value, duration: duration, timing: timing) }
        else { layer.removeAnimation(forKey: key) }
    }

    private func track(_ layer: CALayer, _ key: String, from start: Any, to end: Any,
                       duration: TimeInterval, timing: CAMediaTimingFunction) {
        let track = CABasicAnimation(keyPath: key)
        track.fromValue = start
        track.toValue = end
        track.duration = duration
        track.timingFunction = timing
        layer.add(track, forKey: key)
    }

    func retire() {
        generation += 1
        completed = nil
        for layer in [layer, shell, formClip.layer].compactMap({ $0 }) { layer.removeAllAnimations() }
    }
}
