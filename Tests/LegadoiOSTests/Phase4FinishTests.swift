import Testing
import Foundation
import UIKit
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoReader

@Suite("Phase 4 收尾：排版交互/段落模式/独立配置/目录与拆分", .serialized)
@MainActor
struct Phase4FinishTests {

    private func makeEnvironment() async throws -> (app: AppEnvironment, path: String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-phase4finish-\(UUID().uuidString)", isDirectory: true)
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

    @Test("排版/交互配置：标点挤压、悬挂、禁用点击、音量键与自动翻页")
    func typographyAndInteraction() async throws {
        let (app, _) = try await makeEnvironment()
        let snapshot = app.readerConfig
        defer { app.updateReaderConfig { $0 = snapshot } }
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        try await waitUntil { !model.isPaginating && model.pages.count > 1 }

        model.updateConfig { config in
            config.punctuationCompress = "all"
            config.hangingPunctuation = true
            config.disableTapTurn = true
            config.volumeKeyPage = true
            config.autoPageInterval = 1
        }
        #expect(model.config.punctuationCompress == "all")
        #expect(model.config.hangingPunctuation)
        #expect(model.plan.style.punctuationCompress == .all)
        #expect(model.plan.style.hangingPunctuation)
        try await waitUntil { !model.isPaginating && model.state == .ready && !model.pages.isEmpty }
        #expect(model.image(forUnit: 0, scheme: .light) != nil)

        // 禁用点击翻页：右侧点击不翻页；关闭后右侧点击翻到下一页
        model.jumpToPage(0)
        let before = model.pages.count
        model.updateConfig { $0.punctuationCompress = "all" }
        try await waitUntil { !model.isPaginating && model.state == .ready }
        model.jumpToPage(0)
        let size = CGSize(width: 393, height: 852)
        model.handleTap(at: CGPoint(x: 360, y: 400), in: size)
        #expect(model.pageIndex == 0)

        model.updateConfig { config in
            config.disableTapTurn = false
            config.volumeKeyPage = true
        }
        try await waitUntil { !model.isPaginating && model.state == .ready }
        model.jumpToPage(0)
        #expect(model.pages.count == before)
        model.handleTap(at: CGPoint(x: 360, y: 400), in: size)
        #expect(model.pageIndex == 1)

        // 音量键：音量下=下一页，音量上=上一页；关闭开关后不生效
        model.jumpToPage(0)
        model.handleVolumeKey(up: false)
        #expect(model.pageIndex == 1)
        model.handleVolumeKey(up: true)
        #expect(model.pageIndex == 0)
        model.updateConfig { $0.volumeKeyPage = false }
        model.jumpToPage(0)
        model.handleVolumeKey(up: false)
        #expect(model.pageIndex == 0)

        // 自动翻页（1 秒间隔）自动前进并可在停止后保持停止
        model.updateConfig { $0.autoPageInterval = 1 }
        try await waitUntil { !model.isPaginating && model.state == .ready }
        model.jumpToPage(0)
        model.startAutoPage()
        #expect(model.isAutoPaging)
        try await waitUntil(timeout: 6) { model.pageIndex > 0 || model.chapterIndex > 0 }
        #expect(model.pageIndex > 0 || model.chapterIndex > 0)
        model.stopAutoPage()
        #expect(!model.isAutoPaging)
        let pausedPage = model.pageIndex
        let pausedChapter = model.chapterIndex
        try await Task.sleep(for: .milliseconds(1300))
        #expect(model.pageIndex == pausedPage && model.chapterIndex == pausedChapter)
    }

    @Test("本书独立排版持久化、段落模式、备忘、反转目录与超长章导入拆分")
    func independentConfigParagraphMemoReverseAndSplit() async throws {
        let (app, path) = try await makeEnvironment()
        let snapshot = app.readerConfig
        defer { app.updateReaderConfig { $0 = snapshot } }
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        try await waitUntil { !model.isPaginating && model.state == .ready && !model.pages.isEmpty }

        // 本书独立排版：修改仅影响本书，全局不变；持久化；关闭后回退全局
        await model.setUsesIndependentConfig(true)
        #expect(model.usesIndependentConfig)
        model.updateConfig { config in
            config.textSize = 28
            config.punctuationCompress = "adjacent"
        }
        #expect(model.config.textSize == 28)
        #expect(app.readerConfig.textSize == snapshot.textSize)
        try await waitUntil { !model.isPaginating && model.state == .ready }
        let store = try LegadoStore(path: path)
        let savedBook = try await store.book(bookUrl: book.bookUrl)
        #expect(savedBook?.readConfig?.useIndependentConfig == true)
        #expect(savedBook?.readConfig?.independentReadConfig?.textSize == 28)
        #expect(savedBook?.readConfig?.independentReadConfig?.punctuationCompress == "adjacent")
        #expect(app.readerConfig.textSize == snapshot.textSize)

        await model.setUsesIndependentConfig(false)
        #expect(!model.usesIndependentConfig)
        #expect(model.config.textSize == snapshot.textSize)
        try await waitUntil { !model.isPaginating && model.state == .ready }

        // 段落模式：逐段数据、点击定位与切章
        model.jumpToPage(0)
        model.enterParagraphMode()
        #expect(model.isParagraphMode)
        #expect(model.currentParagraphs.count == 8)
        let lastParagraph = try #require(model.currentParagraphs.last)
        let lastPageBefore = model.pageIndex
        model.selectParagraph(lastParagraph)
        #expect(model.pageIndex >= lastPageBefore)
        model.paragraphModeNextChapter()
        try await waitUntil { model.chapterIndex == 1 && !model.isPaginating && model.state == .ready }
        #expect(model.isParagraphMode)
        #expect(model.currentParagraphs.count == 8)
        #expect(model.chapterTitle.contains("夜行船"))
        model.paragraphModePrevChapter()
        try await waitUntil { model.chapterIndex == 0 && !model.isPaginating && model.state == .ready }
        model.exitParagraphMode()
        #expect(!model.isParagraphMode)

        // 本书备忘：保存后可重新读取
        model.startMemoEditing()
        #expect(model.memoEditing)
        model.memoDraft = "本书备忘测试内容"
        model.saveMemoEditing()
        #expect(!model.memoEditing)
        #expect(model.bookMemo == "本书备忘测试内容")
        try await waitUntil { model.bookMemo == "本书备忘测试内容" }
        try await Task.sleep(for: .milliseconds(120))
        let memo = try await store.memo(bookUrl: book.bookUrl)
        #expect(memo?.content == "本书备忘测试内容")
        await model.loadMemo()
        #expect(model.bookMemo == "本书备忘测试内容")

        // 目录升降序：只反转目录行展示顺序并持久化 reverseTocDisplay；阅读章节/正文/页码/进度均不变
        let firstName = model.chapters.first?.title
        let lastName = model.chapters.last?.title
        #expect(firstName?.contains("山雨欲来") == true)
        #expect(lastName?.contains("雪落无声") == true)
        model.jumpToPage(min(1, model.pages.count - 1))
        let chapterBefore = model.chapterIndex
        let pageBefore = model.pageIndex
        let anchorBefore = model.currentAnchorPosition
        let pagesBefore = model.pages.map(\.chapterPosition)
        let storedChapterBefore = try await store.book(bookUrl: book.bookUrl)?.durChapterIndex
        let ascendingRowIndices = model.tocRows.map(\.chapterIndex)
        #expect(ascendingRowIndices == Array(0..<model.chapters.count))

        await model.toggleReverseToc()
        #expect(model.isTOCReversed)
        #expect(model.tocRows.map(\.chapterIndex) == Array((0..<model.chapters.count).reversed()))
        #expect(model.tocRows.first?.title == lastName)
        #expect(model.tocRows.last?.title == firstName)
        #expect(model.chapterIndex == chapterBefore)
        #expect(model.pageIndex == pageBefore)
        #expect(model.currentAnchorPosition == anchorBefore)
        #expect(model.pages.map(\.chapterPosition) == pagesBefore)
        #expect(model.chapters.first?.title == firstName)
        #expect(model.chapters.map(\.index) == Array(0..<model.chapters.count))
        let reversedBook = try #require(try await store.book(bookUrl: book.bookUrl))
        #expect(reversedBook.readConfig?.reverseTocDisplay == true)
        #expect(reversedBook.readConfig?.reverseToc == false)
        #expect(reversedBook.durChapterIndex == storedChapterBefore)

        await model.toggleReverseToc()
        #expect(!model.isTOCReversed)
        #expect(model.tocRows.map(\.chapterIndex) == ascendingRowIndices)
        #expect(model.chapterIndex == chapterBefore)
        #expect(model.pageIndex == pageBefore)
        let restoredBook = try await store.book(bookUrl: book.bookUrl)
        #expect(restoredBook?.readConfig?.reverseTocDisplay == false)

        // 导入超长章：纯文本章节超过 2 万字符自动按段落拆分并编号
        let line = "清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声。\n"
        let longText = "书名：长章测试\n作者：测试作者\n\n第一章 超长章节\n" + String(repeating: line, count: 800)
        let longBook = try await app.importLocalBook(data: Data(longText.utf8), fileName: "长章测试.txt")
        let longChapters = try await store.chapters(bookUrl: longBook.bookUrl)
        #expect(longChapters.count >= 2)
        let splitParts = longChapters.filter { $0.title.contains("超长章节（") }
        #expect(splitParts.count >= 2)
        #expect(splitParts.first?.title.contains("（1/\(splitParts.count)）") == true)
        var contents: [String] = []
        for chapter in splitParts {
            contents.append(try await store.localContent(bookUrl: longBook.bookUrl, index: chapter.index) ?? "")
        }
        #expect(contents.joined().contains("清晨的薄雾还没有散去"))
        #expect(contents.joined().filter { !$0.isWhitespace }.count >= 800 * 25)
    }

    @Test("卷曲翻页锁定时只禁用 pan 手势，dataSource 始终保持有效")
    func curlLockKeepsDataSourceAndDisablesPan() async throws {
        let (app, path) = try await makeEnvironment()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        #expect(!model.pages.isEmpty)

        let controller = ReaderPagesController()
        controller.loadViewIfNeeded()
        let pageController = try #require(controller.children.compactMap { $0 as? UIPageViewController }.first)
        let pans = pageController.gestureRecognizers.compactMap { $0 as? UIPanGestureRecognizer }
        #expect(!pans.isEmpty)
        let unit = model.currentUnit
        let token = model.renderToken(scheme: .light)

        controller.apply(model: model, unit: unit, scheme: .light, token: token, locked: false)
        #expect(pageController.dataSource === controller)
        #expect(pans.allSatisfy { $0.isEnabled })

        // 加载/重排/菜单打开等锁定态：不置空 dataSource，仅禁用卷曲 pan；
        // 否则 UIPageViewController 翻页会拿 0 个目标控制器触发 NSInvalidArgumentException。
        controller.apply(model: model, unit: unit, scheme: .light, token: token, locked: true)
        #expect(pageController.dataSource === controller)
        #expect(pans.allSatisfy { !$0.isEnabled })

        controller.apply(model: model, unit: unit, scheme: .light, token: token, locked: false)
        #expect(pans.allSatisfy { $0.isEnabled })
    }

    @Test("同页刷新原地重绘不替换页控制器，尺寸变化重建容器后立即装入当前页")
    func sameUnitRefreshAndResizeRebuildKeepContainerPopulated() async throws {
        let (app, path) = try await makeEnvironment()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        #expect(!model.pages.isEmpty)

        let controller = ReaderPagesController()
        controller.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        controller.loadViewIfNeeded()
        let token = model.renderToken(scheme: .light)
        controller.apply(model: model, unit: model.currentUnit, scheme: .light, token: token, locked: false)

        let oldContainer = try #require(controller.children.compactMap { $0 as? UIPageViewController }.first)
        let originalPage = try #require(oldContainer.viewControllers?.first as? ReaderPageViewController)

        // 同页 token 变化（如高亮更新）：只原地重配内容，不 setViewControllers 替换页控制器。
        controller.apply(model: model, unit: model.currentUnit, scheme: .light, token: token + "#refresh", locked: false)
        #expect(oldContainer.viewControllers?.first === originalPage)

        // 同页旋转/尺寸变化：旧容器被重建为空容器后必须立即装入当前页，不能等重试或留空。
        controller.view.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
        controller.apply(model: model, unit: model.currentUnit, scheme: .light, token: token + "#refresh", locked: false)
        let newContainer = try #require(controller.children.compactMap { $0 as? UIPageViewController }.first)
        #expect(newContainer !== oldContainer)
        let pageAfterResize = try #require(newContainer.viewControllers?.first as? ReaderPageViewController)
        #expect(pageAfterResize.unit == model.currentUnit)
    }
}
