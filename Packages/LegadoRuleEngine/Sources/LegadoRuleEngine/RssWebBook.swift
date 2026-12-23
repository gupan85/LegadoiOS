import Foundation
import SwiftSoup
import LegadoCore
import LegadoNetwork

/// 订阅源分类（`sortUrl` 中的 `名称::url` 条目）。
public struct RssSort: Sendable, Hashable, Identifiable {
    public var name: String
    public var url: String
    public var id: String { "\(name)|\(url)" }

    public init(name: String, url: String) {
        self.name = name
        self.url = url
    }
}

/// 一次订阅源刷新（可能跨多页）的结果。
public struct RssRefreshResult: Sendable {
    public var articles: [RssArticle]
    public var pagesFetched: Int
    public var firstPage: FetchedPage
    public var visitedURLs: [String]
    /// 达到 `maxPages` 后仍未抓取的后续页地址（供「加载更多」）。
    public var pendingNextPageURLs: [String]

    public init(
        articles: [RssArticle], pagesFetched: Int, firstPage: FetchedPage,
        visitedURLs: [String], pendingNextPageURLs: [String]
    ) {
        self.articles = articles
        self.pagesFetched = pagesFetched
        self.firstPage = firstPage
        self.visitedURLs = visitedURLs
        self.pendingNextPageURLs = pendingNextPageURLs
    }
}

/// RSS 订阅抓取与解析编排，对应 Android `Rss`（`RssSource` 规则驱动）：
/// - `ruleArticles` 在 RSS 2.0 / Atom（XML 解析）、JSON Feed（JSONPath）或普通 HTML 列表页上选出文章节点；
/// - `ruleTitle / ruleLink / rulePubDate / ruleDescription / ruleImage / ruleContent` 在单个文章节点上求值；
/// - `ruleNextPage` 取下一页；`sortUrl` 描述分类；`searchUrl` 支持 `{{key}}` 搜索；
/// - 正文：优先使用文章节点上的 `ruleContent`，否则抓取 `article.link` 后应用 `ruleContent`（缺省取整页），
///   再按 `contentWhitelist / contentBlacklist` 做行级正则过滤。
public struct RssWebBook: Sendable {
    public let context: RuleEngineContext

    public init(context: RuleEngineContext) {
        self.context = context
    }

    // MARK: - Sorts

