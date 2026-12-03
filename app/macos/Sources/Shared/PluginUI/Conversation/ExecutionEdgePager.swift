import AppKit
import SwiftUI
import ChiefCore
import ChiefPluginAPI

struct ExecutionEdgeTarget: Equatable {
    let thread: JSONText
    let id: JSONText
    let title: String
    let emoji: String
}

struct ExecutionEdgeRoute: Equatable {
    let thread: JSONText
    let source: JSONText
    let older: ExecutionEdgeTarget?
    let newer: ExecutionEdgeTarget?
}

struct ExecutionScrollMarker: NSViewRepresentable {
    let reader: ExecutionEdgePager
    let thread: JSONText
    let id: JSONText?
    var localRoute: ExecutionEdgeRoute? = nil
    @Environment(\.nativeReadingInteractionActive) private var active

    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        marker.reader = reader
        reader.markers.add(marker)
        return marker
    }
    func updateNSView(_ view: Marker, context: Context) {
        let changedPage = view.thread != thread || view.id != id || view.active != active
        if changedPage || view.localRoute != localRoute { reader.invalidateContact(on: view) }
        view.localRoute = localRoute
        view.thread = thread; view.id = id; view.active = active
        view.observeViewport()
        if changedPage { view.restartDwell() }
    }
    final class Marker: NSView {
        weak var reader: ExecutionEdgePager?
        var thread: JSONText?
        var id: JSONText?
        var active = false
        var localRoute: ExecutionEdgeRoute?
        private weak var clip: NSClipView?
        private weak var document: NSView?
        private struct EdgeRest {
            enum Contact {
                case idle
                case measuring(start: TimeInterval, samples: Int, distance: CGFloat)
                case admitted
            }
            var readyAt: ContinuousClock.Instant?
            var contact = Contact.idle
            var atEdge = false
            var admitted: Bool {
                if case .admitted = contact { return true }
                return false
            }

            mutating func update(inwardDistance: CGFloat) {
                atEdge = inwardDistance <= 0.5
                if !atEdge { contact = .idle }
                if abs(inwardDistance) > 0.5 { readyAt = nil }
                else if readyAt == nil { readyAt = .now + .milliseconds(250) }
            }
            mutating func beginContact(at timestamp: TimeInterval) {
                guard atEdge else { contact = .idle; return }
                if let readyAt, readyAt <= .now { contact = .admitted }
                else { contact = .measuring(start: timestamp, samples: 0, distance: 0) }
            }

            mutating func travel(_ dy: CGFloat, sideways: CGFloat, at timestamp: TimeInterval) -> CGFloat? {
                if admitted { return dy }
                guard case let .measuring(start, samples, distance) = contact else { return nil }
                guard timestamp - start <= 0.16, dy > abs(sideways) else {
                    contact = .idle
                    return nil
                }
                let total = distance + dy
                if samples + 1 >= 3 && total >= 36 {
                    contact = .admitted
                    return total
                }
                contact = .measuring(start: start, samples: samples + 1, distance: total)
                return nil
            }
        }
        private var top = EdgeRest(), bottom = EdgeRest()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observeViewport()
        }

        func observeViewport() {
            let next = window == nil ? nil : enclosingScrollView?.contentView
            let nextDocument = next?.documentView
            guard clip !== next || document !== nextDocument else { return }
            let center = NotificationCenter.default
            if let clip { center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip) }
            if let document { center.removeObserver(self, name: NSView.frameDidChangeNotification, object: document) }
            reader?.invalidateContact(on: self)
            clip = next
            document = nextDocument
            if let next {
                next.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(updateEdges),
                    name: NSView.boundsDidChangeNotification, object: next)
            }
            if let nextDocument {
                nextDocument.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(updateEdges),
                    name: NSView.frameDidChangeNotification, object: nextDocument)
            }
            restartDwell()
        }

        @objc private func updateEdges() {
            guard active, let clip else { return }
            let range = ExecutionEdgePager.limits(of: clip)
            top.update(inwardDistance: clip.bounds.minY - range.lowerBound)
            bottom.update(inwardDistance: range.upperBound - clip.bounds.minY)
            if let pull = reader?.pull, !(pull.older ? top.admitted : bottom.admitted) {
                reader?.invalidateContact(on: self)
            }
        }

        func restartDwell() {
            top = EdgeRest()
            bottom = EdgeRest()
            updateEdges()
        }

        func beginContact(at timestamp: TimeInterval) {
            updateEdges()
            // An arrival contact cannot become a candidate halfway through the scroll.
            top.beginContact(at: timestamp)
            bottom.beginContact(at: timestamp)
        }

        func travel(older: Bool, event: NSEvent) -> CGFloat? {
            // A short page can start at either edge. Keep one direction per contact.
            if older {
                bottom.contact = .idle
                return top.travel(event.scrollingDeltaY, sideways: event.scrollingDeltaX, at: event.timestamp)
            }
            top.contact = .idle
            return bottom.travel(-event.scrollingDeltaY, sideways: event.scrollingDeltaX, at: event.timestamp)
        }

        // The mounted Thread supplies readable runs. The Report supplies
        // neighboring cards only at the ends of that history.
        func resolvedRoute(_ outer: ExecutionEdgeRoute) -> ExecutionEdgeRoute {
            guard let localRoute, localRoute.thread == outer.thread, localRoute.source == outer.source else { return outer }
            return .init(thread: outer.thread, source: outer.source,
                         older: localRoute.older ?? outer.older, newer: localRoute.newer ?? outer.newer)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension EnvironmentValues {
    @Entry var reportExecutionEdgePager: ExecutionEdgePager? = nil
}

struct ExecutionEdgePull {
    static let threshold: CGFloat = 144
    static let disarmDistance: CGFloat = 112
    let target: ExecutionEdgeTarget
    let older: Bool
    let distance: CGFloat
    let armed: Bool
}

@MainActor @Observable final class ExecutionEdgePager {
    let markers = NSHashTable<ExecutionScrollMarker.Marker>.weakObjects()
    @ObservationIgnored weak var panel: ExecutionEdgePanel?
    private(set) var pull: ExecutionEdgePull? {
        didSet {
            if pull != nil {
                if panel?.reader !== self { panel?.reader = self }
            } else if panel?.reader === self {
                panel?.reader = nil
            }
        }
    }
    @ObservationIgnored private weak var source: ExecutionScrollMarker.Marker?
    @ObservationIgnored private weak var momentumSource: ExecutionScrollMarker.Marker?
    @ObservationIgnored private var contactRoute: ExecutionEdgeRoute?
    @ObservationIgnored private var discardMomentum = false

    @ObservationIgnored private var axis: Axis?
    @ObservationIgnored private var initialTravel = CGSize.zero

    func invalidateContact(on marker: ExecutionScrollMarker.Marker) {
        if source === marker { cancel() }
    }

    func cancel() {
        let previous = source
        source = nil
        contactRoute = nil
        pull = nil
        previous?.restartDwell()
        axis = nil
        initialTravel = .zero
    }

    func resetViewport() {
        cancel()
        momentumSource = nil
        for marker in markers.allObjects { marker.restartDwell() }
    }

    private func tracksVertical(_ event: NSEvent) -> Bool {
        if let axis { return axis == .vertical }
        initialTravel.width += event.scrollingDeltaX
        initialTravel.height += event.scrollingDeltaY
        let x = abs(initialTravel.width), y = abs(initialTravel.height)
        guard max(x, y) >= 5 else { return false }
        if y > 1.2 * x { axis = .vertical }
        else if x > 1.2 * y { axis = .horizontal }
        return axis == .vertical
    }

    // Observe the reading timeline's own wheel stream. AppKit retains ordinary
    // scrolling and rubber-banding, including the event that reaches the edge.
    func handle(_ event: NSEvent, in window: NSWindow, route: ExecutionEdgeRoute?,
                select: (ExecutionEdgePull) -> Void) -> Bool {
        let phase = event.phase
        if phase.contains(.cancelled) { cancel(); return false }
        // A release can share a packet with the beginning of momentum. Commit
        // the indicated selection once, before ignoring any momentum delta.
        if phase.contains(.ended) {
            momentumSource = source
            if let source, source.active, source.window === window, let route, contactRoute == source.resolvedRoute(route), let pull, pull.armed {
                discardMomentum = true
                select(pull)
            }
            cancel()
            return discardMomentum && !event.momentumPhase.isEmpty
        }
        if !event.momentumPhase.isEmpty {
            if momentumSource == nil, let route {
                momentumSource = marker(at: event, in: window, route: route)
            }
            momentumSource?.restartDwell()
            if event.momentumPhase.contains(.ended) { momentumSource = nil }
            cancel()
            return discardMomentum
        }
        if phase.contains(.began) || phase.contains(.mayBegin) || phase.isEmpty {
            momentumSource = nil
            cancel(); discardMomentum = false
        }
        guard event.hasPreciseScrollingDeltas, phase.contains(.began) || phase.contains(.changed) else { return false }
        guard let route, event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty else {
            cancel(); return false
        }
        if phase.contains(.began) {
            source = marker(at: event, in: window, route: route)
            source?.beginContact(at: event.timestamp)
            contactRoute = source?.resolvedRoute(route)
        }
        guard let source, source.active, let scroll = source.enclosingScrollView,
              scroll.window === window, scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)),
              let contactRoute, contactRoute == source.resolvedRoute(route) else {
            cancel(); return false
        }
        guard tracksVertical(event) else { return false }
        let dy = event.scrollingDeltaY
        guard dy != 0 else { return false }
        let older = pull?.older ?? (dy > 0)
        guard let travel = source.travel(older: older, event: event) else { return false }
        guard let target = older ? contactRoute.older : contactRoute.newer else { return false }
        // Once claimed, only signed finger travel changes progress. Elastic
        // clip bounds and sideways samples can move independently of the fingers.
        if pull == nil {
            // Early samples go to AppKit while intent is uncertain. Pin any
            // resulting rubber-band offset when the preview takes ownership.
            let clip = scroll.contentView
            let bounds = Self.limits(of: clip)
            let edge = older ? bounds.lowerBound : bounds.upperBound
            guard older ? clip.bounds.minY <= edge + 0.5 : clip.bounds.minY >= edge - 0.5 else { return false }
            if abs(clip.bounds.minY - edge) > 0.5 { clip.scroll(to: CGPoint(x: clip.bounds.minX, y: edge)) }
        }
        let distance = min(ExecutionEdgePull.threshold + 12, (pull?.distance ?? 0) + travel)
        if distance > 0 {
            let armed = distance >= ExecutionEdgePull.threshold || (pull?.armed == true && distance > ExecutionEdgePull.disarmDistance)
            if armed && pull?.armed != true {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            pull = ExecutionEdgePull(target: target, older: older, distance: distance, armed: armed)
        } else {
            pull = nil
        }
        // Suppress elastic travel underneath the moving glass once this gesture owns the edge.
        return true
    }

    private func marker(at event: NSEvent, in window: NSWindow, route: ExecutionEdgeRoute) -> ExecutionScrollMarker.Marker? {
        guard let content = window.contentView else { return nil }
        let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        return markers.allObjects.first { marker in
            guard marker.active, marker.thread == route.thread, marker.id == route.source,
                  marker.window === window, let timeline = marker.enclosingScrollView else { return false }
            return Self.verticalInput(from: hit, belongsTo: timeline)
        }
    }

    private static func verticalInput(from hit: NSView?, belongsTo timeline: NSScrollView) -> Bool {
        var candidate = (hit as? NSScrollView) ?? hit?.enclosingScrollView
        while let scroll = candidate {
            if scroll === timeline { return true }
            // Tables and code fences own horizontal travel. A nested viewport
            // with vertical travel keeps its input even if its scroller is hidden.
            guard scroll.hasHorizontalScroller, !scroll.hasVerticalScroller else { return false }
            let range = limits(of: scroll.contentView)
            guard range.upperBound - range.lowerBound <= 0.5 else { return false }
            candidate = scroll.superview?.enclosingScrollView
        }
        return false
    }

    static func limits(of clip: NSClipView) -> ClosedRange<CGFloat> {
        var bounds = clip.bounds
        bounds.origin.y = -1e7
        let top = clip.constrainBoundsRect(bounds).minY
        bounds.origin.y = 1e7
        return top...max(top, clip.constrainBoundsRect(bounds).minY)
    }
}

