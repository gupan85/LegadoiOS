import Testing
import Foundation
@testable import LegadoStorage
import LegadoCore

@Suite("Phase 6 存储：schema v3 迁移、FTS5、章节缓存、源变量、表转储")
struct Phase6StorageTests {

    @Test("schema v3 建表与旧库 v2 → v3 增量迁移、二次迁移幂等")
    func migrationV3() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("legado-storage-p6-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("legado.db").path

        let store = try LegadoStore(path: path)
        #expect(try await store.schemaVersion() == 3)
        let tables = try await store.tableNames()
        for expected in ["source_variables", "auto_task_logs", "chapter_cache", "books_fts", "chapter_cache_fts"] {
            #expect(tables.contains(expected), "缺少表 \(expected)")
        }
        #expect(await store.ftsAvailable)
        try await store.saveBook(Book(bookUrl: "b1", origin: "o", name: "旧库之书", author: "作者甲"))
        #expect(try await store.searchBooks("旧库之书").count == 1)

        // 模拟旧库：删除 v3 新增表/索引并把版本降回 2
        try await store.execute("DROP TABLE source_variables;")
        try await store.execute("DROP TABLE auto_task_logs;")
        try await store.execute("DROP TABLE chapter_cache;")
        try await store.execute("DROP TABLE books_fts;")
        try await store.execute("DROP TABLE chapter_cache_fts;")
        try await store.execute("PRAGMA user_version = 2;")

        let reopened = try LegadoStore(path: path)
        #expect(try await reopened.schemaVersion() == 3)
        let migratedTables = try await reopened.tableNames()
        for expected in ["source_variables", "auto_task_logs", "chapter_cache", "books_fts", "chapter_cache_fts"] {
            #expect(migratedTables.contains(expected), "迁移后缺少表 \(expected)")
        }
        // 旧数据保留，FTS 索引已按已有书籍重建
        #expect(try await reopened.books().count == 1)
        #expect(try await reopened.searchBooks("旧库之书").count == 1)
        #expect(await reopened.ftsAvailable)

        try await reopened.migrate()
        #expect(try await reopened.schemaVersion() == 3)
        let third = try LegadoStore(path: path)
        #expect(try await third.schemaVersion() == 3)
        #expect(try await third.books().count == 1)
    }

    @Test("书架 FTS5 搜索：名称/作者/分类/简介、更新同步、删除同步、短词回退")
    func bookshelfFTSSearch() async throws {
        let store = try LegadoStore.inMemory()
        #expect(await store.ftsAvailable)
        var book1 = Book(
            bookUrl: "https://example.com/1", origin: "o", name: "剑来", author: "烽火戏诸侯",
            kind: "仙侠", intro: "少年负剑下青山，一路向北。"
        )
        let book2 = Book(bookUrl: "https://example.com/2", origin: "o", name: "雪中悍刀行", author: "烽火戏诸侯", kind: "武侠")
        let book3 = Book(bookUrl: "https://example.com/3", origin: "o", name: "凡人修仙传", author: "忘语", kind: "仙侠")
        try await store.saveBooks([book1, book2, book3])

        #expect(try await store.searchBooks("剑来").map(\.bookUrl) == [book1.bookUrl])
        #expect(try await store.searchBooks("雪中悍刀行").map(\.bookUrl) == [book2.bookUrl])
        #expect(Set(try await store.searchBooks("烽火戏诸侯").map(\.bookUrl)) == Set([book1.bookUrl, book2.bookUrl]))
        #expect(try await store.searchBooks("少年负剑").map(\.bookUrl) == [book1.bookUrl])
        #expect(Set(try await store.searchBooks("仙侠").map(\.bookUrl)) == Set([book1.bookUrl, book3.bookUrl]))
        // 2 字符查询走 LIKE 回退
        #expect(try await store.searchBooks("忘语").map(\.bookUrl) == [book3.bookUrl])
        #expect(try await store.searchBooks("不存在的书名").isEmpty)

        // 更新同步
        book1.name = "山河故人"
        try await store.saveBook(book1)
        #expect(try await store.searchBooks("剑来").isEmpty)
        #expect(try await store.searchBooks("山河故人").map(\.bookUrl) == [book1.bookUrl])
        // 删除同步
        try await store.deleteBook(bookUrl: book2.bookUrl)
        #expect(try await store.searchBooks("雪中悍刀行").isEmpty)
        #expect(Set(try await store.searchBooks("烽火戏诸侯").map(\.bookUrl)) == Set([book1.bookUrl]))
    }

