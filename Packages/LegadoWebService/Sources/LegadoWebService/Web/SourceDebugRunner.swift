import Foundation
import LegadoCore
import LegadoRuleEngine

/// 一次书源调试的结果（供 MCP `debug_source` 与 WebSocket `/bookSourceDebug` 复用）。
public struct SourceDebugRun: Sendable, Equatable {
    public let lines: [String]
    public let timedOut: Bool
    public let success: Bool

    public var text: String { lines.joined(separator: "\n") }
}

/// 包内书源调试器：按 key 形态执行「搜索 → 详情 → 目录 → 正文」并收集逐步日志。
/// - `key` 为 `::URL` / `++URL` / `--URL` 或 `http(s)://...`：直接从详情页 URL 开始；
/// - 其余按关键词搜索，取第一条结果继续。
public enum SourceDebugRunner {
    private final class LogBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ line: String) { lock.withLock { lines.append(line) } }
        func snapshot() -> [String] { lock.withLock { lines } }
    }

    public static func run(webBook: WebBook, source: BookSource, key: String, timeout: TimeInterval = 120) async -> SourceDebugRun {
        let buffer = LogBuffer()
        let started = Date()
        let work = Task {
            await perform(webBook: webBook, source: source, key: key, log: { buffer.append($0) })
            return true
        }
        let finished = await withTaskGroup(of: Bool.self) { group -> Bool in
            group.addTask { await work.value }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(Int(max(1, timeout) * 1000)))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        if !finished {
            work.cancel()
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            buffer.append("[超时] 调试超过 \(Int(timeout)) 秒，以上为已收到的部分日志（耗时 \(elapsed)ms）")
            return SourceDebugRun(lines: buffer.snapshot(), timedOut: true, success: false)
        }
        let lines = buffer.snapshot()
        let success = !lines.contains { $0.hasPrefix("[错误]") }
        return SourceDebugRun(lines: lines, timedOut: false, success: success)
    }

    private static func perform(webBook: WebBook, source: BookSource, key rawKey: String, log: @Sendable (String) -> Void) async {
        let started = Date()
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        log("[开始] 书源：\(source.bookSourceName)（\(source.bookSourceUrl)）")
        log("[开始] key：\(key)")
        do {
            let book: Book
            let lower = key.lowercased()
            var directURL: String?
            if key.hasPrefix("::") {
                directURL = String(key.dropFirst(2))
            } else if key.hasPrefix("++") || key.hasPrefix("--") {
                directURL = String(key.dropFirst(2))
            } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                directURL = key
            }

            if let url = directURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                log("[详情] 直接解析 URL：\(url)")
                var candidate = Book(bookUrl: url, tocUrl: url, origin: source.bookSourceUrl, originName: source.bookSourceName, name: "")
                candidate = try await webBook.bookInfo(source: source, book: candidate, canReName: true)
                book = candidate
            } else {
                log("[搜索] 关键词：\(key)")
                let results = try await webBook.search(source: source, key: key)
                log("[搜索] 命中 \(results.count) 本")
                for (index, item) in results.prefix(5).enumerated() {
                    log("  \(index + 1). \(item.name) / \(item.author) / \(item.bookUrl)")
                }
                guard let first = results.first else {
                    log("[错误] 搜索无结果")
                    return
                }
                var candidate = Book(
                    bookUrl: first.bookUrl, tocUrl: first.bookUrl, origin: source.bookSourceUrl,
                    originName: source.bookSourceName, name: first.name, author: first.author,
                    kind: first.kind, coverUrl: first.coverUrl, intro: first.intro,
                    type: source.bookSourceType.rawValue, wordCount: first.wordCount
                )
                log("[详情] 请求：\(first.bookUrl)")
                candidate = try await webBook.bookInfo(source: source, book: candidate, canReName: true)
                book = candidate
            }
            log("[详情] 书名：\(book.name.isEmpty ? "（空）" : book.name)；作者：\(book.author.isEmpty ? "（空）" : book.author)")
            if book.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                log("[错误] 详情解析失败：书名为空")
                return
            }

            log("[目录] 请求：\(book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl)")
            let chapters = try await webBook.chapterList(source: source, book: book, fromBookInfo: true)
            log("[目录] 共 \(chapters.count) 章" + (chapters.first.map { "，首章：\($0.title)" } ?? ""))
            guard !chapters.isEmpty else {
                log("[错误] 目录为空")
                return
            }

            let readable = chapters.filter { !$0.isVolume }
            guard let firstChapter = readable.first ?? chapters.first else {
                log("[错误] 目录没有可读章节")
                return
            }
            let nextURL = readable.count > 1 ? readable[1].url : nil
            log("[正文] 请求：\(firstChapter.title)")
            let content = try await webBook.content(source: source, book: book, chapter: firstChapter, nextChapterUrl: nextURL)
            let text = content.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                log("[错误] 正文为空")
                return
            }
            let preview = text.replacingOccurrences(of: "\n", with: " ").prefix(80)
            log("[正文] 共 \(text.count) 字，预览：\(preview)\(text.count > 80 ? "…" : "")")
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            log("[完成] 耗时 \(elapsed)ms")
        } catch {
            let message = WebBookSourceChecker.describe(error)
            log("[错误] \(message)")
        }
    }
}