    /// 解析订阅源分类：`sortUrl` 为空时仅「全部」；支持 `名称::url` 多行或 `&&` 分隔。
    public static func parseSorts(source: RssSource) -> [RssSort] {
        let raw = source.sortUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else {
            return [RssSort(name: "全部", url: source.sourceUrl)]
        }
        var parts: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            parts.append(contentsOf: JSoupAnalyzer.splitTopLevel(line, separators: ["&&"]))
        }
        var sorts: [RssSort] = []
        var seen = Set<String>()
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            var name: String
            var url: String
            if let range = trimmed.range(of: "::") {
                name = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                url = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                name = trimmed
                url = trimmed
            }
            let resolved = AnalyzeUrl.resolve(url, baseUrl: source.sourceUrl)
            guard !resolved.isEmpty else { continue }
            if name.isEmpty { name = resolved }
            let key = "\(name)|\(resolved)"
            guard seen.insert(key).inserted else { continue }
            sorts.append(RssSort(name: name, url: resolved))
        }
        return sorts.isEmpty ? [RssSort(name: "全部", url: source.sourceUrl)] : sorts
    }

    // MARK: - Fetch

    /// 按订阅源规则解析 URL 并发起请求（支持 `{{key}}` / `@js:` / 选项 / 重试 / 限流 / 字符集 / 订阅源头）。
    public func fetch(
        ruleUrl: String, baseUrl: String?, source: RssSource, key: String? = nil, page: Int? = nil
    ) async throws -> FetchedPage {
        let runtime = context.runtime(for: source)
        let rule = AnalyzeRule(
            baseUrl: baseUrl ?? source.sourceUrl, jsRuntime: runtime, variables: runtime.variables,
            rssSource: source
        )
        rule.page = page
        rule.webJsExecutor = context.webJsExecutor
        if let key { rule.setLocal("key", key) }
        let jsEval: (String) -> String = { code in AnalyzeRule.stringify(rule.evalJS(code)) }
        let built = try AnalyzeUrl.build(
            raw: ruleUrl, baseUrl: baseUrl ?? source.sourceUrl, rssSource: source, page: page, jsEval: jsEval
        )

        if built.webView {
            guard let loader = context.webViewLoader else {
                throw LegadoError.unsupported("webView 选项需要 App 层 WKWebView 支持")
            }
            var urlRequest = URLRequest(url: built.url)
            urlRequest.httpMethod = built.method
            urlRequest.httpBody = built.body
            for (k, v) in built.headers { urlRequest.setValue(v, forHTTPHeaderField: k) }
            let loaded = try await loader(urlRequest)
            let data = Data(loaded.html.utf8)
            return FetchedPage(
                requestedURL: built.url.absoluteString, url: loaded.url, body: loaded.html,
                statusCode: 200, headers: [:], rawData: data
            )
        }

        let request = HTTPRequest(
            url: built.url, method: built.method, headers: built.headers, body: built.body,
            timeout: built.timeout, followRedirects: built.followRedirects
        )
        if let limiter = context.rateLimiter(for: source) { await limiter.acquire() }

        var lastError: Error?
        let attempts = max(0, built.retry) + 1
        for attempt in 0..<attempts {
            do {
                let response = try await context.http.send(request)
                guard (200..<400).contains(response.statusCode) else {
                    throw LegadoError.network("HTTP \(response.statusCode)：\(built.url.absoluteString)")
                }
                let body = WebBook.decode(response: response, charset: built.charset)
                return FetchedPage(
                    requestedURL: built.url.absoluteString, url: response.finalURL.absoluteString,
                    body: body, statusCode: response.statusCode, headers: response.headers, rawData: response.data
                )
            } catch is CancellationError {
                throw LegadoError.cancelled
            } catch let error as LegadoError where error == .cancelled {
                throw error
            } catch {
                lastError = error
                if attempt < attempts - 1 {
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
        }
        throw lastError ?? LegadoError.network("请求失败：\(built.url.absoluteString)")
    }

    // MARK: - Articles

    /// 抓取一个分类的文章（跟随 `ruleNextPage`，最多 `maxPages` 页）；返回去重后的文章列表与未抓取的后续页。
    public func fetchArticles(
        source: RssSource, sort: RssSort? = nil, maxPages: Int = 1, nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) async throws -> RssRefreshResult {
        let target = sort ?? Self.parseSorts(source: source)[0]
        let limit = max(1, maxPages)
        var visited: [String] = []
        var visitedSet = Set<String>()
        var collected: [RssArticle] = []
        var seenLinks = Set<String>()
        var currentURL = target.url
        var pages = 0
        var firstPage: FetchedPage?

        while !currentURL.isEmpty, pages < limit, !visitedSet.contains(currentURL) {
            let page = try await fetch(ruleUrl: currentURL, baseUrl: source.sourceUrl, source: source, page: pages + 1)
            if firstPage == nil { firstPage = page }
            visitedSet.insert(currentURL)
            visited.append(currentURL)
            if visitedSet.insert(page.url).inserted { visited.append(page.url) }
            let parsed = analyzeArticles(
                source: source, body: page.body, baseUrl: page.url, sort: target.name, nowMillis: nowMillis
            )
            for article in parsed where seenLinks.insert(article.link).inserted {
                collected.append(article)
            }
            pages += 1
            let next = nextPageURLs(source: source, body: page.body, baseUrl: page.url)
            currentURL = next.first { !visitedSet.contains($0) } ?? ""
        }
        guard let firstPage else { throw LegadoError.parse("订阅源没有可抓取的分类：\(source.sourceName)") }
        let pending = currentURL.isEmpty ? [] : [currentURL]
        return RssRefreshResult(
            articles: collected, pagesFetched: pages, firstPage: firstPage,
            visitedURLs: visited, pendingNextPageURLs: pending
        )
    }

    /// 对已获取的订阅页正文做文章解析（调试页/离线测试复用，避免重复请求）。
    public func analyzeArticles(
        source: RssSource, body: String, baseUrl: String, sort: String = "全部",
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> [RssArticle] {
        let rule = makeRule(source: source, baseUrl: baseUrl)
        let content = Self.parseFeedContent(body: body, baseUrl: baseUrl)
        rule.setContent(content, baseUrl: baseUrl)
        guard let listRule = source.ruleArticles?.trimmingCharacters(in: .whitespacesAndNewlines), !listRule.isEmpty else {
            return []
        }
        let elements = rule.getRuleElements(listRule)
        var articles: [RssArticle] = []
        var seen = Set<String>()
        for (index, element) in elements.enumerated() {
            rule.setContent(element, baseUrl: baseUrl)
            var title = Self.normalizeWhitespace(rule.getString(source.ruleTitle))
            var link = rule.getString(source.ruleLink, isUrl: true).trimmingCharacters(in: .whitespacesAndNewlines)
            if link.isEmpty { link = baseUrl }
            if title.isEmpty { title = link }
            guard !title.isEmpty, seen.insert(link).inserted else { continue }

            let pubDateRaw = rule.getString(source.rulePubDate).trimmingCharacters(in: .whitespacesAndNewlines)
            let descriptionRaw = rule.getString(source.ruleDescription, unescape: false)
            let description = Self.htmlToPlainText(descriptionRaw)
            let imageRaw = rule.getString(source.ruleImage, isUrl: true).trimmingCharacters(in: .whitespacesAndNewlines)
            let contentRaw = rule.getString(source.ruleContent, unescape: false).trimmingCharacters(in: .whitespacesAndNewlines)
            let content = contentRaw.isEmpty ? nil : Self.sanitizeContent(
                contentRaw, whitelist: source.contentWhitelist, blacklist: source.contentBlacklist
            )
            let order = Self.parseDateMillis(pubDateRaw) ?? (nowMillis - Int64(index))
            let article = RssArticle(
                origin: source.sourceUrl, sort: sort, title: title, order: order, link: link,
                pubDate: pubDateRaw.isEmpty ? nil : pubDateRaw,
                description: description.isEmpty ? nil : description,
                content: content,
                image: imageRaw.isEmpty ? nil : imageRaw,
                group: "默认分组", read: false, type: source.type, savedAt: nowMillis
            )
            articles.append(article)
        }
        return articles
    }

    /// 下一页地址（`ruleNextPage`，支持 CSS / JSON / `@js:`，`isUrl` 自动绝对化）。
    public func nextPageURLs(source: RssSource, body: String, baseUrl: String) -> [String] {
        nextURLs(rule: source.ruleNextPage, source: source, body: body, baseUrl: baseUrl)
    }

    /// 在订阅页正文上按分类抓取搜索：`searchUrl` 中可用 `{{key}}`、`@js:` 与 URL 选项。
    public func search(source: RssSource, key: String, page: Int = 1) async throws -> [RssArticle] {
        guard let searchUrl = source.searchUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !searchUrl.isEmpty else {
            throw LegadoError.rule("订阅源未配置搜索 URL：\(source.sourceName)")
        }
        let keyword = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw LegadoError.rule("搜索关键词为空") }
        let fetched = try await fetch(ruleUrl: searchUrl, baseUrl: source.sourceUrl, source: source, key: keyword, page: page)
        return analyzeArticles(source: source, body: fetched.body, baseUrl: fetched.url, sort: "搜索")
    }

    // MARK: - Content

    /// 抓取文章正文（HTML）：已有 `article.content` 直接返回；否则请求 `article.link` 并按 `ruleContent` 提取，
    /// 支持 `nextContentUrl` 追加后续页，最后做白/黑名单过滤。结果为空时回退到 `article.description`。
    public func content(source: RssSource, article: RssArticle, maxNextPages: Int = 3) async throws -> String {
        if let cached = article.content?.trimmingCharacters(in: .whitespacesAndNewlines), !cached.isEmpty {
            return cached
        }
        let first = try await fetch(ruleUrl: article.link, baseUrl: source.sourceUrl, source: source)
        var html = analyzeContent(source: source, body: first.body, baseUrl: first.url, article: article)
        var visited: Set<String> = [first.url, article.link]
        var nextURL = nextURLs(rule: source.nextContentUrl, source: source, body: first.body, baseUrl: first.url)
            .first { !visited.contains($0) }
        var pages = 1
        while let url = nextURL, pages < max(1, maxNextPages) {
            visited.insert(url)
            guard let page = try? await fetch(ruleUrl: url, baseUrl: first.url, source: source) else { break }
            visited.insert(page.url)
            let part = analyzeContent(source: source, body: page.body, baseUrl: page.url, article: article)
            if !part.isEmpty { html += "\n" + part }
            pages += 1
            nextURL = nextURLs(rule: source.nextContentUrl, source: source, body: page.body, baseUrl: page.url)
                .first { !visited.contains($0) }
        }
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return article.description ?? ""
    }

    /// 在已获取的文章页 HTML 上应用 `ruleContent`（缺省取整页）与白/黑名单过滤。
    public func analyzeContent(source: RssSource, body: String, baseUrl: String, article: RssArticle? = nil) -> String {
        let rule = makeRule(source: source, baseUrl: baseUrl)
        rule.rssArticle = article
        let contentRule = source.ruleContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var content: String
        if contentRule.isEmpty {
            content = body
        } else {
            rule.setContent(body, baseUrl: baseUrl)
            let extracted = rule.getString(contentRule, unescape: false).trimmingCharacters(in: .whitespacesAndNewlines)
            content = extracted.isEmpty ? body : extracted
        }
        content = Self.sanitizeContent(content, whitelist: source.contentWhitelist, blacklist: source.contentBlacklist)
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Helpers

    private func makeRule(source: RssSource, baseUrl: String?) -> AnalyzeRule {
        let runtime = context.runtime(for: source)
        let rule = AnalyzeRule(
            baseUrl: baseUrl ?? source.sourceUrl, jsRuntime: runtime, variables: runtime.variables, rssSource: source
        )
        rule.webJsExecutor = context.webJsExecutor
        return rule
    }

    private func nextURLs(rule ruleText: String?, source: RssSource, body: String, baseUrl: String) -> [String] {
        guard let ruleText = ruleText?.trimmingCharacters(in: .whitespacesAndNewlines), !ruleText.isEmpty else { return [] }
        let rule = makeRule(source: source, baseUrl: baseUrl)
        rule.setContent(Self.parseFeedContent(body: body, baseUrl: baseUrl), baseUrl: baseUrl)
        return (rule.getStringList(ruleText, isUrl: true) ?? []).filter { !$0.isEmpty }
    }

    /// 按内容形态选择解析方式：JSON（`{` / `[` 开头）→ JSONSerialization；XML Feed（`<?xml` / `<rss` / `<feed` / `<rdf`）
    /// → SwiftSoup XML 解析（保留标签大小写与命名空间，避免 HTML 解析器把未闭合的 `<description>` 嵌套到下一个 `<item>`）；
    /// 其他按 HTML 交给 `AnalyzeRule`。
    public static func parseFeedContent(body: String, baseUrl: String) -> Any {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first, first == "{" || first == "[" {
            if let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                return obj
            }
        }
        let head = String(trimmed.prefix(1024)).lowercased()
        if head.hasPrefix("<?xml") || head.contains("<rss") || head.contains("<feed") || head.contains("<rdf:rdf") {
            if let doc = try? SwiftSoup.parse(body, baseUrl, Parser.xmlParser()) {
                return doc
            }
        }
        return body
    }

    /// 白/黑名单过滤：按行（或 `&&`）拆分为正则；黑名单删除命中片段，白名单仅保留命中片段（无任何命中时保留原文）。
    public static func sanitizeContent(_ content: String, whitelist: String?, blacklist: String?) -> String {
        var result = content
        if let blacklist = blacklist?.trimmingCharacters(in: .whitespacesAndNewlines), !blacklist.isEmpty {
            for pattern in patterns(from: blacklist) {
                guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { continue }
                let range = NSRange(location: 0, length: (result as NSString).length)
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "")
            }
        }
        if let whitelist = whitelist?.trimmingCharacters(in: .whitespacesAndNewlines), !whitelist.isEmpty {
            var matched: [String] = []
            for pattern in patterns(from: whitelist) {
                guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { continue }
                let ns = result as NSString
                for match in regex.matches(in: result, options: [], range: NSRange(location: 0, length: ns.length)) {
                    let text = ns.substring(with: match.range)
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { matched.append(text) }
                }
            }
            if !matched.isEmpty { result = matched.joined(separator: "\n") }
        }
        return result
    }

    private static func patterns(from text: String) -> [String] {
        var out: [String] = []
        for line in text.components(separatedBy: .newlines) {
            out.append(contentsOf: JSoupAnalyzer.splitTopLevel(line, separators: ["&&"]))
        }
        return out.filter { !$0.isEmpty }
    }

    /// HTML → 纯文本（块级元素与 `<br>` 均转为换行，连续空行折叠），供列表摘要与原生阅读渲染。
    public static func htmlToPlainText(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: "(?is)<(script|style|noscript)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<hr\\s*/?>", with: "\n", options: .regularExpression)
        // 兼容未闭合的块级标签：开始与结束标签都视作段落分隔
        text = text.replacingOccurrences(of: "(?i)</?(p|div|section|article|blockquote|li|ul|ol|tr|h[1-6]|pre)(\\s[^>]*)?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = AnalyzeRule.unescapeHTML(text)
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        text = text.replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
        let lines: [String] = text.components(separatedBy: "\n").map { line in
            line.trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{00A0}\u{3000}"))
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func normalizeWhitespace(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 解析常见订阅日期格式为毫秒时间戳；无法解析返回 nil。
    public static func parseDateMillis(_ raw: String) -> Int64? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.allSatisfy({ $0.isNumber }) {
            guard let value = Int64(text) else { return nil }
            if value > 100_000_000_000 { return value }        // 毫秒
            if value > 100_000_000 { return value * 1000 }     // 秒
            return nil
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return Int64(date.timeIntervalSince1970 * 1000) }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return Int64(date.timeIntervalSince1970 * 1000) }
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm Z", "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss.SSSZ",
            "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd",
            "yyyy年MM月dd日 HH:mm:ss", "yyyy年MM月dd日 HH:mm", "yyyy年MM月dd日"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return Int64(date.timeIntervalSince1970 * 1000) }
        }
        // 2026-12-23T10:00:00+08:00（带冒号偏移的 ISO 变体）
        let normalized = text.replacingOccurrences(of: "([+-]\\d{2}):(\\d{2})$", with: "$1$2", options: .regularExpression)
        if normalized != text {
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
            if let date = formatter.date(from: normalized) { return Int64(date.timeIntervalSince1970 * 1000) }
        }
        return nil
    }
}
