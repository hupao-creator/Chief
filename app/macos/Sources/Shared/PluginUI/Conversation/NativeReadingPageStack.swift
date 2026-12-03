import AppKit
import QuartzCore
import Observation
import ChiefCore
import SwiftUI

@MainActor @Observable
public final class NativeReadingPageMotion {
    private final class WeakMotion { weak var value: NativeReadingPageMotion?; init(_ value: NativeReadingPageMotion) { self.value = value } }
    private static var registry: [WeakMotion] = []
    fileprivate enum Phase { case idle, opening, replacing, preparingClose, closing }
    fileprivate var phase = Phase.idle
    public var active: Bool { phase != .idle }
    /// The outgoing reader still owns its draft while its parent prepares and returns.
    public var isReturning: Bool { phase == .preparingClose || phase == .closing }
    // The retained parent and both filter hosts join one media-time curve.
    public struct ParentTravel: Equatable, Sendable {
        let start: TimeInterval
        let duration: TimeInterval
        let from: CGFloat
        public let returning: Bool
        let emphasized: Bool

        /// Apply the same normalized visibility to a layer property in its own units.
        public func animate(_ layer: CALayer, keyPath: String, visible: CGFloat, covered: CGFloat,
                            delegate: CAAnimationDelegate? = nil) {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = covered + (visible - covered) * from
            animation.toValue = returning ? visible : covered
            animation.beginTime = layer.convertTime(start, from: nil)
            animation.duration = duration
            animation.timingFunction = emphasized ? NativeReadingPageTiming.emphasizedOpening
                : NativeReadingPageTiming.replacementTimingFunction
            animation.fillMode = .backwards
            if let delegate {
                animation.delegate = delegate
                animation.setValue(start, forKey: "readingTravelStart")
            }
            layer.add(animation, forKey: keyPath)
        }

        public func visibility(at time: TimeInterval) -> CGFloat {
            let elapsed = duration > 0 ? (time - start) / duration : 1
            let fraction = emphasized ? NativeReadingPageTiming.openingProgress(at: elapsed)
                : NativeReadingPageTiming.replacementProgress(at: elapsed)
            return from + ((returning ? 1 : 0) - from) * fraction
        }
    }
    @ObservationIgnored weak var backdropLayer: CALayer?
    public fileprivate(set) var parentTravel: ParentTravel?
    fileprivate func moveParent(returning: Bool, duration: TimeInterval, emphasized: Bool = false) {
        let start = CACurrentMediaTime()
        let from = parentTravel.map { previous in
            backdropLayer?.presentation().map { CGFloat($0.opacity) } ?? previous.visibility(at: start)
        } ?? (returning ? 0 : 1)
        parentTravel = ParentTravel(start: start, duration: duration, from: from,
                                    returning: returning, emphasized: emphasized)
    }
    fileprivate var replacementDirection: CGFloat = 1
    @ObservationIgnored fileprivate var closeAction: (() -> Void)?
    @ObservationIgnored fileprivate var cancelAction: ((Bool) -> Void)?
    public init() { Self.registry.removeAll { $0.value == nil }; Self.registry.append(WeakMotion(self)) }
    public func close() { closeAction?() }
    public func cancel(finishingClose: Bool = false) { cancelAction?(finishingClose) }
    public static func cancelAll(finishingClose: Bool = false) {
        registry.forEach { $0.value?.cancel(finishingClose: finishingClose) }
    }
}

public struct NativeReadingPageStack<Parent: View, Front: View>: View {
    public let open: Bool
    public let identity: JSONText
    public let motion: NativeReadingPageMotion
    public var enabled: Bool
    public var focusBlur: Bool
    public var stationaryParent: Bool
    public var panel: Bool
    private let panelUsesGlass: Bool
    public var isolatesParent: Bool
    private let panelSource: (() -> CGRect?)?
    public var panelIdentity: NativeThreadIdentityVisit?
    public var panelFrontIdentity: JSONText?
    public var reportPanelMotion: Bool
    private let requiresPanelSource: Bool
    public var threadPanelMotion: Bool
    public var emphasizedOpening: Bool
    public var duration: TimeInterval
    public var axis: Axis
    public var direction: CGFloat
    public var onClose: () -> Void
    public var onParentPresentationChange: ((Bool) -> Void)?
    public var prepareParent: (() async -> Void)?
    public var onPanelOutsideClick: (() -> Void)?
    private let parent: Parent
    private let front: Front

