import Foundation
import LegadoCore
import LegadoRuleEngine

/// 书源校验/调试的步骤，对应 Android 书源调试页的各个动作。
enum SourceDebugStep: String, CaseIterable, Identifiable, Sendable {
    case search, explore, bookInfo, toc, content

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: "搜索"
        case .explore: "发现"
        case .bookInfo: "详情"
        case .toc: "目录"
        case .content: "正文"
        }
    }

    var systemImage: String {
        switch self {
        case .search: "magnifyingglass"
        case .explore: "square.grid.2x2"
        case .bookInfo: "info.circle"
        case .toc: "list.bullet.indent"
        case .content: "doc.text"
        }
    }

    var inputPrompt: String {
        switch self {
        case .search: "搜索关键词"
        case .explore: "发现 URL（留空用书源第一个分类）"
        case .bookInfo: "书籍详情页 URL"
        case .toc: "书籍详情页 URL"
        case .content: "章节 URL"
        }
    }

    var placeholder: String {
        switch self {
        case .search: "例如：斗破苍穹"
        case .explore: "留空自动使用 exploreUrl 的第一个分类"
        case .bookInfo: "https://example.com/book/123"
        case .toc: "https://example.com/book/123"
        case .content: "https://example.com/book/123/456.html"
        }
    }
}

/// 一次调试执行的结果：源码（原始响应）+ 解析摘要 + 结果行 + 耗时。
struct SourceDebugOutput: Sendable {
    var step: SourceDebugStep
    var requestURL: String
    var rawHTML: String
    var summary: String
    var lines: [String]
    var durationMilliseconds: Int
}

/// 书源调试执行器：只依赖 WebBook 与日志收集器，可脱离 UI 单测。
struct SourceDebugger: Sendable {
    let webBook: WebBook
    let logs: JSLogCollector

