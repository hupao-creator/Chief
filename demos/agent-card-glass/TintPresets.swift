import ChiefPluginUI
import SwiftUI

struct TintPreset: Identifiable {
    let name: String
    let source: String
    let rgb: UInt32
    let percent: Int
    let scheme: ColorScheme
    var preferred = false

    var id: String { name }
    var hex: String { String(format: "#%06X", rgb) }
    var strength: Double { Double(percent) / 100 }
    var color: Color { NativePalette.color(rgb).swiftUI }

    static let deepPurple = Self(name: "暗紫色", source: "iPhone 14 Pro", rgb: 0x4C4058,
                                 percent: NativePalette.overviewCardTintPercent, scheme: .dark, preferred: true)
    static let starlight = Self(name: "星光色", source: "iPhone 13", rgb: 0xF6EEE1,
                                percent: NativePalette.overviewCardTintPercent, scheme: .light, preferred: true)
    static let all: [Self] = [
        deepPurple,
        .init(name: "纯黑", source: "黑白对照", rgb: 0x000000, percent: 35, scheme: .dark),
        .init(name: "海蓝色", source: "iPhone 12 Pro", rgb: 0x284656, percent: 34, scheme: .dark),
        .init(name: "苍岭绿色", source: "iPhone 13 Pro", rgb: 0x384C3E, percent: 32, scheme: .dark),
        starlight,
        .init(name: "纯白", source: "黑白对照", rgb: 0xFFFFFF, percent: 35, scheme: .light),
        .init(name: "远峰蓝色", source: "iPhone 13 Pro", rgb: 0xACBFD4, percent: 24, scheme: .light),
        .init(name: "粉色", source: "iPhone 15", rgb: 0xF2D9DF, percent: 28, scheme: .light)
    ]
}
