import Foundation
import SwiftSoup
import LegadoCore
import LegadoNetwork

/// 一次网络请求的最终结果。
public struct FetchedPage: Sendable {
    public var requestedURL: String
    public var url: String
    public var body: String
    public var statusCode: Int
    public var headers: [String: String]
    public var rawData: Data

    public var wasRedirected: Bool {
        guard let a = URL(string: requestedURL), let b = URL(string: url) else { return false }
        return a.absoluteString != b.absoluteString
    }
}

/// 正文解析结果：正文文本 + 可能被正文规则改写的标题。
public struct ChapterContent: Sendable {
    public var text: String
    public var title: String
    public var subContent: String?
}

/// 书源取数编排，对应 Android `WebBook` + `BookList` + `BookInfo` + `BookChapterList` + `BookContent`。
public struct WebBook: Sendable {
    public let context: RuleEngineContext

    public init(context: RuleEngineContext) {
        self.context = context
    }

    // MARK: - Search / Explore

    public func search(
        source: BookSource,
        key: String,
        page: Int = 1,
        filter: (@Sendable (_ name: String, _ author: String, _ kind: String?) -> Bool)? = nil,
        shouldBreak: (@Sendable (_ count: Int) -> Bool)? = nil
    ) async throws -> [SearchBook] {
        if source.isJsSource {
            return try await JsSourceBook(context: context).search(
                source: source, key: key, page: page, filter: filter, shouldBreak: shouldBreak
            )
        }
        guard let searchUrl = source.searchUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !searchUrl.isEmpty else {
            throw LegadoError.rule("搜索 URL 为空：\(source.bookSourceName)")
        }
        let fetched = try await fetch(ruleUrl: searchUrl, baseUrl: source.bookSourceUrl, source: source, page: page, key: key)
        return try analyzeBookList(
            source: source, body: fetched.body, baseUrl: fetched.url, ruleUrl: fetched.url,
            isSearch: true, isRedirect: fetched.wasRedirected, filter: filter, shouldBreak: shouldBreak
        )
    }

    public func explore(
        source: BookSource,
        url: String,
        page: Int = 1,
        filter: (@Sendable (_ name: String, _ author: String, _ kind: String?) -> Bool)? = nil
    ) async throws -> [SearchBook] {
        if source.isJsSource {
            return try await JsSourceBook(context: context).explore(source: source, url: url, page: page, filter: filter)
        }
        let fetched = try await fetch(ruleUrl: url, baseUrl: source.bookSourceUrl, source: source, page: page)
        return try analyzeBookList(
            source: source, body: fetched.body, baseUrl: fetched.url, ruleUrl: fetched.url,
            isSearch: false, isRedirect: fetched.wasRedirected, filter: filter, shouldBreak: nil
        )
    }

    /// 对已获取的搜索页 HTML 做列表解析（调试页/离线复现复用，避免重复请求）。
    public func analyzeSearch(source: BookSource, body: String, baseUrl: String, ruleUrl: String? = nil, isRedirect: Bool = false) throws -> [SearchBook] {
        try analyzeBookList(
            source: source, body: body, baseUrl: baseUrl, ruleUrl: ruleUrl ?? baseUrl,
            isSearch: true, isRedirect: isRedirect, filter: nil, shouldBreak: nil
        )
    }

    /// 对已获取的发现页 HTML 做列表解析。
    public func analyzeExplore(source: BookSource, body: String, baseUrl: String, ruleUrl: String? = nil, isRedirect: Bool = false) throws -> [SearchBook] {
        try analyzeBookList(
            source: source, body: body, baseUrl: baseUrl, ruleUrl: ruleUrl ?? baseUrl,
            isSearch: false, isRedirect: isRedirect, filter: nil, shouldBreak: nil
        )
    }

