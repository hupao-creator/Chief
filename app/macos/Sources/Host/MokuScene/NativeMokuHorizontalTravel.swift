import AppKit
import ChiefPluginUI
import Observation
import QuartzCore
import SwiftUI

struct NativeMokuHorizontalDestination: Equatable {
    let offset: CGFloat
    let verticalOffset: CGFloat
    let frame: CGRect?
    let revision: Int
    let viewport: CGSize
    let dragging: Bool
    let inactive: Bool
    let composer: UUID
    let reading: Bool

    func frameInHost(_ frame: CGRect) -> CGRect {
        frame.offsetBy(dx: -offset, dy: -verticalOffset)
    }
}

@MainActor @Observable final class NativeMokuHorizontalTravelHandle {
    @ObservationIgnored weak var view: MokuHorizontalTravelView?
    var compactShellPresented: Bool?
}

extension EnvironmentValues {
    @Entry var nativeMokuHorizontalTravel: NativeMokuHorizontalTravelHandle? = nil
}

extension View {
    /// AppKit can start an accessibility session after the nested host was mounted.
    /// Preserve that host's active session when forwarding the workspace environment.
    func nativeMokuHostEnvironment(_ inherited: EnvironmentValues) -> some View {
        transformEnvironment(\.self) { values in
            let accessible = values.accessibilityEnabled
            values = inherited
            values.accessibilityEnabled = accessible || inherited.accessibilityEnabled
        }
    }
}

/// Preserve the Dock's hosting root and update its observable content. Replacing
/// rootView during an outer update can settle the shell's layout while its face
/// is still animating in the previous coordinate space.
/// The compositor moves the column and reading seat. History and Settings
/// configure their own shell tracks on the same stable host.
struct NativeMokuHorizontalTravel<Content: View>: NSViewRepresentable {
    @ViewBuilder var content: Content
    func makeNSView(context: Context) -> MokuHorizontalTravelView { MokuHorizontalTravelView() }
    func updateNSView(_ view: MokuHorizontalTravelView, context: Context) {
        view.updateContent(AnyView(content.environment(\.nativeMokuHorizontalTravel, view.handle)
            .nativeMokuHostEnvironment(context.environment)), transaction: context.transaction)
    }
    static func dismantleNSView(_ view: MokuHorizontalTravelView, coordinator: ()) { view.retire() }
}

extension View {
    func nativeCollectionDockVisibility(parentVisible: Bool, reading: Bool) -> some View {
        background {
            NativeCollectionDockVisibility(parentVisible: parentVisible, reading: reading)
                .frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct NativeCollectionDockVisibility: NSViewRepresentable {
    let parentVisible: Bool
    let reading: Bool
    @Environment(\.nativeMokuHorizontalTravel) private var handle
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        handle?.view?.configureCollectionVisibility(parentVisible: parentVisible, reading: reading)
    }
}

struct NativeMokuHorizontalTravelCommand: NSViewRepresentable {
    let destination: NativeMokuHorizontalDestination
    let hitRects: [CGRect]
    var history: NativeMokuHistorySeat? = nil
    var settings: (NativeSettingsSeat, NativeMokuSceneState)? = nil
    let onSettled: (NativeMokuHorizontalDestination) -> Void
    @Environment(\.nativeMokuHorizontalTravel) private var handle
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        let departure = history.flatMap { handle?.view?.configureHistory($0) }
        if let settings { handle?.view?.configureSettings(settings.0, state: settings.1, openingFrom: departure) }
        handle?.view?.configure(destination: destination, hitRects: hitRects, onSettled: onSettled)
    }
}

@MainActor final class MokuHorizontalTravelView: NSView, CAAnimationDelegate {
    private let surface = MokuHorizontalSurfaceView()
    private var hosting: NSHostingView<MokuHorizontalContent>?
    private var contentState: MokuHorizontalContentState?
    private var destination: NativeMokuHorizontalDestination?
    private var collectionParentVisible: Bool?
    private let material = NativeMokuBarMaterial()
    private(set) lazy var historyReveal = NativeMokuHistoryReveal(material: material, travel: handle)
    private(set) lazy var settingsReveal = NativeSettingsReveal(material: material)
    let handle = NativeMokuHorizontalTravelHandle()
    private var hitRects: [CGRect] = []
    private var onSettled: ((NativeMokuHorizontalDestination) -> Void)?
    private var generation = 0
    private var activeAxes: [String: Int] = [:]
    // Keep the old screen y until the returning column arrives.
    private var heldLift: CGFloat = 0
    private var travelling: Bool { !activeAxes.isEmpty || heldLift != 0 }

