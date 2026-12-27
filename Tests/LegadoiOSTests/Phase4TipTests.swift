import Testing
import Foundation
import UIKit
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoReader

@MainActor
private final class NetworkKindBox {
    var kind: ReaderNetworkKind

    init(_ kind: ReaderNetworkKind) {
        self.kind = kind
    }
}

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

        // 默认 6 槽位来自旧版枚举（页眉：时间 / 无 / 电量图标；页脚：章节 / 书名 / 页码进度）
        var slots = ReaderInfoTemplate.slots(for: model.config)
        #expect(slots.header == ["{时间}", "", "{电量图标}"])
        #expect(slots.footer == ["{章节}", "{书名}", "{页码}/{总页数}  {阅读进度}"])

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

    @Test("横屏双页开关：默认开启；竖屏始终单页，仅横屏由开关决定")
    func doublePageRuleAndDefaultConfig() throws {
        let defaults = ReadConfig()
        #expect(defaults.landscapeDoublePage)
        // 旧配置缺失该字段时沿用新默认（开启）
        let legacy = try JSONEncoder().encode(["name": "旧配置"])
        let decoded = try JSONDecoder().decode(ReadConfig.self, from: legacy)
        #expect(decoded.landscapeDoublePage)

        let portraitSizes = [
            CGSize(width: 440, height: 956),
            CGSize(width: 466, height: 678),
            CGSize(width: 669, height: 951),
            CGSize(width: 820, height: 1180)
        ]
        let landscapeSizes = [
            CGSize(width: 956, height: 440),
            CGSize(width: 951, height: 669),
            CGSize(width: 1180, height: 820)
        ]
        for size in portraitSizes {
            #expect(!ReaderViewModel.shouldUseDoublePage(size: size, landscapeDoublePage: true))
            #expect(!ReaderViewModel.shouldUseDoublePage(size: size, landscapeDoublePage: false))
        }
        for size in landscapeSizes {
            #expect(ReaderViewModel.shouldUseDoublePage(size: size, landscapeDoublePage: true))
            #expect(!ReaderViewModel.shouldUseDoublePage(size: size, landscapeDoublePage: false))
        }
    }

    @Test("横屏双页开关切换：立即重算双页状态并触发重排")
    func toggleLandscapeDoublePageUpdatesModel() async throws {
        let (app, _) = try await makeEnvironment()
        let snapshot = app.readerConfig
        defer { app.updateReaderConfig { $0 = snapshot } }
        app.updateReaderConfig { $0.landscapeDoublePage = true }
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        model.updateViewport(size: CGSize(width: 951, height: 669), insets: .zero)
        #expect(model.isDoublePage)
        model.updateViewport(size: CGSize(width: 669, height: 951), insets: .zero)
        #expect(!model.isDoublePage)
        model.updateViewport(size: CGSize(width: 951, height: 669), insets: .zero)
        #expect(model.isDoublePage)

        model.updateConfig { $0.landscapeDoublePage = false }
        #expect(!model.isDoublePage)
        model.updateConfig { $0.landscapeDoublePage = true }
        #expect(model.isDoublePage)
    }

    @Test("Duo 呈现策略：内屏/外屏均沉浸隐藏系统状态栏；外屏页眉对齐摄像头圆心，内屏上下边距一致且无需页眉避让")
    func duoPresentationPolicy() {
        let outer = ReaderPresentationPolicy(
            isHingedDevice: true, isOuterDisplay: true,
            safeInsets: UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 84)
        )
        #expect(outer.isImmersive)
        #expect(outer.pageInsets == ReaderInsets(top: 0, bottom: 34, left: 0, right: 0))
        #expect(outer.headerGuard == ReaderHeaderGuard(minHeight: 70, leading: 0, trailing: 84, textCenterY: 45))

        // 内屏：顶部大安全区不再沿用，上下统一取底部安全区；无摄像头页眉带避让。
        let inner = ReaderPresentationPolicy(
            isHingedDevice: true, isOuterDisplay: false,
            safeInsets: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        )
        #expect(inner.isImmersive)
        #expect(inner.pageInsets == ReaderInsets(top: 34, bottom: 34, left: 0, right: 0))
        #expect(inner.headerGuard == nil)

        let slab = ReaderPresentationPolicy(
            isHingedDevice: false, isOuterDisplay: false,
            safeInsets: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        )
        #expect(!slab.isImmersive)
        #expect(slab.pageInsets == ReaderInsets(top: 62, bottom: 34, left: 0, right: 0))
        #expect(slab.headerGuard == nil)
    }

    @Test("页眉带避让与跨页单份几何：双页页眉页脚横跨整跨，外屏页眉带 70pt 且文字中心在摄像头圆心")
    func headerGuardAndSpreadGeometry() {
        let config = ReadConfig()
        let pageSize = CGSize(width: 951, height: 669)
        let doublePlan = ReaderLayoutPlan.resolve(config: config, pageSize: pageSize, insets: .zero, doublePage: true, scheme: .light)
        let g = doublePlan.geometry
        #expect(g.headerRect().width == g.totalContentWidth)
        #expect(g.footerRect().width == g.totalContentWidth)
        #expect(g.headerRect().minX == g.insets.left + g.paddingLeft)

        // 外屏：关闭用户页眉（headerMode == 2）时由 headerGuard 撑出 70pt 页眉带，文字中心 y = 45。
        var outerConfig = ReadConfig()
        outerConfig.headerMode = 2
        let outerPlan = ReaderLayoutPlan.resolve(
            config: outerConfig,
            pageSize: CGSize(width: 466, height: 678),
            insets: ReaderInsets(top: 0, bottom: 34, left: 0, right: 0),
            headerGuard: ReaderHeaderGuard(minHeight: 70, leading: 0, trailing: 84, textCenterY: 45),
            scheme: .light,
            alignsHeaderFooterToBody: true
        )
        let og = outerPlan.geometry
        #expect(og.headerHeight == 70)
        #expect(og.headerVisible)
        #expect(og.contentOriginY == 76) // paddingTop 6 + 页眉 70
        #expect(og.headerRect().minX == 20)
        let expectedHeaderMaxX: CGFloat = 466 - 20 - 84
        #expect(og.headerRect().maxX == expectedHeaderMaxX) // 右侧避让摄像头/系统栏安全区
        #expect(og.headerTextRect().midY == 45)
        // 外屏页眉页脚不叠加隐藏的 16pt 水平内边距：章节左缘与正文左缘对齐 20pt，时间/电量右缘贴近摄像头安全区（362pt）。
        #expect(og.headerPaddingLeft == 0 && og.headerPaddingRight == 0)
        #expect(og.footerPaddingLeft == 0 && og.footerPaddingRight == 0)
        #expect(og.headerTextRect().minX == 20)
        #expect(og.headerTextRect().maxX == expectedHeaderMaxX)
        #expect(og.footerRect().minX == 20)
        #expect(og.footerRect().maxX == 446)
    }

    @Test("双页页眉页脚取信息规则：单页空白页跳过；双页任一页为空仍用另一页信息绘制")
    func spreadChromeInfoHandlesBlankPages() {
        func info(page: Int, blank: Bool) -> ReaderRenderInfo {
            ReaderRenderInfo(
                bookName: "书", chapterTitle: "章", chapterIndex: 0, chapterCount: 1,
                pageIndex: page, totalPages: 2, chapterProgress: 0, bookProgress: 0,
                timeText: "12:00", batteryPercent: 80, headerTemplates: [], footerTemplates: [], isBlank: blank
            )
        }
        let left = info(page: 0, blank: false)
        let right = info(page: 1, blank: false)
        let blank = info(page: 1, blank: true)

        #expect(ReaderPageRenderer.spreadChromeInfo(infos: [left], doublePage: false)?.pageIndex == 0)
        #expect(ReaderPageRenderer.spreadChromeInfo(infos: [blank], doublePage: false) == nil)
        #expect(ReaderPageRenderer.spreadChromeInfo(infos: [left, right], doublePage: true)?.pageIndex == 0)
        #expect(ReaderPageRenderer.spreadChromeInfo(infos: [left, blank], doublePage: true)?.pageIndex == 0)
        #expect(ReaderPageRenderer.spreadChromeInfo(infos: [blank, right], doublePage: true)?.pageIndex == 1)
    }

    @Test("Duo 视口更新：外屏/内屏均进入沉浸阅读并默认显示页眉页脚；切回直板恢复普通安全区")
    func duoViewportUpdatesModel() async throws {
        let (app, _) = try await makeEnvironment()
        let snapshot = app.readerConfig
        defer { app.updateReaderConfig { $0 = snapshot } }
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        model.updateViewport(
            size: CGSize(width: 466, height: 678),
            insets: UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 84),
            isHingedDevice: true,
            isOuterDisplay: true
        )
        #expect(model.isImmersiveReading)
        #expect(model.plan.geometry.headerHeight == 70)
        #expect(model.plan.geometry.headerGuard?.textCenterY == 45)
        #expect(model.plan.geometry.headerRect().maxX == 362)

        model.updateViewport(
            size: CGSize(width: 669, height: 951),
            insets: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0),
            isHingedDevice: true,
            isOuterDisplay: false
        )
        #expect(model.isImmersiveReading)
        #expect(model.plan.geometry.headerGuard == nil)
        // 内屏：页眉带与页脚带等高（默认 31pt），上下页边距均为 34 + 6 + 31 = 71pt，保持对称。
        #expect(model.plan.geometry.headerHeight == 31)
        #expect(model.plan.geometry.footerHeight == 31)
        #expect(model.plan.geometry.contentOriginY == 71)
        #expect(model.plan.geometry.pageSize.height - model.plan.geometry.contentRect().maxY == 71)

        // 内屏关闭页脚后仍保留自绘系统页眉带，且上下正文边距保持对称。
        model.updateConfig { $0.footerMode = 1 }
        #expect(model.plan.geometry.headerHeight == 18)
        #expect(model.plan.geometry.footerHeight == 18)
        #expect(model.plan.geometry.contentOriginY == 58)
        #expect(model.plan.geometry.pageSize.height - model.plan.geometry.contentRect().maxY == 58)
        model.updateConfig { $0.footerMode = 0 }

        model.updateViewport(
            size: CGSize(width: 440, height: 956),
            insets: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
            isHingedDevice: false,
            isOuterDisplay: false
        )
        #expect(!model.isImmersiveReading)
        #expect(model.plan.geometry.headerGuard == nil)
    }

    @Test("页眉网络图标渲染：Wi-Fi / 5G / 无网络三态均可绘制且像素不同")
    func headerNetworkIconRenders() {
        var config = ReadConfig()
        config.headerMode = 0
        config.footerMode = 1
        let plan = ReaderLayoutPlan.resolve(config: config, pageSize: CGSize(width: 466, height: 678), scheme: .light)
        let page = TextPage(
            index: 0, text: "正文", title: "", chapterIndex: 0,
            height: 0, leftLineSize: 0, lines: [], doublePage: false, isChapterEnd: false
        )
        let templates = ["", "", "{时间}  {网络图标}  {电量图标}"]
        func render(_ kind: ReaderNetworkKind, headerTemplates: [String] = templates) -> Data? {
            let info = ReaderRenderInfo(
                bookName: "书", chapterTitle: "章", chapterIndex: 0, chapterCount: 1,
                pageIndex: 0, totalPages: 1, chapterProgress: 0, bookProgress: 0,
                timeText: "12:00", batteryPercent: 80, headerTemplates: headerTemplates, footerTemplates: [],
                isBlank: false, networkKind: kind
            )
            return ReaderPageRenderer.renderChrome(pages: [page], infos: [info], plan: plan, scale: 2)?.pngData()
        }
        let wifi = render(.wifi)
        let cellular = render(.cellular)
        let none = render(.none)
        #expect(wifi != nil && cellular != nil && none != nil)
        #expect(wifi != cellular)
        #expect(wifi != none)
        #expect(cellular != none)
        // 无网络时跳过图标并吞掉其后的分隔空白：与直接省略图标的模板渲染结果完全一致。
        let omitted = render(.none, headerTemplates: ["", "", "{时间}  {电量图标}"])
        #expect(none != nil && none == omitted)
    }

    @Test("页眉网络图标：翻页落定后去抖刷新，快速连续翻页只更新一次，类型未变不重绘")
    func networkKindRefreshesAfterPageTurnWithDebounce() async throws {
        let (app, _) = try await makeEnvironment()
        let snapshot = app.readerConfig
        defer { app.updateReaderConfig { $0 = snapshot } }
        let book = try await sampleBook(in: app)
        let state = NetworkKindBox(.wifi)
        let model = ReaderViewModel(app: app, book: book, networkKindProvider: { state.kind })
        await model.start()
        #expect(model.state == .ready)
        #expect(model.currentNetworkKind == .wifi)
        let initialImageVersion = model.imageVersion

        // 快速连续翻页：去抖窗口内多次触发只保留最后一次，最终更新为 5G。
        state.kind = .cellular
        model.prewarmImages(scheme: .light)
        try await Task.sleep(for: .milliseconds(60))
        model.prewarmImages(scheme: .light)
        try await Task.sleep(for: .milliseconds(60))
        model.prewarmImages(scheme: .light)
        try await Task.sleep(for: .milliseconds(80))
        #expect(model.currentNetworkKind == .wifi) // 仍在去抖窗口内
        try await waitUntil { model.currentNetworkKind == .cellular }
        #expect(model.imageVersion == initialImageVersion + 1)

        // 网络类型未变化：翻页落定后短路，不触发重绘。
        let versionAfterChange = model.imageVersion
        model.prewarmImages(scheme: .light)
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.currentNetworkKind == .cellular)
        #expect(model.imageVersion == versionAfterChange)

        // 退出阅读器后取消待执行的网络刷新，不再回写类型或触发重绘。
        state.kind = .wifi
        model.prewarmImages(scheme: .light)
        model.suspendForDismiss()
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.currentNetworkKind == .cellular)
        #expect(model.imageVersion == versionAfterChange)
    }
}
