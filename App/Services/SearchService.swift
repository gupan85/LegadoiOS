import Foundation
import LegadoCore
import LegadoRuleEngine

/// 单个书源的一次搜索输出（成功或失败都保留，便于 UI 展示与失败重试）。
struct SourceSearchOutcome: Sendable, Identifiable {
    let sourceUrl: String
    let sourceName: String
    let books: [SearchBook]
    let errorMessage: String?
    let durationMilliseconds: Int

    var id: String { sourceUrl }
    var isSuccess: Bool { errorMessage == nil }
}

/// 多源并发搜索进度。
struct SearchProgress: Sendable, Equatable {
    let completed: Int
    let total: Int
    let found: Int
    let lastSourceName: String
    let lastError: String?
}

/// 多书源并发搜索：限制并发度、单源超时、失败隔离、支持取消。
enum SearchService {

    /// 可参与搜索的书源：启用且（配置了 searchUrl，或为 JS 单文件书源——Phase 9 起走 `JsSourceBook.search`）。
    static func searchableSources(from sources: [BookSource]) -> [BookSource] {
        sources.filter { source in
            source.enabled
                && (source.isJsSource || !(source.searchUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    static func search(
        keyword: String,
        sources: [BookSource],
        webBook: WebBook,
        maxConcurrency: Int = 32,
        perSourceTimeout: TimeInterval = 60,
        filter: (@Sendable (String, String, String?) -> Bool)? = nil,
        onOutcome: (@Sendable (SourceSearchOutcome) -> Void)? = nil,
        onProgress: (@Sendable (SearchProgress) -> Void)? = nil
    ) async -> [SourceSearchOutcome] {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = searchableSources(from: sources)
        guard !key.isEmpty, !candidates.isEmpty else { return [] }

        let total = candidates.count
        let limit = max(1, min(maxConcurrency, total))
        var outcomes = [SourceSearchOutcome?](repeating: nil, count: total)

        await withTaskGroup(of: (Int, SourceSearchOutcome).self) { group in
            var nextIndex = 0
            var completed = 0
            var found = 0

            func launch(_ index: Int) {
                let source = candidates[index]
                group.addTask {
                    let started = Date()
                    let outcome: SourceSearchOutcome
                    if Task.isCancelled {
                        outcome = SourceSearchOutcome(sourceUrl: source.bookSourceUrl, sourceName: source.bookSourceName, books: [], errorMessage: "已取消", durationMilliseconds: 0)
                    } else {
                        do {
                            let books = try await withTimeout(perSourceTimeout) {
                                try await webBook.search(source: source, key: key, page: 1, filter: filter)
                            }
                            outcome = SourceSearchOutcome(sourceUrl: source.bookSourceUrl, sourceName: source.bookSourceName, books: books, errorMessage: nil, durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000))
                        } catch is CancellationError {
                            outcome = SourceSearchOutcome(sourceUrl: source.bookSourceUrl, sourceName: source.bookSourceName, books: [], errorMessage: "已取消", durationMilliseconds: 0)
                        } catch let error as LegadoError {
                            outcome = SourceSearchOutcome(sourceUrl: source.bookSourceUrl, sourceName: source.bookSourceName, books: [], errorMessage: error.userMessage, durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000))
                        } catch {
                            outcome = SourceSearchOutcome(sourceUrl: source.bookSourceUrl, sourceName: source.bookSourceName, books: [], errorMessage: error.localizedDescription, durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000))
                        }
                    }
                    return (index, outcome)
                }
            }

            while nextIndex < limit {
                launch(nextIndex)
                nextIndex += 1
            }

            while let (index, outcome) = await group.next() {
                outcomes[index] = outcome
                completed += 1
                found += outcome.books.count
                onOutcome?(outcome)
                onProgress?(SearchProgress(completed: completed, total: total, found: found, lastSourceName: outcome.sourceName, lastError: outcome.errorMessage))
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if nextIndex < total {
                    launch(nextIndex)
                    nextIndex += 1
                }
            }
        }
        return outcomes.compactMap { $0 }
    }

    /// 给异步操作加超时；超时后取消内部任务并抛出 `.timeout`。
    static func withTimeout<T: Sendable>(_ seconds: TimeInterval, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
                throw LegadoError.timeout("超过 \(Int(seconds)) 秒未返回")
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw LegadoError.timeout("无结果")
            }
            return result
        }
    }
}
