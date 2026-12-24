import Foundation
import LegadoCore

/// 本地持久化层：SQLite + 宽容 JSON 列，表名/字段名对齐 Android Room 实体。
/// 以 actor 串行化写入；UI 侧通过 `@Observable` 的 Store 门面调用。
public actor LegadoStore {
    public static let schemaVersion = 4

    let db: SQLiteConnection
    let encoder: JSONEncoder
    let decoder: JSONDecoder
    /// FTS5 是否可用（系统 SQLite 不支持或建表失败时回退到 LIKE 搜索）。
    public private(set) var ftsAvailable: Bool = false

    public init(path: String) throws {
        self.db = try SQLiteConnection(path: path)
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
        var current = try db.query("PRAGMA user_version;").first?.values.first?.int ?? 0
        if current < 1 {
            try db.exec(Self.schemaV1)
            current = 1
        }
        if current < 2 {
            try db.exec(Self.schemaV2)
            try db.exec("PRAGMA user_version = 2;")
            current = 2
        }
        if current < 3 {
            try db.exec(Self.schemaV3)
            let available = Self.installFTS(db)
            self.ftsAvailable = available
            try Self.rebuildFTS(db, available: available)
            try db.exec("PRAGMA user_version = 3;")
            current = 3
        } else {
            self.ftsAvailable = Self.installFTS(db)
        }
        if current < 4 {
            try Self.migrateV4(db)
            try db.exec("PRAGMA user_version = 4;")
            current = 4
        }
    }

    /// 尝试创建 FTS5 虚表（幂等）；失败时保持 LIKE 回退。
    private static func installFTS(_ db: SQLiteConnection) -> Bool {
        do {
            for statement in ftsSchema {
                try db.exec(statement)
            }
            return true
        } catch {
            return false
        }
    }

    /// 重建 FTS 索引（迁移时调用）。
    private static func rebuildFTS(_ db: SQLiteConnection, available: Bool) throws {
        guard available else { return }
        try? db.exec("DELETE FROM books_fts;")
        try? db.exec("DELETE FROM chapter_cache_fts;")
        let decoder = JSONDecoder()
        let rows = try db.query("SELECT data FROM books;")
        for row in rows {
            guard let json = row["data"]?.string, let data = json.data(using: .utf8),
                  let book = try? decoder.decode(Book.self, from: data) else { continue }
            try? db.run("INSERT INTO books_fts (bookUrl, name, author, kind, intro) VALUES (?, ?, ?, ?, ?);",
                        [.text(book.bookUrl), .text(book.name), .text(book.author), .text(book.kind ?? ""), .text(book.intro ?? "")])
        }
        let cached = try db.query("SELECT bookUrl, chapterIndex, title, content FROM chapter_cache;")
        for row in cached {
            guard let bookUrl = row["bookUrl"]?.string, let idx = row["chapterIndex"]?.int else { continue }
            try? db.run("INSERT INTO chapter_cache_fts (bookUrl, chapterIndex, title, content) VALUES (?, ?, ?, ?);",
                        [.text(bookUrl), .int(idx), .text(row["title"]?.string ?? ""), .text(row["content"]?.string ?? "")])
        }
    }

    /// 重建 FTS 索引（恢复备份后调用）。
    public func rebuildFTSIndexes() throws {
        try Self.rebuildFTS(db, available: ftsAvailable)
    }

    func syncBookFTS(_ book: Book) throws {
        guard ftsAvailable else { return }
        try db.run("DELETE FROM books_fts WHERE bookUrl = ?;", [.text(book.bookUrl)])
        try db.run("INSERT INTO books_fts (bookUrl, name, author, kind, intro) VALUES (?, ?, ?, ?, ?);",
                   [.text(book.bookUrl), .text(book.name), .text(book.author), .text(book.kind ?? ""), .text(book.intro ?? "")])
    }


    public static func inMemory() throws -> LegadoStore {
        try LegadoStore(path: ":memory:")
    }

    /// 应用默认数据库路径：Application Support/Legado/legado.db
    public static func defaultPath() throws -> String {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("Legado", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("legado.db").path
    }

    // MARK: - Migration

    public func migrate() throws {
        let current = try schemaVersion()
        if current > Self.schemaVersion {
            throw StorageError.execute("数据库版本 \(current) 高于应用支持的 \(Self.schemaVersion)")
        }
        if current < 1 {
            try db.exec(Self.schemaV1)
            try db.exec("PRAGMA user_version = 1;")
        }
        if (try schemaVersion()) < 2 {
            try db.exec(Self.schemaV2)
            try db.exec("PRAGMA user_version = 2;")
        }
        if (try schemaVersion()) < 3 {
            try db.exec(Self.schemaV3)
            let available = Self.installFTS(db)
            self.ftsAvailable = available
            try Self.rebuildFTS(db, available: available)
            try db.exec("PRAGMA user_version = 3;")
        } else {
            self.ftsAvailable = Self.installFTS(db)
        }
        if (try schemaVersion()) < 4 {
            try Self.migrateV4(db)
            try db.exec("PRAGMA user_version = 4;")
        }
    }

    public func schemaVersion() throws -> Int {
        let rows = try db.query("PRAGMA user_version;")
        return Int(rows.first?.values.first?.int ?? 0)
    }

    public func tableNames() throws -> [String] {
        try db.query("SELECT name FROM sqlite_master WHERE type IN ('table','view') AND name NOT LIKE 'sqlite_%' ORDER BY name;")
            .compactMap { $0["name"]?.string }
    }

    public func count(in table: String) throws -> Int {
        let allowed = Set(Self.allTables)
        guard allowed.contains(table) else { throw StorageError.execute("未知表 \(table)") }
        let rows = try db.query("SELECT COUNT(*) AS c FROM \(table);")
        return Int(rows.first?["c"]?.int ?? 0)
    }

    // MARK: - Books

    public func books() throws -> [Book] {
        let rows = try db.query("SELECT data FROM books ORDER BY durChapterTime DESC, `order` ASC, name ASC;")
        return try rows.map { try decode(Book.self, from: $0["data"]?.string) }
    }

    public func book(bookUrl: String) throws -> Book? {
        let rows = try db.query("SELECT data FROM books WHERE bookUrl = ? LIMIT 1;", [.text(bookUrl)])
        return try rows.first.map { try decode(Book.self, from: $0["data"]?.string) }
    }

    /// 同一本书的唯一约定对齐 Android：按书名+作者匹配（而不是只按 URL）。
    public func book(name: String, author: String) throws -> Book? {
        let rows = try db.query("SELECT data FROM books WHERE name = ? AND author = ? ORDER BY durChapterTime DESC, `order` ASC LIMIT 1;",
                                [.text(name), .text(author)])
        return try rows.first.map { try decode(Book.self, from: $0["data"]?.string) }
    }

    /// 历史数据里同 name+author 存在多条时，只保留最近阅读的一条并删除重复记录。
    /// 返回删除的重复记录数。会尽量保留重复记录里独有的元数据，不迁移其章节/标注（那些仍按旧 URL 归属）。
    @discardableResult
    public func deduplicateBooks() throws -> Int {
        let all = try books() // 已按 durChapterTime DESC, order ASC 排好，第一条即 keeper
        var keepers: [String: Book] = [:]
        var duplicateURLs: [String] = []
        // 本地导入的书按文件区分，即使书名与作者相同也应保留（不能被网络书源的唯一性规则误删）。
        for book in all where !book.isLocal {
            let key = "\(book.name)\u{1F}\(book.author)"
            guard var keeper = keepers[key] else { keepers[key] = book; continue }
            var changed = false
            if (keeper.coverUrl ?? "").isEmpty, let v = book.coverUrl, !v.isEmpty { keeper.coverUrl = v; changed = true }
            if (keeper.intro ?? "").isEmpty, let v = book.intro, !v.isEmpty { keeper.intro = v; changed = true }
            if (keeper.kind ?? "").isEmpty, let v = book.kind, !v.isEmpty { keeper.kind = v; changed = true }
            if (keeper.wordCount ?? "").isEmpty, let v = book.wordCount, !v.isEmpty { keeper.wordCount = v; changed = true }
            if (keeper.latestChapterTitle ?? "").isEmpty, let v = book.latestChapterTitle, !v.isEmpty { keeper.latestChapterTitle = v; changed = true }
            if keeper.group == 0 && book.group != 0 { keeper.group = book.group; changed = true }
            if changed { try saveBook(keeper); keepers[key] = keeper }
            duplicateURLs.append(book.bookUrl)
        }
        for url in duplicateURLs { try deleteBook(bookUrl: url) }
        return duplicateURLs.count
    }

    /// 原子换源：删除旧 URL 的书籍/章节/缓存记录并写入新书新目录。
    public func replaceBookAfterSourceChange(from oldBookUrl: String, to newBook: Book, chapters: [BookChapter]) throws {
        try db.transaction {
            if oldBookUrl != newBook.bookUrl {
                try db.run("DELETE FROM chapters WHERE bookUrl = ?;", [.text(oldBookUrl)])
                try db.run("DELETE FROM chapter_cache WHERE bookUrl = ?;", [.text(oldBookUrl)])
                if ftsAvailable {
                    try? db.run("DELETE FROM chapter_cache_fts WHERE bookUrl = ?;", [.text(oldBookUrl)])
                    try? db.run("DELETE FROM books_fts WHERE bookUrl = ?;", [.text(oldBookUrl)])
                }
                try db.run("DELETE FROM books WHERE bookUrl = ?;", [.text(oldBookUrl)])
            }
            try saveBook(newBook)
            try db.run("DELETE FROM chapters WHERE bookUrl = ?;", [.text(newBook.bookUrl)])
            for (idx, chapter) in chapters.enumerated() {
                let json = try encode(chapter)
                try db.run("INSERT INTO chapters (bookUrl, idx, title, url, data) VALUES (?, ?, ?, ?, ?);",
                           [.text(newBook.bookUrl), .int(Int64(idx)), .text(chapter.title), .text(chapter.url), .text(json)])
            }
        }
    }

    public func saveBook(_ book: Book) throws {
        let json = try encode(book)
        try db.run("""
            INSERT INTO books (bookUrl, name, author, origin, groupId, `order`, durChapterIndex, durChapterTime, data)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(bookUrl) DO UPDATE SET
              name=excluded.name, author=excluded.author, origin=excluded.origin, groupId=excluded.groupId,
              `order`=excluded.`order`, durChapterIndex=excluded.durChapterIndex,
              durChapterTime=excluded.durChapterTime, data=excluded.data;
            """, [.text(book.bookUrl), .text(book.name), .text(book.author), .text(book.origin), .int(book.group),
                  .int(Int64(book.order)), .int(Int64(book.durChapterIndex)), .int(book.durChapterTime), .text(json)])
    }

    public func saveBooks(_ books: [Book]) throws {
        try db.transaction { for book in books { try saveBook(book) } }
    }

    public func deleteBook(bookUrl: String) throws {
        try db.transaction {
            try db.run("DELETE FROM chapters WHERE bookUrl = ?;", [.text(bookUrl)])
            try db.run("DELETE FROM local_contents WHERE bookUrl = ?;", [.text(bookUrl)])
            try db.run("DELETE FROM chapter_cache WHERE bookUrl = ?;", [.text(bookUrl)])
            if ftsAvailable {
                try? db.run("DELETE FROM chapter_cache_fts WHERE bookUrl = ?;", [.text(bookUrl)])
                try? db.run("DELETE FROM books_fts WHERE bookUrl = ?;", [.text(bookUrl)])
            }
            try db.run("DELETE FROM books WHERE bookUrl = ?;", [.text(bookUrl)])
        }
    }

    public func updateProgress(bookUrl: String, chapterIndex: Int, chapterPos: Int, chapterTitle: String?) throws {
        guard var book = try book(bookUrl: bookUrl) else { return }
        book.durChapterIndex = chapterIndex
        book.durChapterPos = chapterPos
        book.durChapterTitle = chapterTitle ?? book.durChapterTitle
        book.durChapterTime = Int64(Date().timeIntervalSince1970 * 1000)
        try saveBook(book)
    }

    // MARK: - Chapters

    public func chapters(bookUrl: String) throws -> [BookChapter] {
        let rows = try db.query("SELECT data FROM chapters WHERE bookUrl = ? ORDER BY idx ASC;", [.text(bookUrl)])
        return try rows.map { try decode(BookChapter.self, from: $0["data"]?.string) }
    }

    public func saveChapters(bookUrl: String, _ chapters: [BookChapter]) throws {
        try db.transaction {
            try db.run("DELETE FROM chapters WHERE bookUrl = ?;", [.text(bookUrl)])
            for (idx, chapter) in chapters.enumerated() {
                let json = try encode(chapter)
                try db.run("INSERT INTO chapters (bookUrl, idx, title, url, data) VALUES (?, ?, ?, ?, ?);",
                           [.text(bookUrl), .int(Int64(idx)), .text(chapter.title), .text(chapter.url), .text(json)])
            }
        }
    }

    public func deleteChapters(bookUrl: String) throws {
        try db.run("DELETE FROM chapters WHERE bookUrl = ?;", [.text(bookUrl)])
    }

    // MARK: - Local book contents (Phase 3)

    /// 本地书章节正文（TXT/EPUB 导入时写入纯文本或 XHTML 片段）。
    public func localContent(bookUrl: String, index: Int) throws -> String? {
        let rows = try db.query("SELECT content FROM local_contents WHERE bookUrl = ? AND idx = ? LIMIT 1;",
                                [.text(bookUrl), .int(Int64(index))])
        return rows.first?["content"]?.string
    }

    public func localContents(bookUrl: String) throws -> [Int: String] {
        let rows = try db.query("SELECT idx, content FROM local_contents WHERE bookUrl = ? ORDER BY idx ASC;", [.text(bookUrl)])
        var result: [Int: String] = [:]
        for row in rows {
            if let idx = row["idx"]?.int, let content = row["content"]?.string {
                result[Int(idx)] = content
            }
        }
        return result
    }

    public func saveLocalContents(bookUrl: String, contents: [String]) throws {
        try db.transaction {
            try db.run("DELETE FROM local_contents WHERE bookUrl = ?;", [.text(bookUrl)])
            for (index, content) in contents.enumerated() {
                try db.run("INSERT INTO local_contents (bookUrl, idx, content) VALUES (?, ?, ?);",
                           [.text(bookUrl), .int(Int64(index)), .text(content)])
            }
        }
    }

    // MARK: - Book groups

    public func bookGroups() throws -> [BookGroup] {
        let rows = try db.query("SELECT data FROM book_groups ORDER BY `order` ASC, groupId ASC;")
        return try rows.map { try decode(BookGroup.self, from: $0["data"]?.string) }
    }

    public func saveBookGroup(_ group: BookGroup) throws {
        let json = try encode(group)
        try db.run("""
            INSERT INTO book_groups (groupId, groupName, `order`, show, data) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(groupId) DO UPDATE SET groupName=excluded.groupName, `order`=excluded.`order`, show=excluded.show, data=excluded.data;
            """, [.int(group.groupId), .text(group.groupName), .int(Int64(group.order)), .int(group.show ? 1 : 0), .text(json)])
    }

    public func saveBookGroups(_ groups: [BookGroup]) throws {
        try db.transaction { for group in groups { try saveBookGroup(group) } }
    }

    /// 删除分组：组内书籍回到「全部」（groupId = 0）。
    public func deleteBookGroup(groupId: Int64) throws {
        try db.transaction {
            try db.run("DELETE FROM book_groups WHERE groupId = ?;", [.int(groupId)])
            for var book in try books() where book.group == groupId {
                book.group = 0
                try saveBook(book)
            }
        }
    }

    public func setBookGroup(bookUrls: [String], groupId: Int64) throws {
        try db.transaction {
            for url in bookUrls {
                guard var book = try book(bookUrl: url) else { continue }
                book.group = groupId
                try saveBook(book)
            }
        }
    }

    // MARK: - Book sources

    public func bookSources() throws -> [BookSource] {
        let rows = try db.query("SELECT data FROM book_sources ORDER BY customOrder ASC, name ASC;")
        return try rows.map { try decode(BookSource.self, from: $0["data"]?.string) }
    }

    public func saveBookSource(_ source: BookSource) throws {
        let json = try encode(source)
        try db.run("""
            INSERT INTO book_sources (bookSourceUrl, name, groupName, enabled, customOrder, data)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(bookSourceUrl) DO UPDATE SET
              name=excluded.name, groupName=excluded.groupName, enabled=excluded.enabled,
              customOrder=excluded.customOrder, data=excluded.data;
            """, [.text(source.bookSourceUrl), .text(source.bookSourceName), .text(source.bookSourceGroup ?? ""),
                  .int(source.enabled ? 1 : 0), .int(Int64(source.customOrder)), .text(json)])
    }

    public func saveBookSources(_ sources: [BookSource]) throws {
        try db.transaction { for source in sources { try saveBookSource(source) } }
    }

    /// 批量更新书源排序（单事务，仅改 customOrder 列与 data JSON 内的对应字段，不重编码整条书源）。
    /// 用于书源列表拖拽排序：一次移动可能影响成百上千条，逐条 `saveBookSource` 会反复编码大 JSON。
    public func updateBookSourceOrders(_ orders: [String: Int]) throws {
        guard !orders.isEmpty else { return }
        try db.transaction {
            for (url, order) in orders {
                try db.run(
                    "UPDATE book_sources SET customOrder = ?, data = json_set(data, '$.customOrder', ?) WHERE bookSourceUrl = ?;",
                    [.int(Int64(order)), .int(Int64(order)), .text(url)]
                )
            }
        }
    }

    public func deleteBookSources(_ urls: [String]) throws {
        try db.transaction { for url in urls { try db.run("DELETE FROM book_sources WHERE bookSourceUrl = ?;", [.text(url)]) } }
    }

    // MARK: - Replace rules

    public func replaceRules() throws -> [ReplaceRule] {
        let rows = try db.query("SELECT data FROM replace_rules ORDER BY id ASC;")
        return try rows.map { try decode(ReplaceRule.self, from: $0["data"]?.string) }
    }

    public func saveReplaceRule(_ rule: ReplaceRule) throws {
        let json = try encode(rule)
        try db.run("""
            INSERT INTO replace_rules (id, name, enabled, data) VALUES (?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name=excluded.name, enabled=excluded.enabled, data=excluded.data;
            """, [.int(rule.id), .text(rule.name), .int(rule.isEnabled ? 1 : 0), .text(json)])
    }

    public func deleteReplaceRule(id: Int64) throws {
        try db.run("DELETE FROM replace_rules WHERE id = ?;", [.int(id)])
    }

    // MARK: - Highlight rules

    public func highlightRules() throws -> [HighlightRule] {
        let rows = try db.query("SELECT data FROM highlight_rules ORDER BY id ASC;")
        return try rows.map { try decode(HighlightRule.self, from: $0["data"]?.string) }
    }

    public func saveHighlightRule(_ rule: HighlightRule) throws {
        let json = try encode(rule)
        try db.run("""
            INSERT INTO highlight_rules (id, data) VALUES (?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.int(rule.id), .text(json)])
    }

    public func deleteHighlightRule(id: Int64) throws {
        try db.run("DELETE FROM highlight_rules WHERE id = ?;", [.int(id)])
    }

    // MARK: - HTTP TTS engines

    public func httpTTSEngines() throws -> [HttpTTS] {
        let rows = try db.query("SELECT data FROM httpTTS ORDER BY id ASC;")
        return try rows.map { try decode(HttpTTS.self, from: $0["data"]?.string) }
    }

    public func saveHttpTTS(_ engine: HttpTTS) throws {
        let json = try encode(engine)
        try db.run("""
            INSERT INTO httpTTS (id, data) VALUES (?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.int(Int64(engine.id)), .text(json)])
    }

    public func deleteHttpTTS(id: Int64) throws {
        try db.run("DELETE FROM httpTTS WHERE id = ?;", [.int(id)])
    }

    // MARK: - Highlights / bookmarks / memos

    public func highlights(bookUrl: String) throws -> [BookHighlight] {
        let rows = try db.query("SELECT data FROM highlights WHERE bookUrl = ? ORDER BY chapterIndex ASC, chapterPos ASC;", [.text(bookUrl)])
        return try rows.map { try decode(BookHighlight.self, from: $0["data"]?.string) }
    }

    public func saveHighlight(_ highlight: BookHighlight) throws {
        let id = highlight.id ?? "\(highlight.bookUrl)|\(highlight.chapterIndex)|\(highlight.chapterPos)|\(highlight.chapterPosEnd)"
        let json = try encode(highlight)
        try db.run("""
            INSERT INTO highlights (id, bookUrl, chapterIndex, chapterPos, data) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.text(id), .text(highlight.bookUrl), .int(Int64(highlight.chapterIndex)), .int(Int64(highlight.chapterPos)), .text(json)])
    }

    public func deleteHighlight(id: String) throws {
        try db.run("DELETE FROM highlights WHERE id = ?;", [.text(id)])
    }

    public func bookmarks(bookUrl: String? = nil) throws -> [Bookmark] {
        let rows: [[String: SQLValue]]
        if let bookUrl {
            rows = try db.query("SELECT data FROM bookmarks WHERE bookUrl = ? ORDER BY chapterIndex ASC, chapterPos ASC;", [.text(bookUrl)])
        } else {
            rows = try db.query("SELECT data FROM bookmarks ORDER BY chapterIndex DESC;")
        }
        return try rows.map { try decode(Bookmark.self, from: $0["data"]?.string) }
    }

    public func saveBookmark(_ bookmark: Bookmark) throws {
        let id = bookmark.id
        let json = try encode(bookmark)
        try db.run("""
            INSERT INTO bookmarks (id, bookUrl, chapterIndex, chapterPos, data) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.text(id), .text(bookmark.bookUrl ?? ""), .int(Int64(bookmark.chapterIndex)), .int(Int64(bookmark.chapterPos)), .text(json)])
    }

    public func deleteBookmark(id: String) throws {
        try db.run("DELETE FROM bookmarks WHERE id = ?;", [.text(id)])
    }

    public func memo(bookUrl: String) throws -> BookMemo? {
        let rows = try db.query("SELECT data FROM book_memos WHERE bookUrl = ? LIMIT 1;", [.text(bookUrl)])
        return try rows.first.map { try decode(BookMemo.self, from: $0["data"]?.string) }
    }

    public func saveMemo(_ memo: BookMemo) throws {
        let json = try encode(memo)
        try db.run("""
            INSERT INTO book_memos (bookUrl, content, updatedAt, data) VALUES (?, ?, ?, ?)
            ON CONFLICT(bookUrl) DO UPDATE SET content=excluded.content, updatedAt=excluded.updatedAt, data=excluded.data;
            """, [.text(memo.bookUrl), .text(memo.content), .int(memo.updatedAt), .text(json)])
    }

    // MARK: - Search history / cache

    public func searchHistory(limit: Int = 30) throws -> [String] {
        try db.query("SELECT keyword FROM search_keywords ORDER BY time DESC LIMIT ?;", [.int(Int64(limit))])
            .compactMap { $0["keyword"]?.string }
    }

    public func addSearchHistory(_ keyword: String) throws {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try db.run("""
            INSERT INTO search_keywords (keyword, time) VALUES (?, ?)
            ON CONFLICT(keyword) DO UPDATE SET time=excluded.time;
            """, [.text(trimmed), .int(Int64(Date().timeIntervalSince1970 * 1000))])
    }

    public func clearSearchHistory() throws {
        try db.run("DELETE FROM search_keywords;")
    }

    public func cache(key: String) throws -> String? {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let rows = try db.query("SELECT value, expiresAt FROM caches WHERE key = ? LIMIT 1;", [.text(key)])
        guard let row = rows.first, let value = row["value"]?.string else { return nil }
        if let expires = row["expiresAt"]?.int, expires > 0, expires < now {
            try db.run("DELETE FROM caches WHERE key = ?;", [.text(key)])
            return nil
        }
        return value
    }

    public func setCache(key: String, value: String, expiresAt: Int64 = 0) throws {
        try db.run("""
            INSERT INTO caches (key, value, expiresAt) VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value=excluded.value, expiresAt=excluded.expiresAt;
            """, [.text(key), .text(value), .int(expiresAt)])
    }

    // MARK: - RSS sources

    public func rssSources() throws -> [RssSource] {
        let rows = try db.query("SELECT data FROM rssSources;")
        let sources = try rows.map { try decode(RssSource.self, from: $0["data"]?.string) }
        return sources.sorted {
            if $0.customOrder != $1.customOrder { return $0.customOrder < $1.customOrder }
            return $0.sourceName.localizedCompare($1.sourceName) == .orderedAscending
        }
    }

    public func saveRssSource(_ source: RssSource) throws {
        let json = try encode(source)
        try db.run("""
            INSERT INTO rssSources (sourceUrl, data) VALUES (?, ?)
            ON CONFLICT(sourceUrl) DO UPDATE SET data=excluded.data;
            """, [.text(source.sourceUrl), .text(json)])
    }

    public func saveRssSources(_ sources: [RssSource]) throws {
        try db.transaction { for source in sources { try saveRssSource(source) } }
    }

    /// 删除订阅源并级联删除其文章缓存、收藏与阅读记录（对齐 Android `SourceHelp.deleteRssSources`）。
    public func deleteRssSources(_ urls: [String]) throws {
        try db.transaction {
            for url in urls {
                let articles = try rssArticles(origin: url)
                for article in articles {
                    try db.run("DELETE FROM rssArticles WHERE id = ?;", [.text(article.id)])
                }
                let records = try rssReadRecords(origin: url)
                for record in records {
                    try db.run("DELETE FROM rssReadRecords WHERE id = ?;", [.text(record.id)])
                }
                let stars = try rssStars().filter { $0.origin == url }
                for star in stars {
                    try db.run("DELETE FROM rssStars WHERE id = ?;", [.text(star.id)])
                }
                try db.run("DELETE FROM rssSources WHERE sourceUrl = ?;", [.text(url)])
            }
        }
    }

    // MARK: - RSS articles

    public func rssArticles(origin: String? = nil, sort: String? = nil) throws -> [RssArticle] {
        let rows = try db.query("SELECT data FROM rssArticles;")
        var articles = try rows.map { try decode(RssArticle.self, from: $0["data"]?.string) }
        if let origin { articles = articles.filter { $0.origin == origin } }
        if let sort { articles = articles.filter { $0.sort == sort } }
        return articles.sorted { a, b in
            if a.order != b.order { return a.order > b.order }
            if a.savedAt != b.savedAt { return a.savedAt > b.savedAt }
            return a.title.localizedCompare(b.title) == .orderedAscending
        }
    }

    public func rssArticle(id: String) throws -> RssArticle? {
        let rows = try db.query("SELECT data FROM rssArticles WHERE id = ? LIMIT 1;", [.text(id)])
        return try rows.first.map { try decode(RssArticle.self, from: $0["data"]?.string) }
    }

    public func rssArticle(origin: String, link: String, sort: String) throws -> RssArticle? {
        try rssArticle(id: "\(origin)|\(link)|\(sort)")
    }

    /// 保存文章。`mergeExisting` 为 true（刷新列表时）保留已有已读状态、正文缓存与收藏分组，避免刷新覆盖。
    public func saveRssArticle(_ article: RssArticle, mergeExisting: Bool = true) throws {
        var target = article
        if mergeExisting, let existing = try rssArticle(id: article.id) {
            target.read = existing.read || article.read
            if target.content == nil || target.content?.isEmpty == true { target.content = existing.content }
            if target.durPos == 0 { target.durPos = existing.durPos }
            if target.group == "默认分组", existing.group != "默认分组" { target.group = existing.group }
            if target.savedAt == 0 { target.savedAt = existing.savedAt }
        }
        let json = try encode(target)
        try db.run("""
            INSERT INTO rssArticles (id, origin, savedAt, sizeBytes, data) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
              origin=excluded.origin, savedAt=excluded.savedAt, sizeBytes=excluded.sizeBytes, data=excluded.data;
            """, [.text(target.id), .text(target.origin), .int(target.savedAt), .int(Int64(target.cacheByteSize)), .text(json)])
    }

    public func saveRssArticles(_ articles: [RssArticle], mergeExisting: Bool = true) throws {
        try db.transaction {
            for article in articles { try saveRssArticle(article, mergeExisting: mergeExisting) }
        }
    }

    public func deleteRssArticle(id: String) throws {
        try db.run("DELETE FROM rssArticles WHERE id = ?;", [.text(id)])
    }

    /// 更新文章正文（缓存正文到 `rssArticles`），文章不存在时返回 nil。
    public func updateRssArticleContent(id: String, content: String) throws -> RssArticle? {
        guard var article = try rssArticle(id: id) else { return nil }
        article.content = content
        article.savedAt = article.savedAt > 0 ? article.savedAt : Int64(Date().timeIntervalSince1970 * 1000)
        try saveRssArticle(article, mergeExisting: false)
        return article
    }

    /// 手动清理文章缓存（全部或指定源），收藏与阅读记录不受影响；返回清理条数。
    @discardableResult
    public func clearRssArticles(origin: String? = nil) throws -> Int {
        if let origin {
            let ids = try rssArticles(origin: origin).map(\.id)
            try db.transaction {
                for id in ids { try db.run("DELETE FROM rssArticles WHERE id = ?;", [.text(id)]) }
            }
            return ids.count
        }
        let count = try self.count(in: "rssArticles")
        try db.run("DELETE FROM rssArticles;")
        return count
    }

    /// 标记文章已读/未读，并同步 `rssReadRecords`；`record` 为 false 时只置已读不写阅读记录（订阅源关闭「记录阅读」）。
    public func markRssRead(_ article: RssArticle, read: Bool, nowMillis: Int64, record: Bool = true) throws -> RssArticle {
        var target = try rssArticle(id: article.id) ?? article
        target.read = read
        try saveRssArticle(target, mergeExisting: false)
        if read {
            if record {
                var record = target.toRecord(readTime: nowMillis)
                record.read = true
                try saveRssReadRecord(record)
            }
        } else {
            try db.run("DELETE FROM rssReadRecords WHERE id = ?;", [.text(article.link)])
        }
        return target
    }

    // MARK: - RSS stars

    public func rssStars() throws -> [RssStar] {
        let rows = try db.query("SELECT data FROM rssStars;")
        let stars = try rows.map { try decode(RssStar.self, from: $0["data"]?.string) }
        return stars.sorted { a, b in
            if a.starTime != b.starTime { return a.starTime > b.starTime }
            return a.title.localizedCompare(b.title) == .orderedAscending
        }
    }

    public func rssStar(origin: String, link: String) throws -> RssStar? {
        let rows = try db.query("SELECT data FROM rssStars WHERE id = ? LIMIT 1;", [.text("\(origin)|\(link)")])
        return try rows.first.map { try decode(RssStar.self, from: $0["data"]?.string) }
    }

    public func saveRssStar(_ star: RssStar) throws {
        let json = try encode(star)
        try db.run("""
            INSERT INTO rssStars (id, data) VALUES (?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.text(star.id), .text(json)])
    }

    public func deleteRssStar(origin: String, link: String) throws {
        try db.run("DELETE FROM rssStars WHERE id = ?;", [.text("\(origin)|\(link)")])
    }

    // MARK: - RSS read records

    public func rssReadRecords(origin: String? = nil) throws -> [RssReadRecord] {
        let rows = try db.query("SELECT data FROM rssReadRecords;")
        var records = try rows.map { try decode(RssReadRecord.self, from: $0["data"]?.string) }
        if let origin { records = records.filter { $0.origin == origin } }
        return records.sorted { a, b in
            let ta = a.readTime ?? 0, tb = b.readTime ?? 0
            if ta != tb { return ta > tb }
            return a.id < b.id
        }
    }

    public func saveRssReadRecord(_ record: RssReadRecord) throws {
        let json = try encode(record)
        try db.run("""
            INSERT INTO rssReadRecords (id, data) VALUES (?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.text(record.id), .text(json)])
    }

    @discardableResult
    public func clearRssReadRecords(origin: String? = nil) throws -> Int {
        if let origin {
            let ids = try rssReadRecords(origin: origin).map(\.id)
            try db.transaction {
                for id in ids { try db.run("DELETE FROM rssReadRecords WHERE id = ?;", [.text(id)]) }
            }
            return ids.count
        }
        let count = try self.count(in: "rssReadRecords")
        try db.run("DELETE FROM rssReadRecords;")
        return count
    }

    // MARK: - RSS cache governance

    public func rssCacheStats() throws -> RssCacheStats {
        let articles = try rssArticles()
        let stars = try rssStars()
        let records = try rssReadRecords()
        var perSource: [String: Int] = [:]
        var totalBytes = 0
        for article in articles {
            perSource[article.origin, default: 0] += 1
            totalBytes += article.cacheByteSize
        }
        return RssCacheStats(
            articleCount: articles.count, totalBytes: totalBytes,
            readRecordCount: records.count, starredCount: stars.count, perSourceCounts: perSource
        )
    }

    /// 按策略裁剪文章缓存与阅读记录（TTL → 每源上限 → 全局上限 → 总字节上限），收藏文章永不裁剪。
    @discardableResult
    public func pruneRssCache(
        policy: RssCachePolicy = .default,
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> RssCachePrunePlan {
        let articles = try rssArticles()
        let starredKeys = Set(try rssStars().map(\.starKey))
        let records = try rssReadRecords()
        let plan = RssCachePruner.plan(
            articles: articles, starredKeys: starredKeys, readRecords: records,
            policy: policy, nowMillis: nowMillis
        )
        try db.transaction {
            for id in plan.articleIDsToRemove {
                try db.run("DELETE FROM rssArticles WHERE id = ?;", [.text(id)])
            }
            for id in plan.readRecordIDsToRemove {
                try db.run("DELETE FROM rssReadRecords WHERE id = ?;", [.text(id)])
            }
        }
        return plan
    }

    // MARK: - Rule subscriptions

    public func ruleSubs() throws -> [RuleSub] {
        let rows = try db.query("SELECT data FROM ruleSubs;")
        let subs = try rows.map { try decode(RuleSub.self, from: $0["data"]?.string) }
        return subs.sorted {
            if $0.customOrder != $1.customOrder { return $0.customOrder < $1.customOrder }
            return $0.id < $1.id
        }
    }

    public func saveRuleSub(_ sub: RuleSub) throws {
        let json = try encode(sub)
        try db.run("""
            INSERT INTO ruleSubs (id, data) VALUES (?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.int(sub.id), .text(json)])
    }

    public func deleteRuleSub(id: Int64) throws {
        try db.run("DELETE FROM ruleSubs WHERE id = ?;", [.int(id)])
    }

    // MARK: - Dictionary rules

    public func dictRules() throws -> [DictRule] {
        let rows = try db.query("SELECT data FROM dictRules;")
        let rules = try rows.map { try decode(DictRule.self, from: $0["data"]?.string) }
        return rules.sorted {
            if $0.sortNumber != $1.sortNumber { return $0.sortNumber < $1.sortNumber }
            return $0.id < $1.id
        }
    }

    public func saveDictRule(_ rule: DictRule) throws {
        let json = try encode(rule)
        try db.run("""
            INSERT INTO dictRules (id, data) VALUES (?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.int(rule.id), .text(json)])
    }

    public func deleteDictRule(id: Int64) throws {
        try db.run("DELETE FROM dictRules WHERE id = ?;", [.int(id)])
    }

    // MARK: - TXT TOC rules

    public func txtTocRules() throws -> [TxtTocRule] {
        let rows = try db.query("SELECT data FROM txtTocRules;")
        let rules = try rows.map { try decode(TxtTocRule.self, from: $0["data"]?.string) }
        return rules.sorted {
            if $0.serialNumber != $1.serialNumber { return $0.serialNumber < $1.serialNumber }
            return $0.id < $1.id
        }
    }

    public func saveTxtTocRule(_ rule: TxtTocRule) throws {
        let json = try encode(rule)
        try db.run("""
            INSERT INTO txtTocRules (id, data) VALUES (?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.int(rule.id), .text(json)])
    }

    public func deleteTxtTocRule(id: Int64) throws {
        try db.run("DELETE FROM txtTocRules WHERE id = ?;", [.int(id)])
    }

    // MARK: - Generic JSON collections

    public func loadJSON<T: Decodable>(_ type: T.Type, table: String, where clause: String? = nil, _ params: [SQLValue] = []) throws -> [T] {
        guard Self.allTables.contains(table) else { throw StorageError.execute("未知表 \(table)") }
        let sql = "SELECT data FROM \(table)" + (clause.map { " WHERE \($0)" } ?? "") + ";"
        return try db.query(sql, params).map { try decode(type, from: $0["data"]?.string) }
    }

    public func replaceJSON<T: Encodable>(table: String, values: [T]) throws {
        guard Self.allTables.contains(table) else { throw StorageError.execute("未知表 \(table)") }
        try db.transaction {
            try db.run("DELETE FROM \(table);")
            for value in values {
                try db.run("INSERT INTO \(table) (data) VALUES (?);", [.text(try encode(value))])
            }
        }
    }

    public func execute(_ sql: String, _ params: [SQLValue] = []) throws {
        try db.run(sql, params)
    }

    public func query(_ sql: String, _ params: [SQLValue] = []) throws -> [[String: SQLValue]] {
        try db.query(sql, params)
    }

    /// 清空全部业务数据（恢复备份前使用），保留 schema。
    public func clearAllData() throws {
        try db.transaction {
            for table in Self.allTables where table != "book_sources_part" {
                try db.run("DELETE FROM \(table);")
            }
        }
        if ftsAvailable {
            try? db.exec("DELETE FROM books_fts;")
            try? db.exec("DELETE FROM chapter_cache_fts;")
        }
    }

    // MARK: - Encoding

    func encode<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        guard let string = String(data: data, encoding: .utf8) else { throw StorageError.decode("UTF-8 编码失败") }
        return string
    }

    func decode<T: Decodable>(_ type: T.Type, from string: String?) throws -> T {
        guard let string, let data = string.data(using: .utf8) else { throw StorageError.decode("空数据") }
        do { return try decoder.decode(type, from: data) } catch { throw StorageError.decode("\(T.self): \(error)") }
    }

    // MARK: - Schema

    public static let allTables: [String] = [
        "books", "book_groups", "book_sources", "chapters", "local_contents", "replace_rules", "highlight_rules",
        "highlights", "book_memos", "bookmarks", "readRecord", "search_keywords", "caches",
        "cookies", "servers", "ruleSubs", "auto_task_rules", "rssSources", "rssArticles",
        "rssReadRecords", "rssStars", "txtTocRules", "dictRules", "keyboardAssists", "httpTTS",
        "searchBooks", "bookSourceCheckStates", "book_sources_part",
        "source_variables", "auto_task_logs", "chapter_cache"
    ]

    /// 可转储/恢复的实体表（不含视图与 FTS 虚表）。
    public static let dumpableTables: [String] = allTables.filter { $0 != "book_sources_part" }

    private static let schemaV1 = """
    CREATE TABLE IF NOT EXISTS books (
      bookUrl TEXT PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      author TEXT NOT NULL DEFAULT '',
      origin TEXT NOT NULL DEFAULT '',
      groupId INTEGER NOT NULL DEFAULT 0,
      `order` INTEGER NOT NULL DEFAULT 0,
      durChapterIndex INTEGER NOT NULL DEFAULT 0,
      durChapterTime INTEGER NOT NULL DEFAULT 0,
      data TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_books_group ON books(groupId);
    CREATE INDEX IF NOT EXISTS idx_books_time ON books(durChapterTime DESC);

    CREATE TABLE IF NOT EXISTS book_groups (
      groupId INTEGER PRIMARY KEY,
      groupName TEXT NOT NULL DEFAULT '',
      `order` INTEGER NOT NULL DEFAULT 0,
      show INTEGER NOT NULL DEFAULT 1,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS book_sources (
      bookSourceUrl TEXT PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      groupName TEXT NOT NULL DEFAULT '',
      enabled INTEGER NOT NULL DEFAULT 1,
      customOrder INTEGER NOT NULL DEFAULT 0,
      data TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_sources_enabled ON book_sources(enabled, customOrder);

    CREATE TABLE IF NOT EXISTS chapters (
      bookUrl TEXT NOT NULL,
      idx INTEGER NOT NULL,
      title TEXT NOT NULL DEFAULT '',
      url TEXT NOT NULL DEFAULT '',
      data TEXT NOT NULL,
      PRIMARY KEY (bookUrl, idx)
    );

    CREATE TABLE IF NOT EXISTS replace_rules (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL DEFAULT '',
      enabled INTEGER NOT NULL DEFAULT 1,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS highlight_rules (
      id INTEGER PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS highlights (
      id TEXT PRIMARY KEY,
      bookUrl TEXT NOT NULL,
      chapterIndex INTEGER NOT NULL DEFAULT 0,
      chapterPos INTEGER NOT NULL DEFAULT 0,
      data TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_highlights_book ON highlights(bookUrl, chapterIndex);

    CREATE TABLE IF NOT EXISTS book_memos (
      bookUrl TEXT PRIMARY KEY,
      content TEXT NOT NULL DEFAULT '',
      updatedAt INTEGER NOT NULL DEFAULT 0,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS bookmarks (
      id TEXT PRIMARY KEY,
      bookUrl TEXT NOT NULL DEFAULT '',
      chapterIndex INTEGER NOT NULL DEFAULT 0,
      chapterPos INTEGER NOT NULL DEFAULT 0,
      data TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_bookmarks_book ON bookmarks(bookUrl, chapterIndex);

    CREATE TABLE IF NOT EXISTS readRecord (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      bookName TEXT NOT NULL DEFAULT '',
      deviceId TEXT NOT NULL DEFAULT 'local',
      lastRead INTEGER NOT NULL DEFAULT 0,
      readTime INTEGER NOT NULL DEFAULT 0,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS search_keywords (
      keyword TEXT PRIMARY KEY,
      time INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE IF NOT EXISTS caches (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL DEFAULT '',
      expiresAt INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE IF NOT EXISTS cookies (
      url TEXT PRIMARY KEY,
      cookie TEXT NOT NULL DEFAULT '',
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS servers (
      id INTEGER PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS ruleSubs (
      id INTEGER PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS auto_task_rules (
      id INTEGER PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS rssSources (
      sourceUrl TEXT PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS rssArticles (
      id TEXT PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS rssReadRecords (
      id TEXT PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS rssStars (
      id TEXT PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS txtTocRules (
      id INTEGER PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS dictRules (
      id INTEGER PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS keyboardAssists (
      id INTEGER PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS httpTTS (
      id INTEGER PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS searchBooks (
      id TEXT PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS bookSourceCheckStates (
      bookSourceUrl TEXT PRIMARY KEY,
      data TEXT NOT NULL
    );

    CREATE VIEW IF NOT EXISTS book_sources_part AS
      SELECT bookSourceUrl, name, groupName, enabled, customOrder FROM book_sources;
    """

    /// v2：本地书章节正文（Phase 3）。
    private static let schemaV2 = """
    CREATE TABLE IF NOT EXISTS local_contents (
      bookUrl TEXT NOT NULL,
      idx INTEGER NOT NULL,
      content TEXT NOT NULL DEFAULT '',
      PRIMARY KEY (bookUrl, idx)
    );
    """

    /// v3：Phase 6 源变量缓存、自动任务日志、章节缓存（FTS 虚表单独容错创建）。
    private static let schemaV3 = """
    CREATE TABLE IF NOT EXISTS source_variables (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL DEFAULT '',
      expiresAt INTEGER NOT NULL DEFAULT 0,
      updatedAt INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE IF NOT EXISTS auto_task_logs (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      taskId INTEGER NOT NULL DEFAULT 0,
      taskName TEXT NOT NULL DEFAULT '',
      success INTEGER NOT NULL DEFAULT 1,
      message TEXT NOT NULL DEFAULT '',
      log TEXT NOT NULL DEFAULT '',
      runAt INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX IF NOT EXISTS idx_auto_task_logs_run ON auto_task_logs(runAt DESC);
    CREATE TABLE IF NOT EXISTS chapter_cache (
      bookUrl TEXT NOT NULL,
      chapterIndex INTEGER NOT NULL,
      title TEXT NOT NULL DEFAULT '',
      content TEXT NOT NULL DEFAULT '',
      sizeBytes INTEGER NOT NULL DEFAULT 0,
      updatedAt INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (bookUrl, chapterIndex)
    );
    CREATE INDEX IF NOT EXISTS idx_chapter_cache_updated ON chapter_cache(updatedAt ASC);
    """

    /// FTS5 虚表（trigram 分词支持中文子串；不可用时回退 LIKE）。
    private static let ftsSchema: [String] = [
        "CREATE VIRTUAL TABLE IF NOT EXISTS books_fts USING fts5(bookUrl UNINDEXED, name, author, kind, intro, tokenize='trigram');",
        "CREATE VIRTUAL TABLE IF NOT EXISTS chapter_cache_fts USING fts5(bookUrl UNINDEXED, chapterIndex UNINDEXED, title, content, tokenize='trigram');"
    ]

    /// v4：RSS 文章缓存治理所需的索引与冗余列（Phase 7）。
    /// `rssArticles` 旧表仅 id/data，增量加列 `origin` / `savedAt` / `sizeBytes`（容错、幂等）。
    private static let schemaV4 = """
    CREATE INDEX IF NOT EXISTS idx_rss_articles_origin ON rssArticles(origin, savedAt DESC);
    """

    private static func migrateV4(_ db: SQLiteConnection) throws {
        try addColumnIfMissing(db, table: "rssArticles", column: "origin", definition: "TEXT NOT NULL DEFAULT ''")
        try addColumnIfMissing(db, table: "rssArticles", column: "savedAt", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfMissing(db, table: "rssArticles", column: "sizeBytes", definition: "INTEGER NOT NULL DEFAULT 0")
        // 旧数据回填：从 JSON data 解析 origin / savedAt（order 回退），保证裁剪按真实源/时间生效。
        let rows = try db.query("SELECT id, data FROM rssArticles WHERE origin = '' OR savedAt = 0;")
        let decoder = JSONDecoder()
        for row in rows {
            guard let id = row["id"]?.string, let json = row["data"]?.string,
                  let data = json.data(using: .utf8),
                  let article = try? decoder.decode(RssArticle.self, from: data) else { continue }
            let savedAt = article.savedAt > 0 ? article.savedAt : max(0, article.order)
            try db.run(
                "UPDATE rssArticles SET origin = ?, savedAt = ?, sizeBytes = ? WHERE id = ?;",
                [.text(article.origin), .int(savedAt), .int(Int64(article.cacheByteSize)), .text(id)]
            )
        }
        try db.exec(schemaV4)
    }

    private static func addColumnIfMissing(_ db: SQLiteConnection, table: String, column: String, definition: String) throws {
        let columns = try db.query("PRAGMA table_info(\(table));").compactMap { $0["name"]?.string }
        guard !columns.contains(column) else { return }
        try db.exec("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
    }
}
