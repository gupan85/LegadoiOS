import Testing
import Foundation
@testable import LegadoReader
import LegadoCore

@Suite("阅读器预设主题")
struct ReaderThemePresetTests {

    @Test("预设目录：三浅一深，默认预设与初始配置一致")
    func catalogAndDefaults() {
        let presets = ReaderThemePreset.allCases
        #expect(presets.count == 4)
        #expect(presets.filter { $0.scheme == .light }.count == 3)
        #expect(presets.filter { $0.scheme == .dark }.count == 1)
        #expect(presets.map(\.name) == ["默认", "纸张", "护眼", "墨蓝"])

        let config = ReadConfig()
        #expect(ReaderThemePreset.matching(config: config, scheme: .light) == .standard)
        #expect(ReaderThemePreset.matching(config: config, scheme: .dark) == nil)
        #expect(ReaderThemePreset.matching(config: config, scheme: .eink) == nil)

        var custom = config
        custom.bgStr = "#123456"
        #expect(ReaderThemePreset.matching(config: custom, scheme: .light) == nil)
    }

    @Test("配色质量：正文对比度 7–12、次级文字与强调色 ≥ 4.5，低饱和不刺眼")
    func paletteQuality() throws {
        for preset in ReaderThemePreset.allCases {
            let bg = try #require(ReaderRGBA.parse(preset.background))
            let text = try #require(ReaderRGBA.parse(preset.text))
            let tip = try #require(ReaderRGBA.parse(preset.tip))
            let accent = try #require(ReaderRGBA.parse(preset.accent))
            let divider = try #require(ReaderRGBA.parse(preset.divider))

            let textContrast = contrast(bg, text)
            #expect(textContrast >= 7, "\(preset.name) 正文对比度 \(textContrast) 过低")
            #expect(textContrast <= 12, "\(preset.name) 正文对比度 \(textContrast) 过高")
            #expect(contrast(bg, tip) >= 4.5, "\(preset.name) 页眉页脚对比度不足")
            // 默认预设沿用现有强调色（#E53935，约 3.6:1），其余预设按 AA 正文标准 ≥ 4.5:1。
            let minAccentContrast = preset == .standard ? 3.5 : 4.5
            #expect(contrast(bg, accent) >= minAccentContrast, "\(preset.name) 强调色对比度不足")
            #expect(contrast(bg, divider) < 2, "\(preset.name) 分割线过于抢眼")

            let bgHSV = hsv(bg)
            let textHSV = hsv(text)
            #expect(textHSV.saturation <= 0.35, "\(preset.name) 文字饱和度过高")
            if preset.scheme == .dark {
                #expect(bgHSV.saturation <= 0.5, "\(preset.name) 背景饱和度过高")
                #expect(bgHSV.value <= 0.3, "夜间背景过亮")
                #expect(textHSV.value <= 0.9, "夜间文字过亮刺眼")
            } else {
                #expect(bgHSV.saturation <= 0.15, "\(preset.name) 背景饱和度过高")
                #expect(bgHSV.value >= 0.9, "浅色背景过暗")
                #expect(textHSV.value <= 0.3, "浅色主题文字过浅")
            }
        }
    }

