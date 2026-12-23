import Foundation
import LegadoCore
import LegadoStorage

/// 章节缓存策略：每本书的章节数/字节数上限（LRU 淘汰最久未使用）与失败重试/并发。
public struct ChapterCachePolicy: Sendable, Equatable, Hashable, Codable {
    public var maxChaptersPerBook: Int
    public var maxBytesPerBook: Int64
    /// 单章失败后的额外重试次数（0 表示不重试）。
    public var retryLimit: Int
    /// 并发拉取章节数（1–8）。
    public var concurrency: Int
    /// 已缓存章节是否重新拉取覆盖。
    public var refreshExisting: Bool

    public static let `default` = ChapterCachePolicy(
        maxChaptersPerBook: 200, maxBytesPerBook: 20 * 1024 * 1024,
        retryLimit: 2, concurrency: 3, refreshExisting: false
    )

    public init(
        maxChaptersPerBook: Int = 200, maxBytesPerBook: Int64 = 20 * 1024 * 1024,
        retryLimit: Int = 2, concurrency: Int = 3, refreshExisting: Bool = false
    ) {
        self.maxChaptersPerBook = max(0, maxChaptersPerBook)
        self.maxBytesPerBook = max(0, maxBytesPerBook)
        self.retryLimit = max(0, min(retryLimit, 10))
        self.concurrency = max(1, min(concurrency, 8))
        self.refreshExisting = refreshExisting
    }
}

/// 章节缓存范围。
public enum ChapterCacheScope: Sendable, Equatable, Hashable {
    /// 全本。
    case all
    /// 当前章及之后（当前章后）。
    case fromCurrent(Int)
    /// 指定闭区间（按章节 index）。
    case range(ClosedRange<Int>)

    public func indices(in chapters: [BookChapter]) -> [Int] {
        let available = Set(chapters.map(\.index))
        switch self {
        case .all:
            return chapters.map(\.index).sorted()
        case .fromCurrent(let current):
            return chapters.map(\.index).filter { $0 >= current }.sorted()
        case .range(let range):
            return chapters.map(\.index).filter { range.contains($0) && available.contains($0) }.sorted()
        }
    }

    public var label: String {
        switch self {
        case .all: return "全本"
        case .fromCurrent: return "当前章后"
        case .range: return "指定范围"
        }
    }
}

public struct ChapterCacheFailure: Sendable, Equatable, Hashable {
    public var chapterIndex: Int
    public var title: String
    public var message: String

    public init(chapterIndex: Int, title: String, message: String) {
        self.chapterIndex = chapterIndex
        self.title = title
        self.message = message
    }
}

public struct ChapterCacheProgress: Sendable, Equatable {
    public var completed: Int
    public var total: Int
    public var succeeded: Int
    public var failed: Int
    public var skipped: Int
    public var bytesWritten: Int64
    public var currentTitle: String
    public var finished: Bool
    public var cancelled: Bool

    public init(
        completed: Int = 0, total: Int = 0, succeeded: Int = 0, failed: Int = 0, skipped: Int = 0,
        bytesWritten: Int64 = 0, currentTitle: String = "", finished: Bool = false, cancelled: Bool = false
    ) {
        self.completed = completed
        self.total = total
        self.succeeded = succeeded
        self.failed = failed
        self.skipped = skipped
        self.bytesWritten = bytesWritten
        self.currentTitle = currentTitle
        self.finished = finished
        self.cancelled = cancelled
    }

    public var fraction: Double {
        total > 0 ? Double(completed) / Double(total) : 0
    }
}

public struct ChapterCacheRunResult: Sendable, Equatable {
    public var bookUrl: String
    public var bookName: String
    public var requested: Int
    public var succeeded: Int
    public var skipped: Int
    public var failed: Int
    /// 因超出上限被 LRU 淘汰的缓存条数。
    public var trimmed: Int
    public var bytesWritten: Int64
    public var failures: [ChapterCacheFailure]
    public var cancelled: Bool
    public var durationMilliseconds: Int

    public init(
        bookUrl: String, bookName: String, requested: Int = 0, succeeded: Int = 0, skipped: Int = 0,
        failed: Int = 0, trimmed: Int = 0, bytesWritten: Int64 = 0,
        failures: [ChapterCacheFailure] = [], cancelled: Bool = false, durationMilliseconds: Int = 0
    ) {
        self.bookUrl = bookUrl
        self.bookName = bookName
        self.requested = requested
        self.succeeded = succeeded
        self.skipped = skipped
        self.failed = failed
        self.trimmed = trimmed
        self.bytesWritten = bytesWritten
        self.failures = failures
        self.cancelled = cancelled
        self.durationMilliseconds = durationMilliseconds
    }
}

