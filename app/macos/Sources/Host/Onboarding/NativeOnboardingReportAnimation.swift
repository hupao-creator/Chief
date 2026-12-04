import ChiefPluginAPI
import QuartzCore
import SwiftUI

struct NativeOnboardingReportAnimation: View {
    let harnesses: [AnyHarnessPlugin]
    var visitPlaybackStarted: Binding<Bool>? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var windowVisible = true
    @State private var playbackStarted = false
    @State private var startedAt: CFTimeInterval?
    private var active: Bool { windowVisible && scenePhase == .active }

    var body: some View {
        if !harnesses.isEmpty {
            NativeReportIllustrationSurface(agents: Array(harnesses.prefix(3)), startedAt: startedAt)
                .frame(height: 250)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "Long documents come together in one illustrated Super Thread"))
                .accessibilityIdentifier("report-capability-animation")
                .background(NativeSettingsWindowVisibility { windowVisible = $0 })
                .onChange(of: active, initial: true) { _, visible in
                    let visit = visitPlaybackStarted ?? $playbackStarted
                    if NativeCapabilityPlayback.shouldPlay(active: visible, started: visit) {
                        NativeCapabilityPlayback.begin(visit)
                        startedAt = CACurrentMediaTime()
                    } else {
                        startedAt = nil
                    }
                }
        }
    }
}

/// Render each static piece at the window's backing scale. Separate document, figure,
/// and stroke layers can then play the whole illustration from one admission timestamp.
@MainActor struct NativeReportIllustrationArt {
    let agents: [AnyHarnessPlugin]
    let colorScheme: ColorScheme
    private var paper: Color { Color(white: colorScheme == .dark ? 0.17 : 1) }

    func document(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                agents[index % agents.count].logo(size: 19).frame(width: 19, height: 19)
                RoundedRectangle(cornerRadius: 1).fill(.primary.opacity(0.20)).frame(width: 48, height: 4)
                Spacer()
            }
            Rectangle().fill(.primary.opacity(0.08)).frame(height: 1)
            // Dense, varied line lengths suggest lengthy session text without
            // asking the user to read another explanation during setup.
            Canvas { context, size in
                for line in 0..<34 {
                    let paragraph = line / 7
                    let y = CGFloat(line) * 3.7 + CGFloat(paragraph) * 3
                    let heading = line % 7 == 0
                    let fraction = CGFloat((line * 17 + index * 7) % 19) / 18
                    let length = size.width * (heading ? 0.39 : 0.56 + fraction * 0.44)
                    let rect = CGRect(x: 0, y: y, width: length, height: heading ? 2.6 : 1.6)
                    context.fill(Path(roundedRect: rect, cornerRadius: 0.8), with: .color(.primary.opacity(heading ? 0.30 : 0.16)))
                }
            }.frame(height: 139)
        }
        .padding(14).frame(width: 154, height: 212, alignment: .topLeading)
        .background(paper, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.10), lineWidth: 1) }
        .shadow(color: .black.opacity(0.06), radius: 9, y: 5)
    }

    func reportDocument(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 9) {
                ForEach(agents, id: \.descriptor.id) { agent in
                    agent.logo(size: 18).frame(width: 18, height: 18)
                }
                Spacer()
                Capsule().fill(.primary.opacity(0.13)).frame(width: 36, height: 3)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(width: width, height: 214, alignment: .topLeading)
        .background(paper, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.10), lineWidth: 1) }
        .shadow(color: .black.opacity(0.07), radius: 13, y: 7)
    }

    func column(_ index: Int, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            abstractFigure(index).frame(height: 102)
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(.primary.opacity(0.12)).frame(height: 2.5)
                Capsule().fill(.primary.opacity(0.08)).frame(height: 2.5)
                    .padding(.trailing, CGFloat(24 + index * 7))
            }
        }
        .frame(width: width)
    }

    /// An abstract reading sequence, not a fixed template or a claim about real report data.
    @ViewBuilder private func abstractFigure(_ index: Int) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let accent = Color.indigo.opacity(colorScheme == .dark ? 0.78 : 0.64)
            let ink = Color.primary.opacity(0.24)
            ZStack {
                if index == 0 {
                    let (center, satellites) = ReportFigureDrawing.network(width)
                    Circle().fill(accent.opacity(0.12)).frame(width: 45, height: 45).position(center)
                    Circle().fill(accent).frame(width: 19, height: 19).position(center)
                    ForEach(satellites.indices, id: \.self) { node in
                        Circle().fill(paper).frame(width: 12, height: 12)
                            .overlay { Circle().strokeBorder(ink, lineWidth: 1.4) }
                            .position(satellites[node])
                    }
                } else if index == 1 {
                    let (left, middle, destinations) = ReportFigureDrawing.branches(width)
                    Circle().fill(paper).frame(width: 17, height: 17)
                        .overlay { Circle().strokeBorder(ink, lineWidth: 1.2) }.position(left)
                    RoundedRectangle(cornerRadius: 7).fill(accent).frame(width: 29, height: 29).position(middle)
                    ForEach(destinations.indices, id: \.self) { node in
                        RoundedRectangle(cornerRadius: 5).fill(accent.opacity(0.13)).frame(width: 23, height: 20)
                            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(accent.opacity(0.6), lineWidth: 1) }
                            .position(destinations[node])
                    }
                } else {
                    ForEach(0..<3, id: \.self) { row in
                        let y = CGFloat(23 + row * 28)
                        Circle().fill(row == 0 ? accent : accent.opacity(0.16))
                            .frame(width: 15, height: 15).position(x: width * 0.15, y: y)
                        if row == 0 {
                            Image(systemName: "checkmark").font(.system(size: 7, weight: .bold))
                                .foregroundStyle(.white).position(x: width * 0.15, y: y)
                        }
                        Capsule().fill(row == 0 ? accent.opacity(0.5) : Color.primary.opacity(0.18))
                            .frame(width: width * [0.58, 0.43, 0.50][row], height: row == 0 ? 7 : 5)
                            .frame(width: width * 0.62, alignment: .leading).position(x: width * 0.64, y: y)
                    }
                }
            }
            .frame(width: width, height: 102)
        }
    }
}

enum ReportFigureDrawing {
    static func network(_ width: CGFloat) -> (CGPoint, [CGPoint]) {
        (CGPoint(x: width * 0.50, y: 51),
         [CGPoint(x: width * 0.16, y: 24), CGPoint(x: width * 0.79, y: 18),
          CGPoint(x: width * 0.86, y: 67), CGPoint(x: width * 0.49, y: 89),
          CGPoint(x: width * 0.13, y: 75)])
    }

    static func branches(_ width: CGFloat) -> (CGPoint, CGPoint, [CGPoint]) {
        (CGPoint(x: width * 0.14, y: 51), CGPoint(x: width * 0.48, y: 51),
         [CGPoint(x: width * 0.84, y: 23), CGPoint(x: width * 0.84, y: 79)])
    }

    static func path(_ index: Int, width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        if index == 0 {
            let (center, satellites) = network(width)
            for point in satellites { path.move(to: center); path.addLine(to: point) }
        } else {
            let (left, middle, destinations) = branches(width)
            path.move(to: left)
            path.addLine(to: middle)
            for point in destinations {
                path.move(to: middle)
                path.addCurve(to: point, control1: CGPoint(x: width * 0.68, y: 51),
                              control2: CGPoint(x: width * 0.64, y: point.y))
            }
        }
        // Artwork uses a top-left origin. The layer tree has a bottom-left origin.
        var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 120)
        return path.copy(using: &flip)!
    }
}
