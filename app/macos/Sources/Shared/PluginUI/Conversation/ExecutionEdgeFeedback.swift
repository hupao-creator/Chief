import SwiftUI

struct ExecutionEdgeFeedback: View {
    let pull: ExecutionEdgePull?
    var topLeadingClearance: CGFloat = 0
    @Environment(\.locale) private var locale
    private let height: CGFloat = 109.2

    var body: some View {
        GeometryReader { bounds in
            if let pull {
                let execution = pull.target
                let progress = min(1, pull.distance / ExecutionEdgePull.threshold)
                // Keep visible travel in the last third of the pull.
                let remaining = height * (1 - progress) * (1 - 0.38 * progress)
                let edge: Edge = pull.older ? .top : .bottom
                let margin: CGFloat = bounds.size.width <= 540 ? 18 : 32
                HStack(spacing: 12) {
                    Text(execution.emoji).font(.system(size: 27)).accessibilityHidden(true)
                    Text(execution.title)
                        .font(NativeTypography.inter(size: 19, weight: 620))
                        .foregroundStyle(NativePalette.thread.inkStrong.swiftUI)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    HStack(spacing: 9) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(NativePluginLocalization.localize(pull.older ? "上一条" : "下一条", locale: locale))
                                .font(.system(size: 11))
                                .foregroundStyle(NativePalette.thread.muted.swiftUI)
                            Text(NativePluginLocalization.localize(pull.armed ? "松手打开" : (pull.older ? "继续下拉" : "继续上拉"), locale: locale))
                                .font(.system(size: 13, weight: .semibold))
                        }
                        ZStack {
                            Circle().stroke(.secondary.opacity(0.24), lineWidth: 2)
                            Circle().trim(from: 0, to: pull.armed ? 1 : progress)
                                .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Circle().fill().opacity(pull.armed ? 1 : 0)
                            Image(systemName: pull.armed ? "checkmark" : (pull.older ? "arrow.down" : "arrow.up"))
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(pull.armed ? NativePalette.thread.canvas.swiftUI : NativePalette.thread.inkStrong.swiftUI)
                        }
                        .foregroundStyle(NativePalette.thread.accent.swiftUI)
                        .frame(width: 26, height: 26)
                        .accessibilityHidden(true)
                    }
                    .foregroundStyle(pull.armed ? NativePalette.thread.accent.swiftUI : NativePalette.thread.inkStrong.swiftUI)
                    .fixedSize()
                }
                .frame(maxWidth: NativeGeometry.readingWidth)
                .padding(.leading, pull.older ? max(margin, topLeadingClearance) : margin)
                .padding(.trailing, margin)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .nativeRegularCardGlass(in: Rectangle(), opaque: NativePalette.thread.surface.swiftUI)
                .offset(y: pull.older ? -remaining : remaining)
                .frame(maxHeight: .infinity, alignment: pull.older ? .top : .bottom)
                .transition(.asymmetric(insertion: .identity, removal: .move(edge: edge)))
            }
        }
        .clipped()
        .animation(.easeOut(duration: 0.16), value: pull == nil)
        .allowsHitTesting(false)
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
            .overlay { ExecutionEdgeFeedback(pull: panel.reader?.pull, topLeadingClearance: 54) }
    }
}

public extension View {
    func nativeThreadExecutionPanel(label: String, onClose: @escaping () -> Void) -> some View {
        modifier(ExecutionPanelChrome(label: label, onClose: onClose))
    }
}
