import Testing
import Foundation
@testable import LegadoCore

@Suite("Phase 9 生态模型：主题包 / 辅助键盘 / 底栏皮肤 / 多图标")
struct Phase9EcosystemTests {

    // MARK: - 主题导出导入 round-trip

    @Test("主题导出 → 导入 round-trip 相等（含选中主题名）")
    func themeArchiveRoundTrip() throws {
        let themes = ThemeConfig.defaults + [
            ThemeConfig(
                themeName: "自定义青竹", primaryColor: "#2E5D3A", accentColor: "#4E9A5E",
                backgroundColor: "#F3F8F1", bottomBackground: "#E1EEDD"
            )
        ]
        let exported = try ThemeArchiveCodec.export(themes: themes, selectedThemeName: "莫奈柔光")
        let imported = try ThemeArchiveCodec.decode(exported)
        #expect(imported.themes == themes)
        #expect(imported.selectedThemeName == "莫奈柔光")
        #expect(imported.version == 1)
        // 导出为格式化 JSON，可读
        let text = String(decoding: exported, as: UTF8.self)
        #expect(text.contains("\"themes\""))
        #expect(text.contains("自定义青竹"))
        // 字符串接口等价
        let fromString = try ThemeArchiveCodec.decode(ThemeArchiveCodec.exportString(themes: themes))
        #expect(fromString.themes == themes)
    }

    @Test("导入兼容主题数组与单主题对象")
    func themeArchiveCompatibleShapes() throws {
        let listData = try JSONEncoder().encode(Array(ThemeConfig.defaults.prefix(2)))
        let fromList = try ThemeArchiveCodec.decode(listData)
        #expect(fromList.themes.count == 2)
        #expect(fromList.themes[1].themeName == "典雅蓝")

        let single = ThemeConfig(
            themeName: "单主题", primaryColor: "#112233", accentColor: "#445566",
            backgroundColor: "#FFFFFF", bottomBackground: "#EEEEEE"
        )
        let fromSingle = try ThemeArchiveCodec.decode(JSONEncoder().encode(single))
        #expect(fromSingle.themes == [single])
    }

    @Test("导入异常：空数据 / 非 JSON / 空主题数组")
    func themeArchiveErrors() throws {
        #expect(throws: ThemeArchiveError.empty) { try ThemeArchiveCodec.decode(Data()) }
        #expect(throws: ThemeArchiveError.invalidJSON) { try ThemeArchiveCodec.decode("not-json") }
        #expect(throws: ThemeArchiveError.invalidJSON) { try ThemeArchiveCodec.decode("{\"foo\":1}") }
        let empty = try JSONEncoder().encode([ThemeConfig]())
        #expect(throws: ThemeArchiveError.noThemes) { try ThemeArchiveCodec.decode(empty) }
    }

    @Test("主题校验：名称非空、颜色合法")
    func themeValidate() {
        let ok = ThemeConfig(
            themeName: "正常", primaryColor: "#112233", accentColor: "#445566",
            backgroundColor: "#FFFFFF", bottomBackground: "#EEEEEE"
        )
        #expect(ThemeArchiveCodec.validate(ok) == nil)
        var blank = ok
        blank.themeName = "  "
        #expect(ThemeArchiveCodec.validate(blank) == "主题名称不能为空")
        var badColor = ok
        badColor.accentColor = "red"
        #expect(ThemeArchiveCodec.validate(badColor)?.contains("强调色") == true)
    }

    // MARK: - 辅助键盘

    @Test("辅助键盘：仅在光标前缀命中触发词时替换并移动光标")
    func keyboardAssistApply() {
        // 命中：替换结尾触发词，光标随插入片段长度移动
        let hit = KeyboardAssist.apply(key: "##", value: "##", to: "abc##def", cursor: 5)
        #expect(hit?.text == "abc##def")
        #expect(hit?.cursor == 5)

        let expand = KeyboardAssist.apply(key: "<js>", value: "<js></js>", to: "x<js>", cursor: 5)
        #expect(expand?.text == "x<js></js>")
        #expect(expand?.cursor == 10)

        // 未命中：前缀不以触发词结尾
        #expect(KeyboardAssist.apply(key: "@css:", value: "@css:", to: "abc", cursor: 3) == nil)
        // 光标在触发词之前也不命中
        #expect(KeyboardAssist.apply(key: "@css:", value: "@css:", to: "@css:x", cursor: 0) == nil)
        // 空 key / value 不处理
        #expect(KeyboardAssist.apply(key: "", value: "x", to: "x", cursor: 1) == nil)
        #expect(KeyboardAssist.apply(key: "x", value: "", to: "x", cursor: 1) == nil)
        // 越界光标被夹紧
        let clamped = KeyboardAssist.apply(key: "@js:", value: "@js:", to: "@js:", cursor: 999)
        #expect(clamped?.text == "@js:")
    }