/// One monitor survives replacement of the timeline so trailing momentum from
/// a completed turn cannot scroll its destination. A contact starts on the
/// active timeline or one of its horizontal-only viewports.
struct ExecutionEdgeInput: NSViewRepresentable {
    let pager: ExecutionEdgePager
    let route: ExecutionEdgeRoute?
    let select: (ExecutionEdgePull) -> Void

    func makeNSView(context: Context) -> Attachment { Attachment() }
    func updateNSView(_ view: Attachment, context: Context) {
        if view.route?.thread != route?.thread || view.route?.source != route?.source { pager.resetViewport() }
        else if view.route != route { pager.cancel() }
        view.route = route
        pager.panel = context.environment.executionEdgePanel
        view.pager = pager
        view.select = select
    }
    static func dismantleNSView(_ view: Attachment, coordinator: ()) { view.detach() }

    final class Attachment: NSView {
        weak var pager: ExecutionEdgePager?
        var route: ExecutionEdgeRoute?
        var select: ((ExecutionEdgePull) -> Void)?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            for name in [NSWindow.didResignKeyNotification, NSWindow.willBeginSheetNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(interrupt), name: name, object: window)
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let consumed = MainActor.assumeIsolated {
                    guard let self, let window = self.window, event.window === window,
                          let select = self.select else { return false }
                    return self.pager?.handle(event, in: window, route: self.route, select: select) == true
                }
                return consumed ? nil : event
            }
        }
        @objc private func interrupt() { pager?.resetViewport() }
        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            NotificationCenter.default.removeObserver(self)
            interrupt()
        }
    }
}

