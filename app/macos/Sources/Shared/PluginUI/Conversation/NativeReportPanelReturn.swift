import AppKit
import QuartzCore
import SwiftUI

/// Preparation retains layout without a start time. Both native surfaces use
/// the same monotonic start and duration as the owning route's completion.
public struct NativeReportPanelReturn {
    public let source: CGRect?
    public let startedAt: TimeInterval?
    public let duration: TimeInterval
    public init(source: CGRect?, startedAt: TimeInterval?, duration: TimeInterval) {
        self.source = source; self.startedAt = startedAt; self.duration = duration
    }
}

public enum NativeReportColumn: Hashable, Sendable {
    case full, browser, references, execution
}

public extension NativeReportSidecardPresentation {
    var column: NativeReportColumn {
        switch active {
        case nil: .full
        case .browser: .browser
        case .relatedExecutions: selectedExecution == nil ? .references : .execution
        }
    }
}

public extension EnvironmentValues {
    @Entry var nativeReportLayoutSizes: (content: CGSize, workspace: CGSize)?
    @Entry var nativeReportPanelReturn: NativeReportPanelReturn? = nil
}

public extension View {
    func nativeReportMainReturn(size: CGSize, workspaceSize: CGSize? = nil, column: NativeReportColumn? = nil,
                                animated: Bool = false) -> some View {
        // Keep the shrinking edge reachable while SwiftUI lays out its siblings at their destination.
        let coverage = workspaceSize ?? size
        return ReportReturnHost(content: self, main: true, column: column, size: size, animated: animated)
            .frame(width: coverage.width, height: coverage.height)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
    func nativeReportSidecardReturn(size: CGSize) -> some View {
        ReportReturnHost(content: self, main: false, column: nil, size: size, animated: false)
            .frame(width: size.width, height: size.height)
    }
}

private struct ReportReturnHost<Content: View>: NSViewRepresentable {
    let content: Content
    let main: Bool
    let column: NativeReportColumn?
    let size: CGSize
    let animated: Bool
    @Environment(\.nativeReportPanelReturn) private var returning
    func makeNSView(context: Context) -> ReportReturnView { ReportReturnView() }
    func updateNSView(_ view: ReportReturnView, context: Context) {
        view.update(content: AnyView(content.environment(\.self, context.environment)),
            returning: returning, main: main, column: column, size: size, animated: animated,
            dividerEdge: main && column != nil ? context.environment.nativeSidecardDividerEdge : nil,
            paperColor: NativePalette.thread.canvas.swiftUI.resolve(in: context.environment).cgColor,
            strokeColor: NativePalette.thread.line.swiftUI.opacity(0.6).resolve(in: context.environment).cgColor)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReportReturnView, context: Context) -> CGSize? {
        // The surrounding production frame owns both dimensions. Do not let an
        // unspecified sizing probe infer a window minimum from the nested reader.
        return CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
    static func dismantleNSView(_ view: ReportReturnView, coordinator: ()) { view.retire() }
}

/// Retain the reader at fixed native bounds for the shared return animation.
/// SwiftUI's GeometryEffect can resize an NSViewRepresentable's viewport;
/// transforming its hosting layer leaves WebKit bounds and line breaks untouched.
@MainActor private final class ReportReturnView: NSView {
    private let carrier = ReportReturnCarrier()
    private let document = ReportReturnCarrier()
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var column: NativeReportColumn?
    private var targetSize = CGSize.zero
    private var displayLink: CADisplayLink?
    private let pointer = NativeSidecardPointerTracking()
    private var splitVisit = 0
    private let splitKey = "report.document.split"
    private weak var dividerEdge: NativeSidecardDividerEdge?
    private let paper = CALayer()
    private let aperture = CAShapeLayer()
    private var returning: NativeReportPanelReturn?
    private var startedAt: TimeInterval?
    private var main = false
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
    override var fittingSize: NSSize { .zero }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true; clipsToBounds = false
        carrier.wantsLayer = true; carrier.clipsToBounds = false
        carrier.layer?.anchorPoint = .zero
        carrier.layer?.addSublayer(paper)
        paper.isHidden = true
        host.wantsLayer = true
        host.sizingOptions = []; host.safeAreaRegions = []
        document.wantsLayer = true
        document.layer?.anchorPoint = .zero
        document.addSubview(host)
        carrier.addSubview(document); addSubview(carrier)
    }
    required init?(coder: NSCoder) { nil }

    func update(content: AnyView, returning: NativeReportPanelReturn?, main: Bool,
                column: NativeReportColumn?, size: CGSize, animated: Bool,
                dividerEdge: NativeSidecardDividerEdge?, paperColor: CGColor, strokeColor: CGColor) {
        let previousReturn = self.returning
        self.returning = returning; self.main = main
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if self.dividerEdge !== dividerEdge {
            self.dividerEdge?.disconnect(from: document.layer)
            self.dividerEdge = dividerEdge
        }
        defer {
            // A newly attached divider also needs the current split when the
            // document was already at its requested width.
            if let dividerEdge, let shell = document.layer, !dividerEdge.follows(shell) {
                dividerEdge.follow(shell, sizeKey: splitKey, width: document.bounds.width)
            }
            CATransaction.commit()
        }
        paper.backgroundColor = paperColor
        if returning != nil {
            // A route return can interrupt a fold. Retain the actual WebKit
            // viewport and its shell at the same displayed width for the return.
            if previousReturn == nil { settleSplit(at: displayedSize()) }
            startIfReady()
            return
        }
        if previousReturn != nil {
            startedAt = nil
            carrier.layer?.removeAllAnimations()
            document.layer?.removeAllAnimations(); aperture.removeAllAnimations()
            carrier.layer?.mask = nil; paper.isHidden = true
            document.layer?.transform = CATransform3DIdentity; document.layer?.opacity = 1
            carrier.layer?.transform = CATransform3DIdentity
            carrier.layer?.position = .zero; carrier.layer?.opacity = 1
        }
        if column != nil {
            document.layer?.backgroundColor = paperColor
            document.layer?.cornerRadius = 22
            document.layer?.borderWidth = 1
            document.layer?.borderColor = strokeColor
            document.layer?.masksToBounds = true
        }
        host.rootView = content
        let changesColumn = self.column != nil && self.column != column
        self.column = column
        if targetSize != size {
            let now = CACurrentMediaTime()
            let old = displayedSize(at: now)
            targetSize = size
            if changesColumn && animated && previousReturn == nil && window != nil &&
                old.width > 0 && old.height > 0 && size.width > 0 && size.height > 0 {
                playSplit(from: old, to: size, at: now)
            } else { settleSplit(at: size) }
        } else if previousReturn != nil || (!animated && displayLink != nil) {
            settleSplit(at: size)
        }
    }

