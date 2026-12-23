import Foundation
import LegadoCore
import LegadoRuleEngine

/// 订阅源调试步骤（分类 / 文章列表 / 正文）。
enum RssDebugStep: String, CaseIterable, Identifiable, Sendable {
    case sorts, articles, content

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sorts: "分类"
        case .articles: "文章"
        case .content: "正文"
        }
    }

    var systemImage: String {
        switch self {
        case .sorts: "square.grid.2x2"
        case .articles: "list.bullet"
        case .content: "doc.richtext"
        }
    }

    var inputPrompt: String {
        switch self {
        case .sorts: "无需输入，直接列出 sortUrl 解析出的分类"
        case .articles: "分类名称或分类 URL（留空使用第一个分类）"
        case .content: "文章链接 URL"
        }
    }

    var placeholder: String {
        switch self {
        case .sorts: "点击开始调试"
        case .articles: "留空自动使用第一个分类"
        case .content: "https://example.com/post/1"
        }
    }
}

/// 一次订阅源调试的输出：请求地址 + 原始响应 + 摘要 + 结果行 + 耗时。
struct RssDebugOutput: Sendable {
    var step: RssDebugStep
    var requestURL: String
    var rawHTML: String
    var summary: String
    var lines: [String]
    var durationMilliseconds: Int
}

/// 订阅源调试执行器：只依赖 `RssWebBook`，可脱离 UI 单测。
struct RssDebugger: Sendable {
    let rssWebBook: RssWebBook

    func run(step: RssDebugStep, source: RssSource, input: String) async throws -> RssDebugOutput {
        let started = Date()
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestURL: String
        let rawHTML: String
        let summary: String
        let lines: [String]

        switch step {
        case .sorts:
            let sorts = RssWebBook.parseSorts(source: source)
            requestURL = sorts.first?.url ?? source.sourceUrl
            rawHTML = source.sortUrl ?? ""
            summary = "共解析到 \(sorts.count) 个分类"
            lines = sorts.map { "\($0.name) → \($0.url)" }

        case .articles:
            let sorts = RssWebBook.parseSorts(source: source)
            let target: RssSort
            if trimmed.isEmpty {
                target = sorts[0]
            } else if let match = sorts.first(where: { $0.name == trimmed || $0.url == trimmed }) {
                target = match
            } else {
                let directURL = trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://")
                target = RssSort(name: trimmed, url: directURL ? trimmed : source.sourceUrl)
            }
            let result = try await rssWebBook.fetchArticles(source: source, sort: target, maxPages: 1)
            requestURL = result.firstPage.url
            rawHTML = result.firstPage.body
            summary = "HTTP \(result.firstPage.statusCode) · \(rawHTML.count) 字符 · 解析到 \(result.articles.count) 篇文章"
            lines = result.articles.map { article in
                var parts = [article.title]
                if let pubDate = article.pubDate, !pubDate.isEmpty { parts.append("时间：\(pubDate)") }
                if let content = article.content, !content.isEmpty { parts.append("正文 \(content.count) 字符") } else { parts.append("无正文") }
                parts.append(article.link)
                return parts.joined(separator: " · ")
            }

        case .content:
            guard !trimmed.isEmpty else { throw LegadoError.rule("请输入文章链接 URL") }
            let page = try await rssWebBook.fetch(ruleUrl: trimmed, baseUrl: source.sourceUrl, source: source)
            let article = RssArticle(
                origin: source.sourceUrl, sort: "调试", title: "调试文章", link: trimmed, group: "默认分组"
            )
            let content = rssWebBook.analyzeContent(source: source, body: page.body, baseUrl: page.url, article: article)
            let plain = RssWebBook.htmlToPlainText(content)
            requestURL = page.url
            rawHTML = page.body
            summary = "HTTP \(page.statusCode) · \(page.body.count) 字符 · 正文 \(plain.count) 字符"
            lines = [
                "正文长度：\(plain.count) 字符",
                "正文预览：",
                String(plain.prefix(400))
            ]
        }

        return RssDebugOutput(
            step: step, requestURL: requestURL, rawHTML: rawHTML, summary: summary, lines: lines,
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000)
        )
    }
}

@MainActor
extension AppEnvironment {
    var rssDebugger: RssDebugger {
        RssDebugger(rssWebBook: rssWebBook)
    }
}
