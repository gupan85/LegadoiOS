import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore

@Suite("App 资源与设置冒烟")
struct AppSmokeTests {
    @Test("内置 defaultData 随 App 打包且可解码")
    func bundledDefaultData() throws {
        let url = try #require(Bundle.main.url(forResource: "bookSources", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let sources = try JSONDecoder().decode([BookSource].self, from: data)
        #expect(!sources.isEmpty)

        let themeURL = try #require(Bundle.main.url(forResource: "themeConfig", withExtension: "json"))
        let themes = try JSONDecoder().decode([ThemeConfig].self, from: Data(contentsOf: themeURL))
        #expect(themes.count == 4)
    }

    @Test("AppSettings 默认值与编解码")
    func settingsRoundTrip() throws {
        let defaults = AppSettings()
        #expect(defaults.appearanceMode == .system)
        #expect(defaults.selectedThemeName == "默认")
        #expect(defaults.searchThreadCount == 6)
        let data = try JSONEncoder().encode(defaults)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(decoded == defaults)
    }

    @Test("App 主入口类型可用")
    func appEntryExists() {
        #expect(String(describing: LegadoiOSApp.self) == "LegadoiOSApp")
    }

    @Test("旧阅读配置升级时一次性关闭旧默认的底部对齐，之后仍可手动开启")
    @MainActor
    func bottomJustifyMigration() throws {
        let defaults = UserDefaults.standard
        let configKey = "legado.reader.config.v1"
        let migrationKey = "legado.reader.config.bottomJustifyDefaultOff.v1"
        let previousConfig = defaults.data(forKey: configKey)
        let previousMigration = defaults.object(forKey: migrationKey)
        defer {
            if let previousConfig { defaults.set(previousConfig, forKey: configKey) }
            else { defaults.removeObject(forKey: configKey) }
            if let previousMigration { defaults.set(previousMigration, forKey: migrationKey) }
            else { defaults.removeObject(forKey: migrationKey) }
        }

        var legacy = ReadConfig()
        legacy.textBottomJustify = true
        defaults.set(try JSONEncoder().encode(legacy), forKey: configKey)
        defaults.removeObject(forKey: migrationKey)

        let migrated = AppEnvironment()
        #expect(migrated.readerConfig.textBottomJustify == false)

        migrated.updateReaderConfig { $0.textBottomJustify = true }
        #expect(AppEnvironment().readerConfig.textBottomJustify == true)
    }

    @Test("系统控件本地化为简体中文（输入框长按粘贴菜单跟随系统）")
    func simplifiedChineseLocalization() throws {
        let localizations = try #require(Bundle.main.infoDictionary?["CFBundleLocalizations"] as? [String])
        #expect(localizations.contains("zh-Hans"))
        #expect(Bundle.main.developmentLocalization == "zh-Hans")
        #expect(Bundle.main.preferredLocalizations.contains("zh-Hans"))
    }
}