    var presentationCorrection: CGPoint {
        let transform = surface.layer?.presentation()?.transform ?? CATransform3DIdentity
        return CGPoint(x: transform.m41, y: heldLift + transform.m42)
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        surface.wantsLayer = true
        addSubview(surface)
        handle.view = self
    }
    required init?(coder: NSCoder) { nil }

    func updateContent(_ content: AnyView, transaction: Transaction) {
        if let contentState { withTransaction(transaction) { contentState.content = content } }
        else {
            let state = MokuHorizontalContentState(content: content)
            contentState = state
            let host = NSHostingView(rootView: MokuHorizontalContent(state: state))
            host.sizingOptions = []; host.safeAreaRegions = []; host.wantsLayer = true
            hosting = host; surface.addSubview(host)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        placeSurface()
        if hosting?.frame != surface.bounds { hosting?.frame = surface.bounds }
        CATransaction.commit()
    }

    private func placeSurface() {
        let frame = bounds.offsetBy(dx: destination?.offset ?? 0, dy: (destination?.verticalOffset ?? 0) + heldLift)
        if surface.frame != frame { surface.frame = frame }
    }

    func configureCollectionVisibility(parentVisible: Bool, reading: Bool) {
        guard let layer = surface.layer else { return }
        // Entering a member reader immediately admits its Dock. Only the parent
        // handoff itself owns a fade, on the surface that carries the live glass.
        let animate = collectionParentVisible.map { $0 != parentVisible } ?? false
        collectionParentVisible = parentVisible
        NativeCollectionAppearance.overview.setVisible(parentVisible || reading, on: layer,
            animated: animate && window != nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { surface.layer?.removeAnimation(forKey: "collection.opacity") }
    }

    func configureSettings(_ seat: NativeSettingsSeat, state: NativeMokuSceneState, openingFrom departure: NativeSettingsSeat.Pose?) {
        state.settingsReveal = settingsReveal
        if let hosting { settingsReveal.update(seat, hosting: hosting, state: state, openingFrom: departure) }
    }

    func configureHistory(_ seat: NativeMokuHistorySeat) -> NativeSettingsSeat.Pose? {
        hosting.flatMap { historyReveal.update(seat, hosting: $0) }
    }

    func configure(destination next: NativeMokuHorizontalDestination, hitRects: [CGRect],
                   onSettled: @escaping (NativeMokuHorizontalDestination) -> Void) {
        let previous = destination
        self.hitRects = hitRects; self.onSettled = onSettled; destination = next
        let visible = presentationCorrection
        guard previous != next else { return }

        let immediate = previous == nil || next.inactive || next.dragging || previous?.viewport != next.viewport
        if !immediate, previous?.offset == next.offset,
           previous?.verticalOffset == next.verticalOffset, previous?.frame == next.frame,
           previous?.reading == next.reading, travelling { return }
        generation += 1
        let current = generation
        let delta = CGPoint(x: visible.x + (previous?.offset ?? next.offset) - next.offset,
            y: visible.y + (previous?.verticalOffset ?? next.verticalOffset) - next.verticalOffset)
        // Commit both model offsets with their presentation corrections. Moving
        // the host leaves a folding shell's local destination unchanged.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let columnChanged = previous?.frame != next.frame
        let duration: TimeInterval = columnChanged ? NativeSidecardTiming.duration : NativeReadingPageTiming.duration
        let timing = columnChanged
            ? CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            : abs(delta.y) > 0.01 ? CAMediaTimingFunction(name: .easeInEaseOut)
            : next.reading ? NativeReadingPageTiming.emphasizedOpening : CAMediaTimingFunction(name: .easeInEaseOut)

        if immediate || previous?.offset != next.offset {
            retarget("transform.translation.x", delta: immediate ? 0 : delta.x,
                duration: columnChanged ? 0.47 : duration,
                timing: columnChanged ? CAMediaTimingFunction(name: .easeInEaseOut) : timing)
        }
        let holdHeight = !immediate && !next.reading && (next.frame != nil || activeAxes["transform.translation.x"] != nil)
        if immediate || previous?.verticalOffset != next.verticalOffset || heldLift != 0 || holdHeight {
            heldLift = holdHeight && abs(delta.y) > 0.01 ? delta.y : 0
            retarget("transform.translation.y", delta: immediate || holdHeight ? 0 : delta.y, duration: duration, timing: timing)
        }
        placeSurface()
        if !travelling { deliverCompletion(generation: current) }
    }

    private func retarget(_ axis: String, delta: CGFloat, duration: TimeInterval, timing: CAMediaTimingFunction) {
        let layer = surface.layer!
        layer.removeAnimation(forKey: axis)
        guard abs(delta) > 0.01 else { activeAxes[axis] = nil; return }
        activeAxes[axis] = generation
        let animation = CABasicAnimation(keyPath: axis)
        animation.fromValue = delta; animation.toValue = 0
        animation.duration = duration; animation.timingFunction = timing
        // Let Core Animation start the trip when this transaction commits.
        // Preparing the Overview can take time after this layer is configured.
        animation.fillMode = .backwards
        animation.delegate = self; animation.setValue(generation, forKey: "generation")
        layer.add(animation, forKey: axis)
    }

    nonisolated func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        guard flag, let axis = (anim as? CABasicAnimation)?.keyPath,
              let token = anim.value(forKey: "generation") as? Int else { return }
        Task { @MainActor [weak self] in
            guard let self, activeAxes[axis] == token else { return }
            activeAxes[axis] = nil
            if axis == "transform.translation.x", heldLift != 0, destination?.frame == nil {
                let lift = heldLift
                CATransaction.begin(); CATransaction.setDisableActions(true)
                heldLift = 0
                placeSurface()
                retarget("transform.translation.y", delta: lift, duration: NativeReadingPageTiming.duration,
                    timing: CAMediaTimingFunction(name: .easeInEaseOut))
                CATransaction.commit()
            }
            if !travelling { deliverCompletion(generation: generation) }
        }
    }

    private func deliverCompletion(generation expected: Int) {
        // Native delivery can arrive after a reversal, resize or route replacement.
        // Defer immediate receipts too: never publish scene state during updateNSView.
        Task { @MainActor [weak self] in
            guard let self, generation == expected, let destination else { return }
            onSettled?(destination)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if let covered = settingsReveal.coversDuringTravel(local) {
            // The live form is already laid out at its destination. Do not
            // send a pointer press to a field still travelling through it.
            return covered ? self : nil
        }
        if travelling {
            // The controls already have destination coordinates. Absorb presses
            // on both seats so a moving bar cannot click the reading backdrop.
            let visible = presentationCorrection
            return hitRects.contains(where: {
                $0.contains(local) || $0.offsetBy(dx: visible.x, dy: visible.y).contains(local)
            }) ? self : nil
        }
        guard hitRects.contains(where: { $0.contains(local) }),
              let hit = super.hitTest(point), hit !== self, hit !== surface else { return nil }
        return hit
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    func retire() {
        settingsReveal.retire()
        historyReveal.retire()
        material.detach()
        generation += 1; destination = nil; onSettled = nil; handle.view = nil
        heldLift = 0
        activeAxes.removeAll()
        surface.layer?.removeAllAnimations()
        hosting?.removeFromSuperview(); hosting = nil; contentState = nil
    }
}

private final class MokuHorizontalSurfaceView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor @Observable private final class MokuHorizontalContentState {
    var content: AnyView
    init(content: AnyView) { self.content = content }
}

private struct MokuHorizontalContent: View {
    let state: MokuHorizontalContentState
    var body: some View {
        // The nested host occupies the complete logical workspace viewport.
        // Named SwiftUI spaces do not cross an NSHostingView boundary.
        state.content.coordinateSpace(name: "workspace")
    }
}