    @Test("应用预设：只改写所属方案并命中选中态，另一方案保持原样")
    func applyPreservesOtherScheme() throws {
        var config = ReadConfig()
        config.titleColor = "#FF0000"
        config.reviewIconColor = "#00FF00"
        config.bgAlpha = 80
        config.bgType = 1
        config.bgTypeNight = 1
        let nightBG = config.bgStrNight
        let nightText = config.textColorNight
        let nightTip = config.tipColorNight
        let einkBG = config.bgStrEInk

        config.apply(.paper)
        #expect(config.bgStr == "#F5ECD9")
        #expect(config.textColor == "#3B342A")
        #expect(config.textAccentColor == "#8F553D")
        #expect(config.tipColor == "#746857")
        #expect(config.tipDividerColor == "#DCD0B8")
        #expect(config.bgType == 0)
        #expect(config.bgAlpha == 100)
        #expect(config.titleColor.isEmpty)
        #expect(config.reviewIconColor.isEmpty)
        #expect(config.darkStatusIcon)
        // 夜间与墨水屏配色不受浅色预设影响
        #expect(config.bgStrNight == nightBG)
        #expect(config.textColorNight == nightText)
        #expect(config.tipColorNight == nightTip)
        #expect(config.bgTypeNight == 1)
        #expect(config.bgStrEInk == einkBG)
        #expect(ReaderThemePreset.matching(config: config, scheme: .light) == .paper)

        let light = ReaderPalette.resolve(config: config, scheme: .light)
        #expect(same(light.background, "#F5ECD9"))
        #expect(same(light.text, "#3B342A"))
        #expect(same(light.title, "#3B342A"))
        #expect(same(light.tip, "#746857"))
        #expect(same(light.divider, "#DCD0B8"))
        #expect(same(light.accent, "#8F553D"))
        #expect(!light.isDark)

        let paperDay = config
        config.apply(.inkBlue)
        #expect(config.bgStr == paperDay.bgStr)
        #expect(config.textColor == paperDay.textColor)
        #expect(config.tipColor == paperDay.tipColor)
        #expect(config.bgStrNight == "#1E2836")
        #expect(config.textColorNight == "#CBD2DA")
        #expect(config.textAccentColorNight == "#D6A470")
        #expect(config.tipColorNight == "#8C97A4")
        #expect(config.tipDividerColorNight == "#3A4654")
        #expect(config.bgTypeNight == 0)
        #expect(!config.darkStatusIconNight)
        #expect(ReaderThemePreset.matching(config: config, scheme: .dark) == .inkBlue)

        let dark = ReaderPalette.resolve(config: config, scheme: .dark)
        #expect(same(dark.background, "#1E2836"))
        #expect(same(dark.text, "#CBD2DA"))
        #expect(same(dark.tip, "#8C97A4"))
        #expect(same(dark.divider, "#3A4654"))
        #expect(same(dark.accent, "#D6A470"))
        #expect(dark.isDark)
    }

    @Test("调色板：夜间页眉页脚使用独立配色，旧配置解码后回退夜间默认值")
    func nightPaletteUsesNightFields() throws {
        let defaults = ReadConfig()
        let light = ReaderPalette.resolve(config: defaults, scheme: .light)
        #expect(same(light.tip, "#5C5C5C"))
        #expect(same(light.divider, "#BDBDBD"))
        let dark = ReaderPalette.resolve(config: defaults, scheme: .dark)
        #expect(same(dark.tip, "#8A8A8A"))
        #expect(same(dark.divider, "#3A3A3A"))

        let legacy = try JSONDecoder().decode(ReadConfig.self, from: Data(#"{"textSize":22}"#.utf8))
        let legacyDark = ReaderPalette.resolve(config: legacy, scheme: .dark)
        #expect(same(legacyDark.tip, "#8A8A8A"))
        #expect(same(legacyDark.divider, "#3A3A3A"))
    }

    // MARK: - Color math

    private func same(_ color: ReaderRGBA, _ hex: String) -> Bool {
        guard let expected = ReaderRGBA.parse(hex) else { return false }
        return abs(color.r - expected.r) < 0.001
            && abs(color.g - expected.g) < 0.001
            && abs(color.b - expected.b) < 0.001
    }

    private func luminance(_ color: ReaderRGBA) -> Double {
        func linear(_ c: CGFloat) -> Double {
            let value = Double(c)
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
    }

    private func contrast(_ a: ReaderRGBA, _ b: ReaderRGBA) -> Double {
        let la = luminance(a)
        let lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private func hsv(_ color: ReaderRGBA) -> (saturation: Double, value: Double) {
        let r = Double(color.r)
        let g = Double(color.g)
        let b = Double(color.b)
        let maxValue = max(r, g, b)
        let minValue = min(r, g, b)
        let saturation = maxValue == 0 ? 0 : (maxValue - minValue) / maxValue
        return (saturation, maxValue)
    }
}
