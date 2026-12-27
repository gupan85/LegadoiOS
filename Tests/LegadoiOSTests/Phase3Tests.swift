import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoReader

@Suite("Phase 3 本地导入与阅读器集成", .serialized)
@MainActor
struct Phase3Tests {

    private func makeEnvironment() async throws -> (app: AppEnvironment, path: String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-phase3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("test.db").path
        let store = try LegadoStore(path: path)
        let app = AppEnvironment(store: store)
        await app.refreshBooks()
        await app.refreshGroups()
        await app.refreshSources()
        return (app, path)
    }

    @Test("TXT 导入：解析分章、落库 local_contents、本地书标记")
    func importSampleTxt() async throws {
        let (app, _) = try await makeEnvironment()
        let text = LocalBookImporter.uiTestSampleText()
        let book = try await app.importLocalBook(data: Data(text.utf8), fileName: "测试样书.txt")

        #expect(book.isLocal)
        #expect(book.origin == Book.localOrigin)
        #expect(book.name == "测试样书")
        #expect(book.author == "测试作者")
        #expect(book.totalChapterNum == 12)
        #expect(book.latestChapterTitle == "第十二章 雪落无声")
        #expect(book.wordCount?.isEmpty == false)
        #expect(app.books.contains(where: { $0.bookUrl == book.bookUrl }))

        let chapters = try await app.readingChapters(for: book)
        #expect(chapters.count == 12)
        #expect(chapters.first?.title == "第一章 山雨欲来")
        #expect(chapters.last?.title == "第十二章 雪落无声")

        let content = try await app.readerContent(book: book, chapter: chapters[0], chapters: chapters)
        #expect(content.title == "第一章 山雨欲来")
        #expect(content.content.contains("清晨的薄雾还没有散去"))

        // 存储层可按章读写 local_contents
        let store = try #require(app.store)
        let stored = try await store.localContents(bookUrl: book.bookUrl)
        #expect(stored.count == 12)
        #expect(stored[5]?.contains("第六章") == false)
        #expect(stored[5]?.isEmpty == false)

        // 移除后清理本地文件与章节内容
        try await app.removeBooks([book.bookUrl])
        #expect(try await store.localContents(bookUrl: book.bookUrl).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: LocalBookImporter.localBooksRoot().appendingPathComponent(String(book.bookUrl.dropFirst("loc_book://".count))).path))
    }

    @Test("大文件 TXT：≥1MB、3000 章解析与整书落库")
    func importLargeTxt() async throws {
        let (app, _) = try await makeEnvironment()
        var lines: [String] = []
        lines.reserveCapacity(9000)
        let paragraph = "这是用于测试的大篇幅正文内容，用来验证分章、存储与分页的性能表现。"
        for index in 0..<3000 {
            lines.append("第\(index + 1)章 章节标题\(index + 1)")
            lines.append(String(repeating: paragraph, count: 6))
            lines.append("")
        }
        let data = Data(lines.joined(separator: "\n").utf8)
        #expect(data.count >= 1024 * 1024, "测试数据应不小于 1MB，实际 \(data.count) 字节")

        let clock = ContinuousClock()
        let start = clock.now
        let parsed = try await LocalBookImporter.parse(data: data, fileName: "大部头.txt")
        let parseDuration = clock.now - start
        #expect(parsed.chapters.count == 3000)
        #expect(parsed.chapters[0].title == "第1章 章节标题1")
        #expect(parsed.chapters[2999].title == "第3000章 章节标题3000")
        #expect(parseDuration < .seconds(3), "3000 章解析耗时过长：\(parseDuration)")

        let persistStart = clock.now
        let book = try await app.importLocalBook(data: data, fileName: "大部头.txt")
        let persistDuration = clock.now - persistStart
        #expect(book.totalChapterNum == 3000)
        #expect(persistDuration < .seconds(20), "3000 章落库耗时过长：\(persistDuration)")

        let chapters = try await app.readingChapters(for: book)
        #expect(chapters.count == 3000)
        let store = try #require(app.store)
        let sample = try await store.localContent(bookUrl: book.bookUrl, index: 1500)
        #expect(sample?.hasPrefix("这是用于测试") == true)

        // 单章分页性能（约 5000 字，默认排版，竖屏 393×852）
        let longText = String(repeating: "　　" + String(repeating: paragraph, count: 6) + "\n", count: 24)
        let processed = ContentProcessor.process(html: longText, title: "性能章节")
        let plan = ReaderLayoutPlan.resolve(
            config: ReadConfig(), pageSize: CGSize(width: 393, height: 852),
            insets: ReaderInsets(top: 59, bottom: 34), scheme: .light
        )
        #expect(processed.bodyTextLength > 4000)
        let paginateStart = clock.now
        let pages = ReaderTextKitContentBuilder.build(
            processed: processed, chapterIndex: 0, plan: plan, images: [:]
        ).pages.map(\.textPage)
        let paginateDuration = clock.now - paginateStart
        #expect(!pages.isEmpty)
        #expect(paginateDuration < .milliseconds(250), "单章分页耗时过长：\(paginateDuration)，\(pages.count) 页")

        try await app.removeBooks([book.bookUrl])
    }

