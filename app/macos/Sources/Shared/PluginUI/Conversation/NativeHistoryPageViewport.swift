import AppKit
import ChiefCore
import QuartzCore
import SwiftUI

struct NativeAgentHistoryViewportInsets: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled { content.nativeThreadReadingViewport() }
        else { content }
    }
}

struct HistoryPageTravel: Equatable {
    let generation: Int
    let closing: Bool
    let duration: TimeInterval
    let emphasized: Bool
}

/// Keep both documents at their real viewport size. Only the two carriers move.
struct NativeHistoryPageViewport<Current: View, History: View>: View {
    let current: Current
    let history: History
    let identity: JSONText
    let document: JSONText
    let acceptsHistory: Bool
    let replacement: HistoryPageReplacement?
    let onReplacement: (HistoryPageReplacement) -> Void
    let progress: CGFloat
    let direction: CGFloat
    let stationaryParent: Bool
    let open: Bool
    let travel: HistoryPageTravel?
    let onCompletion: (HistoryPageTravel) -> Void

    // The conversation rail consumes document margins and the outer reader consumes
    // content readiness. Forward both across the two native hosting boundaries.
    @State private var currentMargin: CGFloat?
    @State private var historyMargin: (id: JSONText, value: CGFloat?)?
    @State private var currentStatus = NativeReadingContentStatus()
    @State private var historyStatus: (id: JSONText, value: NativeReadingContentStatus)?

    var body: some View {
        HistoryPageHosts(current: current
            .onPreferenceChange(ThreadDocumentLeadingMargin.self) { currentMargin = $0 }
            .onPreferenceChange(NativeReadingContentStatusKey.self) { currentStatus = $0 },
            history: history, identity: identity, document: document, acceptsHistory: acceptsHistory,
            replacement: replacement, onReplacement: onReplacement,
            progress: progress, direction: direction, stationaryParent: stationaryParent,
            open: open, travel: travel, onCompletion: onCompletion,
            onHistoryMargin: { historyMargin = (identity, $0) },
            onHistoryStatus: { historyStatus = (identity, $0) })
            .preference(key: ThreadDocumentLeadingMargin.self,
                        value: [currentMargin, open && historyMargin?.id == identity ? historyMargin?.value : nil]
                            .compactMap { $0 }.min())
            .preference(key: NativeReadingContentStatusKey.self, value: open
                ? (historyStatus?.id == identity ? historyStatus?.value : nil) ?? .init()
                : currentStatus)
    }
}

private struct HistoryPageHosts<Current: View, History: View>: NSViewRepresentable {
    let current: Current
    let history: History
    let identity: JSONText
    let document: JSONText
    let acceptsHistory: Bool
    let replacement: HistoryPageReplacement?
    let onReplacement: (HistoryPageReplacement) -> Void
    let progress: CGFloat
    let direction: CGFloat
    let stationaryParent: Bool
    let open: Bool
    let travel: HistoryPageTravel?
    let onCompletion: (HistoryPageTravel) -> Void
    let onHistoryMargin: (CGFloat?) -> Void
    let onHistoryStatus: (NativeReadingContentStatus) -> Void

    func makeNSView(context: Context) -> HistoryPageHostView { HistoryPageHostView() }
    func updateNSView(_ view: HistoryPageHostView, context: Context) {
        var environment = context.environment
        let paper = environment.nativeAgentReadingPaper
        environment.nativeAgentReadingPaper = nil
        // Keep the full panel on each carrier and the scroll insets inside
        // it, so the document travels with its border at the settled width.
        let insets = NativeAgentHistoryViewportInsets(enabled: paper != nil)
        view.current.show(AnyView(current.modifier(insets).environment(\.self, environment)))
        // SwiftUI may deliver the new identity before its onChange has retired
        // the old navigation command. Keep the old mounted page until admission.
        if acceptsHistory {
            view.history.show(open ? identity : nil, document: document, content: history.modifier(insets), environment: environment,
                              replacement: replacement, onCompletion: onReplacement,
                              onMargin: onHistoryMargin, onStatus: onHistoryStatus)
        }
        view.configure(progress: progress, direction: direction, stationaryParent: stationaryParent,
                       open: open, travel: travel, paper: paper,
                       onCompletion: onCompletion)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HistoryPageHostView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    static func dismantleNSView(_ view: HistoryPageHostView, coordinator: ()) { view.retire() }
}

@Observable private final class HistoryPageContent {
    var content = AnyView(EmptyView())
}

private struct HostedHistoryContent: View {
    let page: HistoryPageContent
    var body: some View { page.content }
}

class HistoryPageSeat: NSView {
    private let page = HistoryPageContent()
    private lazy var host = NSHostingView(rootView: HostedHistoryContent(page: page))
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        host.sizingOptions = []
        host.safeAreaRegions = []
        addSubview(host)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ content: AnyView) { page.content = content }
    override func layout() { super.layout(); host.frame = bounds }

