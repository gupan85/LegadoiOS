import SwiftUI
import Foundation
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
    public var textTertiary: Color
    /// 放在 `accent` 实心填充上的文字/图标色（按 accent 明度自动取白或深黑）。
    public var accentContent: Color
    public var separator: Color
    public var isDark: Bool
    public var isEInk: Bool

    public init(
        background: Color, surface: Color, surfaceElevated: Color, primary: Color, accent: Color,
        textPrimary: Color, textSecondary: Color, separator: Color, isDark: Bool, isEInk: Bool,
        textTertiary: Color? = nil, accentContent: Color = Color(legadoHex: "#FFFFFF")
    ) {
        self.background = background
        self.surface = surface
        self.surfaceElevated = surfaceElevated
        self.primary = primary
        self.accent = accent
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textTertiary = textTertiary ?? textSecondary
        self.accentContent = accentContent
        self.separator = separator
        self.isDark = isDark
        self.isEInk = isEInk
    }

    public static let light = LegadoTheme(
        background: Color(legadoHex: "#F5F5F5"), surface: Color(legadoHex: "#FFFFFF"), surfaceElevated: Color(legadoHex: "#FFFFFF"),
        primary: Color(legadoHex: "#795548"), accent: Color(legadoHex: "#E53935"), textPrimary: Color(legadoHex: "#1C1B1A"),
        textSecondary: Color(legadoHex: "#6B6A68"), separator: Color(legadoHex: "#E3E1DE"), isDark: false, isEInk: false,
        textTertiary: Color(legadoHex: "#7D7C79"), accentContent: Color(legadoHex: "#FFFFFF")
    )

    public static let dark = LegadoTheme(
        background: Color(legadoHex: "#121212"), surface: Color(legadoHex: "#1E1E1E"), surfaceElevated: Color(legadoHex: "#262626"),
        primary: Color(legadoHex: "#BCAAA4"), accent: Color(legadoHex: "#EF5350"), textPrimary: Color(legadoHex: "#E8E6E3"),
        textSecondary: Color(legadoHex: "#9E9C99"), separator: Color(legadoHex: "#2E2E2E"), isDark: true, isEInk: false,
        textTertiary: Color(legadoHex: "#8C8A88"), accentContent: Color(legadoHex: "#FFFFFF")
    )

    public static let eink = LegadoTheme(
        background: Color(legadoHex: "#FFFFFF"), surface: Color(legadoHex: "#FAFAFA"), surfaceElevated: Color(legadoHex: "#FFFFFF"),
        primary: Color(legadoHex: "#333333"), accent: Color(legadoHex: "#111111"), textPrimary: Color(legadoHex: "#111111"),
        textSecondary: Color(legadoHex: "#555555"), separator: Color(legadoHex: "#D0D0D0"), isDark: false, isEInk: true,
        textTertiary: Color(legadoHex: "#6B6B6B"), accentContent: Color(legadoHex: "#FFFFFF")
    )

    /// 解析规则：墨水屏固定黑白；其余模式先由 `AppearanceMode` + 系统明暗确定唯一 `isDark`，
    /// 背景、文字与 `preferredColorScheme` 都服从同一个 `isDark`（白天模式下选夜间主题回退浅底，不混用深底浅字），
    /// 最后对文字与强调色做对比度兜底，保证自定义主题或高亮 accent 也不会发灰不可见。
    public static func resolve(theme: ThemeConfig, mode: AppearanceMode, systemIsDark: Bool) -> LegadoTheme {
        if mode == .eink { return .eink }
        let isDarkMode = mode == .dark || (mode == .system && systemIsDark)
        let bgHex = isDarkMode ? (theme.isNightTheme ? theme.backgroundColor : "#121212") : (theme.isNightTheme ? "#F5F5F5" : theme.backgroundColor)
        let surfaceHex = isDarkMode ? (theme.isNightTheme ? theme.bottomBackground : "#1E1E1E") : "#FFFFFF"
        let fallbackBG = RGBA(hex: isDarkMode ? "#121212" : "#F5F5F5")!
        let bgRGBA = ContrastMath.quantize(RGBA(hex: bgHex) ?? fallbackBG)
        var surfaceRGBA = ContrastMath.quantize(RGBA(hex: surfaceHex) ?? bgRGBA)
        if isDarkMode && ContrastMath.contrast(surfaceRGBA, bgRGBA) < 1.08 {
            // 夜间主题的行底与页面底同色（如「黑白」均为 #424242）时轻微提亮行底，保留层次
            surfaceRGBA = ContrastMath.quantize(ContrastMath.mixLinear(surfaceRGBA, RGBA(red: 1, green: 1, blue: 1), t: 0.025))
        }
        let backgrounds = [bgRGBA, surfaceRGBA]
        let primaryText = ContrastMath.ensuringContrast(
            RGBA(hex: isDarkMode ? "#E8E6E3" : "#1C1B1A")!, minRatio: 7.0, against: backgrounds
        )
        let secondaryText = ContrastMath.ensuringContrast(
            RGBA(hex: isDarkMode ? "#9E9C99" : "#6B6A68")!, minRatio: 4.5, against: backgrounds
        )
        let tertiaryText = ContrastMath.ensuringContrast(
            RGBA(hex: isDarkMode ? "#8C8A88" : "#7D7C79")!, minRatio: 3.0, against: backgrounds
        )
        let accentRGBA = ContrastMath.ensuringContrast(
            RGBA(hex: theme.accentColor) ?? RGBA(hex: "#E53935")!, minRatio: 3.8, against: backgrounds
        )
        // 在纯白与深字之间取对最终 accent 对比度更高者（数学上保证 ≥4.5:1），深红用白字、浅青用深字
        let whiteC = RGBA(hex: "#FFFFFF")!
        let darkC = RGBA(hex: "#1C1B1A")!
        let accentContent = ContrastMath.contrast(whiteC, accentRGBA) >= ContrastMath.contrast(darkC, accentRGBA)
            ? whiteC.hexString : darkC.hexString
        let surfaceColor = Color(legadoHex: surfaceRGBA.hexString)
        return LegadoTheme(
            background: Color(legadoHex: bgRGBA.hexString),
            surface: surfaceColor,
            surfaceElevated: surfaceColor,
            primary: Color(legadoHex: theme.primaryColor),
            accent: Color(legadoHex: accentRGBA.hexString),
            textPrimary: Color(legadoHex: primaryText.hexString),
            textSecondary: Color(legadoHex: secondaryText.hexString),
            separator: Color(legadoHex: isDarkMode ? "#2E2E2E" : theme.bottomBackground),
            isDark: isDarkMode, isEInk: false,
            textTertiary: Color(legadoHex: tertiaryText.hexString),
            accentContent: Color(legadoHex: accentContent)
        )
    }
}

