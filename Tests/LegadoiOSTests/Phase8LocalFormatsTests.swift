import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoReader

@Suite("Phase 8 本地格式扩展", .serialized)
@MainActor
struct Phase8LocalFormatsTests {

    private func makeEnvironment() async throws -> (app: AppEnvironment, path: String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-phase8-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("test.db").path
        let store = try LegadoStore(path: path)
        let app = AppEnvironment(store: store)
        await app.refreshBooks()
        await app.refreshGroups()
        await app.refreshSources()
        await app.refreshReplaceRules()
        await app.refreshHighlightRules()
        return (app, path)
    }

    /// 当前页正文（去换行：分页按 CJK 字符折行，行间以 `\n` 连接，避免跨行子串误判）。
    private func pageText(_ model: ReaderViewModel) -> String {
        (model.currentPage?.text ?? "").replacingOccurrences(of: "\n", with: "")
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                Issue.record("等待条件超时")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - PDF

    @Test("PDF 导入 → 书架/封面/原文件/大纲落盘 → 打开/缩放/大纲跳转/页码定位 → 进度恢复跨会话")
    func pdfImportReadAndRestore() async throws {
        let (app, path) = try await makeEnvironment()
        let book = try await app.importLocalBook(data: LocalBookFixtures.pdfSample(), fileName: "灯塔与海.pdf")

        // 书架记录
        #expect(book.isLocal)
        #expect(book.kind == "pdf")
        #expect(book.name == "灯塔与海")
        #expect(book.author == "样书作者")
        #expect(book.totalChapterNum == 5)
        #expect(book.latestChapterTitle == "第四章 港湾")
        #expect(app.books.contains(where: { $0.bookUrl == book.bookUrl }))
        #expect(LocalBookImporter.isPDF(book))
        #expect(LocalBookImporter.badge(for: book) == "PDF")
        #expect(LocalBookImporter.importSummary(for: book) == "已导入《灯塔与海》，共 5 页")

        // 本地封面（PDF 首页缩略图，JPEG/PNG 真实可解码图片文件）
        let coverPath = try #require(book.customCoverPath)
        #expect(book.displayCover == coverPath)
        #expect(FileManager.default.fileExists(atPath: coverPath))

        // 原文件与多级大纲落盘
        let pdfURL = try #require(LocalBookImporter.pdfSourceURL(for: book.bookUrl))
        #expect(FileManager.default.fileExists(atPath: pdfURL.path))
        #expect(LocalBookImporter.pdfSourceURL(for: "https://example.com/book") == nil)
        let toc = LocalBookImporter.tocNodes(for: book.bookUrl)
        #expect(toc.count == 2)
        #expect(toc[0].title == "第一部分 启航")
        #expect(toc[0].children.map(\.pageIndex) == [0, 1])
        #expect(toc[1].children.map(\.title) == ["第三章 风暴", "第四章 港湾"])

        // 目录（一页一章）与正文文本
        let chapters = try await app.readingChapters(for: book)
        #expect(chapters.count == 5)
        #expect(chapters.map(\.title) == ["第一章 雾港", "第二章 灯塔", "第 3 页", "第三章 风暴", "第四章 港湾"])
        let first = try await app.readerContent(book: book, chapter: chapters[0], chapters: chapters)
        #expect(first.content.contains("Fog Harbor"))
        let fourth = try await app.readerContent(book: book, chapter: chapters[3], chapters: chapters)
        #expect(fourth.content.contains("Tempest"))

        // PDF 阅读器：打开并恢复初始位置
        let model = PdfReaderViewModel(app: app, book: book)
        #expect(model.statusProbe == "pdf.p1/1.z100")
        await model.open()
        #expect(model.state == .ready)
        #expect(model.pageCount == 5)
        #expect(model.pageIndex == 0)
        #expect(model.zoom == 1.0)
        #expect(model.statusProbe == "pdf.p1/5.z100")
        #expect(model.document != nil)
        #expect(model.pageTitle == "第一章 雾港")
        #expect(model.toc.count == 2)
        #expect(model.outlineRows.map(\.depth) == [0, 1, 1, 0, 1, 1])
        #expect(model.outlineRows.map(\.node.title) == ["第一部分 启航", "第一章 雾港", "第二章 灯塔", "第二部分 归航", "第三章 风暴", "第四章 港湾"])

        // 翻页
        model.nextPage()
        #expect(model.pageIndex == 1)
        #expect(model.pageTitle == "第二章 灯塔")
        #expect(model.statusProbe == "pdf.p2/5.z100")
        model.previousPage()
        #expect(model.pageIndex == 0)
        model.previousPage()
        #expect(model.pageIndex == 0)
        #expect(model.toast == "已是第一页")

        // 大纲跳转（嵌套节点：第二部分 → 第三章 风暴 = 第 4 页）
        model.goToOutline(model.toc[1].children[0])
        #expect(model.pageIndex == 3)
        #expect(model.pageTitle == "第三章 风暴")
        #expect(model.showOutline == false)
        #expect(model.statusProbe == "pdf.p4/5.z100")

        // 缩放：±25% 步进、百分比取整、夹取 0.5–4.0、NaN 忽略
        model.zoomIn()
        #expect(model.zoom == 1.25)
        #expect(model.statusProbe == "pdf.p4/5.z125")
        model.zoomIn()
        #expect(model.zoom == 1.56)
        model.zoomOut()
        #expect(model.zoom == 1.25)
        model.resetZoom()
        #expect(model.zoom == 1.0)
        model.setZoom(99)
        #expect(model.zoom == 4.0)
        model.setZoom(0.01)
        #expect(model.zoom == 0.5)
        model.setZoom(.nan)
        #expect(model.zoom == 0.5)
        model.setZoom(2.0)
        #expect(model.zoom == 2.0)

        // 页码定位
        model.showPageJump = true
        model.jumpPageText = " 5 "
        model.submitPageJump()
        #expect(model.pageIndex == 4)
        #expect(model.pageTitle == "第四章 港湾")
        #expect(model.showPageJump == false)
        #expect(model.statusProbe == "pdf.p5/5.z200")
        model.jumpPageText = "99"
        model.submitPageJump()
        #expect(model.pageIndex == 4)
        #expect(model.toast?.contains("1–5") == true)
        model.jumpPageText = "abc"
        model.submitPageJump()
        #expect(model.pageIndex == 4)
        model.jumpPageText = "0"
        model.submitPageJump()
        #expect(model.pageIndex == 4)
        model.nextPage()
        #expect(model.pageIndex == 4)
        #expect(model.toast == "已是最后一页")

        // 进度写入：durChapterIndex = 页码，durChapterPos = 缩放百分比
        await model.persistProgressNow()
        let savedShelf = try #require(app.books.first(where: { $0.bookUrl == book.bookUrl }))
        #expect(savedShelf.durChapterIndex == 4)
        #expect(savedShelf.durChapterPos == 200)
        #expect(savedShelf.durChapterTitle == "第四章 港湾")
        #expect(savedShelf.durChapterTime > 0)

        // 跨会话恢复（新 AppEnvironment 共享同一数据库文件）
        let reopened = AppEnvironment(store: try LegadoStore(path: path))
        await reopened.refreshBooks()
        let restored = try #require(reopened.books.first(where: { $0.bookUrl == book.bookUrl }))
        #expect(restored.durChapterIndex == 4)
        #expect(restored.durChapterPos == 200)
        #expect(restored.durChapterTitle == "第四章 港湾")
        let restoredModel = PdfReaderViewModel(app: reopened, book: restored)
        #expect(restoredModel.pageIndex == 4)
        #expect(restoredModel.zoom == 2.0)
        await restoredModel.open()
        #expect(restoredModel.state == .ready)
        #expect(restoredModel.pageIndex == 4)
        #expect(restoredModel.zoom == 2.0)
        #expect(restoredModel.statusProbe == "pdf.p5/5.z200")
        #expect(restoredModel.pageTitle == "第四章 港湾")

        // 越界进度：页码与缩放均被夹取
        var stale = restored
        stale.durChapterIndex = 999
        stale.durChapterPos = 99999
        let clampedModel = PdfReaderViewModel(app: app, book: stale)
        await clampedModel.open()
        #expect(clampedModel.pageIndex == 4)
        #expect(clampedModel.zoom == 4.0)
        stale.durChapterIndex = -5
        stale.durChapterPos = -20
        let clampLowModel = PdfReaderViewModel(app: app, book: stale)
        await clampLowModel.open()
        #expect(clampLowModel.pageIndex == 0)
        #expect(clampLowModel.zoom == 1.0)

        // 外部跳转（从目录/书签）：指定起始页与缩放优先于书架进度
        let jumpModel = PdfReaderViewModel(app: app, book: restored, startChapterIndex: 1, startChapterPos: 150)
        await jumpModel.open()
        #expect(jumpModel.pageIndex == 1)
        #expect(jumpModel.zoom == 1.5)
        #expect(jumpModel.pageTitle == "第二章 灯塔")

        // 视图回调（PDFView 翻页通知）：同步页码并持久化；越界/相同页忽略
        jumpModel.handleViewPageChange(2)
        #expect(jumpModel.pageIndex == 2)
        jumpModel.handleViewPageChange(2)
        jumpModel.handleViewPageChange(99)
        #expect(jumpModel.pageIndex == 2)
        jumpModel.handleViewPageChange(-1)
        #expect(jumpModel.pageIndex == 2)

        // 清理
        try await app.removeBooks([book.bookUrl])
        #expect(LocalBookImporter.pdfSourceURL(for: book.bookUrl) == nil)
    }

    @Test("PDF 异常：缺失原文件/损坏文件给出中文失败原因并可返回")
    func pdfFailureStates() async throws {
        let (app, _) = try await makeEnvironment()

        // 导入后删除原文件 → 打开失败
        let book = try await app.importLocalBook(data: LocalBookFixtures.pdfSample(), fileName: "待删除.pdf")
        let url = try #require(LocalBookImporter.pdfSourceURL(for: book.bookUrl))
        try FileManager.default.removeItem(at: url)
        let missing = PdfReaderViewModel(app: app, book: book)
        await missing.open()
        guard case .failed(let message) = missing.state else {
            Issue.record("删除原文件后应进入 failed 状态")
            return
        }
        #expect(message.contains("找不到 PDF 原文件"))
        missing.retry()
        #expect(missing.state == .idle)
        try await waitUntil {
            if case .failed = missing.state { return true }
            return false
        }

        // 伪造损坏 PDF 文件 → 打开失败
        let ghostID = "ghost-\(UUID().uuidString.lowercased())"
        let dir = LocalBookImporter.localBooksRoot().appendingPathComponent(ghostID, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("not a pdf at all".utf8).write(to: dir.appendingPathComponent(LocalBookImporter.pdfSourceFileName))
        let ghost = Book(bookUrl: "loc_book://\(ghostID)", origin: Book.localOrigin, originName: "本地导入", name: "损坏PDF", kind: "pdf")
        let broken = PdfReaderViewModel(app: app, book: ghost)
        await broken.open()
        guard case .failed(let brokenMessage) = broken.state else {
            Issue.record("损坏 PDF 应进入 failed 状态")
            return
        }
        #expect(brokenMessage.contains("PDF 文件无法打开"))

        try await app.removeBooks([book.bookUrl])
    }

    // MARK: - EPUB 多级目录

    @Test("EPUB 多级目录：导入 → 目录树展开/折叠/反转 → 嵌套目录跳转正文 → 进度恢复")
    func epubMultiLevelTOCJumpAndRestore() async throws {
        let (app, path) = try await makeEnvironment()
        let book = try await app.importLocalBook(data: LocalBookFixtures.epubSample(), fileName: "多级目录样书.epub")
        #expect(book.isLocal)
        #expect(book.kind == "epub")
        #expect(book.name == "多级目录样书")
        #expect(book.author == "样书作者")
        #expect(book.totalChapterNum == 4)
        #expect(LocalBookImporter.badge(for: book) == "EPUB")
        #expect(LocalBookImporter.importSummary(for: book) == "已导入《多级目录样书》，共 4 章")
        #expect(!LocalBookImporter.isPDF(book))

        // 持久化的多级目录：2 个卷容器（chapterIndex 为 nil）+ 1 个顶层章节
        let toc = LocalBookImporter.tocNodes(for: book.bookUrl)
        #expect(toc.count == 3)
        #expect(toc[0].title == "第一卷 风起")
        #expect(toc[0].chapterIndex == nil)
        #expect(toc[0].children.map(\.title) == ["第一章 山雨", "第二章 夜行"])
        #expect(toc[1].title == "第三章 长街")
        #expect(toc[1].chapterIndex == 2)
        #expect(toc[2].title == "第二卷 潮生")
        #expect(toc[2].children.map(\.chapterIndex) == [3])

        // 阅读器加载
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        #expect(model.chapters.count == 4)
        #expect(model.chapterIndex == 0)
        let chapterOneText = pageText(model)
        #expect(!chapterOneText.isEmpty)
        #expect(model.tocNodes.count == 3)
        #expect(model.tocRows.map(\.depth) == [0, 1, 1, 0, 0, 1])
        #expect(model.tocRows.map(\.chapterIndex) == [nil, 0, 1, 2, nil, 3])
        #expect(model.tocRows.map(\.title) == ["第一卷 风起", "第一章 山雨", "第二章 夜行", "第三章 长街", "第二卷 潮生", "第四章 归舟"])
        #expect(model.tocRows[0].hasChildren)
        #expect(!model.tocRows[1].hasChildren)

        // 折叠「第一卷 风起」：仅隐藏子章节；再次点击恢复
        let groupID = model.tocRows[0].id
        model.toggleTOCRow(groupID)
        #expect(model.isTOCRowCollapsed(groupID))
        #expect(model.tocRows.count == 4)
        #expect(model.tocRows.map(\.title) == ["第一卷 风起", "第三章 长街", "第二卷 潮生", "第四章 归舟"])
        model.toggleTOCRow(groupID)
        #expect(!model.isTOCRowCollapsed(groupID))
        #expect(model.tocRows.count == 6)

        // 点击嵌套章节「第二章 夜行」（深度 1）跳转正文
        let row = try #require(model.tocRows.first(where: { $0.title == "第二章 夜行" }))
        #expect(row.depth == 1)
        #expect(row.chapterIndex == 1)
        model.jumpToChapter(try #require(row.chapterIndex))
        try await waitUntil { model.chapterIndex == 1 && model.state == .ready && !model.isPaginating }
        #expect(model.chapterTitle == "第二章 夜行")
        #expect(pageText(model).contains("油灯忽明忽暗"))

        // 顶层章节「第三章 长街」跳转
        let topRow = try #require(model.tocRows.first(where: { $0.title == "第三章 长街" }))
        model.jumpToChapter(try #require(topRow.chapterIndex))
        try await waitUntil { model.chapterIndex == 2 && model.state == .ready && !model.isPaginating }
        #expect(model.chapterTitle == "第三章 长街")
        #expect(pageText(model).contains("卖糖人"))

        // 进度保存与跨会话恢复
        await model.persistProgressNow()
        #expect(app.books.first(where: { $0.bookUrl == book.bookUrl })?.durChapterIndex == 2)
        #expect(app.books.first(where: { $0.bookUrl == book.bookUrl })?.durChapterTitle == "第三章 长街")
        let reopened = AppEnvironment(store: try LegadoStore(path: path))
        await reopened.refreshBooks()
        let restored = try #require(reopened.books.first(where: { $0.bookUrl == book.bookUrl }))
        #expect(restored.durChapterIndex == 2)
        #expect(restored.durChapterTitle == "第三章 长街")
        let restoredModel = ReaderViewModel(app: reopened, book: restored)
        await restoredModel.start()
        #expect(restoredModel.state == .ready)
        #expect(restoredModel.chapterIndex == 2)
        #expect(restoredModel.chapterTitle == "第三章 长街")
        #expect(restoredModel.tocRows.count == 6)

        // 目录升降序：各层目录行逆序显示但 chapterIndex 保持原下标，当前章节与正文保持不变
        await model.toggleReverseToc()
        #expect(model.isTOCReversed)
        #expect(model.chapterIndex == 2)
        #expect(model.chapterTitle == "第三章 长街")
        #expect(model.chapters[model.chapterIndex].title == "第三章 长街")
        #expect(pageText(model).contains("卖糖人"))
        #expect(model.tocRows.map(\.title) == ["第二卷 潮生", "第四章 归舟", "第三章 长街", "第一卷 风起", "第二章 夜行", "第一章 山雨"])
        #expect(model.tocRows.map(\.chapterIndex) == [nil, 3, 2, nil, 1, 0])
        #expect(model.tocRows.map(\.depth) == [0, 1, 0, 0, 1, 1])
        // 倒序显示下点击「第一章 山雨」→ 仍按原下标 0 跳到正确正文
        let reversedRow = try #require(model.tocRows.first(where: { $0.title == "第一章 山雨" }))
        #expect(reversedRow.chapterIndex == 0)
        model.jumpToChapter(try #require(reversedRow.chapterIndex))
        try await waitUntil { model.chapterIndex == 0 && model.state == .ready && !model.isPaginating }
        #expect(model.chapterTitle == "第一章 山雨")
        #expect(pageText(model) == chapterOneText)
        // 再次切换恢复正序显示，当前章节保持第 1 章
        await model.toggleReverseToc()
        #expect(!model.isTOCReversed)
        #expect(model.chapterIndex == 0)
        #expect(model.chapterTitle == "第一章 山雨")
        #expect(model.chapters[model.chapterIndex].title == "第一章 山雨")
        #expect(model.tocRows.first?.title == "第一卷 风起")

        try await app.removeBooks([book.bookUrl])
    }

    // MARK: - MOBI / UMD

    @Test("MOBI 导入 → 书架/封面/图片资源/章节 → 阅读器渲染正文 → 进度恢复")
    func mobiImportReadAndRestore() async throws {
        let (app, path) = try await makeEnvironment()
        let book = try await app.importLocalBook(data: LocalBookFixtures.mobiSample(), fileName: "雾中山城.mobi")
        #expect(book.isLocal)
        #expect(book.kind == "mobi")
        #expect(book.name == "雾中山城")
        #expect(book.author == "样书作者")
        #expect(book.totalChapterNum == 3)
        #expect(book.latestChapterTitle == "第三章 归途")
        #expect(LocalBookImporter.badge(for: book) == "MOBI")
        #expect(LocalBookImporter.importSummary(for: book) == "已导入《雾中山城》，共 3 章")

        // 封面与内嵌图片资源落盘
        let coverPath = try #require(book.customCoverPath)
        #expect(FileManager.default.fileExists(atPath: coverPath))
        #expect(coverPath.hasSuffix("cover.png"))
        let resourceURL = try #require(LocalBookImporter.resourceURL(bookUrl: book.bookUrl, resourcePath: "mobi/img-0001.png"))
        #expect(FileManager.default.fileExists(atPath: resourceURL.path))

        // 章节与正文
        let chapters = try await app.readingChapters(for: book)
        #expect(chapters.map(\.title) == ["第一章 山雨", "第二章 夜行", "第三章 归途"])
        let second = try await app.readerContent(book: book, chapter: chapters[1], chapters: chapters)
        #expect(second.title == "第二章 夜行")
        #expect(second.content.contains("夜雨敲打着窗棂"))
        let toc = LocalBookImporter.tocNodes(for: book.bookUrl)
        #expect(toc.map(\.title) == ["第一章 山雨", "第二章 夜行", "第三章 归途"])
        #expect(toc.map(\.chapterIndex) == [0, 1, 2])

        // 阅读器：HTML 章节渲染为纯文本页面
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        #expect(model.chapterTitle == "第一章 山雨")
        #expect(pageText(model).contains("清晨的薄雾还没有散去"))
        #expect(model.tocRows.count == 3)
        model.jumpToChapter(2)
        try await waitUntil { model.chapterIndex == 2 && model.state == .ready && !model.isPaginating }
        #expect(model.chapterTitle == "第三章 归途")
        #expect(pageText(model).contains("长街灯火依旧"))
        await model.persistProgressNow()
        #expect(app.books.first(where: { $0.bookUrl == book.bookUrl })?.durChapterIndex == 2)

        let reopened = AppEnvironment(store: try LegadoStore(path: path))
        await reopened.refreshBooks()
        let restored = try #require(reopened.books.first(where: { $0.bookUrl == book.bookUrl }))
        #expect(restored.durChapterIndex == 2)
        #expect(restored.durChapterTitle == "第三章 归途")

        try await app.removeBooks([book.bookUrl])
    }

    @Test("UMD 导入 → 书架/封面/UTF-16 章节 → 阅读器正文 → 进度恢复")
    func umdImportReadAndRestore() async throws {
        let (app, path) = try await makeEnvironment()
        let book = try await app.importLocalBook(data: LocalBookFixtures.umdSample(), fileName: "山海旧事.umd")
        #expect(book.isLocal)
        #expect(book.kind == "umd")
        #expect(book.name == "山海旧事")
        #expect(book.author == "样书作者")
        #expect(book.totalChapterNum == 3)
        #expect(book.latestChapterTitle == "第三章 归途")
        #expect(LocalBookImporter.badge(for: book) == "UMD")
        #expect(LocalBookImporter.importSummary(for: book) == "已导入《山海旧事》，共 3 章")
        let coverPath = try #require(book.customCoverPath)
        #expect(FileManager.default.fileExists(atPath: coverPath))

        let chapters = try await app.readingChapters(for: book)
        #expect(chapters.map(\.title) == ["第一章 山雨", "第二章 夜行", "第三章 归途"])
        let first = try await app.readerContent(book: book, chapter: chapters[0], chapters: chapters)
        #expect(first.content.contains("清晨的薄雾还没有散去"))
        #expect(first.content.contains("\n少年背起行囊"))
        #expect(!first.content.contains("\u{2029}"))

        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        #expect(model.chapterTitle == "第一章 山雨")
        #expect(pageText(model).contains("少年背起行囊"))
        model.jumpToChapter(1)
        try await waitUntil { model.chapterIndex == 1 && model.state == .ready && !model.isPaginating }
        #expect(model.chapterTitle == "第二章 夜行")
        #expect(pageText(model).contains("油灯忽明忽暗"))
        await model.persistProgressNow()

        let reopened = AppEnvironment(store: try LegadoStore(path: path))
        await reopened.refreshBooks()
        let restored = try #require(reopened.books.first(where: { $0.bookUrl == book.bookUrl }))
        #expect(restored.durChapterIndex == 1)
        #expect(restored.durChapterTitle == "第二章 夜行")
        let restoredModel = ReaderViewModel(app: reopened, book: restored)
        await restoredModel.start()
        #expect(restoredModel.chapterIndex == 1)
        #expect(restoredModel.chapterTitle == "第二章 夜行")

        try await app.removeBooks([book.bookUrl])
    }

    // MARK: - Unified routing / errors / lifecycle

    @Test("统一导入路由：无扩展名按魔数识别、TXT 扁平目录回退、错误文案与生命周期无泄漏")
    func routingErrorsAndLifecycle() async throws {
        let (app, _) = try await makeEnvironment()

        // 无扩展名 PDF：按魔数嗅探为 PDF
        let sniffed = try await app.importLocalBook(data: LocalBookFixtures.pdfSample(), fileName: "无扩展名文件")
        #expect(sniffed.kind == "pdf")
        #expect(sniffed.name == "灯塔与海")
        #expect(sniffed.totalChapterNum == 5)

        // 空数据 / 未知二进制 / 损坏 PDF 的中文错误
        await #expect(throws: LocalBookParseError.self) {
            _ = try await app.importLocalBook(data: Data(), fileName: "空.txt")
        }
        do {
            _ = try await app.importLocalBook(data: Data([0x00, 0x01, 0x02, 0x03, 0x00, 0x55]), fileName: "未知.bin")
            Issue.record("未知二进制应导入失败")
        } catch let error as LocalBookParseError {
            guard case .unsupported = error else {
                Issue.record("应为 unsupported，实际 \(error)")
                return
            }
            #expect(error.errorDescription?.contains("不支持") == true)
            #expect(error.errorDescription?.contains("MOBI") == true)
        }
        do {
            _ = try await app.importLocalBook(data: Data("%PDF-1.4 broken".utf8), fileName: "损坏.pdf")
            Issue.record("损坏 PDF 应导入失败")
        } catch let error as LocalBookParseError {
            guard case .corrupt = error else {
                Issue.record("应为 corrupt，实际 \(error)")
                return
            }
            #expect(error.errorDescription?.contains("PDF") == true)
        }
        #expect(app.books.count == 1) // 仅成功导入的无扩展名 PDF 在书架

        // TXT：解析器输出扁平目录（12 章），目录反转后映射一致；删除目录侧车后回退章节列表
        let txtBook = try await app.importLocalBook(data: Data(LocalBookImporter.uiTestSampleText().utf8), fileName: "测试样书.txt")
        #expect(txtBook.kind == "txt")
        #expect(txtBook.totalChapterNum == 12)
        #expect(LocalBookImporter.badge(for: txtBook) == "TXT")
        #expect(LocalBookImporter.importSummary(for: txtBook) == "已导入《测试样书》，共 12 章")
        let txtTOC = LocalBookImporter.tocNodes(for: txtBook.bookUrl)
        #expect(txtTOC.count == 12)
        #expect(txtTOC.map(\.chapterIndex) == Array(0..<12))
        #expect(txtTOC.first?.title == "第一章 山雨欲来")

        let txtModel = ReaderViewModel(app: app, book: txtBook)
        await txtModel.start()
        #expect(txtModel.state == .ready)
        #expect(txtModel.tocRows.count == 12)
        #expect(txtModel.tocRows.allSatisfy { $0.depth == 0 && !$0.hasChildren })
        #expect(txtModel.tocRows.map(\.chapterIndex) == Array(0..<12))

        // 删除 toc.json：目录面板回退为扁平章节列表（id 前缀 ch-）
        let tocURL = try #require(LocalBookImporter.bookDirectory(for: txtBook.bookUrl)?.appendingPathComponent(LocalBookImporter.tocFileName))
        try FileManager.default.removeItem(at: tocURL)
        let fallbackModel = ReaderViewModel(app: app, book: txtBook)
        await fallbackModel.start()
        #expect(fallbackModel.tocNodes.isEmpty)
        #expect(fallbackModel.tocRows.count == 12)
        #expect(fallbackModel.tocRows.first?.id == "ch-0")
        #expect(fallbackModel.tocRows.last?.chapterIndex == 11)

        // 非本地书：不显示本地格式徽标，TOC 为空
        let webBook = Book(bookUrl: "https://example.com/book/1", origin: "https://example.com", name: "网络书", kind: "pdf")
        #expect(LocalBookImporter.badge(for: webBook) == nil)
        #expect(!LocalBookImporter.isPDF(webBook))
        #expect(await app.localBookTOC(for: webBook).isEmpty)

        try await app.removeBooks([txtBook.bookUrl, sniffed.bookUrl])

        // 生命周期：统一导入（含 PDF/MOBI/UMD/EPUB 解析与落盘）后句柄计数回到基线
        let base = LocalBookSource.openHandleCount
        for _ in 0..<2 {
            var imported: [Book] = []
            for sample in LocalBookFixtures.allSamples() {
                imported.append(try await app.importLocalBook(data: sample.data, fileName: sample.fileName))
            }
            #expect(LocalBookSource.openHandleCount == base, "导入后解析句柄应全部释放")
            #expect(imported.compactMap(\.kind).sorted() == ["epub", "mobi", "pdf", "umd"])
            #expect(imported.map(\.totalChapterNum).sorted() == [3, 3, 4, 5])
            try await app.removeBooks(imported.map(\.bookUrl))
        }
        #expect(LocalBookSource.openHandleCount == base)
        #expect(app.books.isEmpty)
        #expect(LocalBookImporter.supportedImportExtensions.contains("pdf"))
        #expect(LocalBookImporter.supportedImportExtensions.contains("mobi"))
        #expect(LocalBookImporter.supportedImportExtensions.contains("umd"))
        #expect(LocalBookImporter.supportedImportExtensions.contains("azw3"))
    }
}
