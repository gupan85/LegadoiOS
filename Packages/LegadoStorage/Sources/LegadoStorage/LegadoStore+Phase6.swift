import Foundation
import LegadoCore

// MARK: - 备份用表转储/恢复值

public enum BackupSQLValue: Codable, Sendable, Hashable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
}

/// 单表快照：列名 + 行（按列顺序的值数组），用于备份/恢复与数据库 diff 校验。
public struct TableSnapshot: Codable, Sendable, Hashable {
    public var table: String
    public var columns: [String]
    public var rows: [[BackupSQLValue]]

    public init(table: String, columns: [String], rows: [[BackupSQLValue]]) {
        self.table = table
        self.columns = columns
        self.rows = rows
    }
}

// MARK: - Phase 6 存储扩展

extension LegadoStore {

    // MARK: 通用表转储 / 恢复

    public func dumpTable(_ table: String) throws -> TableSnapshot {
        guard Self.dumpableTables.contains(table) else { throw StorageError.execute("未知表 \(table)") }
        let columns = try db.query("PRAGMA table_info(\"\(table)\");").compactMap { $0["name"]?.string }
        let rows = try db.query("SELECT * FROM \"\(table)\" ORDER BY rowid;")
        let encodedRows: [[BackupSQLValue]] = rows.map { row in
            columns.map { column in
                switch row[column] ?? .null {
                case .null: return .null
                case .int(let value): return .int(value)
                case .double(let value): return .double(value)
                case .text(let value): return .text(value)
                }
            }
        }
        return TableSnapshot(table: table, columns: columns, rows: encodedRows)
    }

    public func dumpTables(_ tables: [String]) throws -> [TableSnapshot] {
        try tables.map { try dumpTable($0) }
    }

    public func dumpAllTables() throws -> [TableSnapshot] {
        try Self.dumpableTables.map { try dumpTable($0) }
    }

    /// 用快照整体替换某张表（先清空再插入；列按名称匹配当前 schema）。
    public func restoreTable(_ snapshot: TableSnapshot) throws {
        guard Self.dumpableTables.contains(snapshot.table) else { throw StorageError.execute("未知表 \(snapshot.table)") }
        let validColumns = Set(try db.query("PRAGMA table_info(\"\(snapshot.table)\");").compactMap { $0["name"]?.string })
        let kept = snapshot.columns.enumerated().filter { validColumns.contains($0.element) }
        guard !kept.isEmpty else { return }
        let columns = kept.map(\.element)
        let columnList = columns.map { "\"\($0)\"" }.joined(separator: ", ")
        let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
        try db.transaction {
            try db.run("DELETE FROM \"\(snapshot.table)\";")
            for row in snapshot.rows {
                var params: [SQLValue] = []
                params.reserveCapacity(kept.count)
                for (sourceIndex, _) in kept {
                    let value: BackupSQLValue = sourceIndex < row.count ? row[sourceIndex] : .null
                    switch value {
                    case .null: params.append(.null)
                    case .int(let v): params.append(.int(v))
                    case .double(let v): params.append(.double(v))
                    case .text(let v): params.append(.text(v))
                    }
                }
                try db.run("INSERT INTO \"\(snapshot.table)\" (\(columnList)) VALUES (\(placeholders));", params)
            }
        }
    }

    public func restoreTables(_ snapshots: [TableSnapshot]) throws {
        for snapshot in snapshots {
            try restoreTable(snapshot)
        }
        try rebuildFTSIndexes()
    }

    // MARK: Cookies

    public func cookies() throws -> [CookieRecord] {
        try db.query("SELECT url, cookie FROM cookies ORDER BY url ASC;").compactMap { row in
            guard let url = row["url"]?.string, let cookie = row["cookie"]?.string else { return nil }
            return CookieRecord(url: url, cookie: cookie)
        }
    }

