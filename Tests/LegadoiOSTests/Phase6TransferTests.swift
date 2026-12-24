import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoTransfer

@Suite("Phase 6 缓存导出备份同步", .serialized)
@MainActor
struct Phase6TransferTests {

    private func makeEnvironment() async throws -> AppEnvironment {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-phase6-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try LegadoStore(path: dir.appendingPathComponent("test.db").path)
        let app = AppEnvironment(store: store)
        await app.refreshBooks()
        return app
    }

    private func sampleBook(in app: AppEnvironment) async throws -> Book {
        try await app.importLocalBook(data: Data(LocalBookImporter.uiTestSampleText().utf8), fileName: "测试样书.txt")
    }

    // MARK: - 导出

    @Test("本地书 TXT/EPUB 导出写回导出目录，正文与章节数一致")
    func exportLocalBook() async throws {
        let app = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        let chapters = try await app.readingChapters(for: book)
        #expect(chapters.count == 12)

        let txt = await app.exportBook(book: book, options: ExportOptions(format: .txt, encoding: .utf8))
        let txtResult = try #require(txt)
        #expect(txtResult.exportedChapters == 12)
        #expect(txtResult.failures.isEmpty)
        #expect(txtResult.files.count == 1)
        #expect(app.exportURLs.count == 1)
        let txtData = try Data(contentsOf: app.exportURLs[0])
        let txtText = String(data: txtData, encoding: .utf8) ?? ""
        #expect(txtText.contains("山雨欲来"))
        #expect(txtText.contains("第一章") || txtText.contains("第1章"))
        app.clearExportOutput()
        #expect(app.exportURLs.isEmpty)

        let epub = await app.exportBook(book: book, options: ExportOptions(format: .epub, chaptersPerVolume: 5))
        let epubResult = try #require(epub)
        #expect(epubResult.exportedChapters == 12)
        // 每卷 5 章：5 + 5 + 2
        #expect(epubResult.files.count == 3)
        #expect(epubResult.files[0].data.count > 0)
        #expect(String(data: epubResult.files[0].data.prefix(2), encoding: .ascii) == "PK")
        app.clearExportOutput()
    }

    // MARK: - 章节缓存

    @Test("章节缓存优先读取、统计刷新、删除与上限清理")
    func chapterCacheAndReaderPreference() async throws {
        let app = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        let chapters = try await app.readingChapters(for: book)
        let store = try #require(app.store)

        let cached = CachedChapter(
            bookUrl: book.bookUrl, chapterIndex: 0, title: "缓存标题", content: "缓存正文-唯一标记"
        )
        try await store.saveCachedChapter(cached)
        await app.refreshChapterCacheState()
        #expect(app.chapterCacheStats?.totalChapters == 1)
        #expect(app.chapterCacheSummaries.first?.bookUrl == book.bookUrl)

        let cachedRead = try await app.readerContent(book: book, chapter: chapters[0], chapters: chapters)
        #expect(cachedRead.content.contains("缓存正文-唯一标记"))
        let localRead = try await app.readerContent(book: book, chapter: chapters[0], chapters: chapters, preferCache: false)
        #expect(localRead.content.contains("缓存正文-唯一标记") == false)

        // 上限清理：章节数上限设为 0，应清掉缓存。
        app.updateSettings { $0.chapterCacheMaxChaptersPerBook = 0 }
        await app.trimChapterCache(bookUrl: book.bookUrl)
        #expect(app.chapterCacheStats?.totalChapters == 0)

        try await store.saveCachedChapter(cached)
        await app.deleteChapterCache(bookUrl: book.bookUrl)
        #expect(try await store.cachedChapter(bookUrl: book.bookUrl, chapterIndex: 0) == nil)
    }

    // MARK: - 备份 / 恢复

