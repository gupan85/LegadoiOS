import Testing
import Foundation
@testable import LegadoStorage
import LegadoCore

@Suite("LegadoStorage 迁移与 DAO")
struct StorageTests {
    @Test("空库建表、版本校验、二次迁移幂等")
    func migration() async throws {
        let store = try LegadoStore.inMemory()
        #expect(try await store.schemaVersion() == 4)
        let tables = try await store.tableNames()
        #expect(tables.contains("books"))
        #expect(tables.contains("book_sources"))
        #expect(tables.contains("chapters"))
        #expect(tables.contains("book_memos"))
        #expect(tables.contains("book_sources_part"))
        #expect(tables.contains("local_contents"))
        #expect(tables.count >= 26)
        try await store.migrate()
        #expect(try await store.schemaVersion() == 4)
    }

    @Test("书架与章节读写、进度更新、删除级联")
    func booksAndChapters() async throws {
        let store = try LegadoStore.inMemory()
        var book = Book(bookUrl: "https://example.com/book/1", origin: "https://example.com", originName: "示例源", name: "测试书", author: "作者")
        try await store.saveBook(book)
        let chapters = (0..<3).map { BookChapter(bookUrl: book.bookUrl, index: $0, title: "第\($0 + 1)章", url: "https://example.com/\($0)") }
        try await store.saveChapters(bookUrl: book.bookUrl, chapters)
        #expect(try await store.books().count == 1)
        #expect(try await store.chapters(bookUrl: book.bookUrl).map(\.title) == ["第1章", "第2章", "第3章"])
        try await store.updateProgress(bookUrl: book.bookUrl, chapterIndex: 2, chapterPos: 42, chapterTitle: "第3章")
        book = try #require(try await store.book(bookUrl: book.bookUrl))
        #expect(book.durChapterIndex == 2)
        #expect(book.durChapterPos == 42)
        #expect(book.durChapterTitle == "第3章")
        try await store.saveChapters(bookUrl: book.bookUrl, [chapters[0]])
        #expect(try await store.chapters(bookUrl: book.bookUrl).count == 1)
        try await store.saveLocalContents(bookUrl: book.bookUrl, contents: ["正文一", "正文二", "正文三"])
        #expect(try await store.localContent(bookUrl: book.bookUrl, index: 1) == "正文二")
        #expect(try await store.localContents(bookUrl: book.bookUrl).count == 3)
        try await store.deleteBook(bookUrl: book.bookUrl)
        #expect(try await store.books().isEmpty)
        #expect(try await store.chapters(bookUrl: book.bookUrl).isEmpty)
        #expect(try await store.localContents(bookUrl: book.bookUrl).isEmpty)
    }

    @Test("分组读写、移动书籍与删除回退")
    func bookGroups() async throws {
        let store = try LegadoStore.inMemory()
        let bookA = Book(bookUrl: "a", origin: "x", name: "甲")
        let bookB = Book(bookUrl: "b", origin: "x", name: "乙")
        try await store.saveBooks([bookA, bookB])
        let group = BookGroup(groupId: 5, groupName: "玄幻", order: 1)
        try await store.saveBookGroup(group)
        #expect(try await store.bookGroups().map(\.groupName) == ["玄幻"])
        try await store.setBookGroup(bookUrls: ["a"], groupId: 5)
        #expect(try await store.book(bookUrl: "a")?.group == 5)
        #expect(try await store.book(bookUrl: "b")?.group == 0)
        try await store.deleteBookGroup(groupId: 5)
        #expect(try await store.bookGroups().isEmpty)
        #expect(try await store.book(bookUrl: "a")?.group == 0)
    }

    @Test("书源、替换规则、标注、书签、备忘、搜索历史、缓存")
    func collections() async throws {
        let store = try LegadoStore.inMemory()
        var source = BookSource(bookSourceUrl: "https://example.com", bookSourceName: "示例", bookSourceGroup: "分组A,分组B")
        source.ruleSearch = SearchRule(bookList: ".list li")
        try await store.saveBookSource(source)
        let loaded = try #require(try await store.bookSources().first)
        #expect(loaded.groups == ["分组A", "分组B"])
        #expect(loaded.ruleSearch?.bookList == ".list li")

        try await store.saveReplaceRule(ReplaceRule(id: 1, name: "广告", pattern: "广告"))
        #expect(try await store.replaceRules().count == 1)
        try await store.deleteReplaceRule(id: 1)
        #expect(try await store.replaceRules().isEmpty)

        let highlight = BookHighlight(bookUrl: "b", bookName: "书", chapterIndex: 1, chapterPos: 3, chapterPosEnd: 8, bookText: "正文片段")
        try await store.saveHighlight(highlight)
        #expect(try await store.highlights(bookUrl: "b").first?.bookText == "正文片段")
        try await store.deleteHighlight(id: "b|1|3|8")

        let bookmark = Bookmark(bookName: "书", chapterIndex: 1, chapterPos: 9, content: "内容", bookUrl: "b")
        try await store.saveBookmark(bookmark)
        #expect(try await store.bookmarks(bookUrl: "b").count == 1)
        try await store.deleteBookmark(id: bookmark.id)

        try await store.saveMemo(BookMemo(bookUrl: "b", content: "备注"))
        #expect(try await store.memo(bookUrl: "b")?.content == "备注")

        try await store.addSearchHistory("剑来")
        try await store.addSearchHistory("剑来")
        #expect(try await store.searchHistory() == ["剑来"])
        try await store.clearSearchHistory()
        #expect(try await store.searchHistory().isEmpty)

        try await store.setCache(key: "k", value: "v")
        #expect(try await store.cache(key: "k") == "v")
        try await store.setCache(key: "expired", value: "v", expiresAt: 1)
        #expect(try await store.cache(key: "expired") == nil)
    }

    @Test("书源排序批量更新：单事务写入排序列与 JSON 内 customOrder，其他字段不变")
    func bookSourceOrders() async throws {
        let store = try LegadoStore.inMemory()
        let sources = ["A", "B", "C"].map { name in
            BookSource(
                bookSourceUrl: "https://\(name.lowercased()).test",
                bookSourceName: name,
                bookSourceGroup: "分组\(name)",
                customOrder: 0,
                ruleSearch: SearchRule(bookList: ".\(name)")
            )
        }
        try await store.saveBookSources(sources)
        #expect(try await store.bookSources().map(\.bookSourceName) == ["A", "B", "C"])

        try await store.updateBookSourceOrders([
            "https://a.test": 2,
            "https://b.test": 0,
            "https://c.test": 1
        ])
        let loaded = try await store.bookSources()
        #expect(loaded.map(\.bookSourceName) == ["B", "C", "A"])
        #expect(loaded.map(\.customOrder) == [0, 1, 2])
        #expect(loaded.first?.bookSourceGroup == "分组B")
        #expect(loaded.first?.ruleSearch?.bookList == ".B")

        // 空更新无副作用
        try await store.updateBookSourceOrders([:])
        #expect(try await store.bookSources().map(\.bookSourceName) == ["B", "C", "A"])
    }
}
