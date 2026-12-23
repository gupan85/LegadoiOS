import Foundation

// MARK: - Phase 6 同步/缓存/备份相关模型

/// 源变量运行时缓存（对齐 Android `sourceVariable_` 缓存项，Phase 6 独立成表便于备份与清理）。
public struct SourceVariable: Codable, Sendable, Hashable, Identifiable {
    public var key: String
    public var value: String
    /// 过期时间（毫秒时间戳，0 表示不过期）。
    public var expiresAt: Int64
    public var updatedAt: Int64

    public var id: String { key }

    public init(key: String, value: String, expiresAt: Int64 = 0, updatedAt: Int64 = 0) {
        self.key = key
        self.value = value
        self.expiresAt = expiresAt
        self.updatedAt = updatedAt
    }
}

/// 自动任务执行日志（保留最近若干条，随备份/清理策略回收）。
public struct AutoTaskLog: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var taskId: Int64
    public var taskName: String
    public var success: Bool
    public var message: String
    public var log: String
    public var runAt: Int64

    public init(
        id: Int64 = 0, taskId: Int64, taskName: String, success: Bool,
        message: String = "", log: String = "", runAt: Int64 = 0
    ) {
        self.id = id
        self.taskId = taskId
        self.taskName = taskName
        self.success = success
        self.message = message
        self.log = log
        self.runAt = runAt
    }
}

/// 离线章节缓存条目（按书 + 章节索引唯一；超限时按 `updatedAt` 最旧淘汰）。
public struct CachedChapter: Codable, Sendable, Hashable, Identifiable {
    public var bookUrl: String
    public var chapterIndex: Int
    public var title: String
    public var content: String
    public var sizeBytes: Int
    public var updatedAt: Int64

    public var id: String { "\(bookUrl)#\(chapterIndex)" }

    public init(
        bookUrl: String, chapterIndex: Int, title: String, content: String,
        sizeBytes: Int = 0, updatedAt: Int64 = 0
    ) {
        self.bookUrl = bookUrl
        self.chapterIndex = chapterIndex
        self.title = title
        self.content = content
        self.sizeBytes = sizeBytes > 0 ? sizeBytes : content.utf8.count
        self.updatedAt = updatedAt
    }
}

/// 章节缓存按书汇总（缓存管理页展示）。
public struct ChapterCacheBookSummary: Sendable, Hashable, Identifiable {
    public var bookUrl: String
    public var bookName: String
    public var chapterCount: Int
    public var totalBytes: Int64
    public var updatedAt: Int64

    public var id: String { bookUrl }

    public init(bookUrl: String, bookName: String, chapterCount: Int, totalBytes: Int64, updatedAt: Int64) {
        self.bookUrl = bookUrl
        self.bookName = bookName
        self.chapterCount = chapterCount
        self.totalBytes = totalBytes
        self.updatedAt = updatedAt
    }
}

/// 章节缓存总体统计（全局 + 单书上限）。
public struct ChapterCacheStats: Sendable, Hashable {
    public var totalChapters: Int
    public var totalBytes: Int64
    public var bookCount: Int
    public var maxChaptersPerBook: Int
    public var maxBytesPerBook: Int64

    public init(totalChapters: Int, totalBytes: Int64, bookCount: Int, maxChaptersPerBook: Int, maxBytesPerBook: Int64) {
        self.totalChapters = totalChapters
        self.totalBytes = totalBytes
        self.bookCount = bookCount
        self.maxChaptersPerBook = maxChaptersPerBook
        self.maxBytesPerBook = maxBytesPerBook
    }
}