    @Test("辅助键盘：内置默认按键与 JSON 解码宽容")
    func keyboardAssistDefaults() throws {
        #expect(KeyboardAssist.defaults.count == 10)
        #expect(KeyboardAssist.defaults.contains { $0.key == "<js>" && $0.value == "<js></js>" })
        #expect(KeyboardAssist.defaults.contains { $0.key == "@css:" })
        let decoded = try JSONDecoder().decode(KeyboardAssist.self, from: Data("{\"key\":\"##\"}".utf8))
        #expect(decoded.key == "##")
        #expect(decoded.type == 0)
        #expect(decoded.id == 0)
        let roundTrip = try JSONDecoder().decode(KeyboardAssist.self, from: JSONEncoder().encode(KeyboardAssist.defaults[1]))
        #expect(roundTrip == KeyboardAssist.defaults[1])
    }

    // MARK: - 底栏皮肤

    @Test("底栏图集皮肤：目录完整、默认回退")
    func bottomBarSkins() {
        #expect(BottomBarSkinCatalog.all.count == 5)
        #expect(BottomBarSkinCatalog.all.first?.id == BottomBarSkinCatalog.defaultID)
        #expect(Set(BottomBarSkinCatalog.all.map(\.id)).count == BottomBarSkinCatalog.all.count)
        #expect(BottomBarSkinCatalog.skin(id: "night").name == "星夜")
        #expect(BottomBarSkinCatalog.skin(id: "night").usesGlass == false)
        #expect(BottomBarSkinCatalog.skin(id: "不存在") == BottomBarSkinCatalog.all[0])
        for skin in BottomBarSkinCatalog.all {
            #expect(RGBA(hex: skin.topColor) != nil)
            #expect(RGBA(hex: skin.bottomColor) != nil)
            #expect(RGBA(hex: skin.accentColor) != nil)
        }
    }

    // MARK: - 多图标

    @Test("应用图标目录：主图标与 alternate 名称映射")
    func appIconCatalog() {
        #expect(AppIconCatalog.all.count == 3)
        #expect(AppIconCatalog.all[0].alternateName == nil)
        #expect(AppIconCatalog.option(alternateName: "").id == "primary")
        #expect(AppIconCatalog.option(alternateName: nil).id == "primary")
        #expect(AppIconCatalog.option(alternateName: "AppIconNight").id == "night")
        #expect(AppIconCatalog.option(alternateName: "AppIconJade").name == "青竹")
        #expect(AppIconCatalog.option(alternateName: "未知").id == "primary")
        #expect(AppIconCatalog.option(id: "jade").alternateName == "AppIconJade")
        let names = AppIconCatalog.all.compactMap(\.alternateName)
        #expect(Set(names).count == names.count)
    }

    // MARK: - ReadConfig / AppSettings 新字段

    @Test("ReadConfig 段评图标字段默认值、往返与旧数据兼容")
    func readConfigReviewFields() throws {
        let config = ReadConfig()
        #expect(config.reviewIconScale == 100)
        #expect(config.reviewIconSvg == "")
        #expect(config.reviewIconColor == "")

        var custom = config
        custom.reviewIconScale = 140
        custom.reviewIconSvg = "<svg viewBox=\"0 0 24 24\"><text>{{count}}</text></svg>"
        custom.reviewIconColor = "#8B2E2E"
        let decoded = try JSONDecoder().decode(ReadConfig.self, from: JSONEncoder().encode(custom))
        #expect(decoded == custom)
        #expect(decoded.reviewIconScale == 140)
        #expect(decoded.reviewIconSvg.contains("{{count}}"))
        #expect(decoded.reviewIconColor == "#8B2E2E")

        // 旧版 JSON（无新字段）回退默认值
        let legacy = try JSONDecoder().decode(ReadConfig.self, from: Data(#"{"textSize":22}"#.utf8))
        #expect(legacy.reviewIconScale == 100)
        #expect(legacy.reviewIconSvg == "")
        #expect(legacy.reviewIconColor == "")
    }

    @Test("AppSettings 生态字段默认值、往返与旧数据兼容")
    func appSettingsEcosystemFields() throws {
        let settings = AppSettings()
        #expect(settings.bottomBarSkin == BottomBarSkinCatalog.defaultID)
        #expect(settings.appIconName == "")
        #expect(settings.keyboardAssistEnabled == true)

        var custom = settings
        custom.bottomBarSkin = "bamboo"
        custom.appIconName = "AppIconNight"
        custom.keyboardAssistEnabled = false
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(custom))
        #expect(decoded == custom)
        #expect(decoded.bottomBarSkin == "bamboo")
        #expect(decoded.appIconName == "AppIconNight")
        #expect(decoded.keyboardAssistEnabled == false)

        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showExploreTab":false}"#.utf8))
        #expect(legacy.showExploreTab == false)
        #expect(legacy.bottomBarSkin == BottomBarSkinCatalog.defaultID)
        #expect(legacy.appIconName == "")
        #expect(legacy.keyboardAssistEnabled == true)
    }
}
