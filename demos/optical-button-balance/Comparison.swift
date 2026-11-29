import ChiefPluginUI
import SwiftUI
@testable import ChiefUI

/// Design study for icon-bearing buttons. Every sample uses production type,
/// icon, palette and chip components; only the padding being compared differs.
struct Comparison: View {
    private let palette = NativePalette.overview

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Button optical balance").font(.system(size: 24, weight: .semibold))
                Text("Equal layout padding around an icon does not produce equal visible air: the glyph's transparent side bearing already counts. Match the visible ink, not the layout box.")
                    .font(.system(size: 12)).foregroundStyle(palette.muted.swiftUI)
                    .fixedSize(horizontal: false, vertical: true)
            }

            section("Reference · Continue + →", note: "ArrowRight ink is 14/24 of its box. Equal 16/16 leaves ~19pt of visible air on the arrow side against ~17pt on the text side.") {
                HStack(alignment: .top, spacing: 22) {
                    reference(leading: 16, trailing: 16, caption: "Equal 16 / 16", detail: "ink 16.6 · 19.2")
                    reference(leading: 16, trailing: 13, caption: "Optical 16 / 13", detail: "ink 16.6 · 16.2")
                    reference(leading: 16, trailing: 21, caption: "More icon air 16 / 21", detail: "ink 16.6 · 24.2")
                }
            }

            section("Overview filter chips · production metrics", note: "Static capsule substitute: Liquid Glass does not composite offscreen. Production glyph, badge and metrics; equal insets already read 17.6 / 16.9pt, so only the leading inset is compared.") {
                stage {
                    VStack(alignment: .leading, spacing: 16) {
                        chipRow(emoji: nil, title: "Inbox")
                        chipRow(emoji: "📈", title: "股票行情")
                    }
                }
            }

            section("Onboarding primary action · Continue →", note: "The 15pt label-to-arrow gap detaches the arrow from the label. The production control adds symmetric glass chrome; only the label gap changes.") {
                stage {
                    HStack(alignment: .top, spacing: 26) {
                        onboarding(spacing: 15, leadingShift: 0, caption: "Current · 15pt gap")
                        onboarding(spacing: 8, leadingShift: 0, caption: "Optical · 8pt gap")
                        onboarding(spacing: 8, leadingShift: 2, caption: "8pt gap · 2pt shift")
                    }
                }
            }

            audit
        }
        .padding(30)
        .frame(width: 1160, height: 780, alignment: .topLeading)
        .background(palette.canvas.swiftUI)
        .foregroundStyle(palette.ink.swiftUI)
        .environment(\.colorScheme, .dark)
    }

    private func section<Content: View>(_ title: String, note: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(note).font(.system(size: 11)).foregroundStyle(palette.muted.swiftUI)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(palette.lineSoft.swiftUI).frame(height: 1)
            content()
        }
    }

    /// A desktop-like backdrop so the production glass capsules and glass button
    /// render with the edges a reviewer needs to judge.
    private func stage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 20).padding(.vertical, 16)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.31, green: 0.32, blue: 0.35),
                                                  Color(red: 0.14, green: 0.15, blue: 0.16)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(alignment: .topLeading) {
                        Circle().fill(Color(red: 0.62, green: 0.47, blue: 0.28).opacity(0.55))
                            .frame(width: 220, height: 220).blur(radius: 70).offset(x: -30, y: -60)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(Color(red: 0.23, green: 0.42, blue: 0.55).opacity(0.45))
                            .frame(width: 240, height: 240).blur(radius: 80).offset(x: 40, y: 40)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
    }

    private func reference(leading: CGFloat, trailing: CGFloat, caption: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Continue").font(NativeTypography.inter(size: 14, weight: 560))
                NativeIcon(name: "ArrowRight", size: 14, strokeWidth: 1.8)
            }
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .frame(minHeight: 42)
            .background(palette.surface.swiftUI, in: Capsule())
            .overlay(Capsule().stroke(palette.line.swiftUI, lineWidth: 1))
            .fixedSize()
            annotation(caption, detail)
        }
    }

    private func chipRow(emoji: String?, title: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(ChipVariant.all, id: \.id) { variant in
                VStack(alignment: .leading, spacing: 6) {
                    chip(variant: variant, emoji: emoji, title: title)
                        .frame(width: 190, alignment: .leading)
                    annotation(variant.caption, variant.detail)
                }
            }
        }
    }

    /// The production filter chip is a Liquid Glass capsule drawn by
    /// `OverviewTagButtonStyle`; Liquid Glass does not composite into an
    /// offscreen still, so the capsule uses the same static substitute as the
    /// reference row while type, glyph, badge and metrics stay production.
    private func chip(variant: ChipVariant, emoji: String?, title: String) -> some View {
        HStack(spacing: OverviewTagMetrics.chipContentSpacing) {
            OverviewTagPrefix(emoji: emoji)
            OverviewTagTitle(title: title)
        }
        .padding(.leading, OverviewTagMetrics.chipLabelInset + variant.delta)
        .padding(.trailing, OverviewTagMetrics.chipLabelInset)
        .frame(height: OverviewTagMetrics.chipHeight)
        .background(palette.surface.swiftUI, in: Capsule())
        .overlay(Capsule().stroke(palette.line.swiftUI, lineWidth: 1))
        .overlay(alignment: .topTrailing) { OverviewTagUnreadBadge(count: 12) }
        .fixedSize()
    }

    /// The production control uses the system glass style, whose horizontal
    /// chrome is symmetric and owned by AppKit. This stage substitutes a
    /// same-sized capsule so the label geometry stays legible in a still.
    private func onboarding(spacing: CGFloat, leadingShift: CGFloat, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: spacing) {
                Text("Continue").font(.system(size: 12, weight: .medium))
                Image(systemName: "arrow.right")
            }
            .padding(.leading, leadingShift)
            .frame(width: 180, height: 44)
            .background(palette.surface.swiftUI, in: Capsule())
            .overlay(Capsule().stroke(palette.line.swiftUI, lineWidth: 1))
            annotation(caption, "symmetric glass chrome")
        }
    }

    private func annotation(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11, weight: .semibold))
            Text(detail).font(.system(size: 10)).foregroundStyle(palette.muted.swiftUI)
        }
    }

    private var audit: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Audit").font(.system(size: 12, weight: .semibold))
            Text("Icon-only controls are symmetric and unchanged: Chief Bar send (32pt circle, centered 16pt ArrowUp), browser toolbar (28pt circles), reading-panel Close (32pt circle), composer remove (22pt target, centered 10pt X). The composer attachment chip already applies this rule: 4pt trailing against 8pt leading, because the 22pt close target gives its 10pt glyph 6pt of internal air. The rail capsule keeps its emoji centered in a 46.2pt circular seat; its measured ink gaps stay within ~2pt, and growing only the leading edge would decenter the collapsed circle.")
                .font(.system(size: 11)).foregroundStyle(palette.muted.swiftUI)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ChipVariant: Identifiable {
    let id: String
    let caption: String
    let detail: String
    let delta: CGFloat

    static let all: [ChipVariant] = [
        .init(id: "equal", caption: "Current · equal", detail: "ink ~17.6 / ~16.9", delta: 0),
        .init(id: "trim", caption: "Optical · −0.7", detail: "ink ~16.9 / ~16.9", delta: -0.7),
        .init(id: "trim2", caption: "Optical · −2.5", detail: "over-trimmed", delta: -2.5),
        .init(id: "add", caption: "More icon air · +3", detail: "opposite direction", delta: 3),
    ]
}