    func run(step: SourceDebugStep, source: BookSource, input: String) async throws -> SourceDebugOutput {
        let started = Date()
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let output: (requestURL: String, rawHTML: String, summary: String, lines: [String])

        switch step {
        case .search:
            guard let searchUrl = source.searchUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !searchUrl.isEmpty else {
                throw LegadoError.rule("书源未配置搜索 URL")
            }
            guard !trimmed.isEmpty else { throw LegadoError.rule("请输入搜索关键词") }
            let page = try await webBook.fetch(ruleUrl: searchUrl, baseUrl: source.bookSourceUrl, source: source, page: 1, key: trimmed)
            let books = try webBook.analyzeSearch(source: source, body: page.body, baseUrl: page.url, ruleUrl: page.url, isRedirect: page.wasRedirected)
            output = (
                page.url, page.body,
                "HTTP \(page.statusCode) · \(page.body.count) 字符 · 解析到 \(books.count) 本",
                books.map(Self.describe(searchBook:))
            )

        case .explore:
            var urlRule = trimmed
            if urlRule.isEmpty {
                let kinds = webBook.exploreKinds(source: source)
                guard let first = kinds.first(where: { $0.url != nil })?.url else {
                    throw LegadoError.rule("书源未配置发现 URL（exploreUrl 为空或没有可用分类）")
                }
                urlRule = first
            }
            let page = try await webBook.fetch(ruleUrl: urlRule, baseUrl: source.bookSourceUrl, source: source, page: 1)
            let books = try webBook.analyzeExplore(source: source, body: page.body, baseUrl: page.url, ruleUrl: page.url, isRedirect: page.wasRedirected)
            output = (
                page.url, page.body,
                "HTTP \(page.statusCode) · \(page.body.count) 字符 · 解析到 \(books.count) 本",
                books.map(Self.describe(searchBook:))
            )

        case .bookInfo:
            guard !trimmed.isEmpty else { throw LegadoError.rule("请输入书籍详情页 URL") }
            let page = try await webBook.fetch(ruleUrl: trimmed, baseUrl: source.bookSourceUrl, source: source)
            var book = Book(bookUrl: page.url, tocUrl: "", origin: source.bookSourceUrl, originName: source.bookSourceName, name: "", type: source.bookSourceType.rawValue)
            webBook.analyzeBookInfo(source: source, book: &book, baseUrl: trimmed, redirectUrl: page.url, body: page.body, canReName: true)
            let lines = [
                "书名：\(book.name)",
                "作者：\(book.author)",
                "分类：\(book.kind ?? "—")",
                "字数：\(book.wordCount ?? "—")",
                "最新：\(book.latestChapterTitle ?? "—")",
                "封面：\(book.coverUrl ?? "—")",
                "目录：\(book.tocUrl)",
                "简介：\(book.displayIntro?.prefix(120) ?? "—")"
            ]
            output = (page.url, page.body, "HTTP \(page.statusCode) · \(page.body.count) 字符 · 详情解析完成", lines)

        case .toc:
            guard !trimmed.isEmpty else { throw LegadoError.rule("请输入书籍详情页 URL") }
            let page = try await webBook.fetch(ruleUrl: trimmed, baseUrl: source.bookSourceUrl, source: source)
            var book = Book(bookUrl: page.url, tocUrl: "", origin: source.bookSourceUrl, originName: source.bookSourceName, name: "", type: source.bookSourceType.rawValue)
            webBook.analyzeBookInfo(source: source, book: &book, baseUrl: trimmed, redirectUrl: page.url, body: page.body, canReName: true)
            let chapters = try await webBook.chapterList(source: source, book: book)
            var rawHTML = page.body
            var requestURL = page.url
            if !book.tocUrl.isEmpty, book.tocUrl != page.url {
                if let tocPage = try? await webBook.fetch(ruleUrl: book.tocUrl, baseUrl: page.url, source: source) {
                    rawHTML = tocPage.body
                    requestURL = tocPage.url
                }
            }
            let vipCount = chapters.filter(\.isVip).count
            var lines = ["共 \(chapters.count) 章（VIP \(vipCount) 章），目录地址：\(book.tocUrl)"]
            lines.append(contentsOf: chapters.prefix(30).enumerated().map { index, chapter in
                "\(index + 1). \(chapter.title)\(chapter.isVip ? " [VIP]" : "") → \(chapter.url)"
            })
            if chapters.count > 30 { lines.append("… 其余 \(chapters.count - 30) 章已省略") }
            output = (requestURL, rawHTML, "共解析到 \(chapters.count) 章", lines)

        case .content:
            guard !trimmed.isEmpty else { throw LegadoError.rule("请输入章节 URL") }
            let page = try await webBook.fetch(ruleUrl: trimmed, baseUrl: source.bookSourceUrl, source: source)
            let book = Book(bookUrl: trimmed, tocUrl: trimmed, origin: source.bookSourceUrl, originName: source.bookSourceName, name: "调试", type: source.bookSourceType.rawValue)
            let chapter = BookChapter(bookUrl: trimmed, index: 0, title: "调试章节", url: trimmed)
            let result = try await webBook.content(source: source, book: book, chapter: chapter, html: page.body)
            let preview = String(result.text.prefix(400))
            let lines = [
                "标题：\(result.title)",
                "正文长度：\(result.text.count) 字符",
                "正文预览：",
                preview
            ]
            output = (page.url, page.body, "HTTP \(page.statusCode) · 正文 \(result.text.count) 字符", lines)
        }

        return SourceDebugOutput(
            step: step,
            requestURL: output.requestURL,
            rawHTML: output.rawHTML,
            summary: output.summary,
            lines: output.lines,
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000)
        )
    }

    private static func describe(searchBook book: SearchBook) -> String {
        var parts = [book.name]
        if !book.author.isEmpty { parts.append("作者：\(book.author)") }
        if let kind = book.kind, !kind.isEmpty { parts.append("分类：\(kind)") }
        if let latest = book.lastChapter, !latest.isEmpty { parts.append("最新：\(latest)") }
        parts.append(book.bookUrl)
        return parts.joined(separator: " · ")
    }
}
