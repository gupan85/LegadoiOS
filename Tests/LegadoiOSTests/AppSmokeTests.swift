import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage

@Suite("App 资源与设置冒烟", .serialized)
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

    @Test("ReadConfig 默认显示系统状态栏并关闭页眉；仅旧默认时间/电量页眉会被关闭")
    func nativeStatusBarConfigDefaults() throws {
        let defaults = ReadConfig()
        #expect(defaults.showSystemStatusBar)
        #expect(defaults.headerMode == 2)
        #expect(defaults.footerMode == 0)

        var legacy = ReadConfig()
        legacy.headerMode = 0
        #expect(legacy.usesLegacySystemInfoHeader)
        let disabled = legacy.disableLegacySystemInfoHeader()
        #expect(disabled)
        #expect(legacy.headerMode == 2)
        let disabledAgain = legacy.disableLegacySystemInfoHeader()
        #expect(!disabledAgain)

        // 自定义模板 / 自定义旧枚举值均不迁移
        var customTemplate = ReadConfig()
        customTemplate.headerMode = 0
        customTemplate.tipHeaderLeftTemplate = "{书名}"
        let customTemplateChanged = customTemplate.disableLegacySystemInfoHeader()
        #expect(!customTemplateChanged)

        var customLegacy = ReadConfig()
        customLegacy.headerMode = 0
        customLegacy.tipHeaderLeft = ReadTip.bookName.rawValue
        let customLegacyChanged = customLegacy.disableLegacySystemInfoHeader()
        #expect(!customLegacyChanged)

        // 宽容解码：旧配置缺失新字段时默认显示系统状态栏、页眉关闭
        let decoded = try JSONDecoder().decode(ReadConfig.self, from: Data("{}".utf8))
        #expect(decoded.showSystemStatusBar)
        #expect(decoded.headerMode == 2)
    }

    @Test("旧阅读配置升级：默认时间/电量页眉一次性关闭，之后手动开启与自定义页眉均保留")
    @MainActor
    func legacySystemInfoHeaderMigration() throws {
        let defaults = UserDefaults.standard
        let configKey = "legado.reader.config.v1"
        let bottomKey = "legado.reader.config.bottomJustifyDefaultOff.v1"
        let headerKey = "legado.reader.config.systemStatusBarHeader.v1"
        let keys = [configKey, bottomKey, headerKey]
        let previous: [String: Any?] = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for (key, value) in previous {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }

        // 模拟旧版默认配置：headerMode=0、模板 nil、旧枚举 2/0/3，且没有 showSystemStatusBar 字段
        var legacy = ReadConfig()
        legacy.headerMode = 0
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        object.removeValue(forKey: "showSystemStatusBar")
        defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: configKey)
        defaults.set(true, forKey: bottomKey)
        defaults.removeObject(forKey: headerKey)

        let migrated = AppEnvironment()
        #expect(migrated.readerConfig.showSystemStatusBar)
        #expect(migrated.readerConfig.headerMode == 2)

        // 迁移只执行一次：之后用户手动开启默认页眉会保留
        migrated.updateReaderConfig { $0.headerMode = 0 }
        #expect(AppEnvironment().readerConfig.headerMode == 0)

        // 自定义页眉不迁移
        var custom = ReadConfig()
        custom.headerMode = 0
        custom.tipHeaderLeftTemplate = "{书名}"
        defaults.set(try JSONEncoder().encode(custom), forKey: configKey)
        defaults.removeObject(forKey: headerKey)
        let kept = AppEnvironment()
        #expect(kept.readerConfig.headerMode == 0)
        #expect(kept.readerConfig.tipHeaderLeftTemplate == "{书名}")
    }

    @Test("旧版本书独立配置的默认时间/电量页眉一次性关闭，自定义页眉保留")
    @MainActor
    func legacyBookIndependentHeaderMigration() async throws {
        let defaults = UserDefaults.standard
        let keys = [
            "legado.reader.config.v1",
            "legado.reader.config.bottomJustifyDefaultOff.v1",
            "legado.reader.config.systemStatusBarHeader.v1",
            "legado.reader.config.systemStatusBarHeader.books.v1"
        ]
        let previous: [String: Any?] = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for (key, value) in previous {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        defaults.removeObject(forKey: "legado.reader.config.systemStatusBarHeader.books.v1")

        let store = try LegadoStore.inMemory()
        var legacy = ReadConfig()
        legacy.headerMode = 0
        var custom = ReadConfig()
        custom.headerMode = 0
        custom.tipHeaderLeftTemplate = "{书名}"
        let books = [
            Book(
                bookUrl: "legacy", origin: "x", name: "旧默认页眉",
                readConfig: BookReadConfig(useIndependentConfig: true, independentReadConfig: legacy)
            ),
            Book(
                bookUrl: "custom", origin: "x", name: "自定义页眉",
                readConfig: BookReadConfig(useIndependentConfig: true, independentReadConfig: custom)
            )
        ]
        try await store.saveBooks(books)

        let app = AppEnvironment(store: store)
        await app.refreshBooks()

        let legacySaved = try #require(try await store.book(bookUrl: "legacy"))
        #expect(legacySaved.readConfig?.independentReadConfig?.headerMode == 2)
        #expect(legacySaved.readConfig?.independentReadConfig?.showSystemStatusBar == true)
        #expect(app.books.first { $0.bookUrl == "legacy" }?.readConfig?.independentReadConfig?.headerMode == 2)

        let customSaved = try #require(try await store.book(bookUrl: "custom"))
        #expect(customSaved.readConfig?.independentReadConfig?.headerMode == 0)
        #expect(customSaved.readConfig?.independentReadConfig?.tipHeaderLeftTemplate == "{书名}")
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
