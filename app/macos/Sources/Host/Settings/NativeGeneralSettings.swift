import AppKit
import ChiefCore
import ChiefPluginUI
import SwiftUI

public struct NativeGeneralPreferences: Equatable, Sendable {
    public enum Theme: String, CaseIterable, Sendable {
        case system, light, dark

        var appearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }

        func label(_ locale: DesktopLocale) -> String {
            switch self {
            case .system: locale.text("跟随系统", "Follow System")
            case .light: locale.text("浅色", "Light")
            case .dark: locale.text("深色", "Dark")
            }
        }
    }

    public var theme: Theme = .system
    public var vimNavigationEnabled = false
    public var fullScreenWallpaperEnabled = false
    public init() {}
}

struct NativeGeneralSettings: View {
    @Binding var preferences: NativeGeneralPreferences
    let locale: DesktopLocale

    var body: some View {
        NativeSettingsGroup {
            NativeSettingsRow(label: locale.text("界面主题", "Interface theme")) {
                NativeSettingsSelect(value: Binding(
                    get: { JSONText(preferences.theme.rawValue) },
                    set: { if let theme = NativeGeneralPreferences.Theme(rawValue: $0.string) { preferences.theme = theme } }
                ), options: NativeGeneralPreferences.Theme.allCases.map {
                    NativeSettingsOption(id: JSONText($0.rawValue), label: $0.label(locale))
                }).nativeSettingsControl("theme")
            }
            NativeSettingsRow(label: locale.text("Vim 操作", "Vim navigation")) {
                NativeSettingsToggle(value: $preferences.vimNavigationEnabled).nativeSettingsControl("vimNavigation")
            }
            NativeSettingsRow(label: locale.text("全屏壁纸", "Full-screen wallpaper"),
                description: locale.text("在全屏的总览和 Thread 阅读面板背后显示当前显示器的桌面壁纸。开启时，macOS 可能会请求访问壁纸所在文件夹。",
                    "Show this display’s desktop picture behind Overview and thread panels in full screen. When you turn this on, macOS may ask to access the folder containing the picture.")) {
                NativeSettingsToggle(value: $preferences.fullScreenWallpaperEnabled).nativeSettingsControl("fullScreenWallpaper")
            }
        }
        .environment(\.nativeSettingsInteractionScope, "general")
        .frame(maxWidth: NativeSettingsContentLayout.formWidth, alignment: .leading)
    }
}
