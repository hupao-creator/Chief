import AppKit
import QuartzCore
import SwiftUI

struct ExecutionEdgeFeedback: View {
    let pull: ExecutionEdgePull?
    var topLeadingClearance: CGFloat = 0
    var cornerRadius: CGFloat = 0

    var body: some View {
        ExecutionEdgeFeedbackSurface(pull: pull, topLeadingClearance: topLeadingClearance, cornerRadius: cornerRadius)
            .allowsHitTesting(false)
    }
}

private struct ExecutionEdgeFeedbackSurface: NSViewRepresentable {
    let pull: ExecutionEdgePull?
    let topLeadingClearance: CGFloat
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        // This aperture stays at the panel edge while the glass strip travels.
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        guard let pull else {
            view.dismiss()
            return
        }
        let strip = ExecutionEdgeStrip(pull: pull, topLeadingClearance: topLeadingClearance, cornerRadius: cornerRadius)
            .environment(\.self, context.environment)
        view.track(pull, content: AnyView(strip))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Surface, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.clear() }

    final class Surface: NSView {
        private var pull: ExecutionEdgePull?
        private var strip: NSHostingView<AnyView>?
        private let dismissKey = "edge.dismiss"

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func accessibilityChildren() -> [Any]? {
            pull == nil ? [] : super.accessibilityChildren()
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            wantsLayer = true
        }
        required init?(coder: NSCoder) { nil }

        func track(_ next: ExecutionEdgePull, content: AnyView) {
            // A fresh contact owns its exact distance, even while the preceding
            // contact's strip is still travelling away.
            pull = next
            let host: NSHostingView<AnyView>
            if let strip {
                host = strip
                host.layer?.removeAnimation(forKey: dismissKey)
                host.rootView = content
            } else {
                host = NSHostingView(rootView: content)
                host.sizingOptions = []
                host.safeAreaRegions = []
                host.wantsLayer = true
                addSubview(host)
                strip = host
            }
            place()
        }

        override func layout() {
            super.layout()
            place()
        }

        private func place() {
            guard let pull, let strip else { return }
            let height = ExecutionEdgeStrip.height
            let progress = min(1, pull.distance / ExecutionEdgePull.threshold)
            let remaining = height * (1 - progress) * (1 - 0.38 * progress)
            let y = pull.older ? -remaining : bounds.height - height + remaining
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            strip.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
            CATransaction.commit()
        }

        func dismiss() {
            guard let last = pull else { return }
            pull = nil
            guard window != nil, !bounds.isEmpty, let strip, let layer = strip.layer else {
                clear()
                return
            }
            let departure = last.older ? -bounds.height : bounds.height
            let from = layer.presentation()?.position.y ?? layer.position.y
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self, weak strip] in
                Task { @MainActor in
                    guard let self, let strip, self.pull == nil, self.strip === strip,
                          strip.layer?.animation(forKey: self.dismissKey) == nil else { return }
                    self.clear()
                }
            }
            strip.frame = strip.frame.offsetBy(dx: 0, dy: departure)
            let travel = CABasicAnimation(keyPath: "position.y")
            travel.fromValue = from
            travel.toValue = layer.position.y
            travel.duration = 0.16
            travel.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(travel, forKey: dismissKey)
            CATransaction.commit()
        }

        func clear() {
            pull = nil
            strip?.layer?.removeAnimation(forKey: dismissKey)
            strip?.removeFromSuperview()
            strip = nil
        }
    }
}

private struct ExecutionEdgeStrip: View {
    static let height: CGFloat = 109.2
    let pull: ExecutionEdgePull
    let topLeadingClearance: CGFloat
    let cornerRadius: CGFloat
    @Environment(\.locale) private var locale

    var body: some View {
        GeometryReader { bounds in
            let execution = pull.target
            let progress = min(1, pull.distance / ExecutionEdgePull.threshold)
            let margin: CGFloat = bounds.size.width <= 540 ? 18 : 32
            let shape = RoundedRectangle(cornerRadius: cornerRadius)
            HStack(spacing: 12) {
                NativeThreadHeading.emojiText(execution.emoji).accessibilityHidden(true)
                NativeThreadHeading.titleText(execution.title)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 9) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(NativePluginLocalization.localize(pull.older ? "上一条" : "下一条", locale: locale))
                            .font(.system(size: 16))
                            .foregroundStyle(NativePalette.thread.muted.swiftUI)
                        Text(NativePluginLocalization.localize(pull.armed ? "松手打开" : (pull.older ? "继续下拉" : "继续上拉"), locale: locale))
                            .font(.system(size: 20, weight: .semibold))
                    }
                    ZStack {
                        Circle().stroke(.secondary.opacity(0.24), lineWidth: 2)
                        Circle().trim(from: 0, to: pull.armed ? 1 : progress)
                            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Circle().fill().opacity(pull.armed ? 1 : 0)
                        Image(systemName: pull.armed ? "checkmark" : (pull.older ? "arrow.down" : "arrow.up"))
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(pull.armed ? NativePalette.thread.canvas.swiftUI : NativePalette.thread.inkStrong.swiftUI)
                    }
                    .foregroundStyle(NativePalette.thread.accent.swiftUI)
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                }
                .foregroundStyle(pull.armed ? NativePalette.thread.accent.swiftUI : NativePalette.thread.inkStrong.swiftUI)
                .fixedSize()
            }
            .frame(maxWidth: NativeGeometry.readingWidth)
            .padding(.leading, pull.older ? max(margin, topLeadingClearance) : margin)
            .padding(.trailing, margin)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .clipShape(shape)
            .nativeRegularCardGlass(in: shape, opaque: NativePalette.thread.surface.swiftUI)
        }
    }
}

struct ExecutionEdgeObservation: View {
    let pull: ExecutionEdgePull?

    var body: some View {
        if let pull {
            Color.clear.nativeReadingObservation("edgePreview", role: "history.edgePreview",
                value: .object(["row": .string(pull.target.id), "armed": .bool(pull.armed), "distance": .number(pull.distance)]))
        }
    }
}

/// The shell and its retained AppKit reader have separate SwiftUI roots.
/// Keep gesture ownership in the active reader and paint its preview above Close.
@MainActor @Observable final class ExecutionEdgePanel {
    var reader: ExecutionEdgePager?
}

extension EnvironmentValues {
    @Entry var executionEdgePanel: ExecutionEdgePanel? = nil
}

private struct ExecutionPanelChrome: ViewModifier {
    let label: String
    let onClose: () -> Void
    @State private var panel = ExecutionEdgePanel()

    func body(content: Content) -> some View {
        content
            .environment(\.executionEdgePanel, panel)
            .overlay(alignment: .topLeading) {
                let covered = panel.reader?.pull?.older == true
                NativeReadingPanelCloseButton(label: label, onClose: onClose)
                    .accessibilityIdentifier("reading-panel-close")
                    .disabled(covered)
                    .accessibilityHidden(covered)
                    .padding(NativeReadingPanelCloseButton.edgeInset)
            }
            .overlay {
                ExecutionEdgeFeedback(pull: panel.reader?.pull, topLeadingClearance: 54,
                    cornerRadius: NativeGeometry.agentReadingCornerRadius)
            }
    }
}

public extension View {
    func nativeThreadExecutionPanel(label: String, onClose: @escaping () -> Void) -> some View {
        modifier(ExecutionPanelChrome(label: label, onClose: onClose))
    }
}
