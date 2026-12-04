import AppKit
import ChiefPluginAPI
import QuartzCore
import SwiftUI

struct NativeReportIllustrationSurface: NSViewRepresentable {
    let agents: [AnyHarnessPlugin]
    let startedAt: CFTimeInterval?

    func makeNSView(context: Context) -> NativeReportIllustrationView { NativeReportIllustrationView() }
    func updateNSView(_ view: NativeReportIllustrationView, context: Context) {
        view.update(agents: agents, environment: context.environment, startedAt: startedAt)
    }
}

@MainActor final class NativeReportIllustrationView: NSView {
    private struct ArtKey: Equatable {
        let size: CGSize
        let agents: [String]
        let scheme: ColorScheme
        let contrast: ColorSchemeContrast
        let scale: CGFloat
    }

    private let deck = CALayer()
    private let conveyor = CALayer()
    private let edges = CAGradientLayer()
    private let documents = (0..<6).map { _ in CALayer() }
    private let report = CALayer()
    private let paper = CALayer()
    private let columns = (0..<3).map { _ in CALayer() }
    private let figures = (0..<3).map { _ in CALayer() }
    private let strokes = (0..<2).map { _ in CAShapeLayer() }
    private var agents = [AnyHarnessPlugin]()
    private var environment = EnvironmentValues()
    private var startedAt: CFTimeInterval?
    private var rendered: ArtKey?
    private var appliedStart: CFTimeInterval?

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        edges.colors = [0.0, 1, 1, 0].map { CGColor(gray: 1, alpha: $0) }
        edges.locations = [0, 0.06, 0.94, 1]
        edges.startPoint = CGPoint(x: 0, y: 0.5)
        edges.endPoint = CGPoint(x: 1, y: 0.5)
        deck.mask = edges
        deck.masksToBounds = true
        layer?.addSublayer(deck)
        deck.addSublayer(conveyor)
        documents.forEach(conveyor.addSublayer)
        layer?.addSublayer(report)
        report.addSublayer(paper)
        for index in columns.indices {
            let column = columns[index]
            report.addSublayer(column)
            if index < strokes.count {
                let stroke = strokes[index]
                stroke.fillColor = nil
                stroke.lineWidth = index == 0 ? 1.2 : 1.4
                stroke.lineCap = .round
                column.addSublayer(stroke)
            }
            column.addSublayer(figures[index])
        }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    func update(agents: [AnyHarnessPlugin], environment: EnvironmentValues, startedAt: CFTimeInterval?) {
        self.agents = agents
        self.environment = environment
        self.startedAt = startedAt
        needsLayout = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard bounds.width > 8, bounds.height > 0, !agents.isEmpty else { return }
        let key = ArtKey(size: bounds.size, agents: agents.map(\.descriptor.id.string),
                         scheme: environment.colorScheme, contrast: environment.colorSchemeContrast,
                         scale: window?.backingScaleFactor ?? environment.displayScale)
        let redraw = key != rendered
        guard redraw || appliedStart != startedAt else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if redraw {
            rendered = key
            renderArt(key)
        }
        appliedStart = startedAt
        composeMotion()
        CATransaction.commit()
    }

    private func renderArt(_ key: ArtKey) {
        let art = NativeReportIllustrationArt(agents: agents, colorScheme: key.scheme)
        let paperWidth = max(1, bounds.width - 16)
        let columnWidth = max(1, (paperWidth - 72) / 3)
        let sheetSize = CGSize(width: paperWidth, height: 214)
        deck.frame = bounds
        edges.frame = deck.bounds
        conveyor.bounds = deck.bounds
        conveyor.position = CGPoint(x: bounds.midX, y: bounds.midY)
        // Insets include the real SwiftUI shadows so the cards retain their soft edges.
        for (index, card) in documents.enumerated() {
            card.bounds.size = CGSize(width: 194, height: 252)
            draw(art.document(index).padding(20), on: card, scale: key.scale)
        }
        report.bounds.size = sheetSize
        report.position = CGPoint(x: bounds.midX, y: bounds.midY)
        paper.frame = report.bounds.insetBy(dx: -28, dy: -28)
        draw(art.reportDocument(width: paperWidth).padding(28), on: paper, scale: key.scale)
        for (index, column) in columns.enumerated() {
            let frame = CGRect(x: 18 + CGFloat(index) * (columnWidth + 18),
                               y: sheetSize.height - 53 - 120, width: columnWidth, height: 120)
            column.bounds.size = frame.size
            column.position = CGPoint(x: frame.midX, y: frame.midY)
            let figure = figures[index]
            figure.frame = column.bounds
            draw(art.column(index, width: columnWidth), on: figure, scale: key.scale)
            if index < strokes.count {
                let stroke = strokes[index]
                stroke.frame = column.bounds
                stroke.path = ReportFigureDrawing.path(index, width: columnWidth)
                stroke.strokeColor = Color.primary.opacity(0.24).resolve(in: environment).cgColor
                stroke.contentsScale = key.scale
            }
        }
    }