    @Test("章节缓存：写入/读取/汇总、FTS 搜索、按章节数与字节 LRU 淘汰、清理")
    func chapterCache() async throws {
        let store = try LegadoStore.inMemory()
        try await store.saveBook(Book(bookUrl: "b1", origin: "o", name: "缓存之书"))
        try await store.saveBook(Book(bookUrl: "b2", origin: "o", name: "另一本书"))

        try await store.saveCachedChapter(CachedChapter(bookUrl: "b1", chapterIndex: 0, title: "第一章 青石巷", content: "清晨的薄雾还没有散去，青石铺成的长街上已经传来脚步声。", updatedAt: 100))
        try await store.saveCachedChapter(CachedChapter(bookUrl: "b1", chapterIndex: 1, title: "第二章 夜行船", content: "渡口的小船解开了缆绳，船夫撑着长篙。", updatedAt: 200))
        try await store.saveCachedChapter(CachedChapter(bookUrl: "b1", chapterIndex: 2, title: "第三章 故人来", content: "灯火次第亮起，长街热闹起来。", updatedAt: 300))
        try await store.saveCachedChapter(CachedChapter(bookUrl: "b2", chapterIndex: 0, title: "第一章 雪落", content: "雪停之后，整座山城安静下来。", updatedAt: 150))

        #expect(try await store.cachedChapters(bookUrl: "b1").map(\.chapterIndex) == [0, 1, 2])
        #expect(try await store.cachedChapter(bookUrl: "b1", chapterIndex: 1)?.title == "第二章 夜行船")
        let stats = try await store.chapterCacheStats()
        #expect(stats.chapters == 4)
        #expect(stats.books == 2)
        #expect(stats.bytes > 0)
        let summaries = try await store.chapterCacheSummaries()
        #expect(summaries.count == 2)
        let b1 = try #require(summaries.first { $0.bookUrl == "b1" })
        #expect(b1.bookName == "缓存之书")
        #expect(b1.chapterCount == 3)

        // 章节全文搜索（FTS 命中 + 短词回退）
        #expect(try await store.searchCachedChapters("青石铺成").first?.chapterIndex == 0)
        #expect(try await store.searchCachedChapters("船夫").first?.chapterIndex == 1)

        // 章节数上限：b1 最多 2 章，应淘汰最旧的 chapter 0
        let removedByCount = try await store.trimChapterCache(bookUrl: "b1", maxChapters: 2, maxBytes: 10_000_000)
        #expect(removedByCount == 1)
        #expect(try await store.cachedChapters(bookUrl: "b1").map(\.chapterIndex) == [1, 2])
        #expect(try await store.searchCachedChapters("青石铺成").isEmpty)

        // 访问刷新 LRU：touch chapter 1 后，写入新章节触发按字节淘汰时 chapter 2（更旧）先被淘汰
        try await store.touchCachedChapter(bookUrl: "b1", chapterIndex: 1, at: 500)
        let oneChapterBytes = Int64(try await store.cachedChapter(bookUrl: "b1", chapterIndex: 1)?.sizeBytes ?? 0)
        let removedByBytes = try await store.trimChapterCache(bookUrl: "b1", maxChapters: 10, maxBytes: oneChapterBytes)
        #expect(removedByBytes == 1)
        #expect(try await store.cachedChapters(bookUrl: "b1").map(\.chapterIndex) == [1])

        // 删除单章 / 按书 / 全部
        try await store.deleteCachedChapter(bookUrl: "b2", chapterIndex: 0)
        #expect(try await store.cachedChapters(bookUrl: "b2").isEmpty)
        try await store.saveCachedChapter(CachedChapter(bookUrl: "b2", chapterIndex: 1, title: "第二章", content: "内容"))
        try await store.deleteCachedChapters(bookUrl: "b2")
        #expect(try await store.cachedChapters(bookUrl: "b2").isEmpty)
        try await store.clearChapterCache()
        #expect(try await store.chapterCacheStats().chapters == 0)
        #expect(try await store.searchCachedChapters("内容").isEmpty)
    }

    @Test("源变量、Cookies、Servers、自动任务与日志裁剪")
    func phase6Collections() async throws {
        let store = try LegadoStore.inMemory()

        try await store.setSourceVariable(SourceVariable(key: "v1", value: "token-1", updatedAt: 10))
        try await store.setSourceVariable(SourceVariable(key: "expired", value: "old", expiresAt: 5, updatedAt: 1))
        #expect(try await store.sourceVariable(key: "v1")?.value == "token-1")
        #expect(try await store.sourceVariable(key: "expired", now: 100) == nil)
        #expect(try await store.sourceVariables(now: 100).map(\.key) == ["v1"])
        try await store.setSourceVariable(SourceVariable(key: "v1", value: "token-2", updatedAt: 20))
        #expect(try await store.sourceVariable(key: "v1")?.value == "token-2")
        try await store.deleteSourceVariable(key: "v1")
        #expect(try await store.sourceVariables(now: 100).isEmpty)
        try await store.setSourceVariable(SourceVariable(key: "v2", value: "x"))
        try await store.clearSourceVariables()
        #expect(try await store.sourceVariables(now: 100).isEmpty)

        try await store.saveCookie(CookieRecord(url: "https://a.example", cookie: "sid=1"))
        try await store.saveCookie(CookieRecord(url: "https://a.example", cookie: "sid=2"))
        try await store.saveCookie(CookieRecord(url: "https://b.example", cookie: "uid=3"))
        #expect(try await store.cookies().count == 2)
        #expect(try await store.cookies().first?.cookie == "sid=2")
        try await store.deleteCookie(url: "https://b.example")
        #expect(try await store.cookies().map(\.url) == ["https://a.example"])
        try await store.clearCookies()
        #expect(try await store.cookies().isEmpty)

        try await store.saveServer(Server(id: 1, name: "坚果云", url: "https://dav.example/dav", username: "u", password: "p"))
        #expect(try await store.servers().first?.name == "坚果云")
        try await store.deleteServer(id: 1)
        #expect(try await store.servers().isEmpty)

        try await store.saveAutoTaskRule(AutoTaskRule(id: 1, name: "签到", cron: "0 8 * * *", script: "return []"))
        #expect(try await store.autoTaskRules().first?.name == "签到")
        for index in 0..<5 {
            try await store.appendAutoTaskLog(AutoTaskLog(taskId: 1, taskName: "签到", success: true, message: "m\(index)", log: "log\(index)", runAt: Int64(1000 + index)), maxEntries: 3)
        }
        let logs = try await store.autoTaskLogs(limit: 10)
        #expect(logs.count == 3)
        #expect(logs.map(\.message) == ["m4", "m3", "m2"])
        #expect(try await store.autoTaskLogs(limit: 10, taskId: 1).count == 3)
        try await store.clearAutoTaskLogs()
        #expect(try await store.autoTaskLogs().isEmpty)
        try await store.deleteAutoTaskRule(id: 1)
        #expect(try await store.autoTaskRules().isEmpty)
    }

