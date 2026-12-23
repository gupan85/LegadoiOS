import SwiftUI
import LegadoCore

/// 语义化主题令牌：UI 只使用语义色，不直接写十六进制颜色。
/// 由 `ThemeConfig` + `AppearanceMode` + 系统明暗解析得到。
public struct LegadoTheme: Sendable, Equatable {
    public var background: Color
    public var surface: Color
    public var surfaceElevated: Color
    public var primary: Color
    public var accent: Color
    public var textPrimary: Color
    public var textSecondary: Color
    public var separator: Color
    public var isDark: Bool
    public var isEInk: Bool

    public init(
        background: Color, surface: Color, surfaceElevated: Color, primary: Color, accent: Color,
        textPrimary: Color, textSecondary: Color, separator: Color, isDark: Bool, isEInk: Bool
    ) {
        self.background = background
        self.surface = surface
        self.surfaceElevated = surfaceElevated
        self.primary = primary
        self.accent = accent
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.separator = separator
        self.isDark = isDark
        self.isEInk = isEInk
    }

    public static let light = LegadoTheme(
        background: Color(legadoHex: "#F5F5F5"), surface: Color(legadoHex: "#FFFFFF"), surfaceElevated: Color(legadoHex: "#FFFFFF"),
        primary: Color(legadoHex: "#795548"), accent: Color(legadoHex: "#E53935"), textPrimary: Color(legadoHex: "#1C1B1A"),
        textSecondary: Color(legadoHex: "#6B6A68"), separator: Color(legadoHex: "#E3E1DE"), isDark: false, isEInk: false
    )

    public static let dark = LegadoTheme(
        background: Color(legadoHex: "#121212"), surface: Color(legadoHex: "#1E1E1E"), surfaceElevated: Color(legadoHex: "#262626"),
        primary: Color(legadoHex: "#BCAAA4"), accent: Color(legadoHex: "#EF5350"), textPrimary: Color(legadoHex: "#E8E6E3"),
        textSecondary: Color(legadoHex: "#9E9C99"), separator: Color(legadoHex: "#2E2E2E"), isDark: true, isEInk: false
    )

    public static let eink = LegadoTheme(
        background: Color(legadoHex: "#FFFFFF"), surface: Color(legadoHex: "#FAFAFA"), surfaceElevated: Color(legadoHex: "#FFFFFF"),
        primary: Color(legadoHex: "#333333"), accent: Color(legadoHex: "#111111"), textPrimary: Color(legadoHex: "#111111"),
        textSecondary: Color(legadoHex: "#555555"), separator: Color(legadoHex: "#D0D0D0"), isDark: false, isEInk: true
    )

    /// 解析规则：墨水屏固定黑白；夜间优先用主题的夜间背景，亮色主题套用通用暗色底。
    public static func resolve(theme: ThemeConfig, mode: AppearanceMode, systemIsDark: Bool) -> LegadoTheme {
        if mode == .eink { return .eink }
        let isDarkMode = mode == .dark || (mode == .system && systemIsDark)
        if !isDarkMode {
            return LegadoTheme(
                background: Color(legadoHex: theme.backgroundColor),
                surface: .white,
                surfaceElevated: .white,
                primary: Color(legadoHex: theme.primaryColor),
                accent: Color(legadoHex: theme.accentColor),
                textPrimary: Color(legadoHex: "#1C1B1A"),
                textSecondary: Color(legadoHex: "#6B6A68"),
                separator: Color(legadoHex: theme.bottomBackground),
                isDark: false, isEInk: false
            )
        }
        let background = theme.isNightTheme ? Color(legadoHex: theme.backgroundColor) : LegadoTheme.dark.background
        let surface = theme.isNightTheme ? Color(legadoHex: theme.bottomBackground) : LegadoTheme.dark.surface
        return LegadoTheme(
            background: background,
            surface: surface,
            surfaceElevated: surface,
            primary: Color(legadoHex: theme.primaryColor),
            accent: Color(legadoHex: theme.accentColor),
            textPrimary: LegadoTheme.dark.textPrimary,
            textSecondary: LegadoTheme.dark.textSecondary,
            separator: LegadoTheme.dark.separator,
            isDark: true, isEInk: false
        )
    }
}

private struct LegadoThemeKey: EnvironmentKey {
    static let defaultValue: LegadoTheme = .light
}

public extension EnvironmentValues {
    var legadoTheme: LegadoTheme {
        get { self[LegadoThemeKey.self] }
        set { self[LegadoThemeKey.self] = newValue }
    }
}

public extension View {
    func legadoTheme(_ theme: LegadoTheme) -> some View {
        environment(\.legadoTheme, theme)
    }
}

public extension Color {
    /// 解析 `#RRGGBB` / `#RRGGBBAA`；非法输入返回 nil。
    init?(hex: String) {
        guard let rgba = RGBA(hex: hex) else { return nil }
        self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }

    /// 非失败版本：用于主题令牌里的字面量，非法输入回退为透明。
    init(legadoHex hex: String) {
        if let rgba = RGBA(hex: hex) {
            self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
        } else {
            self = .clear
        }
    }
}
