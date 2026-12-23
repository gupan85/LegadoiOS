import Foundation
import LegadoCore
import LegadoRuleEngine

/// 书源校验/调试的步骤，对应 Android 书源调试页的各个动作。
enum SourceDebugStep: String, CaseIterable, Identifiable, Sendable {
    case search, explore, bookInfo, toc, content, review

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: "搜索"
        case .explore: "发现"
        case .bookInfo: "详情"
        case .toc: "目录"
        case .content: "正文"
        case .review: "段评"
        }
    }

    var systemImage: String {
        switch self {
        case .search: "magnifyingglass"
        case .explore: "square.grid.2x2"
        case .bookInfo: "info.circle"
        case .toc: "list.bullet.indent"
        case .content: "doc.text"
        case .review: "text.bubble"
        }
    }

    var inputPrompt: String {
        switch self {
        case .search: "搜索关键词"
        case .explore: "发现 URL（留空用书源第一个分类）"
        case .bookInfo: "书籍详情页 URL"
        case .toc: "书籍详情页 URL"
        case .content: "章节 URL"
        case .review: "章节 URL（调试 getReviewSummary / getReviewDetail）"
        }
    }

    var placeholder: String {
        switch self {
        case .search: "例如：斗破苍穹"
        case .explore: "留空自动使用 exploreUrl 的第一个分类"
        case .bookInfo: "https://example.com/book/123"
        case .toc: "https://example.com/book/123"
        case .content: "https://example.com/book/123/456.html"
        case .review: "https://example.com/book/123/456.html"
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

        if source.isJsSource {
            output = try await runJsSource(step: step, source: source, input: trimmed)
            return SourceDebugOutput(
                step: step,
                requestURL: output.requestURL,
                rawHTML: output.rawHTML,
                summary: output.summary,
                lines: output.lines,
                durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000)
            )
        }

        switch step {
        case .review:
            throw LegadoError.rule("段评调试仅支持 JS 单文件书源（声明式书源请在阅读页使用段评面板）")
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

    // MARK: - JS 单文件书源调试

    private static let jsRawNote = "（JS 单文件书源无 HTML 响应；函数调用、解析结果与 JS 日志见「结果」「日志」页签。）"

    private func runJsSource(
        step: SourceDebugStep, source: BookSource, input: String
    ) async throws -> (requestURL: String, rawHTML: String, summary: String, lines: [String]) {
        let raw = Self.jsRawNote
        switch step {
        case .search:
            guard !input.isEmpty else { throw LegadoError.rule("请输入搜索关键词") }
            let books = try await webBook.search(source: source, key: input, page: 1)
            return ("JS:search(\(input), 1)", raw, "JS search 返回 \(books.count) 本", books.map(Self.describe(searchBook:)))
        case .explore:
            var url = input
            if url.isEmpty {
                let kinds = webBook.exploreKinds(source: source)
                guard let first = kinds.first(where: { !($0.url ?? "").isEmpty })?.url else {
                    throw LegadoError.rule("书源未配置发现分类（exploreUrl 为空或没有可用分类）")
                }
                url = first
            }
            let books = try await webBook.explore(source: source, url: url, page: 1)
            return ("JS:explore(\(url), 1)", raw, "JS explore 返回 \(books.count) 本", books.map(Self.describe(searchBook:)))
        case .bookInfo:
            guard !input.isEmpty else { throw LegadoError.rule("请输入书籍详情页 URL") }
            let book = try await webBook.bookInfo(source: source, book: Self.jsBook(url: input, source: source), canReName: true)
            return ("JS:getBookInfo(\(input))", raw, "JS getBookInfo 解析完成", Self.describe(book: book))
        case .toc:
            guard !input.isEmpty else { throw LegadoError.rule("请输入书籍详情页 URL") }
            let detailed = try await webBook.bookInfo(source: source, book: Self.jsBook(url: input, source: source), canReName: true)
            let chapters = try await webBook.chapterList(source: source, book: detailed)
            var lines = ["共 \(chapters.count) 章，目录地址：\(detailed.tocUrl)"]
            lines.append(contentsOf: chapters.prefix(30).enumerated().map { index, chapter in
                "\(index + 1). \(chapter.title)\(chapter.isVip ? " [VIP]" : "") → \(chapter.url)"
            })
            if chapters.count > 30 { lines.append("… 其余 \(chapters.count - 30) 章已省略") }
            return ("JS:getChapters(\(input))", raw, "JS getChapters 返回 \(chapters.count) 章", lines)
        case .content:
            guard !input.isEmpty else { throw LegadoError.rule("请输入章节 URL") }
            let book = Self.jsBook(url: input, source: source)
            let chapter = BookChapter(bookUrl: input, index: 0, title: "调试章节", url: input)
            let result = try await webBook.content(source: source, book: book, chapter: chapter)
            let lines = ["标题：\(result.title)", "正文长度：\(result.text.count) 字符", "正文预览：", String(result.text.prefix(400))]
            return ("JS:getContent(\(input))", raw, "JS getContent 返回正文 \(result.text.count) 字符", lines)
        case .review:
            guard !input.isEmpty else { throw LegadoError.rule("请输入章节 URL") }
            let book = Self.jsBook(url: input, source: source)
            let chapter = BookChapter(bookUrl: input, index: 0, title: "调试章节", url: input)
            guard let summary = try await webBook.reviewSummary(source: source, book: book, chapter: chapter) else {
                throw LegadoError.rule("该 JS 源未声明 getReviewSummary/getReviewDetail 段评函数")
            }
            var lines: [String] = []
            let paragraphs = summary.counts.keys.sorted()
            lines.append("段评统计：\(summary.counts.count) 个段落，共 \(summary.counts.values.reduce(0, +)) 条")
            for index in paragraphs {
                lines.append("第 \(index) 段：\(summary.counts[index] ?? 0) 条（paraData: \(summary.keys[index] ?? "")）")
            }
            if let first = paragraphs.first,
               let detail = try await webBook.reviewDetail(
                   source: source, book: book, chapter: chapter,
                   paraIndex: first, paraData: summary.keys[first] ?? "\(first)", page: 1
               ) {
                lines.append("")
                lines.append("第 \(first) 段详情：\(detail.items.count) 条\(detail.nextPageUrl == nil ? "" : "（有下一页）")")
                for (offset, item) in detail.items.prefix(10).enumerated() {
                    let name = item.name ?? "匿名"
                    let content = String((item.content ?? "").prefix(40))
                    lines.append("\(offset + 1). \(name)：\(content)（赞 \(item.likeCount ?? 0) / 回复 \(item.replyCount ?? 0)）")
                }
            }
            return ("JS:getReviewSummary(\(input))", raw, "JS 段评：\(summary.counts.count) 个段落有评论", lines)
        }
    }

    private static func jsBook(url: String, source: BookSource) -> Book {
        Book(bookUrl: url, tocUrl: url, origin: source.bookSourceUrl, originName: source.bookSourceName, name: "", type: source.bookSourceType.rawValue)
    }

    private static func describe(book: Book) -> [String] {
        [
            "书名：\(book.name)",
            "作者：\(book.author)",
            "分类：\(book.kind ?? "—")",
            "字数：\(book.wordCount ?? "—")",
            "最新：\(book.latestChapterTitle ?? "—")",
            "封面：\(book.coverUrl ?? "—")",
            "目录：\(book.tocUrl)",
            "简介：\(book.displayIntro?.prefix(120) ?? "—")"
        ]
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