    /// 解析书源的发现分类：支持 `分类::url` 文本、JSON 数组，以及 `@js:` / `<js>` 动态生成。
    public func exploreKinds(source: BookSource) -> [ExploreKind] {
        guard let raw = source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return [] }
        let lower = raw.lowercased()
        if lower.hasPrefix("@js:") {
            let value = context.runtime(for: source).evaluateSync(String(raw.dropFirst(4)))
            return ExploreKind.parseList(AnalyzeRule.stringify(value))
        }
        if lower.hasPrefix("<js>") {
            let body = String(raw.dropFirst(4))
            let code = body.range(of: "<", options: .backwards).map { String(body[..<$0.lowerBound]) } ?? body
            let value = context.runtime(for: source).evaluateSync(code)
            return ExploreKind.parseList(AnalyzeRule.stringify(value))
        }
        return ExploreKind.parseList(raw)
    }

    /// 精准搜索：在书源中按「书名 + 作者」精确命中第一本。
    public func preciseSearch(source: BookSource, name: String, author: String) async throws -> Book {
        let key = author.isEmpty ? name : name
        let results = try await search(source: source, key: key, filter: { n, a, _ in
            n == name && (author.isEmpty || a == author)
        }, shouldBreak: { $0 > 0 })
        guard let first = results.first else {
            throw LegadoError.parse("未搜索到 \(name)(\(author))")
        }
        return Book(
            bookUrl: first.bookUrl, tocUrl: first.bookUrl, origin: first.origin, originName: first.originName,
            name: first.name, author: first.author, kind: first.kind, coverUrl: first.coverUrl,
            intro: first.intro, type: source.bookSourceType.rawValue, wordCount: first.wordCount
        )
    }

    // MARK: - Book info

    public func bookInfo(source: BookSource, book: Book, canReName: Bool = true, html: String? = nil) async throws -> Book {
        var book = book
        if source.isJsSource, html == nil {
            return try await JsSourceBook(context: context).bookInfo(source: source, book: book, canReName: canReName)
        }
        if book.origin.isEmpty || book.origin == Book.localOrigin { book.origin = source.bookSourceUrl }
        if book.originName.isEmpty { book.originName = source.bookSourceName }
        book.type = source.bookSourceType.rawValue
        if let html, !html.isEmpty {
            analyzeBookInfo(source: source, book: &book, baseUrl: book.bookUrl, redirectUrl: book.bookUrl, body: html, canReName: canReName)
            return book
        }
        let fetched = try await fetch(ruleUrl: book.bookUrl, baseUrl: source.bookSourceUrl, source: source, book: book)
        analyzeBookInfo(source: source, book: &book, baseUrl: book.bookUrl, redirectUrl: fetched.url, body: fetched.body, canReName: canReName)
        return book
    }

    /// 对齐 Android `BookInfo.analyzeBookInfo` 的字段处理顺序与容错策略。
    public func analyzeBookInfo(source: BookSource, book: inout Book, baseUrl: String, redirectUrl: String, body: String, canReName: Bool) {
        let infoRule = source.ruleBookInfo ?? BookInfoRule()
        let rule = makeRule(source: source, book: book, baseUrl: baseUrl)
        rule.fromBookInfo = true
        rule.setContent(body, baseUrl: baseUrl)

        if let initRule = infoRule.initRule?.trimmingCharacters(in: .whitespacesAndNewlines), !initRule.isEmpty {
            if let element = rule.getElement(initRule) {
                rule.setContent(element)
            }
        }
        let rename = canReName && !(infoRule.canReName ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        let name = HtmlFormatter.formatBookName(rule.getString(infoRule.name))
        if !name.isEmpty && (rename || book.name.isEmpty) { book.name = name }
        let author = HtmlFormatter.formatBookAuthor(rule.getString(infoRule.author))
        if !author.isEmpty && (rename || book.author.isEmpty) { book.author = author }

        if let kinds = rule.getStringList(infoRule.kind) {
            let kind = kinds.filter { !$0.isEmpty }.joined(separator: ",")
            if !kind.isEmpty { book.kind = kind }
        }
        let wordCount = HtmlFormatter.wordCountFormat(rule.getString(infoRule.wordCount))
        if !wordCount.isEmpty { book.wordCount = wordCount }
        let lastChapter = rule.getString(infoRule.lastChapter)
        if !lastChapter.isEmpty { book.latestChapterTitle = lastChapter }

        let intro = rule.getString(infoRule.intro)
        let introTrim = intro.drop(while: { $0.isWhitespace })
        if introTrim.hasPrefix("<usehtml>") || introTrim.hasPrefix("<md>") || introTrim.hasPrefix("<useweb>") {
            book.intro = String(introTrim)
        } else {
            let formatted = HtmlFormatter.formatIntro(intro)
            if !formatted.isEmpty { book.intro = formatted }
        }

        let cover = rule.getString(infoRule.coverUrl)
        if !cover.isEmpty {
            book.coverUrl = AnalyzeUrl.resolve(cover.trimmingCharacters(in: .whitespacesAndNewlines), baseUrl: redirectUrl)
        }

        let tocUrl = rule.getString(infoRule.tocUrl, isUrl: true)
        book.tocUrl = tocUrl.isEmpty ? baseUrl : tocUrl
        if book.tocUrl == baseUrl {
            book.tocHtml = body
        }
    }

    // MARK: - Chapter list

    public func chapterList(source: BookSource, book: Book, fromBookInfo: Bool = false, html: String? = nil) async throws -> [BookChapter] {
        if source.isJsSource, html == nil {
            return try await JsSourceBook(context: context).chapterList(source: source, book: book)
        }
        let tocRule = source.ruleToc ?? TocRule()
        var reverse = false
        var listRule = tocRule.chapterList ?? ""
        if listRule.hasPrefix("-") { reverse = true; listRule.removeFirst() }
        if listRule.hasPrefix("+") { listRule.removeFirst() }

        var collected: [BookChapter] = []
        var visited: Set<String> = []

        let firstPage: (body: String, baseUrl: String, redirectUrl: String)
        if let html, !html.isEmpty {
            firstPage = (html, book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl, book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl)
        } else if book.bookUrl == book.tocUrl, let cached = book.tocHtml, !cached.isEmpty {
            firstPage = (cached, book.tocUrl, book.tocUrl)
        } else {
            let tocUrl = book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl
            let fetched = try await fetch(ruleUrl: tocUrl, baseUrl: book.bookUrl, source: source, book: book)
            firstPage = (fetched.body, tocUrl, fetched.url)
        }
        visited.insert(firstPage.redirectUrl)
        visited.insert(firstPage.baseUrl)

        var pageData = analyzeChapterListPage(
            source: source, book: book, tocRule: tocRule, listRule: listRule,
            body: firstPage.body, baseUrl: firstPage.baseUrl, redirectUrl: firstPage.redirectUrl,
            fromBookInfo: fromBookInfo, getNextUrl: true
        )
        collected.append(contentsOf: pageData.chapters)

        if pageData.nextUrls.count == 1 {
            var nextUrl = pageData.nextUrls[0]
            while !nextUrl.isEmpty && !visited.contains(nextUrl) {
                visited.insert(nextUrl)
                let fetched = try await fetch(ruleUrl: nextUrl, baseUrl: firstPage.baseUrl, source: source, book: book)
                pageData = analyzeChapterListPage(
                    source: source, book: book, tocRule: tocRule, listRule: listRule,
                    body: fetched.body, baseUrl: nextUrl, redirectUrl: fetched.url,
                    fromBookInfo: fromBookInfo, getNextUrl: true
                )
                collected.append(contentsOf: pageData.chapters)
                nextUrl = pageData.nextUrls.first ?? ""
            }
        } else if pageData.nextUrls.count > 1 {
            let urls = pageData.nextUrls
            let base = firstPage.baseUrl
            let pages = try await fetchPagesConcurrently(urls: urls, baseUrl: base, source: source, book: book)
            for (url, fetched) in pages {
                let data = analyzeChapterListPage(
                    source: source, book: book, tocRule: tocRule, listRule: listRule,
                    body: fetched.body, baseUrl: url, redirectUrl: fetched.url,
                    fromBookInfo: fromBookInfo, getNextUrl: false
                )
                collected.append(contentsOf: data.chapters)
            }
        }

        if collected.isEmpty { throw LegadoError.parse("目录为空：\(source.bookSourceName)") }
        var list = reverse ? collected.reversed().map { $0 } : collected
        // 去重（保持顺序）
        var seen: Set<String> = []
        list = list.filter { chapter in
            let key = "\(chapter.title)|\(chapter.url)"
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
        if book.readConfig?.reverseToc == true { list.reverse() }
        for index in list.indices { list[index].index = index }

        // formatJs：逐章格式化标题
        if let formatJs = tocRule.formatJs, !formatJs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let runtime = context.runtime(for: source)
            for index in list.indices {
                let chapter = list[index]
                var bindings: [String: Any] = [
                    "index": index + 1, "gInt": 0, "title": chapter.title,
                    "chapter": AnalyzeRule.chapterDictionary(chapter)
                ]
                if let bookDict = Optional(AnalyzeRule.bookDictionary(book)) { bindings["book"] = bookDict }
                if let value = runtime.evaluateSync(formatJs, bindings: bindings), !(value is NSNull) {
                    let title = AnalyzeRule.stringify(value)
                    if !title.isEmpty { list[index].title = title }
                }
            }
        }
        return list
    }

    private func fetchPagesConcurrently(urls: [String], baseUrl: String, source: BookSource, book: Book) async throws -> [(String, FetchedPage)] {
        try await withThrowingTaskGroup(of: (Int, FetchedPage).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    let page = try await fetch(ruleUrl: url, baseUrl: baseUrl, source: source, book: book)
                    return (index, page)
                }
            }
            var results: [(Int, FetchedPage)] = []
            for try await item in group { results.append(item) }
            results.sort { $0.0 < $1.0 }
            return Array(zip(urls, results.map { $0.1 }))
        }
    }

    private func analyzeChapterListPage(
        source: BookSource, book: Book, tocRule: TocRule, listRule: String,
        body: String, baseUrl: String, redirectUrl: String, fromBookInfo: Bool, getNextUrl: Bool
    ) -> (chapters: [BookChapter], nextUrls: [String]) {
        let rule = makeRule(source: source, book: book, baseUrl: baseUrl)
        rule.fromBookInfo = fromBookInfo
        rule.setContent(body, baseUrl: baseUrl)
        let elements = rule.getRuleElements(listRule)
        var nextUrls: [String] = []
        if getNextUrl, let nextRule = tocRule.nextTocUrl, !nextRule.isEmpty {
            let list = rule.getStringList(nextRule, isUrl: true) ?? []
            for url in list where url != redirectUrl && !url.isEmpty {
                nextUrls.append(url)
            }
        }
        guard !elements.isEmpty else { return ([], nextUrls) }

        var chapters: [BookChapter] = []
        for (index, element) in elements.enumerated() {
            rule.setContent(element, baseUrl: baseUrl)
            var chapter = BookChapter(bookUrl: book.bookUrl, index: index, title: "", url: "", baseUrl: redirectUrl)
            rule.chapter = chapter
            chapter.title = rule.getString(tocRule.chapterName).trimmingCharacters(in: .whitespacesAndNewlines)
            chapter.url = rule.getString(tocRule.chapterUrl).trimmingCharacters(in: .whitespacesAndNewlines)
            let info = rule.getString(tocRule.updateTime)
            let isVolume = rule.getString(tocRule.isVolume)
            if isVolume.isTrue {
                chapter.isVolume = true
            } else if let match = info.firstMatch(of: /\s*([0-9万千百\.]{1,6}字)/) {
                chapter.wordCount = Self.parseWordCount(String(match.1))
            }
            if chapter.url.isEmpty {
                chapter.url = chapter.isVolume ? chapter.title + "\(index)" : baseUrl
            }
            guard !chapter.title.isEmpty else { continue }
            if rule.getString(tocRule.isVip).isTrue { chapter.isVip = true }
            if rule.getString(tocRule.isPay).isTrue { chapter.isPay = true }
            chapters.append(chapter)
        }
        return (chapters, nextUrls)
    }

    // MARK: - Content

    public func content(
        source: BookSource, book: Book, chapter: BookChapter, nextChapterUrl: String? = nil, html: String? = nil
    ) async throws -> ChapterContent {
        if source.isJsSource, html == nil {
            return try await JsSourceBook(context: context).content(
                source: source, book: book, chapter: chapter, nextChapterUrl: nextChapterUrl
            )
        }
        let contentRule = source.ruleContent ?? ContentRule()
        if (contentRule.content ?? "").isEmpty {
            return ChapterContent(text: chapter.url, title: chapter.title)
        }
        if chapter.isVolume && chapter.url.hasPrefix(chapter.title) {
            return ChapterContent(text: "", title: chapter.title)
        }
        let chapterAbsolute = AnalyzeUrl.resolve(chapter.url, baseUrl: book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl)

        let firstBody: String
        let firstBaseUrl: String
        let firstRedirect: String
        if let html, !html.isEmpty {
            firstBody = html
            firstBaseUrl = chapterAbsolute
            firstRedirect = chapterAbsolute
        } else if chapter.url == book.bookUrl, let tocHtml = book.tocHtml, !tocHtml.isEmpty {
            firstBody = tocHtml
            firstBaseUrl = chapterAbsolute
            firstRedirect = chapterAbsolute
        } else {
            let fetched = try await fetch(ruleUrl: chapter.url, baseUrl: book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl, source: source, book: book, chapter: chapter, nextChapterUrl: nextChapterUrl)
            firstBody = fetched.body
            firstBaseUrl = chapterAbsolute
            firstRedirect = fetched.url
        }

        var pageData = analyzeContentPage(
            source: source, book: book, chapter: chapter, contentRule: contentRule,
            body: firstBody, baseUrl: firstBaseUrl, redirectUrl: firstRedirect,
            nextChapterUrl: nextChapterUrl, getNextPageUrl: true
        )
        var contentList = [pageData.content]
        var visited: Set<String> = [firstBaseUrl, firstRedirect]

        if pageData.nextUrls.count == 1 {
            var nextUrl = pageData.nextUrls[0]
            while !nextUrl.isEmpty && !visited.contains(nextUrl) {
                if let nextChapterUrl, !nextChapterUrl.isEmpty,
                   AnalyzeUrl.resolve(nextUrl, baseUrl: firstRedirect) == AnalyzeUrl.resolve(nextChapterUrl, baseUrl: firstRedirect) {
                    break
                }
                visited.insert(nextUrl)
                let fetched = try await fetch(ruleUrl: nextUrl, baseUrl: firstRedirect, source: source, book: book, chapter: chapter, nextChapterUrl: nextChapterUrl)
                pageData = analyzeContentPage(
                    source: source, book: book, chapter: chapter, contentRule: contentRule,
                    body: fetched.body, baseUrl: nextUrl, redirectUrl: fetched.url,
                    nextChapterUrl: nextChapterUrl, getNextPageUrl: false
                )
                contentList.append(pageData.content)
                nextUrl = pageData.nextUrls.first ?? ""
            }
        } else if pageData.nextUrls.count > 1 {
            let urls = pageData.nextUrls
            let base = firstRedirect
            let pages = try await fetchPagesConcurrently(urls: urls, baseUrl: base, source: source, book: book)
            for (url, fetched) in pages {
                let data = analyzeContentPage(
                    source: source, book: book, chapter: chapter, contentRule: contentRule,
                    body: fetched.body, baseUrl: url, redirectUrl: fetched.url,
                    nextChapterUrl: nextChapterUrl, getNextPageUrl: false
                )
                contentList.append(data.content)
            }
        }

        var contentStr = contentList.joined(separator: "\n")
        let rule = makeRule(source: source, book: book, chapter: chapter, baseUrl: firstBaseUrl)
        rule.nextChapterUrl = nextChapterUrl
        rule.setContent(firstBody, baseUrl: firstBaseUrl)

        if let replaceRegex = contentRule.replaceRegex, !replaceRegex.isEmpty {
            contentStr = contentStr.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n")
            contentStr = rule.getString(replaceRegex, content: contentStr)
        }

        var title = chapter.title
        if let titleRule = contentRule.title, !titleRule.trimmingCharacters(in: .whitespaces).isEmpty {
            let rawTitle = rule.getString(titleRule)
            if !rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let match = rawTitle.firstMatch(of: /(.*)((?:data|https?):[\s\S]+)$/) {
                    let group1 = String(match.1)
                    title = group1.isEmpty ? chapter.title : group1
                } else {
                    title = rawTitle
                }
            }
        }
        if !chapter.isVolume && contentStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw LegadoError.parse("内容为空：\(chapter.title)")
        }
        return ChapterContent(text: contentStr, title: title, subContent: pageData.subContent)
    }

    private func analyzeContentPage(
        source: BookSource, book: Book, chapter: BookChapter, contentRule: ContentRule,
        body: String, baseUrl: String, redirectUrl: String, nextChapterUrl: String?, getNextPageUrl: Bool
    ) -> (content: String, nextUrls: [String], subContent: String?) {
        let rule = makeRule(source: source, book: book, chapter: chapter, baseUrl: baseUrl)
        rule.nextChapterUrl = nextChapterUrl
        rule.setContent(body, baseUrl: baseUrl)
        var content = rule.getString(contentRule.content, unescape: false)
        if source.bookSourceType == .text || source.bookSourceType == .image {
            content = HtmlFormatter.formatContent(content, baseUrl: redirectUrl)
        }
        var nextUrls: [String] = []
        if getNextPageUrl, let nextRule = contentRule.nextContentUrl, !nextRule.isEmpty {
            nextUrls = rule.getStringList(nextRule, isUrl: true) ?? []
        }
        var subContent: String?
        if let subRule = contentRule.subContent, !subRule.trimmingCharacters(in: .whitespaces).isEmpty {
            let raw = rule.getString(subRule)
            if !raw.isEmpty { subContent = raw }
        }
        return (content, nextUrls, subContent)
    }

    // MARK: - Batch content / Review（Phase 9）

    /// 批量正文：JS 单文件源调用 `getContentBatch`（`java.cacheContent` 回存）；返回批量上下文。
    /// 非 JS 源或未声明 `getContentBatch` 时返回 nil，由调用方退回单章流程。
    public func contentBatch(source: BookSource, book: Book, chapters: [BookChapter]) async throws -> BatchContentContext? {
        guard source.isJsSource else { return nil }
        return try await JsSourceBook(context: context).contentBatch(source: source, book: book, chapters: chapters)
    }

    public func reviewEngine() -> ReviewEngine {
        ReviewEngine(webBook: self)
    }

    /// 段评统计（声明式规则或 JS 源 `getReviewSummary`）。
    public func reviewSummary(source: BookSource, book: Book, chapter: BookChapter) async throws -> ReviewRuleParser.SummaryResult? {
        try await reviewEngine().summary(source: source, book: book, chapter: chapter)
    }

    /// 段评详情（声明式规则或 JS 源 `getReviewDetail`）。
    public func reviewDetail(
        source: BookSource, book: Book, chapter: BookChapter, paraIndex: Int, paraData: String, page: Int = 1
    ) async throws -> ReviewRuleParser.DetailPage? {
        try await reviewEngine().detail(
            source: source, book: book, chapter: chapter, paraIndex: paraIndex, paraData: paraData, page: page
        )
    }

    /// 段评回复（声明式 `reviewQuoteUrl` 或 JS 源 `getReviewReplies`）。
    public func reviewReplies(
        source: BookSource, book: Book, chapter: BookChapter,
        paraIndex: Int, paraData: String, reviewId: String, page: Int = 1
    ) async throws -> [ReviewRuleParser.DetailItem]? {
        try await reviewEngine().replies(
            source: source, book: book, chapter: chapter, paraIndex: paraIndex,
            paraData: paraData, reviewId: reviewId, page: page
        )
    }

    // MARK: - Fetch

    /// 解析 URL 规则并发起请求（支持 @js:/{{}}/页码/选项/重试/限流/字符集）。
    public func fetch(
        ruleUrl: String, baseUrl: String?, source: BookSource, book: Book? = nil, chapter: BookChapter? = nil,
        page: Int? = nil, key: String? = nil, nextChapterUrl: String? = nil,
        locals: [String: String] = [:]
    ) async throws -> FetchedPage {
        let runtime = context.runtime(for: source)
        let rule = AnalyzeRule(
            source: source, book: book, chapter: chapter, baseUrl: baseUrl ?? source.bookSourceUrl,
            jsRuntime: runtime, variables: runtime.variables
        )
        rule.page = page
        rule.nextChapterUrl = nextChapterUrl
        rule.webJsExecutor = context.webJsExecutor
        if let key { rule.setLocal("key", key) }
        for (name, value) in locals { rule.setLocal(name, value) }
        let jsEval: (String) -> String = { code in AnalyzeRule.stringify(rule.evalJS(code)) }
        let built = try AnalyzeUrl.build(raw: ruleUrl, baseUrl: baseUrl ?? source.bookSourceUrl, source: source, page: page, jsEval: jsEval)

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
            return FetchedPage(requestedURL: built.url.absoluteString, url: loaded.url, body: loaded.html, statusCode: 200, headers: [:], rawData: data)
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
                let body = Self.decode(response: response, charset: built.charset)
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

    /// 按显式字符集 → Content-Type → HTML meta 的顺序探测编码。
    static func decode(response: HTTPResponse, charset: String?) -> String {
        if let charset, let encoding = AnalyzeUrl.charsetEncoding(charset), let text = String(data: response.data, encoding: encoding) {
            return text
        }
        if let ct = response.headers.first(where: { $0.key.lowercased() == "content-type" })?.value,
           let range = ct.range(of: "charset=", options: .caseInsensitive) {
            let name = ct[range.upperBound...].prefix(while: { $0 != ";" && $0 != " " }).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if let encoding = AnalyzeUrl.charsetEncoding(String(name)), let text = String(data: response.data, encoding: encoding) {
                return text
            }
        }
        if let sniffed = sniffMetaCharset(response.data), let encoding = AnalyzeUrl.charsetEncoding(sniffed),
           let text = String(data: response.data, encoding: encoding) {
            return text
        }
        return String(data: response.data, encoding: .utf8) ?? String(decoding: response.data, as: UTF8.self)
    }

    static func sniffMetaCharset(_ data: Data) -> String? {
        let head = String(decoding: data.prefix(2048), as: UTF8.self).lowercased()
        guard let regex = try? NSRegularExpression(pattern: "charset\\s*=\\s*[\"']?([a-z0-9_\\-]+)") else { return nil }
        let ns = head as NSString
        guard let match = regex.firstMatch(in: head, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let name = ns.substring(with: match.range(at: 1))
        return ["gbk", "gb2312", "gb18030", "big5"].contains(name) ? name : nil
    }

    // MARK: - Book list parsing

    private func analyzeBookList(
        source: BookSource, body: String, baseUrl: String, ruleUrl: String,
        isSearch: Bool, isRedirect: Bool,
        filter: (@Sendable (String, String, String?) -> Bool)?,
        shouldBreak: (@Sendable (Int) -> Bool)?
    ) throws -> [SearchBook] {
        let rule = makeRule(source: source, baseUrl: baseUrl)
        rule.setContent(body, baseUrl: baseUrl)

        if isSearch, let pattern = source.bookUrlPattern, !pattern.isEmpty, baseUrl.range(of: pattern, options: .regularExpression) != nil {
            if let item = infoItem(source: source, rule: rule, baseUrl: baseUrl, ruleUrl: ruleUrl, body: body, isRedirect: isRedirect, filter: filter) {
                return [item]
            }
            return []
        }

        let listRuleModel: BookListRule
        if isSearch {
            let s = source.ruleSearch ?? SearchRule()
            listRuleModel = BookListRule(
                bookList: s.bookList, name: s.name, author: s.author, intro: s.intro, kind: s.kind,
                lastChapter: s.lastChapter, updateTime: s.updateTime, bookUrl: s.bookUrl,
                coverUrl: s.coverUrl, wordCount: s.wordCount
            )
        } else if let explore = source.ruleExplore, !(explore.bookList ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            listRuleModel = BookListRule(
                bookList: explore.bookList, name: explore.name, author: explore.author, intro: explore.intro,
                kind: explore.kind, lastChapter: explore.lastChapter, updateTime: explore.updateTime,
                bookUrl: explore.bookUrl, coverUrl: explore.coverUrl, wordCount: explore.wordCount
            )
        } else {
            let s = source.ruleSearch ?? SearchRule()
            listRuleModel = BookListRule(
                bookList: s.bookList, name: s.name, author: s.author, intro: s.intro, kind: s.kind,
                lastChapter: s.lastChapter, updateTime: s.updateTime, bookUrl: s.bookUrl,
                coverUrl: s.coverUrl, wordCount: s.wordCount
            )
        }

        var listRule = listRuleModel.bookList ?? ""
        var reverse = false
        if listRule.hasPrefix("-") { reverse = true; listRule.removeFirst() }
        if listRule.hasPrefix("+") { listRule.removeFirst() }

        let items = rule.getRuleElements(listRule)
        if items.isEmpty && (source.bookUrlPattern ?? "").isEmpty {
            if let item = infoItem(source: source, rule: rule, baseUrl: baseUrl, ruleUrl: ruleUrl, body: body, isRedirect: isRedirect, filter: filter) {
                return [item]
            }
            return []
        }

        var results: [SearchBook] = []
        var seen: Set<String> = []
        for item in items {
            rule.setContent(item, baseUrl: baseUrl)
            let name = HtmlFormatter.formatBookName(rule.getString(listRuleModel.name))
            guard !name.isEmpty else { continue }
            let author = HtmlFormatter.formatBookAuthor(rule.getString(listRuleModel.author))
            let kind = rule.getStringList(listRuleModel.kind)?.filter { !$0.isEmpty }.joined(separator: ",")
            if let filter, !filter(name, author, kind) { continue }

            let wordCount = HtmlFormatter.wordCountFormat(rule.getString(listRuleModel.wordCount))
            let lastChapter = rule.getString(listRuleModel.lastChapter)
            let intro = HtmlFormatter.formatIntro(rule.getString(listRuleModel.intro))
            let coverRaw = rule.getString(listRuleModel.coverUrl)
            let coverUrl = coverRaw.isEmpty ? nil : AnalyzeUrl.resolve(coverRaw.trimmingCharacters(in: .whitespacesAndNewlines), baseUrl: baseUrl)
            var bookUrl = rule.getString(listRuleModel.bookUrl, isUrl: true)
            if bookUrl.isEmpty { bookUrl = baseUrl }
            let book = SearchBook(
                bookUrl: bookUrl, origin: source.bookSourceUrl, originName: source.bookSourceName,
                name: name, author: author, kind: kind?.isEmpty == false ? kind : nil,
                intro: intro.isEmpty ? nil : intro, coverUrl: coverUrl,
                lastChapter: lastChapter.isEmpty ? nil : lastChapter,
                updateTime: rule.getString(listRuleModel.updateTime).nilIfEmpty,
                wordCount: wordCount.isEmpty ? nil : wordCount
            )
            let dedupeKey = "\(book.bookUrl)|\(book.name)|\(book.author)"
            if seen.insert(dedupeKey).inserted {
                results.append(book)
            }
            if let shouldBreak, shouldBreak(results.count) { break }
        }
        if reverse { results.reverse() }
        return results
    }

    /// 列表为空/命中详情页时，直接按详情规则解析出一条结果。
    private func infoItem(
        source: BookSource, rule: AnalyzeRule, baseUrl: String, ruleUrl: String, body: String,
        isRedirect: Bool, filter: (@Sendable (String, String, String?) -> Bool)?
    ) -> SearchBook? {
        var book = Book(bookUrl: isRedirect ? baseUrl : AnalyzeUrl.resolve(ruleUrl, baseUrl: baseUrl), name: "")
        book.origin = source.bookSourceUrl
        book.originName = source.bookSourceName
        book.type = source.bookSourceType.rawValue
        analyzeBookInfo(source: source, book: &book, baseUrl: baseUrl, redirectUrl: baseUrl, body: body, canReName: false)
        if let filter, !filter(book.name, book.author, book.kind) { return nil }
        guard !book.name.isEmpty else { return nil }
        return SearchBook(
            bookUrl: book.bookUrl, origin: book.origin, originName: book.originName, name: book.name,
            author: book.author, kind: book.kind, intro: book.intro, coverUrl: book.coverUrl,
            lastChapter: book.latestChapterTitle, updateTime: nil, wordCount: book.wordCount
        )
    }

    // MARK: - Helpers

    private func makeRule(source: BookSource, book: Book? = nil, chapter: BookChapter? = nil, baseUrl: String?) -> AnalyzeRule {
        let runtime = context.runtime(for: source)
        let rule = AnalyzeRule(
            source: source, book: book, chapter: chapter, baseUrl: baseUrl ?? source.bookSourceUrl,
            jsRuntime: runtime, variables: runtime.variables
        )
        rule.webJsExecutor = context.webJsExecutor
        return rule
    }

    private static func parseWordCount(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return nil }
        if first.isNumber {
            let numberPart = trimmed.prefix(while: { $0.isNumber || $0 == "." })
            guard let value = Double(numberPart) else { return nil }
            if trimmed.contains("万") { return Int(value * 10000) }
            if trimmed.contains("千") { return Int(value * 1000) }
            return Int(value)
        }
        return nil
    }
}

private extension String {
    var isTrue: Bool {
        let v = trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return v == "true" || v == "1" || v == "yes"
    }
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
