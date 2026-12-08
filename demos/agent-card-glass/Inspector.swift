import ChiefPluginUI
import SwiftUI

private enum GlassKind: String, CaseIterable { case regular = "Regular", clear = "Clear" }
private enum Backdrop: String, CaseIterable { case slate = "石墨", spectrum = "色带" }
private enum Appearance: String, CaseIterable { case system = "系统", light = "浅色", dark = "深色" }

private struct Settings: Equatable {
    var kind = GlassKind.clear
    var customColor: Color?
    var customIntensity: Double?
    var radius = Double(NativeGeometry.overviewCardRadius)
    var backdrop = Backdrop.slate
    var appearance = Appearance.dark

    mutating func apply(_ preset: TintPreset) {
        kind = .clear
        customColor = preset.preferred ? nil : preset.color
        customIntensity = preset.preferred ? nil : preset.strength
        appearance = preset.scheme == .dark ? .dark : .light
    }
}

struct GlassInspector: View {
    @State private var settings = Settings()
    @Environment(\.colorScheme) private var scheme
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
                    tint: intensity == 0 ? nil : currentSwatch.opacity(intensity),
                    cornerRadius: settings.radius)
                    .frame(width: NativeGeometry.overviewCard.width, height: NativeGeometry.overviewCard.height)
            }
            .frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            VStack(alignment: .leading, spacing: 15) {
                Text("卡片材质").font(.title2.weight(.semibold))
                Picker("玻璃", selection: $settings.kind) {
                    ForEach(GlassKind.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("Clear 配色")
                        Spacer()
                        if let preset = TintPreset.all.first(where: matches) {
                            Text(preset.source)
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                    presetRow(.dark)
                    presetRow(.light)
                }
                Divider()
                ColorPicker(selection: Binding(get: { currentSwatch }, set: {
                    settings.customColor = $0
                    if intensity == 0 { settings.customIntensity = 0.35 }
                }), supportsOpacity: false) {
                    HStack {
                        Text("染色")
                        if let active = TintPreset.all.first(where: { currentSwatch == $0.color }) {
                            Text(active.hex).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityLabel("染色")
                slider("染色强度", value: Binding(get: { intensity }, set: { settings.customIntensity = $0 }), range: 0...1, step: 0.01,
                       display: intensity.formatted(.percent.precision(.fractionLength(0))))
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
                Button("恢复默认值") { settings = Settings(appearance: settings.appearance) }
                    .disabled(settings == Settings(appearance: settings.appearance))
            }
            .padding(24)
            .frame(width: 456)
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

    private var defaultPreset: TintPreset { scheme == .dark ? .pureBlack : .warmWhite }
    private var currentSwatch: Color { settings.customColor ?? defaultPreset.color }
    private var intensity: Double { settings.customIntensity ?? defaultPreset.strength }

    private func matches(_ preset: TintPreset) -> Bool {
        settings.kind == .clear && currentSwatch == preset.color && scheme == preset.scheme &&
            abs(intensity - preset.strength) < 0.0001
    }

    private func presetRow(_ scheme: ColorScheme) -> some View {
        HStack(spacing: 5) {
            Text(scheme == .dark ? "深色" : "浅色").font(.caption).foregroundStyle(.secondary)
            ForEach(TintPreset.all.filter { $0.scheme == scheme }) { preset in
                let selected = matches(preset)
                Button {
                    settings.apply(preset)
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(preset.color)
                            .overlay { Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 0.5) }
                            .frame(width: 10, height: 10)
                        Text(preset.name)
                        if preset.preferred {
                            Image(systemName: "star.fill").font(.system(size: 8))
                        }
                    }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(selected ? .accentColor : nil)
                .accessibilityLabel("\(scheme == .dark ? "深色" : "浅色") · \(preset.name)")
                .accessibilityValue("\(preset.hex)，\(preset.percent)%\(preset.preferred ? "，首选" : "")")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help("\(preset.source) · \(preset.name) · \(preset.hex) · \(preset.percent)%\(preset.preferred ? " · 首选" : "")")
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