    private func displayedSize(at time: TimeInterval = CACurrentMediaTime()) -> CGSize {
        guard let layer = document.layer else { return host.frame.size }
        return NativeSidecardTiming.displayedSize(of: layer, key: splitKey, at: time)
    }

    private func playSplit(from start: CGSize, to end: CGSize, at time: TimeInterval) {
        guard let layer = document.layer else { settleSplit(at: end); return }
        stopDisplayLink()
        placeShell(at: end)
        let visit = splitVisit
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, splitVisit == visit else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                settleSplit(at: targetSize)
                CATransaction.commit()
            }
        }
        NativeSidecardTiming.resize(layer, from: start, to: end, key: splitKey, at: time)
        dividerEdge?.follow(layer, sizeKey: splitKey, width: end.width)
        CATransaction.commit()
        host.setFrameSize(start)
        // WebKit's responsive document follows its real NSView viewport. Only
        // this retained child needs a main-thread layout sample during travel.
        let link = self.displayLink(target: self, selector: #selector(fitDocument(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
        pointer.start(in: self) { [weak self] in
            guard let self else { return }
            fitViewport(to: displayedSize(), forInput: true)
        }
    }

    @objc private func fitDocument(_ link: CADisplayLink) {
        guard link === displayLink else { return }
        fitViewport(to: displayedSize(at: link.targetTimestamp))
    }

    private func fitViewport(to size: CGSize, forInput: Bool = false) {
        guard displayLink != nil else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if host.frame.size != size { host.setFrameSize(size) }
        // WebKit may already own the drag. Its selection and mouse-up need the
        // current event's coordinates before the next display-link callback.
        if forInput { host.layoutSubtreeIfNeeded() }
        CATransaction.commit()
    }

    private func placeShell(at size: CGSize) {
        let frame = CGRect(origin: .zero, size: size)
        carrier.frame = frame
        paper.frame = frame
        document.frame = frame
    }

    private func settleSplit(at size: CGSize) {
        stopDisplayLink()
        document.layer?.removeAnimation(forKey: splitKey)
        placeShell(at: size)
        host.frame = CGRect(origin: .zero, size: size)
        if let shell = document.layer { dividerEdge?.follow(shell, sizeKey: splitKey, width: size.width) }
    }

    private func stopDisplayLink() {
        splitVisit += 1
        displayLink?.invalidate()
        displayLink = nil
        pointer.stop()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, displayLink != nil {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            settleSplit(at: targetSize)
            CATransaction.commit()
        }
        startIfReady()
    }

    private func startIfReady() {
        guard let returning, let start = returning.startedAt, startedAt != start,
              window != nil, carrier.bounds.width > 0, carrier.bounds.height > 0,
              let layer = carrier.layer else { return }
        startedAt = start
        if main, let source = returning.source, let content = document.layer {
            NativeReadingPanelReturn.animate(surface: layer, content: content, aperture: aperture, paper: paper,
                fromPosition: .zero,
                fromPath: CGPath(roundedRect: carrier.bounds, cornerWidth: 22, cornerHeight: 22, transform: nil),
                source: source, readerWidth: carrier.bounds.width,
                duration: returning.duration, startedAt: start)
        } else {
            // The auxiliary surface retains its original position and viewport.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.opacity; fade.toValue = 0
            fade.beginTime = layer.convertTime(start, from: nil); fade.duration = returning.duration
            fade.timingFunction = NativeReadingPanelReturn.timing
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer.opacity = 0
            layer.add(fade, forKey: "report.sidecard.return")
            CATransaction.commit()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard returning == nil else { return nil }
        guard column != nil else { return super.hitTest(point) }
        let local = convert(point, from: superview)
        let size = displayedSize()
        let path = CGPath(roundedRect: CGRect(origin: .zero, size: size),
                          cornerWidth: 22, cornerHeight: 22, transform: nil)
        guard path.contains(local) else { return nil }
        // The shell's model bounds already have the target width. Dispatch through
        // the live viewport directly so that AppKit can hit its still-visible edge.
        fitViewport(to: size, forInput: true)
        return host.hitTest(document.convert(local, from: self)) ?? self
    }
    override func accessibilityChildren() -> [Any]? {
        returning == nil ? super.accessibilityChildren() : []
    }
    func retire() {
        stopDisplayLink()
        dividerEdge?.disconnect(from: document.layer)
        carrier.layer?.removeAllAnimations()
        document.layer?.removeAllAnimations(); aperture.removeAllAnimations()
        host.rootView = AnyView(EmptyView())
    }
}

private final class ReportReturnCarrier: NSView {
    override var isFlipped: Bool { true }
}
