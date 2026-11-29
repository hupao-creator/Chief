import SwiftUI

struct ExecutionEdgeFeedback: View {
    let pager: ExecutionEdgePager
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let height: CGFloat = 84

    var body: some View {
        GeometryReader { bounds in
            if let pull = pager.pull {
                let execution = pull.target
                let progress = min(1, pull.distance / ExecutionEdgePull.threshold)
                // Reduce the remaining travel as the title approaches its resting position.
                let remaining = height * (1 - progress) * (1 - progress)
                let edge: Edge = pull.older ? .top : .bottom
                HStack(spacing: 12) {
                    Text(execution.emoji).font(.system(size: 27)).accessibilityHidden(true)
                    Text(execution.title)
                        .font(NativeTypography.inter(size: 19, weight: 620))
                        .foregroundStyle(NativePalette.thread.inkStrong.swiftUI)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 4) {
                        Label(NativePluginLocalization.localize(pull.older ? "上一条" : "下一条", locale: locale),
                              systemImage: pull.older ? "arrow.up" : "arrow.down")
                        if pull.armed {
                            Text(NativePluginLocalization.localize("松手打开", locale: locale)).foregroundStyle(NativePalette.thread.accent.swiftUI)
                        }
                    }
                    .fixedSize().font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NativePalette.thread.muted.swiftUI)
                }
                .frame(maxWidth: NativeGeometry.readingWidth)
                .padding(.horizontal, bounds.size.width <= 540 ? 18 : 32)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .nativeRegularCardGlass(in: UnevenRoundedRectangle(
                    topLeadingRadius: pull.older ? 0 : 20,
                    bottomLeadingRadius: pull.older ? 20 : 0,
                    bottomTrailingRadius: pull.older ? 20 : 0,
                    topTrailingRadius: pull.older ? 0 : 20),
                    opaque: NativePalette.thread.surface.swiftUI)
                .padding(.horizontal, 8)
                .nativeReadingObservation("edgePreview", role: "history.edgePreview",
                    value: .object(["row": .string(execution.id), "armed": .bool(pull.armed), "distance": .number(pull.distance)]))
                .offset(y: pull.older ? -remaining : remaining)
                .frame(maxHeight: .infinity, alignment: pull.older ? .top : .bottom)
                .transition(.asymmetric(insertion: .identity, removal: .move(edge: edge)))
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: pager.pull == nil)
        .allowsHitTesting(false)
    }
}