    private func draw(_ content: some View, on layer: CALayer, scale: CGFloat) {
        let renderer = ImageRenderer(content: content.environment(\.self, environment))
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(layer.bounds.size)
        layer.contentsScale = scale
        layer.contents = renderer.cgImage
    }

    private func composeMotion() {
        track(conveyor, "transform.translation.x", from: 0, to: -300, at: 0.3, duration: 3.4, linear: true)
        for (index, card) in documents.enumerated() {
            let lean = CGFloat(index % 3 - 1)
            let source = CGPoint(x: CGFloat(52 + index * 176), y: bounds.midY - CGFloat(index % 2) * 5)
            let stack = CGPoint(x: bounds.midX + 300 + lean * 9, y: bounds.midY + 4)
            track(card, "position", from: source, to: stack, at: 3.75, duration: 0.72, spring: true)
            let upright = CATransform3DMakeRotation(-lean * 3 * .pi / 180, 0, 0, 1)
            let small = CATransform3DScale(CATransform3DMakeRotation(-lean * 7 * .pi / 180, 0, 0, 1), 0.32, 0.32, 1)
            track(card, "transform", from: NSValue(caTransform3D: upright), to: NSValue(caTransform3D: small),
                  at: 3.75, duration: 0.72, spring: true)
            track(card, "opacity", from: 1, to: 0, at: 4.4, duration: 0.65)
        }
        let folded = CATransform3DMakeScale(0.28, 0.6, 1)
        track(report, "transform", from: NSValue(caTransform3D: folded), to: NSValue(caTransform3D: CATransform3DIdentity),
              at: 4.4, duration: 0.65)
        track(report, "opacity", from: 0, to: 1, at: 4.4, duration: 0.65)
        for (index, column) in columns.enumerated() {
            let start = 5.05 + Double(index) * 0.16
            track(column, "opacity", from: 0, to: 1, at: start, duration: 0.6)
            track(column, "transform.translation.y", from: -9, to: 0, at: start, duration: 0.6)
            if index < strokes.count {
                track(strokes[index], "strokeEnd", from: 0, to: 1, at: start, duration: 0.6)
            }
        }
    }

    private func track(_ layer: CALayer, _ property: String, from: Any, to: Any, at offset: TimeInterval,
                       duration: TimeInterval, linear: Bool = false, spring: Bool = false) {
        layer.removeAnimation(forKey: property)
        layer.setValue(to, forKeyPath: property)
        guard let startedAt, CACurrentMediaTime() < startedAt + offset + duration else { return }
        let motion: CABasicAnimation
        if spring {
            let gather = CASpringAnimation(keyPath: property)
            let frequency = 2 * Double.pi / 0.72
            gather.mass = 1
            gather.stiffness = frequency * frequency
            gather.damping = 2 * 0.88 * frequency
            motion = gather
        } else {
            motion = CABasicAnimation(keyPath: property)
            motion.timingFunction = CAMediaTimingFunction(name: linear ? .linear : .easeInEaseOut)
        }
        motion.fromValue = from
        motion.toValue = to
        motion.duration = duration
        motion.beginTime = layer.convertTime(startedAt + offset, from: nil)
        motion.fillMode = .backwards
        layer.add(motion, forKey: property)
    }
}