    @Test("全表转储 → 清空 → 恢复后快照完全一致（含 Cookies/源变量/章节缓存/自动任务日志/FTS 重建）")
    func tableSnapshotRoundTrip() async throws {
        let store = try LegadoStore.inMemory()
        let book = Book(bookUrl: "b1", origin: "o", name: "转储之书", author: "作者", variable: "{\"k\":1}", persistedCoverUrl: "p.jpg", customCoverPath: "/tmp/cover.jpg")
        try await store.saveBook(book)
        try await store.saveBookGroup(BookGroup(groupId: 1, groupName: "分组"))
        try await store.saveChapters(bookUrl: "b1", [BookChapter(bookUrl: "b1", index: 0, title: "第一章", url: "u0")])
        try await store.saveLocalContents(bookUrl: "b1", contents: ["正文一", "正文二"])
        try await store.saveBookSource(BookSource(bookSourceUrl: "s1", bookSourceName: "源"))
        try await store.saveReplaceRule(ReplaceRule(id: 1, name: "r", pattern: "a"))
        try await store.saveHighlightRule(HighlightRule(id: 1, name: "h", pattern: "b"))
        try await store.saveHighlight(BookHighlight(bookUrl: "b1", bookName: "转储之书", chapterIndex: 0, chapterPos: 1, chapterPosEnd: 3, bookText: "正文"))
        try await store.saveBookmark(Bookmark(bookName: "转储之书", chapterIndex: 0, chapterPos: 2, content: "书签", bookUrl: "b1"))
        try await store.saveMemo(BookMemo(bookUrl: "b1", content: "备忘"))
        try await store.setCache(key: "k", value: "v")
        try await store.addSearchHistory("关键词")
        try await store.saveCookie(CookieRecord(url: "https://a.example", cookie: "sid=1"))
        try await store.saveServer(Server(id: 3, name: "dav", url: "https://dav.example", username: "u", password: "p"))
        try await store.setSourceVariable(SourceVariable(key: "sourceVariable_s1", value: "{\"token\":\"t\"}"))
        try await store.saveCachedChapter(CachedChapter(bookUrl: "b1", chapterIndex: 0, title: "第一章", content: "缓存正文"))
        try await store.saveAutoTaskRule(AutoTaskRule(id: 7, name: "任务", cron: "*/30 * * * *", script: "return []"))
        try await store.appendAutoTaskLog(AutoTaskLog(taskId: 7, taskName: "任务", success: true, message: "ok", log: "log", runAt: 123))
        try await store.saveHttpTTS(HttpTTS(id: 1, name: "TTS", url: "https://tts.example"))

        let before = try await store.dumpAllTables()
        #expect(before.count == LegadoStore.dumpableTables.count)
        #expect(before.first { $0.table == "books" }?.rows.count == 1)

        try await store.clearAllData()
        #expect(try await store.books().isEmpty)
        #expect(try await store.cookies().isEmpty)
        #expect(try await store.sourceVariables(now: 1).isEmpty)
        #expect(try await store.chapterCacheStats().chapters == 0)
        #expect(try await store.autoTaskLogs().isEmpty)
        #expect(try await store.searchBooks("转储之书").isEmpty)

        try await store.restoreTables(before)
        let after = try await store.dumpAllTables()
        #expect(after == before)
        #expect(try await store.searchBooks("转储之书").count == 1)
        #expect(try await store.searchCachedChapters("缓存正文").count == 1)
        #expect(try await store.cookies().first?.cookie == "sid=1")
        #expect(try await store.sourceVariable(key: "sourceVariable_s1")?.value == "{\"token\":\"t\"}")
    }
}