    func paint(_ paper: NativeAgentReadingPaper, moving: Bool) {
        guard let layer else { return }
        NativeAgentReadingPaper.shape(layer)
        paper.paint(layer, visible: moving)
    }
}

private final class HistoryPageHostView: NSView {
    let current = HistoryPageSeat()
    let history = NativeHistoryReplacementViewport()
    private var progress: CGFloat = 0
    private var direction: CGFloat = 1
    private var stationaryParent = false
    private var open = false
    private var travel: HistoryPageTravel?
    private var submitted: HistoryPageTravel?
    private var paper: NativeAgentReadingPaper?
    private var onCompletion: ((HistoryPageTravel) -> Void)?
    private let animationKey = "history.page.travel"

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(current)
        addSubview(history)
    }
    required init?(coder: NSCoder) { nil }

    func configure(progress: CGFloat, direction: CGFloat, stationaryParent: Bool,
                   open: Bool, travel: HistoryPageTravel?, paper: NativeAgentReadingPaper?,
                   onCompletion: @escaping (HistoryPageTravel) -> Void) {
        self.progress = progress
        self.direction = direction
        self.stationaryParent = stationaryParent
        self.open = open
        self.travel = travel
        self.onCompletion = onCompletion
        if self.paper !== paper {
            self.paper?.setMoving(false, for: self)
            self.paper = paper
        }
        positionPages()
    }

    override func layout() { super.layout(); positionPages() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); positionPages() }

    private func positionPages() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let paper {
            let moving = window != nil && !bounds.isEmpty && (travel != nil || history.replacing)
            paper.setMoving(moving, for: self)
            current.paint(paper, moving: moving)
            history.paint(paper, moving: moving)
        }
        for seat in [current, history] where seat.frame.size != bounds.size {
            seat.frame.size = bounds.size
        }
        guard let currentLayer = current.layer, let historyLayer = history.layer else { return }
        let distance = bounds.height * direction
        let target = travel.map { $0.closing ? CGFloat.zero : 1 } ?? progress
        let historyY = distance * (1 - target)
        let currentY = stationaryParent ? 0 : -distance * target
        guard let travel else {
            submitted = nil
            currentLayer.removeAnimation(forKey: animationKey)
            historyLayer.removeAnimation(forKey: animationKey)
            currentLayer.setAffineTransform(.init(translationX: 0, y: currentY))
            historyLayer.setAffineTransform(.init(translationX: 0, y: historyY))
            return
        }
        guard travel != submitted, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        // Reversal samples a single edge for both pages, even if AppKit has
        // already adopted their target frames. Their bounds remain adjacent.
        let startY = submitted != nil
            ? (historyLayer.presentation() ?? historyLayer).affineTransform().ty
            : distance * (1 - progress)
        submitted = travel
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, submitted == travel else { return }
                onCompletion?(travel)
            }
        }
        let timing = travel.emphasized ? NativeReadingPageTiming.emphasizedOpening
            : NativeReadingPageTiming.replacementTimingFunction
        for (layer, from, to) in [(currentLayer, stationaryParent ? 0 : startY - distance, currentY),
                                  (historyLayer, startY, historyY)] {
            layer.setAffineTransform(.init(translationX: 0, y: to))
            let animation = CABasicAnimation(keyPath: "transform.translation.y")
            animation.fromValue = from
            animation.toValue = to
            animation.duration = travel.duration
            animation.timingFunction = timing
            layer.add(animation, forKey: animationKey)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard travel == nil, !history.replacing else { return nil }
        let seat: NSView = open ? history : current
        return seat.hitTest(convert(point, from: superview))
    }

    override func accessibilityChildren() -> [Any]? {
        guard travel == nil, !history.replacing else { return [] }
        return open ? [history] : [current]
    }

    func retire() {
        travel = nil
        submitted = nil
        onCompletion = nil
        paper?.setMoving(false, for: self)
        history.retire()
        current.layer?.removeAnimation(forKey: animationKey)
        history.layer?.removeAnimation(forKey: animationKey)
    }
}