    public func saveCookie(_ record: CookieRecord) throws {
        let json = try encode(record)
        try db.run("""
            INSERT INTO cookies (url, cookie, data) VALUES (?, ?, ?)
            ON CONFLICT(url) DO UPDATE SET cookie=excluded.cookie, data=excluded.data;
            """, [.text(record.url), .text(record.cookie), .text(json)])
    }

    public func saveCookies(_ records: [CookieRecord]) throws {
        try db.transaction { for record in records { try saveCookie(record) } }
    }

    public func deleteCookie(url: String) throws {
        try db.run("DELETE FROM cookies WHERE url = ?;", [.text(url)])
    }

    public func clearCookies() throws {
        try db.run("DELETE FROM cookies;")
    }

    // MARK: Servers (WebDAV)

    public func servers() throws -> [Server] {
        let rows = try db.query("SELECT data FROM servers ORDER BY id ASC;")
        return try rows.map { try decode(Server.self, from: $0["data"]?.string) }
    }

    public func saveServer(_ server: Server) throws {
        let json = try encode(server)
        try db.run("""
            INSERT INTO servers (id, data) VALUES (?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.int(server.id), .text(json)])
    }

    public func deleteServer(id: Int64) throws {
        try db.run("DELETE FROM servers WHERE id = ?;", [.int(id)])
    }

    // MARK: Auto tasks

    public func autoTaskRules() throws -> [AutoTaskRule] {
        let rows = try db.query("SELECT data FROM auto_task_rules ORDER BY id ASC;")
        return try rows.map { try decode(AutoTaskRule.self, from: $0["data"]?.string) }
    }

    public func saveAutoTaskRule(_ rule: AutoTaskRule) throws {
        let json = try encode(rule)
        try db.run("""
            INSERT INTO auto_task_rules (id, data) VALUES (?, ?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data;
            """, [.int(rule.id), .text(json)])
    }

    public func deleteAutoTaskRule(id: Int64) throws {
        try db.run("DELETE FROM auto_task_rules WHERE id = ?;", [.int(id)])
    }

    public func autoTaskLogs(limit: Int = 100, taskId: Int64? = nil) throws -> [AutoTaskLog] {
        let rows: [[String: SQLValue]]
        if let taskId {
            rows = try db.query("SELECT id, taskId, taskName, success, message, log, runAt FROM auto_task_logs WHERE taskId = ? ORDER BY runAt DESC, id DESC LIMIT ?;",
                                [.int(taskId), .int(Int64(limit))])
        } else {
            rows = try db.query("SELECT id, taskId, taskName, success, message, log, runAt FROM auto_task_logs ORDER BY runAt DESC, id DESC LIMIT ?;",
                                [.int(Int64(limit))])
        }
        return rows.map { row in
            AutoTaskLog(
                id: row["id"]?.int ?? 0,
                taskId: row["taskId"]?.int ?? 0,
                taskName: row["taskName"]?.string ?? "",
                success: (row["success"]?.int ?? 0) != 0,
                message: row["message"]?.string ?? "",
                log: row["log"]?.string ?? "",
                runAt: row["runAt"]?.int ?? 0
            )
        }
    }

    /// 追加一条执行日志并裁剪到 `maxEntries` 条以内，返回带自增 id 的日志。
    @discardableResult
    public func appendAutoTaskLog(_ log: AutoTaskLog, maxEntries: Int = 100) throws -> AutoTaskLog {
        try db.run("""
            INSERT INTO auto_task_logs (taskId, taskName, success, message, log, runAt) VALUES (?, ?, ?, ?, ?, ?);
            """, [.int(log.taskId), .text(log.taskName), .int(log.success ? 1 : 0), .text(log.message), .text(log.log), .int(log.runAt)])
        let id = db.lastInsertRowID()
        let limit = max(1, maxEntries)
        try db.run("DELETE FROM auto_task_logs WHERE id NOT IN (SELECT id FROM auto_task_logs ORDER BY runAt DESC, id DESC LIMIT ?);", [.int(Int64(limit))])
        var saved = log
        saved.id = id
        return saved
    }

    public func clearAutoTaskLogs() throws {
        try db.run("DELETE FROM auto_task_logs;")
    }

    // MARK: Source variables

    public func sourceVariables(now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws -> [SourceVariable] {
        try db.run("DELETE FROM source_variables WHERE expiresAt > 0 AND expiresAt < ?;", [.int(now)])
        let rows = try db.query("SELECT key, value, expiresAt, updatedAt FROM source_variables ORDER BY key ASC;")
        return rows.compactMap { row in
            guard let key = row["key"]?.string, let value = row["value"]?.string else { return nil }
            return SourceVariable(key: key, value: value, expiresAt: row["expiresAt"]?.int ?? 0, updatedAt: row["updatedAt"]?.int ?? 0)
        }
    }

    public func sourceVariable(key: String, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws -> SourceVariable? {
        let rows = try db.query("SELECT key, value, expiresAt, updatedAt FROM source_variables WHERE key = ? LIMIT 1;", [.text(key)])
        guard let row = rows.first, let value = row["value"]?.string else { return nil }
        let expiresAt = row["expiresAt"]?.int ?? 0
        if expiresAt > 0, expiresAt < now {
            try db.run("DELETE FROM source_variables WHERE key = ?;", [.text(key)])
            return nil
        }
        return SourceVariable(key: key, value: value, expiresAt: expiresAt, updatedAt: row["updatedAt"]?.int ?? 0)
    }

    public func setSourceVariable(_ variable: SourceVariable) throws {
        var target = variable
        if target.updatedAt == 0 { target.updatedAt = Int64(Date().timeIntervalSince1970 * 1000) }
        try db.run("""
            INSERT INTO source_variables (key, value, expiresAt, updatedAt) VALUES (?, ?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value=excluded.value, expiresAt=excluded.expiresAt, updatedAt=excluded.updatedAt;
            """, [.text(target.key), .text(target.value), .int(target.expiresAt), .int(target.updatedAt)])
    }

    public func deleteSourceVariable(key: String) throws {
        try db.run("DELETE FROM source_variables WHERE key = ?;", [.text(key)])
    }

    public func clearSourceVariables() throws {
        try db.run("DELETE FROM source_variables;")
    }

    // MARK: Chapter cache

    private func decodeCachedChapter(_ row: [String: SQLValue]) -> CachedChapter? {
        guard let bookUrl = row["bookUrl"]?.string, let index = row["chapterIndex"]?.int else { return nil }
        return CachedChapter(
            bookUrl: bookUrl, chapterIndex: Int(index), title: row["title"]?.string ?? "",
            content: row["content"]?.string ?? "", sizeBytes: Int(row["sizeBytes"]?.int ?? 0),
            updatedAt: row["updatedAt"]?.int ?? 0
        )
    }

    public func cachedChapters(bookUrl: String) throws -> [CachedChapter] {
        let rows = try db.query("SELECT bookUrl, chapterIndex, title, content, sizeBytes, updatedAt FROM chapter_cache WHERE bookUrl = ? ORDER BY chapterIndex ASC;", [.text(bookUrl)])
        return rows.compactMap(decodeCachedChapter)
    }

    public func cachedChapter(bookUrl: String, chapterIndex: Int) throws -> CachedChapter? {
        let rows = try db.query("SELECT bookUrl, chapterIndex, title, content, sizeBytes, updatedAt FROM chapter_cache WHERE bookUrl = ? AND chapterIndex = ? LIMIT 1;",
                                [.text(bookUrl), .int(Int64(chapterIndex))])
        return rows.first.flatMap(decodeCachedChapter)
    }

    /// 写入/更新章节缓存并同步 FTS 索引。
    public func saveCachedChapter(_ chapter: CachedChapter) throws {
        var target = chapter
        if target.sizeBytes <= 0 { target.sizeBytes = target.content.utf8.count }
        if target.updatedAt == 0 { target.updatedAt = Int64(Date().timeIntervalSince1970 * 1000) }
        try db.run("""
            INSERT INTO chapter_cache (bookUrl, chapterIndex, title, content, sizeBytes, updatedAt) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(bookUrl, chapterIndex) DO UPDATE SET
              title=excluded.title, content=excluded.content, sizeBytes=excluded.sizeBytes, updatedAt=excluded.updatedAt;
            """, [.text(target.bookUrl), .int(Int64(target.chapterIndex)), .text(target.title), .text(target.content),
                  .int(Int64(target.sizeBytes)), .int(target.updatedAt)])
        if ftsAvailable {
            try? db.run("DELETE FROM chapter_cache_fts WHERE bookUrl = ? AND chapterIndex = ?;",
                        [.text(target.bookUrl), .int(Int64(target.chapterIndex))])
            try? db.run("INSERT INTO chapter_cache_fts (bookUrl, chapterIndex, title, content) VALUES (?, ?, ?, ?);",
                        [.text(target.bookUrl), .int(Int64(target.chapterIndex)), .text(target.title), .text(target.content)])
        }
    }

    public func touchCachedChapter(bookUrl: String, chapterIndex: Int, at: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws {
        try db.run("UPDATE chapter_cache SET updatedAt = ? WHERE bookUrl = ? AND chapterIndex = ?;",
                   [.int(at), .text(bookUrl), .int(Int64(chapterIndex))])
    }

    public func deleteCachedChapter(bookUrl: String, chapterIndex: Int) throws {
        try db.run("DELETE FROM chapter_cache WHERE bookUrl = ? AND chapterIndex = ?;", [.text(bookUrl), .int(Int64(chapterIndex))])
        if ftsAvailable {
            try? db.run("DELETE FROM chapter_cache_fts WHERE bookUrl = ? AND chapterIndex = ?;", [.text(bookUrl), .int(Int64(chapterIndex))])
        }
    }

    public func deleteCachedChapters(bookUrl: String) throws {
        try db.run("DELETE FROM chapter_cache WHERE bookUrl = ?;", [.text(bookUrl)])
        if ftsAvailable {
            try? db.run("DELETE FROM chapter_cache_fts WHERE bookUrl = ?;", [.text(bookUrl)])
        }
    }

    public func clearChapterCache() throws {
        try db.run("DELETE FROM chapter_cache;")
        if ftsAvailable { try? db.run("DELETE FROM chapter_cache_fts;") }
    }

    public func chapterCacheSummaries() throws -> [ChapterCacheBookSummary] {
        let rows = try db.query("""
            SELECT c.bookUrl AS bookUrl, COUNT(*) AS chapters, COALESCE(SUM(c.sizeBytes), 0) AS bytes,
                   COALESCE(MAX(c.updatedAt), 0) AS updatedAt, COALESCE(b.name, '') AS bookName
            FROM chapter_cache c LEFT JOIN books b ON b.bookUrl = c.bookUrl
            GROUP BY c.bookUrl ORDER BY updatedAt DESC;
            """)
        return rows.compactMap { row in
            guard let bookUrl = row["bookUrl"]?.string else { return nil }
            return ChapterCacheBookSummary(
                bookUrl: bookUrl,
                bookName: row["bookName"]?.string ?? "",
                chapterCount: Int(row["chapters"]?.int ?? 0),
                totalBytes: row["bytes"]?.int ?? 0,
                updatedAt: row["updatedAt"]?.int ?? 0
            )
        }
    }

    public func chapterCacheStats() throws -> (chapters: Int, bytes: Int64, books: Int) {
        let rows = try db.query("SELECT COUNT(*) AS chapters, COALESCE(SUM(sizeBytes), 0) AS bytes, COUNT(DISTINCT bookUrl) AS books FROM chapter_cache;")
        let row = rows.first
        return (Int(row?["chapters"]?.int ?? 0), row?["bytes"]?.int ?? 0, Int(row?["books"]?.int ?? 0))
    }

    /// 某书缓存按最久未使用（updatedAt 升序）排列，供 LRU 淘汰。
    public func chapterCacheEntriesOldestFirst(bookUrl: String) throws -> [CachedChapter] {
        let rows = try db.query("SELECT bookUrl, chapterIndex, title, content, sizeBytes, updatedAt FROM chapter_cache WHERE bookUrl = ? ORDER BY updatedAt ASC, chapterIndex ASC;", [.text(bookUrl)])
        return rows.compactMap(decodeCachedChapter)
    }

    /// 按章节数与字节数上限淘汰某书最久未使用的缓存，返回删除条数。
    @discardableResult
    public func trimChapterCache(bookUrl: String, maxChapters: Int, maxBytes: Int64) throws -> Int {
        let entries = try chapterCacheEntriesOldestFirst(bookUrl: bookUrl)
        var count = entries.count
        var total = entries.reduce(Int64(0)) { $0 + Int64($1.sizeBytes) }
        var removed = 0
        let chapterLimit = max(0, maxChapters)
        let byteLimit = max(0, maxBytes)
        for entry in entries {
            if count <= chapterLimit && total <= byteLimit { break }
            try deleteCachedChapter(bookUrl: bookUrl, chapterIndex: entry.chapterIndex)
            count -= 1
            total -= Int64(entry.sizeBytes)
            removed += 1
        }
        return removed
    }

    // MARK: Full-text search

    /// 书架搜索：优先 FTS5 trigram（≥3 字符），否则回退内存 LIKE 过滤。
    public func searchBooks(_ query: String, limit: Int = 200) throws -> [Book] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return try books() }
        if ftsAvailable, keyword.count >= 3 {
            let escaped = keyword.replacingOccurrences(of: "\"", with: "\"\"")
            let phrase = "\"\(escaped)\""
            if let rows = try? db.query("""
                SELECT b.data FROM books_fts f JOIN books b ON b.bookUrl = f.bookUrl
                WHERE books_fts MATCH ? ORDER BY b.durChapterTime DESC, b.name ASC LIMIT ?;
                """, [.text(phrase), .int(Int64(limit))]) {
                if !rows.isEmpty {
                    return rows.compactMap { row in
                        guard let json = row["data"]?.string else { return nil }
                        return try? decode(Book.self, from: json)
                    }
                }
            }
        }
        return try books().filter { book in
            let fields = [book.name, book.author, book.kind ?? "", book.intro ?? ""]
            return fields.contains { $0.range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// 章节缓存全文搜索（书内搜索缓存索引），优先 FTS5，否则内存过滤。
    public func searchCachedChapters(_ query: String, limit: Int = 50) throws -> [CachedChapter] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return [] }
        if ftsAvailable, keyword.count >= 3 {
            let escaped = keyword.replacingOccurrences(of: "\"", with: "\"\"")
            let phrase = "\"\(escaped)\""
            if let rows = try? db.query("""
                SELECT c.bookUrl, c.chapterIndex, c.title, c.content, c.sizeBytes, c.updatedAt
                FROM chapter_cache_fts f JOIN chapter_cache c ON c.bookUrl = f.bookUrl AND c.chapterIndex = f.chapterIndex
                WHERE chapter_cache_fts MATCH ? ORDER BY c.updatedAt DESC LIMIT ?;
                """, [.text(phrase), .int(Int64(limit))]) {
                if !rows.isEmpty { return rows.compactMap(decodeCachedChapter) }
            }
        }
        let rows = try db.query("SELECT bookUrl, chapterIndex, title, content, sizeBytes, updatedAt FROM chapter_cache ORDER BY updatedAt DESC;")
        let entries = rows.compactMap(decodeCachedChapter)
        let matches = entries.filter { entry in
            entry.title.range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || entry.content.range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        return Array(matches.prefix(limit))
    }
}
