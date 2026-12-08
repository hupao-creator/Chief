import ChiefPluginUI
import SwiftUI

private enum GlassKind: String, CaseIterable { case regular = "Regular", clear = "Clear" }
private enum Backdrop: String, CaseIterable { case slate = "石墨", spectrum = "色带" }
private enum Appearance: String, CaseIterable { case system = "系统", light = "浅色", dark = "深色" }

private struct Settings: Equatable {
    var kind = GlassKind.regular
    var color = Color.indigo
    var intensity = 0.0
    var radius = Double(NativeGeometry.overviewCardRadius)
    var backdrop = Backdrop.slate
    var appearance = Appearance.dark
}

struct GlassInspector: View {
    @State private var settings = Settings()
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let setAppearance: (NSAppearance.Name?) -> Void

    private static let projection = try! composeThreadCard(
        .standard(identity: .init(usage: .init(parts: [
            .init(suffix: "tokens", id: "tokens", value: "33.7K", numericValue: 33_700)
        ])), extensions: []), layoutContext: .init(availableCols: 1))

    private let identity = ThreadCardIdentityView(title: "制作线程卡片玻璃材质调试工具",
        model: "gpt-6.2-astra", effort: "high", fastMode: true, runtime: .init(startedAt: 0, endedAt: 23_000),
        excerpt: "我会先核对 main 上的卡片、emoji badge 和现有 demo，再把材质控件接到真实卡片上。完成后我会打开本地预览，实际操作控件并验证还原结果。")

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                PreviewBackdrop(spectrum: settings.backdrop == .spectrum)
                DemoAgentCard(identity: identity, presentation: Self.projection,
                    status: .init(kind: .running, label: "运行中"), emoji: "🎛️",
                    glass: settings.kind == .regular ? .regular : .clear,
                    tint: settings.intensity == 0 ? nil : settings.color.opacity(settings.intensity),
                    cornerRadius: settings.radius)
                    .frame(width: NativeGeometry.overviewCard.width, height: NativeGeometry.overviewCard.height)
            }
            .frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            VStack(alignment: .leading, spacing: 19) {
                Text("卡片材质").font(.title2.weight(.semibold))
                Picker("玻璃", selection: $settings.kind) {
                    ForEach(GlassKind.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented)
                ColorPicker("染色", selection: Binding(get: { settings.color }, set: {
                    settings.color = $0
                    if settings.intensity == 0 { settings.intensity = 0.35 }
                }), supportsOpacity: false)
                slider("染色强度", value: $settings.intensity, range: 0...1, step: 0.01,
                       display: settings.intensity.formatted(.percent.precision(.fractionLength(0))))
                slider("圆角", value: $settings.radius, range: 0...48, step: 1,
                       display: "\(Int(settings.radius)) pt")
                Divider()
                Picker("背景", selection: $settings.backdrop) {
                    ForEach(Backdrop.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented)
                Picker("外观", selection: $settings.appearance) {
                    ForEach(Appearance.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented)
                if reduceTransparency {
                    Text("系统已开启「降低透明度」，卡片使用不透明底色。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("恢复默认值") { settings = Settings() }
                    .disabled(settings == Settings())
            }
            .padding(24)
            .frame(width: 255)
        }
        .environment(\.scenePhase, .active)
        .environment(\.locale, Locale(identifier: "zh-Hans"))
        .onChange(of: settings.appearance, initial: true) { _, appearance in
            switch appearance {
            case .system: setAppearance(nil)
            case .light: setAppearance(.aqua)
            case .dark: setAppearance(.darkAqua)
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                        step: Double, display: String) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text(display).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step) { Text(title) }.labelsHidden()
        }
    }
}

private struct PreviewBackdrop: View {
    let spectrum: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let light = scheme == .light
        let colors: [UInt32] = spectrum
            ? (light ? [0xe3d6bb, 0x9cbab7, 0x6c9899, 0xe7ad86] : [0x362e45, 0x304d61, 0x548e90, 0xa67564])
            : (light ? [0xbbc4d0, 0xe4e6ea, 0xb5bec9] : [0x4a4e58, 0x596170, 0x242833])
        LinearGradient(colors: colors.map { NativePalette.color($0).swiftUI },
                       startPoint: .topTrailing, endPoint: .bottomLeading)
            .overlay {
                if spectrum {
                    GeometryReader { proxy in
                        Path { path in
                            for offset in [0.30, 0.34, 0.38, 0.73] {
                                let x = proxy.size.width * offset
                                path.move(to: CGPoint(x: x + 130, y: 0))
                                path.addLine(to: CGPoint(x: x - 110, y: proxy.size.height))
                            }
                        }.stroke(.white.opacity(0.28), lineWidth: 5)
                    }.clipped()
                }
            }
            .accessibilityHidden(true)
    }
}