/// 离线章节缓存服务：按范围/全本/当前章后排队拉取正文，失败重试、限并发、可取消；
/// 写入后按每本书的章节数与字节数双上限执行 LRU 淘汰（最久未更新优先删除）。
public actor ChapterCacheService {
    public typealias Fetcher = @Sendable (Book, BookChapter, [BookChapter]) async throws -> (title: String, content: String)

    private let store: LegadoStore
    private var policy: ChapterCachePolicy
    private let fetcher: Fetcher
    private var cancelled = false
    private var running = false

    private struct Outcome: Sendable {
        var chapter: BookChapter
        var title: String?
        var content: String?
        var error: String?
    }

    public init(store: LegadoStore, policy: ChapterCachePolicy = .default, fetcher: @escaping Fetcher) {
        self.store = store
        self.policy = policy
        self.fetcher = fetcher
    }

    public func currentPolicy() -> ChapterCachePolicy { policy }

    public func updatePolicy(_ newPolicy: ChapterCachePolicy) { policy = newPolicy }

    public func cancel() { cancelled = true }

    public func isRunning() -> Bool { running }

    /// 缓存指定范围章节。
    public func cache(
        book: Book,
        chapters: [BookChapter],
        scope: ChapterCacheScope,
        progress: (@Sendable (ChapterCacheProgress) -> Void)? = nil
    ) async -> ChapterCacheRunResult {
        let started = Date()
        cancelled = false
        running = true
        defer { running = false }

        let indexSet = Set(scope.indices(in: chapters))
        let targets = chapters.filter { indexSet.contains($0.index) }.sorted { $0.index < $1.index }
        let total = targets.count
        var state = ChapterCacheProgress(total: total)
        guard total > 0 else {
            var done = state
            done.finished = true
            progress?(done)
            return ChapterCacheRunResult(bookUrl: book.bookUrl, bookName: book.name)
        }
        progress?(state)

        // 跳过已缓存章节（除非 refreshExisting）
        var pending: [BookChapter] = []
        for chapter in targets {
            if !policy.refreshExisting, (try? await store.cachedChapter(bookUrl: book.bookUrl, chapterIndex: chapter.index)) != nil {
                state.skipped += 1
                state.completed += 1
                progress?(state)
            } else {
                pending.append(chapter)
            }
        }

        var failures: [ChapterCacheFailure] = []
        if !pending.isEmpty {
            let maxWorkers = max(1, min(policy.concurrency, pending.count))
            let retryLimit = policy.retryLimit
            let book = book
            let allChapters = chapters

            await withTaskGroup(of: Outcome.self) { group in
                var nextIndex = 0
                var inFlight = 0
                func addNext() {
                    guard nextIndex < pending.count else { return }
                    let chapter = pending[nextIndex]
                    nextIndex += 1
                    inFlight += 1
                    group.addTask { [fetcher] in
                        var lastError = "未知错误"
                        for attempt in 0...retryLimit {
                            do {
                                let result = try await fetcher(book, chapter, allChapters)
                                return Outcome(chapter: chapter, title: result.title, content: result.content, error: nil)
                            } catch {
                                lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                                if attempt < retryLimit {
                                    try? await Task.sleep(for: .milliseconds(20 * (attempt + 1)))
                                }
                            }
                        }
                        return Outcome(chapter: chapter, title: nil, content: nil, error: lastError)
                    }
                }
                while inFlight < maxWorkers && nextIndex < pending.count { addNext() }
                while let outcome = await group.next() {
                    inFlight -= 1
                    if cancelled {
                        // 取消后不再写入剩余结果，等待在途任务收尾
                        state.cancelled = true
                        continue
                    }
                    if let content = outcome.content {
                        let title = (outcome.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                            ? outcome.title! : outcome.chapter.title
                        let cached = CachedChapter(
                            bookUrl: book.bookUrl, chapterIndex: outcome.chapter.index, title: title,
                            content: content, updatedAt: Int64(Date().timeIntervalSince1970 * 1000)
                        )
                        do {
                            try await store.saveCachedChapter(cached)
                            state.succeeded += 1
                            state.bytesWritten += Int64(cached.sizeBytes)
                        } catch {
                            state.failed += 1
                            failures.append(ChapterCacheFailure(
                                chapterIndex: outcome.chapter.index, title: outcome.chapter.title,
                                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                            ))
                        }
                    } else {
                        state.failed += 1
                        failures.append(ChapterCacheFailure(
                            chapterIndex: outcome.chapter.index, title: outcome.chapter.title,
                            message: outcome.error ?? "未知错误"
                        ))
                    }
                    state.completed += 1
                    state.currentTitle = outcome.chapter.title
                    progress?(state)
                    if !cancelled { addNext() }
                }
            }
        }

        var trimmed = 0
        if !cancelled {
            trimmed = (try? await store.trimChapterCache(
                bookUrl: book.bookUrl,
                maxChapters: policy.maxChaptersPerBook,
                maxBytes: policy.maxBytesPerBook
            )) ?? 0
        }
        state.finished = true
        state.cancelled = cancelled
        progress?(state)
        let duration = Int(Date().timeIntervalSince(started) * 1000)
        return ChapterCacheRunResult(
            bookUrl: book.bookUrl, bookName: book.name, requested: total,
            succeeded: state.succeeded, skipped: state.skipped, failed: state.failed,
            trimmed: trimmed, bytesWritten: state.bytesWritten, failures: failures,
            cancelled: state.cancelled, durationMilliseconds: duration
        )
    }

    /// 按当前策略裁剪某书缓存。
    @discardableResult
    public func trim(bookUrl: String) async throws -> Int {
        try await store.trimChapterCache(
            bookUrl: bookUrl, maxChapters: policy.maxChaptersPerBook, maxBytes: policy.maxBytesPerBook
        )
    }

    public func remove(bookUrl: String) async throws {
        try await store.deleteCachedChapters(bookUrl: bookUrl)
    }

    public func clear() async throws {
        try await store.clearChapterCache()
    }

    public func stats() async throws -> ChapterCacheStats {
        let raw = try await store.chapterCacheStats()
        return ChapterCacheStats(
            totalChapters: raw.chapters, totalBytes: raw.bytes, bookCount: raw.books,
            maxChaptersPerBook: policy.maxChaptersPerBook, maxBytesPerBook: policy.maxBytesPerBook
        )
    }
}
