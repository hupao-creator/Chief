import AppKit
import QuartzCore
import SwiftUI

public enum NativeSidecardTiming {
    public static let duration: TimeInterval = 0.38
    private static let x1 = 0.22, x2 = 0.36
    public static let foldAnimation = Animation.timingCurve(x1, 1, x2, 1, duration: duration)
    public static var timingFunction: CAMediaTimingFunction { .init(controlPoints: Float(x1), 1, Float(x2), 1) }

    static func progress(elapsed: TimeInterval) -> CGFloat {
        let curve = UnitCurve.bezier(startControlPoint: .init(x: x1, y: 1), endControlPoint: .init(x: x2, y: 1))
        return curve.value(at: min(1, max(0, elapsed / duration)))
    }
}

/// Responders convert the original window event into their own coordinates.
/// Align their frames on input, including captured drags and releases.
@MainActor final class NativeSidecardPointerTracking {
    private var monitor: Any?

    func start(in view: NSView, align: @escaping @MainActor () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .scrollWheel,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseUp, .rightMouseUp, .otherMouseUp,
            .magnify, .smartMagnify, .rotate, .swipe, .pressure
        ]) { [weak view] event in
            MainActor.assumeIsolated {
                if let window = view?.window, event.window === window { align() }
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

extension NSView {
    /// AppKit also hit-tests during window layout. Moving a view here would
    /// invalidate the same layout pass, so translate the query into its frame.
    func hitTest(_ point: CGPoint, displayedOrigin: CGPoint) -> NSView? {
        hitTest(CGPoint(x: point.x + (frame.origin.x - displayedOrigin.x),
                        y: point.y + (frame.origin.y - displayedOrigin.y)))
    }
}

/// The document takes its destination size once. The surrounding native seat
/// carries the shell, its rounded aperture and the retained document together.
public struct NativeSidecardFold: ViewModifier {
    private let request: SidecardFoldRequest
    private let frameIdentifier: String
    private let reportReturn: Bool
    private let animatesContentSize: Bool
    private let onCompletion: (UUID) -> Void
    @Environment(\.nativeReportPanelReturn) private var returning

    public init(progress: CGFloat, source: CGRect?, destination: CGRect,
                frameIdentifier: String, animatesContentSize: Bool = false, fadesOnClose: Bool = false,
                reportReturn: Bool = false, animated: Bool = true, selection: AnyHashable? = nil,
                completionID: UUID? = nil, onCompletion: @escaping (UUID) -> Void = { _ in }) {
        request = SidecardFoldRequest(progress: min(1, max(0, progress)), source: source,
            destination: destination, fadesOnClose: fadesOnClose, animated: animated,
            selection: selection, completionID: completionID)
        self.frameIdentifier = frameIdentifier
        self.reportReturn = reportReturn
        self.animatesContentSize = animatesContentSize
        self.onCompletion = onCompletion
    }

    public func body(content: Content) -> some View {
        SidecardFoldSurface(request: request, identifier: frameIdentifier,
            returning: reportReturn ? returning : nil, onCompletion: onCompletion,
            content: content
                .frame(width: request.destination.width, height: request.destination.height, alignment: .topLeading)
                .transaction(value: request.destination.size) { if !animatesContentSize { $0.animation = nil } })
    }
}

private struct SidecardFoldRequest: Equatable {
    let progress: CGFloat
    let source: CGRect?
    let destination: CGRect
    let fadesOnClose: Bool
    let animated: Bool
    let selection: AnyHashable?
    let completionID: UUID?

    func pose(at p: CGFloat) -> SidecardPose {
        let source = source ?? CGRect(x: destination.maxX - 42, y: destination.midY - 21, width: 42, height: 42)
        let width = min(source.width, destination.width), height = min(source.height, destination.height)
        let seed = CGRect(x: destination.width - width,
            y: min(max(0, source.midY - destination.minY - height / 2), destination.height - height),
            width: width, height: height)
        let q = 1 - p
        return SidecardPose(offset: CGPoint(x: destination.minX + (source.minX - destination.minX - seed.minX) * q,
            y: destination.minY + (source.minY - destination.minY - seed.minY) * q),
            size: destination.size, aperture: CGRect(x: seed.minX * q, y: seed.minY * q,
                width: width + (destination.width - width) * p, height: height + (destination.height - height) * p),
            opacity: Float(min(1, p * 5)))
    }
}

private struct SidecardPose: Equatable {
    var offset: CGPoint
    var size: CGSize
    var aperture: CGRect
    var opacity: Float
    var radius: CGFloat
    init(offset: CGPoint, size: CGSize, aperture: CGRect, opacity: Float, radius: CGFloat? = nil) {
        self.offset = offset
        self.size = size
        self.aperture = aperture
        self.opacity = opacity
        self.radius = radius ?? min(21, aperture.width / 2, aperture.height / 2)
    }
    var visibleRect: CGRect { aperture.offsetBy(dx: offset.x, dy: offset.y) }
}

/// WindowServer keeps playing a submitted fold during a main-thread stall.
/// The local presentation tree can still reflect the last run-loop pass when
/// input resumes, so interruption and input sample the submitted CA clock.
private struct SidecardFoldLeg {
    let from: SidecardPose
    let to: SidecardPose
    let startedAt: TimeInterval
    let fadeStart: CGFloat
    let fadeEnd: CGFloat

    init(from: SidecardPose, to: SidecardPose, startedAt: TimeInterval, request: SidecardFoldRequest) {
        self.from = from
        self.to = to
        self.startedAt = startedAt
        var start: CGFloat = 0, end: CGFloat = 1
        if to.opacity > from.opacity && to.opacity == 1 {
            let admitted = CGFloat(from.opacity) / 5
            end = (0.2 - admitted) / (1 - admitted)
        } else if !request.fadesOnClose && from.opacity == 1 && to.opacity == 0 {
            let seedHeight = request.pose(at: 0).aperture.height
            let extent = from.size.height - seedHeight
            let progress = extent > 0 ? (from.aperture.height - seedHeight) / extent : 1
            if progress > 0.2 { start = 1 - 0.2 / min(1, progress) }
        }
        fadeStart = start
        fadeEnd = end
    }

    func pose(at time: TimeInterval) -> SidecardPose {
        let p = NativeSidecardTiming.progress(elapsed: time - startedAt)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        func point(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: mix(a.x, b.x), y: mix(a.y, b.y)) }
        func size(_ a: CGSize, _ b: CGSize) -> CGSize { CGSize(width: mix(a.width, b.width), height: mix(a.height, b.height)) }
        let alpha = Float(min(1, max(0, (p - fadeStart) / (fadeEnd - fadeStart))))
        return SidecardPose(offset: point(from.offset, to.offset), size: size(from.size, to.size),
            aperture: CGRect(origin: point(from.aperture.origin, to.aperture.origin), size: size(from.aperture.size, to.aperture.size)),
            opacity: from.opacity + (to.opacity - from.opacity) * alpha, radius: mix(from.radius, to.radius))
    }

    func opacityTrack() -> CAKeyframeAnimation {
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.duration = NativeSidecardTiming.duration
        opacity.values = [from.opacity, to.opacity]
        opacity.keyTimes = [0, 1]
        if fadeStart > 0 {
            opacity.values = [from.opacity, from.opacity, to.opacity]
            opacity.keyTimes = [0, NSNumber(value: Double(fadeStart)), 1]
        } else if fadeEnd < 1 {
            opacity.values = [from.opacity, to.opacity, to.opacity]
            opacity.keyTimes = [0, NSNumber(value: Double(fadeEnd)), 1]
        }
        return opacity
    }
}

private struct SidecardFoldSurface<Content: View>: NSViewRepresentable {
    let request: SidecardFoldRequest
    let identifier: String
    let returning: NativeReportPanelReturn?
    let onCompletion: (UUID) -> Void
    let content: Content

    func makeNSView(context: Context) -> SidecardFoldView { SidecardFoldView() }
    func updateNSView(_ view: SidecardFoldView, context: Context) {
        view.update(request, returning: returning, content: AnyView(content.environment(\.self, context.environment)),
            paper: NativePalette.thread.canvas.swiftUI.resolve(in: context.environment).cgColor,
            border: NativePalette.thread.line.swiftUI.opacity(0.6).resolve(in: context.environment).cgColor,
            markerID: identifier + "-frame", enabled: context.environment.isEnabled, onCompletion: onCompletion)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidecardFoldView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    static func dismantleNSView(_ view: SidecardFoldView, coordinator: ()) { view.retire() }
}

private final class SidecardSeat: NSView {
    override var isFlipped: Bool { true }
}

private final class SidecardFrameMarker: NSView, NativeReadingPresentedFrame {
    weak var owner: SidecardFoldView?
    func presentedFrame(in view: NSView?) -> CGRect { owner?.presentedFrame(in: view) ?? .zero }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class SidecardFoldView: NSView {
    private let seat = SidecardSeat()
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private let aperture = CALayer()
    private let marker = SidecardFrameMarker()
    private var request: SidecardFoldRequest?
    private var target: SidecardPose?
    private var leg: SidecardFoldLeg?
    private var returning = false
    private var returnStart: TimeInterval?
    private var sequence = 0
    private var interactive = false
    private var windowSize: CGSize?
    private let pointer = NativeSidecardPointerTracking()
    private var onCompletion: ((UUID) -> Void)?
    private let key = "sidecard.fold"

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var intrinsicContentSize: NSSize { CGSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Report's outer column may already have its new width when its
        // outgoing Sidecard is still travelling over the old column.
        clipsToBounds = false
        seat.wantsLayer = true
        seat.layer?.anchorPoint = .zero
        seat.layer?.cornerRadius = 21
        seat.layer?.borderWidth = 1
        aperture.anchorPoint = .zero
        aperture.backgroundColor = CGColor(gray: 1, alpha: 1)
        seat.layer?.mask = aperture
        host.sizingOptions = []
        host.safeAreaRegions = []
        seat.addSubview(host)
        addSubview(seat)
        marker.owner = self
        marker.setAccessibilityElement(false)
        addSubview(marker)
    }
    required init?(coder: NSCoder) { nil }

    func update(_ next: SidecardFoldRequest, returning route: NativeReportPanelReturn?, content: AnyView,
                paper: CGColor, border: CGColor, markerID: String, enabled: Bool, onCompletion: @escaping (UUID) -> Void) {
        self.onCompletion = onCompletion
        interactive = enabled && next.progress > 0 && route == nil
        marker.identifier = .init(markerID)
        let previous = request
        let viewport = window?.contentView?.bounds.size
        let resized = windowSize != nil && viewport != windowSize
        windowSize = viewport

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        seat.layer?.backgroundColor = paper
        seat.layer?.borderColor = border
        if let route {
            if !returning, let pose = displayedPose {
                stop()
                install(pose)
            }
            returning = true
            if let start = route.startedAt, returnStart != start, let layer = seat.layer {
                returnStart = start
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = layer.opacity
                fade.toValue = 0
                fade.beginTime = layer.convertTime(start, from: nil)
                fade.duration = route.duration
                fade.timingFunction = NativeReadingPanelReturn.timing
                layer.opacity = 0
                layer.add(fade, forKey: "report.sidecard.return")
            }
            return
        }
        host.rootView = content
        let interruptedReturn = returning
        returning = false
        returnStart = nil
        request = next
        guard next != previous || interruptedReturn || resized else { return }
        var end = next.pose(at: next.progress)
        let now = CACurrentMediaTime()
        var from = leg?.pose(at: now) ?? target ?? end
        let changed = previous?.progress != next.progress || previous?.selection != next.selection
        let wasMoving = leg != nil
        if !interruptedReturn, !resized, next.animated, !changed,
           previous?.completionID == next.completionID,
           end == target || (next.fadesOnClose && next.progress == 0 && previous?.destination == next.destination) {
            // Measuring a launcher again does not interrupt travel to the same endpoint.
            return
        }
        if next.fadesOnClose && next.progress == 0 && previous?.progress != 0 {
            // A link dismissal fades where the Browser is currently displayed.
            end = from
            end.opacity = 0
        }
        if next.fadesOnClose && previous?.progress == 0 && next.progress > 0 && !wasMoving {
            from = next.pose(at: 0)
        }
        stop()
        install(end)
        let retargetsLauncher = wasMoving && next.progress == 0 && previous?.source != next.source
        let animate = next.animated && previous != nil && window != nil && !resized &&
            (changed || retargetsLauncher) && !interruptedReturn
        guard animate, from != end, from.opacity > 0 || end.opacity > 0 else { complete(); return }
        submit(SidecardFoldLeg(from: from, to: end, startedAt: now, request: next))
        if interactive && from.offset != end.offset {
            pointer.start(in: self) { [weak self] in self?.alignInput() }
        }
    }

    private var displayedPose: SidecardPose? {
        leg?.pose(at: CACurrentMediaTime()) ?? target
    }

    fileprivate func presentedFrame(in view: NSView?) -> CGRect {
        convert(displayedPose?.visibleRect ?? .zero, to: view)
    }

    private func install(_ pose: SidecardPose) {
        target = pose
        seat.frame = CGRect(origin: pose.offset, size: pose.size)
        seat.layer?.position = pose.offset
        seat.layer?.opacity = pose.opacity
        host.frame = seat.bounds
        aperture.frame = pose.aperture
        aperture.cornerRadius = pose.radius
        marker.frame = pose.visibleRect
    }

    private func submit(_ leg: SidecardFoldLeg) {
        let from = leg.from, to = leg.to
        guard let layer = seat.layer else { complete(); return }
        self.leg = leg
        let ticket = sequence
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                guard let self, ticket == self.sequence else { return }
                self.leg = nil
                self.pointer.stop()
                // Hit testing may have fitted AppKit's event coordinates to a
                // moving seat. Restore the settled coordinate system.
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.install(to)
                CATransaction.commit()
                self.complete()
            }
        }
        func basic(_ path: String, _ start: Any, _ end: Any) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: path)
            animation.fromValue = start
            animation.toValue = end
            animation.duration = NativeSidecardTiming.duration
            return animation
        }
        func add(_ tracks: [CAAnimation], to layer: CALayer) {
            let group = CAAnimationGroup()
            group.animations = tracks
            group.beginTime = layer.convertTime(leg.startedAt, from: nil)
            group.duration = NativeSidecardTiming.duration
            group.timingFunction = NativeSidecardTiming.timingFunction
            layer.add(group, forKey: key)
        }
        add([basic("position", NSValue(point: from.offset), NSValue(point: to.offset)),
             basic("bounds.size", NSValue(size: from.size), NSValue(size: to.size)), leg.opacityTrack()], to: layer)
        add([basic("position", NSValue(point: from.aperture.origin), NSValue(point: to.aperture.origin)),
             basic("bounds.size", NSValue(size: from.aperture.size), NSValue(size: to.aperture.size)),
             basic("cornerRadius", from.radius, to.radius)], to: aperture)
        CATransaction.commit()
    }

    private func complete() {
        guard let id = request?.completionID else { return }
        let ticket = sequence
        Task { @MainActor [weak self] in
            guard let self, ticket == sequence, request?.completionID == id else { return }
            onCompletion?(id)
        }
    }

    private func stop() {
        sequence += 1
        leg = nil
        pointer.stop()
        seat.layer?.removeAnimation(forKey: key)
        seat.layer?.removeAnimation(forKey: "report.sidecard.return")
        aperture.removeAnimation(forKey: key)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard interactive, let pose = displayedPose else { return nil }
        let local = convert(point, from: superview)
        let shape = CGPath(roundedRect: pose.visibleRect, cornerWidth: pose.radius, cornerHeight: pose.radius, transform: nil)
        guard shape.contains(local) else { return nil }
        // A narrowing paper can briefly extend past the destination document.
        return seat.hitTest(local, displayedOrigin: pose.offset) ?? self
    }

    private func alignInput() {
        guard leg != nil, let pose = displayedPose, let target,
              seat.frame.origin != pose.offset else { return }
        // The responder receives the original window event. Align its actual
        // frame and keep the visible layer on its independent position track.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        seat.setFrameOrigin(pose.offset)
        seat.layer?.position = target.offset
        CATransaction.commit()
    }

    override func accessibilityChildren() -> [Any]? {
        interactive ? super.accessibilityChildren() : []
    }

    func retire() {
        stop()
        onCompletion = nil
        request = nil
        host.rootView = AnyView(EmptyView())
    }
}