    private var usesLayerBackdrop: Bool { panel && isolatesParent && stationaryParent && axis == .horizontal }

    private var animatesTravel: Bool {
        enabled && (!requiresPanelSource || panelSource?() != nil)
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.nativeReadingEntranceReady) private var parentEntranceReady
    @State private var progress = 0.0
    @State private var historyTravel: HistoryPageTravel?
    @State private var panelTransition: NativeReadingPanelTransition?
    @State private var panelContentReady = false
    @State private var panelReaderPreloading = false
    @State private var reportReturnStartedAt: TimeInterval?
    @State private var generation = 0
    @State private var mountedIdentity: JSONText?
    @State private var animationTask: Task<Void, Never>?
    @State private var geometry = NativeReadingPageGeometry()
    @State private var frames = NativeReadingPageFrames()

    public init(open: Bool, identity: JSONText, motion: NativeReadingPageMotion,
                enabled: Bool = true, focusBlur: Bool = false, stationaryParent: Bool = false,
                emphasizedOpening: Bool = false, panel: Bool = false,
                panelUsesGlass: Bool = false,
                isolatesParent: Bool = false, panelSource: (() -> CGRect?)? = nil,
                panelIdentity: NativeThreadIdentityVisit? = nil, panelFrontIdentity: JSONText? = nil, threadPanelMotion: Bool = false, reportPanelMotion: Bool = false,
                requiresPanelSource: Bool = false,
                duration: TimeInterval = NativeReadingPageTiming.duration,
                axis: Axis = .horizontal,
                direction: CGFloat = 1,
                onParentPresentationChange: ((Bool) -> Void)? = nil,
                prepareParent: (() async -> Void)? = nil,
                onPanelOutsideClick: (() -> Void)? = nil,
                onClose: @escaping () -> Void,
                @ViewBuilder parent: () -> Parent, @ViewBuilder front: () -> Front) {
        self.open = open; self.identity = identity; self.motion = motion; self.enabled = enabled
        self.focusBlur = focusBlur; self.stationaryParent = stationaryParent
        self.emphasizedOpening = emphasizedOpening; self.duration = duration
        self.panel = panel; self.panelSource = panelSource
        self.panelUsesGlass = panelUsesGlass
        self.isolatesParent = isolatesParent
        self.panelIdentity = panelIdentity; self.panelFrontIdentity = panelFrontIdentity
        self.requiresPanelSource = requiresPanelSource
        self.reportPanelMotion = reportPanelMotion
        self.threadPanelMotion = threadPanelMotion
        self.axis = axis
        self.direction = direction
        self.onParentPresentationChange = onParentPresentationChange; self.prepareParent = prepareParent
        self.onPanelOutsideClick = onPanelOutsideClick
        self.onClose = onClose; self.parent = parent(); self.front = front()
    }
    public var body: some View {
        GeometryReader { bounds in
            let geometryContext = NativeReadingPageGeometry.Context(identity: identity, axis: axis,
                direction: direction, size: bounds.size)
            // Observe replacement state even while motion is idle.
            let openingOrClosing = motion.phase != .replacing && motion.active
            let panelBounds = NativeReadingPanelGeometry.frame(in: bounds.size)
            Group {
                if axis == .vertical && !panel {
                    // Disable the current document only once offscreen. An earlier
                    // change would remove its scroller gutter mid-flight.
                    NativeHistoryPageViewport(current: parent
                        .opacity(open && !openingOrClosing ? 0 : 1)
                        .allowsHitTesting(!open && enabled)
                        .disabled(open && progress == 1 && !openingOrClosing)
                        .accessibilityHidden(open),
                        history: historyPage(height: bounds.size.height),
                        progress: progress, direction: direction, stationaryParent: stationaryParent,
                        open: open, travel: historyTravel, onCompletion: finishHistoryTravel)
                } else {
                    readingLayers(in: bounds.size, geometryContext: geometryContext,
                                  openingOrClosing: openingOrClosing, panelBounds: panelBounds)
                }
            }
            .background {
                if axis == .horizontal {
                    NativeReadingPageAnchor(geometry: geometry, role: .root, geometryContext: geometryContext)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background {
                if !panel && axis == .horizontal {
                    NativeReadingPageFrameSource(frames: frames)
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onChange(of: bounds.size) { _, _ in settle(finishingClose: true) }
        }
        .clipped()
        .disabled(!enabled)
        .accessibilityElement(children: .contain)
        .onAppear {
            bindActions()
            mountedIdentity = identity
            settle()
        }
        .onChange(of: open) { _, value in
            bindActions()
            if value { mountedIdentity = identity }
            if value && animatesTravel { animate(closing: false) }
            else { settle() }
        }
        .onChange(of: identity) { _, _ in
            bindActions()
            if open && mountedIdentity != identity {
                settle()
                if axis == .vertical && direction != 0 && enabled { trackReplacement() }
            }
            mountedIdentity = identity
        }
        .onChange(of: scenePhase) { _, value in if value != .active { settle(finishingClose: true) } }
        .onChange(of: direction, initial: true) { _, value in
            motion.replacementDirection = value
            bindActions()
        }
        .onChange(of: enabled) { _, value in
            bindActions()
            if !value { settle() }
        }
        .onDisappear {
            settle()
            motion.closeAction = nil; motion.cancelAction = nil
        }
    }

    private func readingLayers(in size: CGSize, geometryContext: NativeReadingPageGeometry.Context,
                               openingOrClosing: Bool, panelBounds: CGRect) -> some View {
        let depth = usesLayerBackdrop ? 0 : progress
        return ZStack {
            Group {
                if isolatesParent {
                    // Keep the source host available through title handoff;
                    // settled panels need only the existing window material.
                    NativeReadingParentSurface(frozen: panel && open && panelContentReady && !motion.active
                        && motion.parentTravel == nil && panelIdentity?.pending != true,
                        motion: motion, visibility: usesLayerBackdrop ? 1 - progress : 1,
                        travel: usesLayerBackdrop ? motion.parentTravel : nil,
                        finished: { command in
                            // A retreat can finish while another Close prepares its source.
                            if !command.returning && panelTransition == nil && motion.parentTravel == command {
                                motion.parentTravel = nil
                            }
                        }, content: parent)
                } else { parent }
            }
                .overlay { Color.black.opacity(axis == .horizontal ? 0.14 * depth : 0).allowsHitTesting(false) }
                .blur(radius: panel ? 5 * depth : axis == .horizontal && focusBlur && motion.active ? 16 * progress : 0)
                .offset(x: stationaryParent || axis == .vertical ? 0 : -0.25 * size.width * progress * direction,
                        y: stationaryParent || axis == .horizontal ? 0 : -size.height * progress * direction)
                .opacity(panel ? 1 - (isolatesParent ? 1 : 0.78) * depth : open && !openingOrClosing ? 0 : 1)
                .allowsHitTesting(!open && enabled)
                .disabled(open && (axis == .horizontal || progress == 1 && !openingOrClosing))
                .accessibilityHidden(open)
            if panel && open {
                NativeReadingPanelBackdrop(panel: panelBounds,
                    onDismiss: enabled && !motion.active ? onPanelOutsideClick : nil)
                    .accessibilityHidden(true)
            }
            if open && panel {
                NativeReadingPanelViewport(target: panelBounds, source: panelSource?(),
                    usesGlass: panelUsesGlass,
                    open: panelContentReady || panelTransition != nil,
                    transition: panelTransition, contentReady: panelContentReady,
                    readerPreloading: panelReaderPreloading,
                    identity: panelIdentity,
                    onOpeningStarted: preloadPanelReader,
                    onCompletion: finishPanelTransition,
                    // A host retaining routes supplies a stable container identity;
                    // it still owns each document's route identity inside.
                    content: front.id(panelFrontIdentity ?? identity)
                        .environment(\.nativeReadingEntranceReady,
                            parentEntranceReady && panelContentReady
                                && !motion.active
                                && (panelIdentity?.pending != true))
                        .environment(\.nativeThreadIdentityVisit, panelIdentity)
                        .environment(\.nativeReadingPanelClosing, motion.phase == .closing)
                        .environment(\.nativeReportPanelReturn, reportPanelMotion && panelContentReady && motion.isReturning
                            ? NativeReportPanelReturn(source: panelSource?()?.offsetBy(dx: -panelBounds.minX, dy: -panelBounds.minY),
                                startedAt: reportReturnStartedAt, duration: duration) : nil))
            } else if open {
                front.id(identity)
                    .environment(\.nativeReadingEntranceReady, parentEntranceReady && !motion.active)
                    .frame(width: size.width, height: size.height)
                    .background {
                        NativeReadingPageAnchor(geometry: geometry, role: .front, geometryContext: geometryContext)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .modifier(ReadingPageSurface(progress: progress, active: motion.active))
                    .offset(x: size.width * (1 - progress) * direction)
            }
        }
    }

    @ViewBuilder private func historyPage(height: CGFloat) -> some View {
        if open {
            ZStack {
                ForEach([identity], id: \.self) { _ in
                    front
                        .environment(\.nativeReadingEntranceReady, parentEntranceReady && !motion.active)
                        .transition(.asymmetric(
                            insertion: .modifier(
                                active: ReadingPageReplacementOffset(travel: height, motion: motion),
                                identity: ReadingPageReplacementOffset(travel: 0, motion: motion)),
                            removal: .modifier(
                                active: ReadingPageReplacementOffset(travel: -height, motion: motion),
                                identity: ReadingPageReplacementOffset(travel: 0, motion: motion))))
                }
            }
            .animation(direction != 0 ? curve : nil, value: identity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bindActions() {
        motion.closeAction = { requestClose() }
        motion.cancelAction = { settle(finishingClose: $0, cancelReturn: true) }
    }

    private func requestClose() {
        guard open, !motion.isReturning else { return }
        // Reversing an opening uses the already participating parent immediately.
        // Only a settled detail needs to refresh its retained, paused backdrop.
        guard let prepareParent, !motion.active else {
            if animatesTravel { animate(closing: true) }
            else { onClose() }
            return
        }
        animationTask?.cancel(); animationTask = nil
        frames.stop()
        generation += 1
        let token = generation
        motion.phase = .preparingClose
        onParentPresentationChange?(true)
        animationTask = Task { @MainActor in
            guard !Task.isCancelled, generation == token else { return }
            await prepareParent()
            guard !Task.isCancelled, generation == token else { return }
            // The workspace refreshed the source after this action was bound.
            // Sample it now, while the returned projection still owns this visit.
            let missingSource = panel && panelSource != nil && panelSource?() == nil
            if !animatesTravel {
                progress = 0
                motion.phase = .idle
                onClose()
            } else { animate(closing: true, fadeInPlace: missingSource) }
        }
    }

    private func settle(finishingClose: Bool = false, cancelReturn: Bool = false) {
        panelIdentity?.finish()
        // Layout/activation can interrupt the animation after Close was accepted.
        // Complete that visit's intent, but never close a replacement route or
        // turn an explicit cancellation into navigation.
        let finishClose = finishingClose && motion.isReturning && open && mountedIdentity == identity
        let reopening = cancelReturn && !finishingClose && open ? motion.parentTravel : nil
        let retreat = reopening?.returning == true
        // Once the reader is restored, another Open leaves the independent
        // backdrop retreat on its original clock, even during Close preparation.
        let continuingRetreat = usesLayerBackdrop && reopening?.returning == false && panelTransition == nil
        animationTask?.cancel(); animationTask = nil
        frames.stop()
        generation += 1
        let token = generation
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if retreat {
                motion.moveParent(returning: false, duration: duration)
                if usesLayerBackdrop { progress = 1 }
            } else {
                if !continuingRetreat { motion.parentTravel = nil }
                progress = open ? 1 : 0
            }
            panelTransition = nil
            historyTravel = nil
            panelContentReady = open
            panelReaderPreloading = false
            reportReturnStartedAt = nil
            motion.phase = .idle
        }
        if retreat && !usesLayerBackdrop {
            // Reopening restores the live reader immediately. Keep its partially
            // revealed parent drawable until the backdrop and filters retreat.
            withAnimation(curve, completionCriteria: .removed) { progress = 1 } completion: {
                if generation == token { motion.parentTravel = nil }
            }
        }
        onParentPresentationChange?(!open || finishClose)
        if finishClose { onClose() }
    }

    private var curve: Animation { .timingCurve(0.42, 0, 0.58, 1, duration: duration) }

    private func trackReplacement() {
        motion.phase = .replacing
        let token = generation
        animationTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(duration + 2.0 / 60)) } catch { return }
            guard generation == token else { return }
            motion.phase = .idle
            animationTask = nil
        }
    }

    private func preloadPanelReader(_ token: Int) {
        guard threadPanelMotion, generation == token,
              panelTransition?.generation == token, panelTransition?.closing == false else { return }
        panelReaderPreloading = true
    }

    private func finishHistoryTravel(_ command: HistoryPageTravel) {
        guard generation == command.generation, historyTravel == command else { return }
        progress = command.closing ? 0 : 1
        historyTravel = nil
        motion.phase = .idle
        if command.closing { onClose() }
        else { onParentPresentationChange?(false) }
    }

    private func finishPanelTransition(_ token: Int, _ wasClosing: Bool) {
        guard generation == token, panelTransition?.generation == token else { return }
        panelTransition = nil
        motion.parentTravel = nil
        reportReturnStartedAt = nil
        motion.phase = .idle
        if wasClosing { onClose() }
        else {
            panelContentReady = true
            onParentPresentationChange?(false)
        }
    }

    private func animate(closing: Bool, fadeInPlace: Bool = false) {
        // Freeze Overview's display projection before mounting a panel. Its
        // authoritative catalog still receives updates, and return preparation
        // refreshes the retained canvas before closing begins.
        onParentPresentationChange?(!panel || closing)
        guard closing || direction != 0 else {
            settle()
            if closing { onClose() }
            return
        }
        let returningDuringOpening = closing && motion.phase == .opening
        motion.phase = closing ? .closing : .opening
        if panel {
            animationTask?.cancel(); animationTask = nil
            frames.stop()
            generation += 1
            let travelDuration = fadeInPlace ? 0.16 : duration
            if isolatesParent {
                motion.moveParent(returning: closing, duration: travelDuration, emphasized: !closing && emphasizedOpening)
            }
            reportReturnStartedAt = closing && reportPanelMotion && panelContentReady && !fadeInPlace ? CACurrentMediaTime() : nil
            if !closing { panelContentReady = false; panelReaderPreloading = false }
            panelTransition = NativeReadingPanelTransition(generation: generation, closing: closing,
                duration: travelDuration, emphasized: !closing && emphasizedOpening, thread: threadPanelMotion,
                report: reportPanelMotion && panelContentReady, fadeInPlace: fadeInPlace)
            if usesLayerBackdrop {
                progress = closing ? 0 : 1
            } else {
                withAnimation(!closing && emphasizedOpening
                    ? .timingCurve(0.76, 0, 0.24, 1, duration: duration) : .timingCurve(0.42, 0, 0.58, 1, duration: travelDuration)) {
                    progress = closing ? 0 : 1
                }
            }
            return
        }
        if axis == .vertical {
            animationTask?.cancel(); animationTask = nil
            generation += 1
            historyTravel = HistoryPageTravel(generation: generation, closing: closing,
                duration: duration, emphasized: emphasizedOpening && !closing)
            return
        }
        animationTask?.cancel(); animationTask = nil
        let frameGeneration = frames.begin()
        generation += 1
        let token = generation
        let initialProgress: Double
        if returningDuringOpening, let displayed = geometry.progress(identity: identity, direction: direction) {
            // A queued SwiftUI update can be ahead of the native geometry at
            // the click. Retarget from that committed pose, without flushing
            // pending layout or advancing the opening before reversing it.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { progress = displayed }
            initialProgress = displayed
        } else { initialProgress = progress }
        // Horizontal travel shares progress with the parent blur and page
        // shadow. Explicit samples let cancellation settle all three together.
        let controlPoints: (x1: Double, x2: Double) = !closing && emphasizedOpening
            ? (0.76, 0.24) : (0.42, 0.58)
        let targetProgress = closing ? 0.0 : 1.0
        animationTask = Task { @MainActor in
            // Commit the offscreen front (or reveal the blurred retained
            // parent on return) before advancing the shared timeline. Without
            // preparation SwiftUI can coalesce insertion with its final pose.
            do { try await Task.sleep(for: .seconds(2.0 / 60)) } catch { return }
            guard !Task.isCancelled, generation == token else { return }
            let start = ContinuousClock.now
            animationTask = nil
            frames.start(generation: frameGeneration) {
                // A settle or retarget may have retired this route after the
                // display callback was queued. Progress has no asynchronous hop.
                guard generation == token else { return }
                let elapsed = start.duration(to: .now)
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                let time = min(1, seconds / duration)
                let eased = NativeReadingPageTiming.sample(x1: controlPoints.x1, x2: controlPoints.x2, at: time)
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { progress = initialProgress + (targetProgress - initialProgress) * eased }
                guard generation == token, time >= 1 else { return }
                frames.stop()
                motion.phase = .idle
                if !closing { onParentPresentationChange?(false) }
                // Keep destination, navigation and selection until return ends.
                if closing { onClose() }
            }
        }
    }
}

/// A departing view retains its insertion-time transition. Read the live
/// direction so reversing TOC order does not send both pages to the same edge.
private struct ReadingPageReplacementOffset: ViewModifier, @MainActor Animatable {
    var travel: CGFloat
    let motion: NativeReadingPageMotion
    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }
    func body(content: Content) -> some View {
        content.offset(y: travel * motion.replacementDirection)
    }
}

/// The shadow travels with the opaque page and fades at both endpoints.
private struct ReadingPageSurface: ViewModifier, @MainActor Animatable {
    var progress: Double
    let active: Bool
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let envelope = max(0, min(1, min(progress, 1 - progress) / 0.15))
        content.clipShape(RoundedRectangle(cornerRadius: active ? 24 : 0))
            .shadow(color: .black.opacity(active ? 0.16 * envelope : 0), radius: 12, x: -8, y: 0)
    }
}

/// These anchors belong to the two viewport surfaces, not to a history identity's
/// transitioning content. Geometry is read only when reversing an opening.
@MainActor final class NativeReadingPageGeometry {
    enum Role { case root, front }
    struct Context: Equatable {
        let identity: JSONText
        let axis: Axis
        let direction: CGFloat
        let size: CGSize
    }
    private weak var root: NativeReadingPageAnchorView?
    private weak var front: NativeReadingPageAnchorView?

    func install(_ view: NativeReadingPageAnchorView, role: Role, context: Context) {
        if owns(view, role: role), view.geometryContext == context { return }
        if view.owner !== self { view.owner?.remove(view) }
        view.owner = self
        view.geometryContext = context
        switch role { case .root: root = view; case .front: front = view }
    }

    func remove(_ view: NativeReadingPageAnchorView) {
        if root === view { root = nil }
        if front === view { front = nil }
        if view.owner === self { view.owner = nil; view.geometryContext = nil }
    }

    func owns(_ view: NativeReadingPageAnchorView, role: Role) -> Bool {
        guard view.owner === self else { return false }
        switch role { case .root: return root === view; case .front: return front === view }
    }

    func progress(identity: JSONText, direction: CGFloat) -> Double? {
        guard let root, let front, root !== front, owns(root, role: .root), owns(front, role: .front),
              let rootContext = root.geometryContext, let frontContext = front.geometryContext else { return nil }
        let rootWindow = root.window
        let frontWindow = front.window
        guard let window = rootWindow, frontWindow === window,
              root.ancestorShared(with: front) != nil else { return nil }
        let rootBounds = root.bounds
        let frontFrame = front.convert(front.bounds, to: root)
        let tolerance = 1 / max(1, window.backingScaleFactor)
        return Self.progress(rootBounds: rootBounds, frontFrame: frontFrame,
            rootContext: rootContext, frontContext: frontContext,
            identity: identity, direction: direction, tolerance: tolerance)
    }

    static func progress(rootBounds: CGRect, frontFrame: CGRect, rootContext: Context, frontContext: Context,
                         identity: JSONText, direction: CGFloat, tolerance: CGFloat) -> Double? {
        guard rootContext == frontContext, rootContext.identity == identity,
              rootContext.axis == .horizontal, rootContext.direction == direction else { return nil }
        let size = rootContext.size
        let values = [rootBounds.origin.x, rootBounds.origin.y, rootBounds.width, rootBounds.height,
            frontFrame.origin.x, frontFrame.origin.y, frontFrame.width, frontFrame.height,
            size.width, size.height, direction, tolerance]
        guard values.allSatisfy({ $0.isFinite }), size.width > 0, size.height > 0,
              abs(direction) == 1, tolerance >= 0, rootBounds.width > 0, rootBounds.height > 0,
              abs(rootBounds.width - size.width) <= tolerance, abs(rootBounds.height - size.height) <= tolerance,
              abs(frontFrame.width - size.width) <= tolerance, abs(frontFrame.height - size.height) <= tolerance,
              abs(frontFrame.minY - rootBounds.minY) <= tolerance else { return nil }
        let travel = rootBounds.width * direction
        guard travel.isFinite, travel != 0 else { return nil }
        let progress = 1 - (frontFrame.minX - rootBounds.minX) / travel
        let rounding = tolerance / abs(travel)
        guard progress.isFinite, progress >= -rounding, progress <= 1 + rounding else { return nil }
        return Double(min(1, max(0, progress)))
    }
}

private struct NativeReadingPageAnchor: NSViewRepresentable {
    let geometry: NativeReadingPageGeometry
    let role: NativeReadingPageGeometry.Role
    let geometryContext: NativeReadingPageGeometry.Context
    func makeNSView(context: Context) -> NativeReadingPageAnchorView { NativeReadingPageAnchorView() }
    func updateNSView(_ view: NativeReadingPageAnchorView, context: Context) {
        geometry.install(view, role: role, context: geometryContext)
    }
    static func dismantleNSView(_ view: NativeReadingPageAnchorView, coordinator: ()) { view.owner?.remove(view) }
}

@MainActor final class NativeReadingPageAnchorView: NSView {
    fileprivate(set) weak var owner: NativeReadingPageGeometry?
    fileprivate var geometryContext: NativeReadingPageGeometry.Context?
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

/// Shared by the production shell and native fixture. Margins yield only when
/// the viewport cannot support a readable compact surface.
public enum NativeReadingPanelGeometry {
    public static func frame(in size: CGSize) -> CGRect {
        let horizontal = min(76, max(12, (size.width - 320) / 2))
        let top = min(58, max(12, size.height * 0.1))
        let bottom = min(88, max(12, size.height * 0.15))
        return CGRect(x: horizontal, y: top, width: max(1, size.width - 2 * horizontal), height: max(1, size.height - top - bottom))
    }
}
