import Foundation
import LegadoCore

/// 单本书的阅读进度摘要。
struct ReadingBookStat: Codable, Sendable, Equatable, Identifiable {
    let bookUrl: String
    let name: String
    let author: String
    let chapterTitle: String
    let chapterIndex: Int
    let totalChapters: Int
    let durChapterTime: Int64
    let finished: Bool

    var id: String { bookUrl }
}

/// 阅读记录统计（Phase 10 诊断页）。
struct ReadingStatistics: Codable, Sendable, Equatable {
    /// 书架藏书总数。
    var totalBooks: Int = 0
    /// 有阅读进度的书籍数（章节索引/偏移/时间任一大于 0）。
    var startedBooks: Int = 0
    /// 已读完书籍数（到达最后一章且已读过最后一章内容）。
    var finishedBooks: Int = 0
    /// 累计到达章节数（含当前章，按各书已到达的章节序号求和）。
    var chaptersRead: Int = 0
    /// 最近一次阅读时间（毫秒时间戳）。
    var lastReadAt: Int64?
    /// 最近阅读的书籍（按最近阅读时间倒序，最多 5 本）。
    var recentBooks: [ReadingBookStat] = []
    /// 阅读天数（`readRecord` 与书籍最近进度日期的去重自然日数）。
    var readingDays: Int = 0
    /// `readRecord` 条数。
    var readRecordCount: Int = 0
    /// 累计阅读时长（分钟，来自 `readRecord.readTime` 毫秒求和）。
    var totalReadTimeMinutes: Int = 0

    var isEmpty: Bool { totalBooks == 0 && readRecordCount == 0 }
}

enum ReadingStatsCalculator {
    /// 纯函数：由书架与 `readRecord` 表记录计算统计结果。
    static func compute(
        books: [Book], readRecords: [ReadRecord], calendar: Calendar = .current
    ) -> ReadingStatistics {
        var stats = ReadingStatistics()
        stats.totalBooks = books.count
        stats.readRecordCount = readRecords.count

        var recent: [ReadingBookStat] = []
        var dayKeys = Set<String>()
        let formatter = dayFormatter(calendar: calendar)

        for book in books {
            let total = max(book.totalChapterNum, 0)
            let index = max(book.durChapterIndex, 0)
            let started = book.durChapterTime > 0 || book.durChapterIndex > 0 || book.durChapterPos > 0
            let finished = total > 0 && book.durChapterIndex >= total - 1 && book.durChapterPos > 0
            if started {
                stats.startedBooks += 1
                let reached = min(max(index + 1, 1), total > 0 ? total : index + 1)
                stats.chaptersRead += reached
            }
            if finished { stats.finishedBooks += 1 }
            if book.durChapterTime > 0 {
                stats.lastReadAt = max(stats.lastReadAt ?? 0, book.durChapterTime)
                dayKeys.insert(formatter.string(from: Date(timeIntervalSince1970: Double(book.durChapterTime) / 1000)))
            }
            if started {
                recent.append(ReadingBookStat(
                    bookUrl: book.bookUrl,
                    name: book.name,
                    author: book.author,
                    chapterTitle: book.durChapterTitle ?? "",
                    chapterIndex: index,
                    totalChapters: total,
                    durChapterTime: book.durChapterTime,
                    finished: finished
                ))
            }
        }

        recent.sort { lhs, rhs in
            if lhs.durChapterTime != rhs.durChapterTime { return lhs.durChapterTime > rhs.durChapterTime }
            return lhs.name < rhs.name
        }
        stats.recentBooks = Array(recent.prefix(5))

        var readMilliseconds: Int64 = 0
        for record in readRecords {
            readMilliseconds += max(0, record.readTime)
            if record.lastRead > 0 {
                dayKeys.insert(formatter.string(from: Date(timeIntervalSince1970: Double(record.lastRead) / 1000)))
            }
        }
        stats.readingDays = dayKeys.count
        stats.totalReadTimeMinutes = Int(readMilliseconds / 60_000)
        return stats
    }

    private static func dayFormatter(calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}
