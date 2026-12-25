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

@Suite("主题对比度与明暗一致性")
struct ThemeContrastTests {
    private func rgba(_ color: Color) -> RGBA {
        let comps = color.cgColor?.components ?? [0, 0, 0, 1]
        // SwiftUI sRGB 灰度空间 components 只有 2 个值
        if comps.count == 2 {
            return RGBA(red: comps[0], green: comps[0], blue: comps[0], alpha: comps[1])
        }
        return RGBA(red: comps[0], green: comps[1], blue: comps[2], alpha: comps.count > 3 ? comps[3] : 1)
    }

    private func contrast(_ a: Color, _ b: Color) -> Double {
        func lum(_ c: RGBA) -> Double {
            func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c.red) + 0.7152 * lin(c.green) + 0.0722 * lin(c.blue)
        }
        let la = lum(rgba(a)), lb = lum(rgba(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    @Test("所有内置与极端主题在各外观模式下文字和 accent 对比度达标")
    func contrastFloorEverywhere() {
        let configs = ThemeConfig.defaults + [
            ThemeConfig(themeName: "测试极白强调", primaryColor: "#FFFFFF", accentColor: "#FFFFFF", backgroundColor: "#FFFFFF", bottomBackground: "#F0F0F0"),
            ThemeConfig(themeName: "测试夜底浅灰字", isNightTheme: true, primaryColor: "#222222", accentColor: "#222222", backgroundColor: "#222222", bottomBackground: "#262626"),
        ]
        for cfg in configs {
            for mode in AppearanceMode.allCases {
                for systemIsDark in [false, true] {
                    let t = LegadoTheme.resolve(theme: cfg, mode: mode, systemIsDark: systemIsDark)
                    let label = "\(cfg.themeName)/\(mode)/sysDark=\(systemIsDark)"
                    #expect(contrast(t.textPrimary, t.background) >= 6.9, "主字对页面底不达标 \(label)")
                    #expect(contrast(t.textPrimary, t.surface) >= 6.9, "主字对行底不达标 \(label)")
                    #expect(contrast(t.textSecondary, t.background) >= 4.4, "次要灰字对页面底不达标 \(label)")
                    #expect(contrast(t.textSecondary, t.surface) >= 4.4, "次要灰字对行底不达标 \(label)")
                    #expect(contrast(t.accent, t.surface) >= 3.7, "accent 对行底不达标 \(label)")
                    #expect(contrast(t.accent, t.background) >= 3.7, "accent 对页面底不达标 \(label)")
                    #expect(contrast(t.accentContent, t.accent) >= 3.0, "accent 上文字不清晰 \(label)")
                    if mode != .eink {
                        let expectedDark = mode == .dark || (mode == .system && systemIsDark)
                        #expect(t.isDark == expectedDark, "isDark 与外观模式不同源 \(label)")
                        if expectedDark {
                            #expect(t.background != Color(legadoHex: "#FFFFFF"), "深色模式不应出现纯白页面底 \(label)")
                        } else if cfg.isNightTheme {
                            #expect(contrast(Color(legadoHex: "#1C1B1A"), t.background) > 10, "白天选夜间主题应回退浅底 \(label)")
                        }
                    }
                }
            }
        }
    }

    @Test("典雅蓝使用蓝色 accent 且新增勃艮第红主题")
    func blueAndRoseThemes() {
        let blue = ThemeConfig.defaults.first { $0.themeName == "典雅蓝" }!
        #expect(blue.accentColor == "#03A9F4")
        let blueLight = LegadoTheme.resolve(theme: blue, mode: .light, systemIsDark: false)
        #expect(contrast(blueLight.accent, blueLight.surface) >= 3.7)
        let rose = ThemeConfig.defaults.first { $0.themeName == "勃艮第红" }
        #expect(rose?.accentColor == "#AD1457")
        #expect(ThemeConfig.defaults.filter { $0.themeName == "勃艮第红" }.count == 1)
    }
}
