import Testing
import SwiftUI
import LegadoUI
import LegadoCore

@Suite("主题令牌解析")
struct ThemeTests {
    private let defaultTheme = ThemeConfig.defaults[0]
    private let nightTheme = ThemeConfig.defaults[2]

    @Test("白天模式使用主题背景与主色")
    func light() {
        let theme = LegadoTheme.resolve(theme: defaultTheme, mode: .light, systemIsDark: true)
        #expect(theme.isDark == false)
        #expect(theme.isEInk == false)
        #expect(theme.background == Color(hex: defaultTheme.backgroundColor))
        #expect(theme.accent == Color(hex: defaultTheme.accentColor))
    }

    @Test("跟随系统：系统暗色时切到暗色")
    func systemFollowsDark() {
        let lightResolved = LegadoTheme.resolve(theme: defaultTheme, mode: .system, systemIsDark: false)
        #expect(lightResolved.isDark == false)
        let darkResolved = LegadoTheme.resolve(theme: defaultTheme, mode: .system, systemIsDark: true)
        #expect(darkResolved.isDark == true)
        // 亮色主题在暗色模式下用通用暗底，而不是刺眼的亮背景
        #expect(darkResolved.background == LegadoTheme.dark.background)
    }

    @Test("夜间主题在暗色模式下使用自身背景")
    func nightThemeUsesOwnBackground() {
        let theme = LegadoTheme.resolve(theme: nightTheme, mode: .dark, systemIsDark: false)
        #expect(theme.isDark == true)
        #expect(theme.background == Color(hex: nightTheme.backgroundColor))
    }

    @Test("墨水屏固定黑白")
    func eink() {
        let theme = LegadoTheme.resolve(theme: defaultTheme, mode: .eink, systemIsDark: true)
        #expect(theme.isEInk == true)
        #expect(theme.isDark == false)
        #expect(theme.background == Color(hex: "#FFFFFF"))
        #expect(theme.textPrimary == Color(hex: "#111111"))
    }

    @Test("十六进制颜色解析容错")
    func hexParsing() {
        #expect(Color(hex: "#FF0000") != nil)
        #expect(Color(hex: "00FF00FF") != nil)
        #expect(Color(hex: "xyz") == nil)
        #expect(Color(hex: "#12345") == nil)
    }
}
