import AppKit
import ChiefPluginAPI
import ChiefPluginUI
import QuartzCore
import SwiftUI

/// Cover and text planes receive the same visit and absolute compositor start.
struct NativeReportCarouselTurn: Equatable {
    let id = UUID()
    let outgoing: ApplicationThreadRef
    let direction: Int
    let duration: TimeInterval
    var start: CFTimeInterval?
}

enum NativeReportCarouselPart { case cover, metadata }

struct NativeReportCarouselPlane<Content: View>: NSViewRepresentable {
    let part: NativeReportCarouselPart
    let turn: NativeReportCarouselTurn?
    let outgoing: Bool
    var interactive = false
    var finished: (UUID) -> Void = { _ in }
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> ReportCarouselPlaneView { ReportCarouselPlaneView() }

    func updateNSView(_ view: ReportCarouselPlaneView, context: Context) {
        view.show(AnyView(content().environment(\.self, context.environment)), part: part, turn: turn,
                  outgoing: outgoing, interactive: interactive, finished: finished)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReportCarouselPlaneView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    static func dismantleNSView(_ view: ReportCarouselPlaneView, coordinator: ()) { view.retire() }
}

final class ReportCarouselPlaneView: NSView {
    private struct Pose: Equatable {
        let part: NativeReportCarouselPart
        let turn: NativeReportCarouselTurn?
        let outgoing: Bool
        let size: CGSize
    }

    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private let surface = NSView()
    private var part = NativeReportCarouselPart.cover
    private var turn: NativeReportCarouselTurn?
    private var outgoing = false
    private var interactive = false
    private var applied: Pose?
    private var revision = 0
    private var finished: ((UUID) -> Void)?
    private let key = "report.carousel.cover"

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        surface.wantsLayer = true
        host.sizingOptions = []
        host.safeAreaRegions = []
        surface.addSubview(host)
        addSubview(surface)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ content: AnyView, part: NativeReportCarouselPart, turn: NativeReportCarouselTurn?, outgoing: Bool,
              interactive: Bool, finished: @escaping (UUID) -> Void) {
        self.part = part
        self.turn = turn
        self.outgoing = outgoing
        self.interactive = interactive
        self.finished = finished
        host.rootView = content
        synchronize()
    }

    override func layout() {
        super.layout()
        synchronize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applied = nil
        revision += 1
        if window == nil { clear() } else { synchronize() }
    }

    private func synchronize() {
        guard bounds.width > 0, bounds.height > 0, let layer = surface.layer else { return }
        let pose = Pose(part: part, turn: turn, outgoing: outgoing, size: bounds.size)
        guard pose != applied else { return }
        applied = pose
        revision += 1
        let token = revision
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        resetLayer()
        // Keep the live content at a fixed size and move its carrier. Changing
        // the hosted WebKit frame would change its viewport during the turn.
        surface.frame = bounds
        host.frame = surface.bounds
        guard let turn, window != nil else { return }
        let distance = CGFloat(turn.direction) * bounds.width
        let from = outgoing ? 0 : distance
        let to = outgoing ? -distance : 0
        guard let start = turn.start else {
            if part == .cover { layer.setAffineTransform(CGAffineTransform(translationX: from, y: 0)) }
            else { layer.opacity = outgoing ? 1 : 0 }
            return
        }

        let animation = CABasicAnimation()
        animation.duration = turn.duration
        animation.beginTime = layer.convertTime(start, from: nil)
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.fillMode = .backwards
        if part == .cover {
            if !outgoing {
                // Only the incoming cover can unlock controls or restart the
                // dwell. A cancelled or resized visit retires its old callback.
                CATransaction.setCompletionBlock { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, revision == token, window != nil else { return }
                        finished?(turn.id)
                    }
                }
            }
            layer.setAffineTransform(CGAffineTransform(translationX: to, y: 0))
            animation.keyPath = "transform.translation.x"
            animation.fromValue = from
            animation.toValue = to
            layer.add(animation, forKey: key)
        } else {
            layer.mask = ThreadCardInkMask.layer(in: layer.bounds, outgoing: outgoing, mirrored: turn.direction < 0,
                                                 animation: animation)
        }
    }

    private func resetLayer() {
        guard let layer = surface.layer else { return }
        layer.removeAnimation(forKey: key)
        layer.setAffineTransform(.identity)
        layer.mask = nil
        layer.opacity = 1
    }

    private func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        resetLayer()
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { interactive ? super.hitTest(point) : nil }
    override func accessibilityChildren() -> [Any]? { interactive ? super.accessibilityChildren() : [] }

    func retire() {
        applied = nil
        revision += 1
        turn = nil
        finished = nil
        clear()
    }
}