    @Test("加密备份 → 删除书籍与改设置 → 恢复后书架/设置一致；错密码被拒")
    func backupAndRestoreEncrypted() async throws {
        let app = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        app.updateSettings {
            $0.autoBackupIntervalDays = 9
            $0.chapterCacheMaxChaptersPerBook = 55
        }
        let data = try #require(await app.makeBackupData(password: "phase6-secret"))

        #expect(app.inspectBackup(data: data, password: "wrong") == nil)
        #expect(app.inspectBackup(data: data, password: "phase6-secret") != nil)

        let store = try #require(app.store)
        try await store.deleteBook(bookUrl: book.bookUrl)
        await app.refreshBooks()
        #expect(app.books.isEmpty)
        app.updateSettings {
            $0.autoBackupIntervalDays = 2
            $0.chapterCacheMaxChaptersPerBook = 10
        }

        let result = try #require(await app.restoreBackup(data: data, password: "phase6-secret"))
        #expect(result.restoredKeys.contains(.bookshelf))
        #expect(app.books.contains { $0.bookUrl == book.bookUrl })
        #expect(app.settings.autoBackupIntervalDays == 9)
        #expect(app.settings.chapterCacheMaxChaptersPerBook == 55)

        let wrong = await app.restoreBackup(data: data, password: "bad-password")
        #expect(wrong == nil)
    }

    // MARK: - 自动任务 / 后台任务

    @Test("自动任务保存校验、单书目录更新任务与后台任务标识")
    func autoTaskAndBackgroundIdentifiers() async throws {
        let app = try await makeEnvironment()
        let book = try await sampleBook(in: app)

        var invalid = AutoTaskRule(name: "坏任务", cron: "not a cron", script: "[]")
        let badSaved = await app.saveAutoTaskRule(invalid)
        #expect(badSaved == false)
        #expect(app.transferMessage?.isEmpty == false)

        let task = AutoTaskContext.bookUpdateTask(for: book)
        invalid = task
        let saved = await app.saveAutoTaskRule(task)
        #expect(saved == true)
        #expect(app.autoTaskRules.contains { $0.name == "更新《\(book.name)》" })
        let savedRule = try #require(app.autoTaskRules.first { $0.name == "更新《\(book.name)》" })
        await app.deleteAutoTaskRule(id: savedRule.id)
        #expect(app.autoTaskRules.isEmpty == true)

        let ids = AutoTaskRunner.backgroundTaskIdentifiers
        #expect(ids.count == 3)
        #expect(await app.handleBackgroundTask(identifier: "unknown.identifier") == false)
        #expect(await app.handleBackgroundTask(identifier: ids[2]) == true)
    }

    @Test("阅读自动预下载：相邻章正文持久化、不覆盖已有缓存，N<2 时不写")
    func readingAutoPreDownloadPersistsNeighbors() async throws {
        let app = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        let chapters = try await app.readingChapters(for: book)
        let store = try #require(app.store)
        #expect(chapters.count == 12)
        var networkBook = book
        networkBook.bookUrl = "https://example.org/book/1"
        networkBook.origin = "https://example.org/source"
        networkBook.originName = "测试源"
        #expect(networkBook.isLocal == false)

        app.updateSettings { $0.preDownloadNum = 2 }
        await app.saveAutoPreDownloadedChapter(
            book: networkBook, chapter: chapters[1], title: "预取标题", content: "预取正文-1"
        )
        let cached = try #require(try await store.cachedChapter(bookUrl: networkBook.bookUrl, chapterIndex: chapters[1].index))
        #expect(cached.title == "预取标题")
        #expect(cached.content == "预取正文-1")

        // 已有的缓存（无论是手动缓存还是上一轮预下载）不能被覆盖。
        await app.saveAutoPreDownloadedChapter(
            book: networkBook, chapter: chapters[1], title: "被覆盖", content: "被覆盖"
        )
        let after = try #require(try await store.cachedChapter(bookUrl: networkBook.bookUrl, chapterIndex: chapters[1].index))
        #expect(after.content == "预取正文-1")

        app.updateSettings { $0.preDownloadNum = 1 }
        await app.saveAutoPreDownloadedChapter(
            book: networkBook, chapter: chapters[2], title: "预取标题", content: "预取正文-2"
        )
        #expect(try await store.cachedChapter(bookUrl: networkBook.bookUrl, chapterIndex: chapters[2].index) == nil)
    }
}