    @Test("阅读进度与书签跨会话保持")
    func progressAndBookmarkPersistence() async throws {
        let (app, path) = try await makeEnvironment()
        let book = try await app.importLocalBook(data: Data(LocalBookImporter.uiTestSampleText().utf8), fileName: "测试样书.txt")
        let chapters = try await app.readingChapters(for: book)

        // 模拟退出阅读：保存进度到第 5 章字符偏移 120
        await app.saveReadingProgress(bookUrl: book.bookUrl, chapterIndex: 4, chapterPos: 120, chapterTitle: chapters[4].title)
        #expect(app.books.first(where: { $0.bookUrl == book.bookUrl })?.durChapterIndex == 4)

        let store = try #require(app.store)
        let bookmark = Bookmark(
            bookName: book.name, bookAuthor: book.author, chapterIndex: 4, chapterPos: 120,
            content: "故人相见不相识", time: 1_760_000_000_000, bookUrl: book.bookUrl
        )
        try await store.saveBookmark(bookmark)

        // 新会话（共享同一数据库文件）读取：进度与书签仍在
        let reopened = AppEnvironment(store: try LegadoStore(path: path))
        await reopened.refreshBooks()
        let restored = try #require(reopened.books.first(where: { $0.bookUrl == book.bookUrl }))
        #expect(restored.durChapterIndex == 4)
        #expect(restored.durChapterPos == 120)
        #expect(restored.durChapterTitle == chapters[4].title)
        #expect(restored.durChapterTime > 0)

        let bookmarks = try await store.bookmarks(bookUrl: book.bookUrl)
        #expect(bookmarks.count == 1)
        #expect(bookmarks.first?.chapterPos == 120)
        #expect(bookmarks.first?.content == "故人相见不相识")

        // 删除书签
        if let id = bookmarks.first?.id {
            try await store.deleteBookmark(id: id)
        }
        let afterDelete = try await store.bookmarks(bookUrl: book.bookUrl)
        #expect(afterDelete.isEmpty)
    }

    @Test("书架分组 CRUD 与批量移动")
    func bookGroups() async throws {
        let (app, _) = try await makeEnvironment()
        let bookA = try await app.importLocalBook(data: Data(LocalBookImporter.uiTestSampleText(chapterCount: 2).utf8), fileName: "甲书.txt")
        let bookB = try await app.importLocalBook(data: Data(LocalBookImporter.uiTestSampleText(chapterCount: 3).utf8), fileName: "乙书.txt")

        let group = try await app.createBookGroup(name: " 武侠 ")
        #expect(group.groupName == "武侠")
        #expect(group.groupId == 1)
        #expect(app.bookGroups.count == 1)

        try await app.moveBooks([bookA.bookUrl, bookB.bookUrl], toGroup: group.groupId)
        #expect(app.books.filter { $0.group == group.groupId }.count == 2)

        // 空名被拒绝
        await #expect(throws: LegadoError.self) {
            _ = try await app.createBookGroup(name: "   ")
        }

        // 删除分组：书移回默认分组
        try await app.deleteBookGroup(group.groupId)
        #expect(app.bookGroups.isEmpty)
        #expect(app.books.allSatisfy { $0.group == 0 })
        #expect(app.books.count == 2)
    }

    @Test("阅读器配置持久化（字号/标题/行距）")
    func readerConfigPersistence() async throws {
        let (app, _) = try await makeEnvironment()
        let snapshot = app.readerConfig
        defer {
            app.updateReaderConfig { config in config = snapshot }
        }
        app.updateReaderConfig { config in
            config.textSize = 26
            config.titleMode = 2
            config.lineSpacingExtra = 18
            config.paragraphSpacing = 6
            config.splitChapterTitle = true
            config.textFont = "STSongti-SC-Regular"
            config.titleFont = "STSongti-SC-Regular"
        }
        let reloaded = AppEnvironment()
        #expect(reloaded.readerConfig.textSize == 26)
        #expect(reloaded.readerConfig.titleMode == 2)
        #expect(reloaded.readerConfig.lineSpacingExtra == 18)
        #expect(reloaded.readerConfig.paragraphSpacing == 6)
        #expect(reloaded.readerConfig.splitChapterTitle)
        #expect(reloaded.readerConfig.textFont == "STSongti-SC-Regular")
        #expect(reloaded.readerConfig.titleFont == "STSongti-SC-Regular")
    }
}
