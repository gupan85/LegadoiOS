import Foundation
import LegadoCore
import LegadoRuleEngine

/// 包内默认书源校验器：按「搜索 → 详情 → 目录 → 正文」顺序走通一次真实取数。
/// 校验结果写入 `bookSourceCheckStates`（由调用方负责持久化），不修改书源分组或备注。
public struct WebBookSourceChecker: Sendable {
    public let webBook: WebBook
    /// 默认校验关键词。
    public static let defaultKeyword = "我的"

    public init(webBook: WebBook) {
        self.webBook = webBook
    }

    public func check(source: BookSource, keyword: String? = nil) async -> SourceCheckResult {
        let started = Date()
        let key = keyword?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? Self.defaultKeyword
        let url = source.bookSourceUrl
        do {
            let (book, hitCount, tocCount, contentLength) = try await run(source: source, keyword: key)
            let elapsed = Self.milliseconds(since: started)
            let detail = "搜索命中 \(hitCount) 本；详情《\(book.name)》；目录 \(tocCount) 章；首章正文 \(contentLength) 字"
            return SourceCheckResult(
                bookSourceUrl: url, status: .passed, detail: detail,
                checkedAt: Self.nowMilliseconds(), respondTime: elapsed
            )
        } catch {
            let elapsed = Self.milliseconds(since: started)
            return SourceCheckResult(
                bookSourceUrl: url, status: .failed, detail: Self.describe(error),
                checkedAt: Self.nowMilliseconds(), respondTime: elapsed
            )
        }
    }

    /// 校验步骤；返回 (书籍, 搜索结果数, 目录章数, 首章正文字数)。
    func run(source: BookSource, keyword: String) async throws -> (book: Book, hitCount: Int, tocCount: Int, contentLength: Int) {
        let searchUrl = source.searchUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let exploreUrl = source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if searchUrl.isEmpty && exploreUrl.isEmpty {
            throw SourceCheckFailure("未配置搜索与发现规则，无法校验")
        }

        var hit: SearchBook
        var hitCount = 0
        if !searchUrl.isEmpty {
            let results = try await webBook.search(source: source, key: keyword)
            hitCount = results.count
            guard let first = results.first else {
                throw SourceCheckFailure("搜索无结果（关键词：\(keyword)）")
            }
            hit = first
        } else {
            let kinds = webBook.exploreKinds(source: source)
            guard let kind = kinds.first(where: { !($0.url ?? "").isEmpty }) ?? kinds.first else {
                throw SourceCheckFailure("发现页没有可用分类")
            }
            let results = try await webBook.explore(source: source, url: kind.url ?? "")
            hitCount = results.count
            guard let first = results.first else {
                throw SourceCheckFailure("发现页无结果（分类：\(kind.title)）")
            }
            hit = first
        }

        var book = Book(
            bookUrl: hit.bookUrl, tocUrl: hit.bookUrl, origin: source.bookSourceUrl, originName: source.bookSourceName,
            name: hit.name, author: hit.author, kind: hit.kind, coverUrl: hit.coverUrl,
            intro: hit.intro, type: source.bookSourceType.rawValue, wordCount: hit.wordCount
        )
        book = try await webBook.bookInfo(source: source, book: book, canReName: true)
        guard !book.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SourceCheckFailure("详情页解析失败：书名为空")
        }

        let chapters = try await webBook.chapterList(source: source, book: book, fromBookInfo: true)
        guard !chapters.isEmpty else {
            throw SourceCheckFailure("目录为空")
        }

        let readable = chapters.filter { !$0.isVolume }
        guard let firstChapter = readable.first ?? chapters.first else {
            throw SourceCheckFailure("目录没有可读章节")
        }
        let nextUrl = readable.count > 1 ? readable[1].url : nil
        let content = try await webBook.content(source: source, book: book, chapter: firstChapter, nextChapterUrl: nextUrl)
        let text = content.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw SourceCheckFailure("正文为空：\(firstChapter.title)")
        }
        return (book, hitCount, chapters.count, text.count)
    }

    static func describe(_ error: Error) -> String {
        if let failure = error as? SourceCheckFailure { return failure.message }
        if let legado = error as? LegadoError { return legado.userMessage }
        return error.localizedDescription
    }

    static func nowMilliseconds() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    static func milliseconds(since date: Date) -> Int64 {
        max(0, Int64(Date().timeIntervalSince(date) * 1000))
    }
}

struct SourceCheckFailure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
