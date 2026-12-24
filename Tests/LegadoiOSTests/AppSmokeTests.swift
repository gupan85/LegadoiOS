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
        #expect(defaults.preDownloadNum == 2)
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

    @Test("自动预下载下标对齐 Android preDownload 的前后范围")
    func preDownloadIndicesMatchAndroid() {
        #expect(AppEnvironment.autoPreDownloadIndices(current: 5, chapterCount: 20, preDownloadNum: 2) == [7, 3])
        #expect(AppEnvironment.autoPreDownloadIndices(current: 5, chapterCount: 20, preDownloadNum: 4) == [7, 8, 9, 3, 2, 1])
        #expect(AppEnvironment.autoPreDownloadIndices(current: 0, chapterCount: 5, preDownloadNum: 2) == [2])
        #expect(AppEnvironment.autoPreDownloadIndices(current: 19, chapterCount: 20, preDownloadNum: 5) == [17, 16, 15, 14])
        #expect(AppEnvironment.autoPreDownloadIndices(current: 5, chapterCount: 20, preDownloadNum: 1).isEmpty)
        #expect(AppEnvironment.autoPreDownloadIndices(current: 5, chapterCount: 20, preDownloadNum: 0).isEmpty)
        #expect(AppEnvironment.autoPreDownloadIndices(current: 20, chapterCount: 20, preDownloadNum: 2).isEmpty)
        #expect(AppEnvironment.autoPreDownloadIndices(current: 5, chapterCount: 6, preDownloadNum: 4) == [3, 2, 1])
    }

    @Test("阅读进度百分比在无进度/首章/末章/越界时的取值")
    func bookReadingProgressPercent() throws {
        func makeBook(totalChapterNum: Int, durChapterIndex: Int = 0, durChapterTime: Int64 = 0) -> Book {
            Book(bookUrl: "test://progress", name: "测试书", totalChapterNum: totalChapterNum,
                 durChapterIndex: durChapterIndex, durChapterTime: durChapterTime)
        }

        #expect(makeBook(totalChapterNum: 50).readingProgressPercent == nil)
        #expect(makeBook(totalChapterNum: 0, durChapterIndex: 1).readingProgressPercent == nil)
        #expect(makeBook(totalChapterNum: 50, durChapterTime: 1).readingProgressPercent == "2%")
        #expect(makeBook(totalChapterNum: 400, durChapterIndex: 7, durChapterTime: 1).readingProgressPercent == "2%")
        #expect(makeBook(totalChapterNum: 50, durChapterIndex: 49, durChapterTime: 1).readingProgressPercent == "100%")
        #expect(makeBook(totalChapterNum: 50, durChapterIndex: 999, durChapterTime: 1).readingProgressPercent == "100%")
        let fraction = try #require(makeBook(totalChapterNum: 50, durChapterIndex: 7, durChapterTime: 1).readingProgressFraction)
        #expect(abs(fraction - 0.16) < 1e-9)
    }
}