/// WCAG 对比度计算与线性空间混色（不依赖 UIColor，纯函数便于单元测试）。
enum ContrastMath {
    static func relativeLuminance(_ c: RGBA) -> Double {
        func linear(_ v: Double) -> Double {
            v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    static func contrast(_ a: RGBA, _ b: RGBA) -> Double {
        let la = relativeLuminance(a), lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `t` 为向 target 混合的比例（线性光空间，尽量保持原色相）。
    static func mixLinear(_ color: RGBA, _ target: RGBA, t: Double) -> RGBA {
        func toLinear(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        func toSRGB(_ v: Double) -> Double {
            let clamped = min(1, max(0, v))
            return clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * pow(clamped, 1 / 2.4) - 0.055
        }
        return RGBA(
            red: toSRGB(toLinear(color.red) * (1 - t) + toLinear(target.red) * t),
            green: toSRGB(toLinear(color.green) * (1 - t) + toLinear(target.green) * t),
            blue: toSRGB(toLinear(color.blue) * (1 - t) + toLinear(target.blue) * t)
        )
    }

    static func quantize(_ c: RGBA) -> RGBA {
        RGBA(hex: c.hexString) ?? c
    }

    static func ensuringContrast(_ fg: RGBA, minRatio: Double, against rawBackgrounds: [RGBA]) -> RGBA {
        let backgrounds = rawBackgrounds.map(quantize)
        func ok(_ c: RGBA) -> Bool {
            let q = quantize(c)
            return backgrounds.allSatisfy { contrast(q, $0) >= minRatio }
        }
        if ok(fg) { return quantize(fg) }
        // 方向按「纯黑/纯白哪个对所有背景能达到更高对比度」决定，避免浅色背景上的浅色前景被误判为继续往白混
        let black = RGBA(red: 0, green: 0, blue: 0)
        let white = RGBA(red: 1, green: 1, blue: 1)
        func minRatioIf(_ target: RGBA) -> Double {
            backgrounds.map { contrast(target, $0) }.min() ?? 21
        }
        let target = minRatioIf(white) >= minRatioIf(black) ? white : black
        for step in 1...60 {
            let candidate = mixLinear(fg, target, t: Double(step) * 0.02)
            if ok(candidate) { return quantize(candidate) }
        }
        return target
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
