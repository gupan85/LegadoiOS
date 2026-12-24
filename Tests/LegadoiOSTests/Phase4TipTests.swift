import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoReader

@Suite("Phase 4 页眉页脚模板与边距联动", .serialized)
@MainActor
struct Phase4TipTests {

    private func makeEnvironment() async throws -> (app: AppEnvironment, path: String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-phase4tip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("test.db").path
        let store = try LegadoStore(path: path)
        let app = AppEnvironment(store: store)
        await app.refreshBooks()
        return (app, path)
    }

    private func sampleBook(in app: AppEnvironment) async throws -> Book {
        try await app.importLocalBook(data: Data(LocalBookImporter.uiTestSampleText().utf8), fileName: "测试样书.txt")
    }

    private func waitUntil(timeout: TimeInterval = 8, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                Issue.record("等待条件超时")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("6 槽位模板、上下边距联动、渲染与配置持久化")
    func tipTemplatesGeometryLinkageAndRender() async throws {
        let (app, _) = try await makeEnvironment()
        let snapshot = app.readerConfig
        defer { app.updateReaderConfig { $0 = snapshot } }
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        let base = model.plan.geometry
        let insets = base.insets
        // 默认显示系统状态栏、关闭页眉（旧版默认时间/电量模板仍保留在模板系统中）
        #expect(model.config.showSystemStatusBar)
        #expect(model.config.headerMode == 2)
        #expect(base.headerHeight == 0)
        // 状态栏图标深浅跟随纸面：亮色/墨水屏深色图标，夜间浅色图标
        #expect(model.prefersDarkStatusIcons(for: .light))
        #expect(!model.prefersDarkStatusIcons(for: .dark))
        #expect(model.prefersDarkStatusIcons(for: .eink))

        // 默认 6 槽位来自旧版枚举（页眉：时间 / 无 / 电量图标；页脚：章节 / 无 / 页码进度）
        var slots = ReaderInfoTemplate.slots(for: model.config)
        #expect(slots.header == ["{时间}", "", "{电量图标}"])
        #expect(slots.footer == ["{章节}", "", "{页码}/{总页数}  {阅读进度}"])

        // 开启页眉并修改槽位模板 + 内边距 + 字号 + 取消上下边距联动 + 正文上下边距
        model.updateConfig { config in
            config.headerMode = 0
            config.tipHeaderLeftTemplate = "{书名} · {章节序号}/{章节总数}"
            config.tipHeaderMiddleTemplate = ""
            config.tipHeaderRightTemplate = "{电量图标数值}"
            config.tipFooterLeftTemplate = "{章节}"
            config.tipFooterMiddleTemplate = "{页码}/{总页数}"
            config.tipFooterRightTemplate = "{阅读进度} {电量}"
            config.tipTextSize = 14
            config.headerPaddingTop = 8
            config.headerPaddingBottom = 2
            config.footerPaddingTop = 4
            config.footerPaddingBottom = 10
            config.paddingTopBottomLinked = false
            config.paddingTop = 10
            config.paddingBottom = 4
        }
        slots = ReaderInfoTemplate.slots(for: model.config)
        #expect(slots.header == ["{书名} · {章节序号}/{章节总数}", "", "{电量图标数值}"])
        #expect(slots.footer == ["{章节}", "{页码}/{总页数}", "{阅读进度} {电量}"])
        #expect(model.config.paddingTopBottomLinked == false)

        let changed = model.plan.geometry
        // 字号 14 → 行高 ceil(14*1.45)=21；页眉 8+2+21=31；页脚 4+10+21+1=36
        #expect(changed.headerHeight == CGFloat(31))
        #expect(changed.footerHeight == CGFloat(36))
        #expect(changed.contentOriginY == insets.top + CGFloat(10) + changed.headerHeight)
        let expectedHeight = base.contentHeight
            - (changed.headerHeight - base.headerHeight)
            - (changed.footerHeight - base.footerHeight)
            - (changed.paddingTop - base.paddingTop)
            - (changed.paddingBottom - base.paddingBottom)
        #expect(changed.contentHeight == expectedHeight)
        // 正文夹在页眉与页脚之间，不与二者重叠
        #expect(changed.contentRect().minY == changed.headerRect().maxY + changed.paddingTop)
        #expect(changed.contentRect().maxY == changed.footerRect().minY)

        // 等待重排完成并能渲染含内联电量图标的页眉页脚
        try await waitUntil { model.state == .ready && !model.isPaginating && !model.pages.isEmpty }
        #expect(model.image(forUnit: 0, scheme: .light) != nil)

        // 配置持久化：新实例可读回模板与联动开关
        let reopened = AppEnvironment()
        #expect(reopened.readerConfig.showSystemStatusBar)
        #expect(reopened.readerConfig.headerMode == 0)
        #expect(reopened.readerConfig.tipHeaderLeftTemplate == "{书名} · {章节序号}/{章节总数}")
        #expect(reopened.readerConfig.tipHeaderRightTemplate == "{电量图标数值}")
        #expect(reopened.readerConfig.tipFooterMiddleTemplate == "{页码}/{总页数}")
        #expect(reopened.readerConfig.paddingTopBottomLinked == false)
        #expect(reopened.readerConfig.tipTextSize == 14)
        #expect(reopened.readerConfig.headerPaddingTop == 8)
        #expect(reopened.readerConfig.footerPaddingBottom == 10)

        // 隐藏页眉/页脚：正文区域回收对应高度
        let beforeHide = model.plan.geometry
        model.updateConfig { config in
            config.headerMode = 2
            config.footerMode = 1
        }
        let hidden = model.plan.geometry
        #expect(hidden.headerHeight == CGFloat(0))
        #expect(hidden.footerHeight == CGFloat(0))
        #expect(hidden.contentOriginY == insets.top + hidden.paddingTop)
        #expect(hidden.contentHeight == beforeHide.contentHeight + beforeHide.headerHeight + beforeHide.footerHeight)
        try await waitUntil { model.state == .ready && !model.isPaginating && !model.pages.isEmpty }
        #expect(model.image(forUnit: 0, scheme: .light) != nil)

        // 空模板槽位不绘制但其余槽位仍正常（时间中间槽为空、右侧数值图标保留）
        model.updateConfig { config in
            config.headerMode = 0
            config.footerMode = 0
            config.tipHeaderLeftTemplate = ""
            config.tipHeaderMiddleTemplate = ""
            config.tipHeaderRightTemplate = ""
            config.tipFooterLeftTemplate = ""
            config.tipFooterMiddleTemplate = ""
            config.tipFooterRightTemplate = ""
        }
        try await waitUntil { model.state == .ready && !model.isPaginating && !model.pages.isEmpty }
        #expect(ReaderInfoTemplate.slots(for: model.config).header == ["", "", ""])
        #expect(ReaderInfoTemplate.slots(for: model.config).footer == ["", "", ""])
        #expect(model.image(forUnit: 0, scheme: .light) != nil)
    }

    @Test("预设主题：应用、模式切换、选中态与持久化")
    func themePresetsApplyAndPersist() async throws {
        let (app, _) = try await makeEnvironment()
        let configSnapshot = app.readerConfig
        let modeSnapshot = app.settings.appearanceMode
        defer {
            app.updateReaderConfig { $0 = configSnapshot }
            app.updateSettings { $0.appearanceMode = modeSnapshot }
        }
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        #expect(ReaderThemePreset.matching(config: model.config, scheme: .light) == .standard)

        // 浅色预设：写入白天配色并切到白天模式
        model.applyThemePreset(.eyeCare, currentScheme: .light)
        #expect(model.appearanceMode == .light)
        #expect(model.config.bgStr == "#E3ECE0")
        #expect(model.config.textColor == "#2F3A2E")
        #expect(model.colorScheme(systemIsDark: true) == .light)
        #expect(ReaderThemePreset.matching(config: model.config, scheme: .light) == .eyeCare)
        try await waitUntil { model.state == .ready && !model.isPaginating && !model.pages.isEmpty }

        // 已选中预设重复点击不触发重排
        let revision = model.pagesRevision
        model.applyThemePreset(.eyeCare, currentScheme: .light)
        #expect(model.pagesRevision == revision)

        // 深色预设：写入夜间配色并切到夜间模式，白天配色保留
        model.applyThemePreset(.inkBlue, currentScheme: .light)
        #expect(model.appearanceMode == .dark)
        #expect(model.colorScheme(systemIsDark: false) == .dark)
        #expect(model.config.bgStr == "#E3ECE0")
        #expect(model.config.bgStrNight == "#1E2836")
        #expect(model.config.tipColorNight == "#8C97A4")
        #expect(model.config.tipDividerColorNight == "#3A4654")
        #expect(ReaderThemePreset.matching(config: model.config, scheme: .dark) == .inkBlue)
        #expect(ReaderThemePreset.matching(config: model.config, scheme: .light) == .eyeCare)

        // 持久化：新环境读回配色与外观模式
        let reopened = AppEnvironment()
        #expect(reopened.readerConfig.bgStr == "#E3ECE0")
        #expect(reopened.readerConfig.bgStrNight == "#1E2836")
        #expect(reopened.readerConfig.tipDividerColorNight == "#3A4654")
        #expect(reopened.settings.appearanceMode == .dark)

        // 墨水屏下点选浅色预设：退出墨水屏并切回白天
        model.setAppearanceMode(.eink)
        #expect(model.colorScheme(systemIsDark: true) == .eink)
        model.applyThemePreset(.paper, currentScheme: .eink)
        #expect(model.appearanceMode == .light)
        #expect(model.config.bgStr == "#F5ECD9")
        #expect(model.colorScheme(systemIsDark: true) == .light)
    }
}
