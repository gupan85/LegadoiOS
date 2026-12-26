import Testing
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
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

    @Test("界面主题与外观模式双向联动，跟随系统与墨水屏不打断")
    @MainActor
    func themeAppearanceLinkage() {
        let key = "legado.app.settings.v1"
        let defaults = UserDefaults.standard
        let original = defaults.data(forKey: key)
        defer {
            if let original {
                defaults.set(original, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        let app = AppEnvironment()
        app.updateSettings { $0.appearanceMode = .light }
        app.selectTheme(named: "A屏黑")
        #expect(app.settings.selectedThemeName == "A屏黑")
        #expect(app.settings.appearanceMode == .dark)
        app.selectTheme(named: "典雅蓝")
        #expect(app.settings.appearanceMode == .light)
        app.updateSettings { $0.appearanceMode = .system }
        app.selectTheme(named: "黑白")
        #expect(app.settings.appearanceMode == .system)
        app.updateSettings { $0.appearanceMode = .eink }
        app.selectTheme(named: "勃艮第红")
        #expect(app.settings.appearanceMode == .eink)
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

private struct CoverFrameKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct GridCardFrameKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension AppSmokeTests {
    @MainActor
    @Test("BookCoverView 在瘦高/偏宽/方形原图下仍保持统一 3:4 外框与列宽")
    func flexibleCoverResistsNativeImageRatio() throws {
        let specs: [(String, CGSize)] = [
            ("tall", CGSize(width: 300, height: 428)),
            ("wide", CGSize(width: 600, height: 750)),
            ("square", CGSize(width: 500, height: 500))
        ]
        var paths: [String?] = []
        for (name, size) in specs {
            let data = try #require(UIGraphicsImageRenderer(size: size).image { ctx in
                UIColor.blue.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
            }.pngData())
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(name)-\(UUID().uuidString).png")
            try data.write(to: url)
            paths.append(url.path)
        }
        paths.append(nil) // 占位图也参与同行对齐

        final class Box { var frames: [Int: CGRect] = [:] }
        let box = Box()
        let grid = LazyVGrid(columns: BookGridMetrics.columns, spacing: 16) {
            ForEach(paths.indices, id: \.self) { i in
                BookCoverView(urlString: paths[i], cornerRadius: 10)
                    .background(GeometryReader { geo in
                        Color.clear.preference(key: CoverFrameKey.self, value: [i: geo.frame(in: .named("coverGrid"))])
                    })
            }
        }
        .padding(.horizontal, BookGridMetrics.spacing)
        .coordinateSpace(name: "coverGrid")
        .frame(width: 393)
        .legadoTheme(.light)
        .onPreferenceChange(CoverFrameKey.self) { box.frames = $0 }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 800))
        let host = UIHostingController(rootView: grid)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))

        let expectedW: CGFloat = (393 - 32 - 32) / 3
        let expectedH = expectedW * 4 / 3
        let topY = try #require(box.frames[0]).minY
        for i in 0..<4 {
            let r = try #require(box.frames[i])
            #expect(abs(r.width - expectedW) < 0.5, "封面 \(i) 宽 \(r.width) 应等于列宽 \(expectedW)")
            #expect(abs(r.height - expectedH) < 0.5, "封面 \(i) 高 \(r.height) 应为 \(expectedH)（3:4）")
            if i < 3 {
                #expect(abs(r.minY - topY) < 0.5, "封面 \(i) 顶边应与第一行对齐")
            } else {
                #expect(r.minY > topY + expectedH - 1, "第 4 张封面应换到第二行")
            }
        }
        #expect(abs(try #require(box.frames[0]).minX - 16) < 0.5)

        // 固定尺寸分支同样不应被宽图撑大
        final class FixedBox { var rect: CGRect = .zero }
        let fbox = FixedBox()
        let fixed = BookCoverView(urlString: paths[1], width: 48, height: 64)
            .background(GeometryReader { geo in
                Color.clear.preference(key: CoverFrameKey.self, value: [-1: geo.frame(in: .global)])
            })
            .onPreferenceChange(CoverFrameKey.self) { fbox.rect = $0[-1] ?? .zero }
        let fhost = UIHostingController(rootView: fixed)
        window.rootViewController = fhost
        fhost.view.frame = CGRect(x: 0, y: 0, width: 393, height: 800)
        fhost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        let fboxSize = fbox.rect.size
        #expect(abs(fboxSize.width - 48) < 0.1 && abs(fboxSize.height - 64) < 0.1, "固定 48x64 封面被撑成 \(fboxSize)")
    }

    @MainActor
    @Test("共享网格与卡片外壳：3:4 常量、竖屏三列等距与双端卡片渲染")
    func sharedBookGridAndCardLayout() throws {
        #expect(abs(BookCoverView.aspectRatio - 0.75) < 1e-9)
        #expect(BookCoverView.listSize == CGSize(width: 48, height: 64))
        // 文件选择器依赖非动态 UTI 才能稳定只放行支持的电子书后缀（防止 UTImportedTypeDeclarations 丢失导致灰掉）。
        for ext in ["mobi", "prc", "azw3", "azw", "umd"] {
            let type = UTType(filenameExtension: ext)
            #expect(type != nil && type?.isDynamic == false, "\(ext) 未映射到已声明的非动态 UTI：\(String(describing: type))")
        }

        final class Box { var frames: [Int: CGRect] = [:] }
        let box = Box()
        let grid = BookGridView {
            ForEach(0..<4, id: \.self) { i in
                BookGridCard(urlString: nil, isSelecting: i == 0, isSelected: i == 0) {
                    Text("测试书名 \(i)")
                        .font(.footnote.weight(.medium))
                        .lineLimit(2)
                    Text("作者 \(i)")
                        .font(.caption2)
                }
                .background(GeometryReader { geo in
                    Color.clear.preference(key: GridCardFrameKey.self, value: [i: geo.frame(in: .named("gridRoot"))])
                })
            }
        }
        .padding(.horizontal, BookGridMetrics.spacing)
        .coordinateSpace(name: "gridRoot")
        .frame(width: 393, alignment: .topLeading)
        .legadoTheme(.light)
        .onPreferenceChange(GridCardFrameKey.self) { box.frames = $0 }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 1000))
        let host = UIHostingController(rootView: grid)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.backgroundColor = .systemBackground
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))

        let y0 = try #require(box.frames[0]?.minY)
        let row0 = [0, 1, 2, 3].compactMap { box.frames[$0] }.filter { abs($0.minY - y0) < 1 }.sorted { $0.minX < $1.minX }
        #expect(row0.count == 3, "393pt 竖屏应为 3 列：\(row0.map { $0.minX })")
        #expect(abs(row0[0].minX - 16) < 1.0)
        #expect(abs((row0[1].minX - row0[0].maxX) - 16) < 1.0)
        #expect(abs((row0[2].minX - row0[1].maxX) - 16) < 1.0)
        #expect(abs((393 - row0[2].maxX) - 16) < 1.0)
        if let row2 = box.frames[3] {
            #expect(row2.minY > row0[0].minY + 20, "第 4 项应换到第二行")
        }

        // 渲染三类卡片样张（书架带进度 / 发现在架 / 发现批量选中+在架）导出 PNG 供视觉核对。
        let sample = HStack(alignment: .top, spacing: 16) {
            BookGridCard(urlString: nil) {
                Text("书架书名的长度测试").font(.footnote.weight(.medium)).lineLimit(2)
                HStack {
                    Text("TXT · 作者").font(.caption2)
                    Spacer(minLength: 0)
                    Text("已读 42%").font(.caption2).fixedSize(horizontal: true, vertical: false)
                }
            }
            BookGridCard(
                urlString: nil,
                badge: {
                    Text("在架").font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.blue.opacity(0.92), in: .capsule).padding(5)
                },
                footer: {
                    Text("发现页书名示例").font(.footnote.weight(.medium)).lineLimit(2)
                    Text("发现页作者").font(.caption2)
                }
            )
            BookGridCard(
                urlString: nil, isSelecting: true, isSelected: true,
                badge: {
                    Text("在架").font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.blue.opacity(0.92), in: .capsule).padding(5)
                },
                footer: {
                    Text("批量选中书名").font(.footnote.weight(.medium)).lineLimit(2)
                    Text("作者名").font(.caption2)
                }
            )
        }
        .padding(16)
        .frame(width: 393)
        .background(Color(red: 0.96, green: 0.96, blue: 0.96))
        .legadoTheme(.light)

        let renderer = ImageRenderer(content: sample)
        renderer.scale = 3
        let image = try #require(renderer.uiImage)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("book-grid-card-sample.png")
        try #require(image.pngData()).write(to: out)
        print("SAMPLE_PNG=\(out.path)")
    }

    @Test("默认封面选款：同一本书稳定同款，8 款模板均可达")
    func defaultCoverStyleSelectionIsStable() {
        // 锁定 FNV-1a 的选款结果，防止误换 Swift Hasher（进程间随机化）导致封面每次启动变样。
        #expect(DefaultCoverStyle.styleIndex(forSeed: "山河故人|陈平") == 0)
        #expect(DefaultCoverStyle.styleIndex(forSeed: "深海来信|林晚") == 5)
        #expect(DefaultCoverStyle.styleIndex(forSeed: "测试样书|测试作者") == 1)

        let reached = Set((0..<400).map { DefaultCoverStyle.styleIndex(forSeed: "书名\($0)|作者") })
        #expect(reached.count == DefaultCoverStyle.all.count)
    }
}