/// Keeps one wheel monitor at the Report viewport across execution visits.
public struct NativeReportExecutionEdges: ViewModifier {
    let source: ApplicationExecutionRef?
    let previous: ApplicationExecutionPresentation?
    let next: ApplicationExecutionPresentation?
    let select: (ApplicationExecutionRef, NativeReportExecutionDirection) -> Void
    @State private var pager = ExecutionEdgePager()

    public init(source: ApplicationExecutionRef?, previous: ApplicationExecutionPresentation?, next: ApplicationExecutionPresentation?,
                select: @escaping (ApplicationExecutionRef, NativeReportExecutionDirection) -> Void) {
        self.source = source; self.previous = previous; self.next = next; self.select = select
    }

    public func body(content: Content) -> some View {
        content
            .environment(\.reportExecutionEdgePager, pager)
            .overlay {
                ZStack {
                    ExecutionEdgeFeedback(pull: pager.pull, topLeadingClearance: 48)
                    ExecutionEdgeObservation(pull: pager.pull)
                }
                .background(ExecutionEdgeInput(pager: pager, route: route) { pull in
                    let target = pull.target
                    select(.init(thread: .init(threadID: target.thread, typeID: "agent"), executionID: target.id),
                           pull.older ? .previous : .next)
                })
                .allowsHitTesting(false)
            }
    }

    private var route: ExecutionEdgeRoute? {
        guard let source else { return nil }
        func target(_ presentation: ApplicationExecutionPresentation?) -> ExecutionEdgeTarget? {
            presentation.map { .init(thread: $0.reference.thread.threadID, id: $0.reference.executionID,
                title: $0.title.string, emoji: $0.emoji ?? "📝") }
        }
        return .init(thread: source.thread.threadID, source: source.executionID, older: target(previous), newer: target(next))
    }
}
