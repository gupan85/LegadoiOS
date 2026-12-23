import Foundation
import Testing
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

@Suite("RSS 订阅解析：RSS 2.0 / Atom / JSON / HTML 夹具")
struct RSSWebBookTests {

    // MARK: - Sources

    private func rss2Source() -> RssSource {
        var source = RssSource(sourceUrl: "https://rss.fixture.test/feed", sourceName: "示例科技周刊", sourceGroup: "科技")
        source.ruleArticles = "tag.item"
        source.ruleTitle = "tag.title@text"
        source.ruleLink = "tag.link@text"
        source.rulePubDate = "tag.pubDate@text"
        source.ruleDescription = "tag.description@text"
        source.ruleImage = "tag.enclosure@url"
        source.ruleContent = "tag.content:encoded@text"
        source.ruleNextPage = "tag.atom:link@href"
        source.contentBlacklist = "<p class=\"ad\">[\\s\\S]*?</p>"
        source.searchUrl = "https://rss.fixture.test/search?q={{key}}"
        return source
    }

    private func atomSource() -> RssSource {
        var source = RssSource(sourceUrl: "https://atom.fixture.test/feed", sourceName: "Atom 示例博客")
        source.ruleArticles = "tag.entry"
        source.ruleTitle = "tag.title@text"
        source.ruleLink = "tag.link@href"
        source.rulePubDate = "tag.published@text"
        source.ruleDescription = "tag.summary@text"
        source.ruleContent = "tag.content@text"
        return source
    }

    private func jsonSource() -> RssSource {
        var source = RssSource(sourceUrl: "https://json.fixture.test/feed.json", sourceName: "JSON Feed 示例")
        source.ruleArticles = "$.data.items[*]"
        source.ruleTitle = "$.title"
        source.ruleLink = "$.url"
        source.rulePubDate = "$.published"
        source.ruleDescription = "$.summary"
        source.ruleImage = "$.cover"
        source.ruleContent = "$.content"
        return source
    }

    private func htmlSource() -> RssSource {
        var source = RssSource(sourceUrl: "https://html.fixture.test/list", sourceName: "HTML 列表页")
        source.ruleArticles = "class.post"
        source.ruleTitle = "class.title@text"
        source.ruleLink = "tag.a@href"
        source.rulePubDate = "class.date@text"
        source.ruleDescription = "class.desc@text"
        return source
    }

    private func makeContext() async -> (RuleEngineContext, MockHTTPClient) {
        let client = MockHTTPClient()
        await client.add(urlPrefix: "https://rss.fixture.test/feed?page=2", headers: ["Content-Type": "application/rss+xml; charset=utf-8"], body: Fixtures.text("rss/feed_rss2_page2.xml"))
        await client.add(urlPrefix: "https://rss.fixture.test/feed", headers: ["Content-Type": "application/rss+xml; charset=utf-8"], body: Fixtures.text("rss/feed_rss2.xml"))
        await client.add(urlPrefix: "https://rss.fixture.test/search", headers: ["Content-Type": "application/rss+xml; charset=utf-8"], body: Fixtures.text("rss/search_feed.xml"))
        await client.add(urlPrefix: "https://rss.fixture.test/post/1", body: Fixtures.text("rss/article_1.html"))
        await client.add(urlPrefix: "https://rss.fixture.test/post/2", body: Fixtures.text("rss/article_1.html"))
        await client.add(urlPrefix: "https://rss.fixture.test/post/3", body: Fixtures.text("rss/article_1.html"))
        await client.add(urlPrefix: "https://atom.fixture.test/feed", headers: ["Content-Type": "application/atom+xml; charset=utf-8"], body: Fixtures.text("rss/feed_atom.xml"))
        await client.add(urlPrefix: "https://json.fixture.test/feed.json", headers: ["Content-Type": "application/json; charset=utf-8"], body: Fixtures.text("rss/feed_json.json"))
        await client.add(urlPrefix: "https://html.fixture.test/list", body: Fixtures.text("rss/feed_html.html"))
        return (RuleEngineContext(http: client), client)
    }

    // MARK: - Tests

    @Test("RSS 2.0：XML 解析、未闭合 HTML 不破坏条目、多页抓取与去重、正文黑名单")
    func rss2Feed() async throws {
        let (context, _) = await makeContext()
        let rss = RssWebBook(context: context)
        let source = rss2Source()
        let now: Int64 = 1_800_000_000_000
        let result = try await rss.fetchArticles(source: source, maxPages: 2, nowMillis: now)
        #expect(result.pagesFetched == 2)
        #expect(result.pendingNextPageURLs.isEmpty)
        #expect(result.articles.map(\.title) == ["Swift 6 并发模型入门", "iOS 26 界面适配笔记", "每周开源速览", "第二页：旧文章归档"])
        #expect(result.articles.allSatisfy { $0.origin == source.sourceUrl && $0.sort == "全部" && $0.savedAt == now })

        let first = result.articles[0]
        #expect(first.link == "https://rss.fixture.test/post/1")
        #expect(first.pubDate == "Wed, 23 Dec 2026 08:30:00 +0800")
        #expect(first.image == "https://rss.fixture.test/img/1.png")
        #expect(first.description == "介绍 actor 隔离与 Sendable 的基础知识。\n包含未闭合的段落标签。")
        let content = try #require(first.content)
        #expect(content.contains("Swift 6 的并发模型以数据隔离为核心。"))
        #expect(content.contains("第二条正文。"))
        #expect(!content.contains("广告位"))
        #expect(first.order == RssWebBook.parseDateMillis("Wed, 23 Dec 2026 08:30:00 +0800"))
        #expect(result.articles[0].order > result.articles[1].order)
        #expect(result.articles[1].order > result.articles[2].order)
        #expect(result.articles[2].content == nil)
        #expect(result.articles[3].link == "https://rss.fixture.test/post/0")
    }

    @Test("RSS 2.0：单页刷新返回待抓取的下一页地址")
    func rss2NextPagePending() async throws {
        let (context, _) = await makeContext()
        let rss = RssWebBook(context: context)
        let result = try await rss.fetchArticles(source: rss2Source(), maxPages: 1)
        #expect(result.pagesFetched == 1)
        #expect(result.articles.count == 3)
        #expect(result.pendingNextPageURLs == ["https://rss.fixture.test/feed?page=2"])
    }

    @Test("Atom 1.0：entry/link@href/ISO 时间/摘要/正文")
    func atomFeed() async throws {
        let (context, _) = await makeContext()
        let rss = RssWebBook(context: context)
        let result = try await rss.fetchArticles(source: atomSource())
        #expect(result.articles.count == 2)
        let first = result.articles[0]
        #expect(first.title == "用 SwiftUI 写一个 RSS 阅读器")
        #expect(first.link == "https://atom.fixture.test/posts/101")
        #expect(first.pubDate == "2026-12-23T02:00:00Z")
        #expect(first.description == "从解析到渲染的完整实践。")
        #expect(first.content?.contains("Atom 正文第一段。") == true)
        #expect(first.content?.contains("Atom 正文第二段。") == true)
        #expect(first.order == 1_797_991_200_000)
        let second = result.articles[1]
        #expect(second.title == "CoreText 排版札记")
        #expect(second.link == "https://atom.fixture.test/posts/102")
        // 2026-12-20T10:15:00+08:00 = 2026-12-20T02:15:00Z
        #expect(second.order == RssWebBook.parseDateMillis("2026-12-20T02:15:00Z"))
    }

    @Test("JSON Feed：JSONPath 列表、相对链接/图片绝对化、可选正文")
    func jsonFeed() async throws {
        let (context, _) = await makeContext()
        let rss = RssWebBook(context: context)
        let result = try await rss.fetchArticles(source: jsonSource())
        #expect(result.articles.count == 2)
        let first = result.articles[0]
        #expect(first.title == "JSON Feed 规范速读")
        #expect(first.link == "https://json.fixture.test/posts/j1")
        #expect(first.image == "https://json.fixture.test/img/j1.jpg")
        #expect(first.description == "JSON Feed 是一种更简单的订阅格式。")
        #expect(first.content?.contains("JSON Feed 使用 JSON 描述文章列表。") == true)
        #expect(first.pubDate == "2026-12-23T09:00:00+08:00")
        #expect(first.order == RssWebBook.parseDateMillis("2026-12-23T01:00:00Z"))
        let second = result.articles[1]
        #expect(second.link == "https://json.fixture.test/posts/j2")
        #expect(second.content == nil)
        #expect(second.image == "https://json.fixture.test/img/j2.jpg")
    }

    @Test("HTML 列表页：class 规则、相对链接绝对化")
    func htmlListFeed() async throws {
        let (context, _) = await makeContext()
        let rss = RssWebBook(context: context)
        let result = try await rss.fetchArticles(source: htmlSource())
        #expect(result.articles.map(\.title) == ["用规则引擎抓取网页", "排版系统的取舍"])
        #expect(result.articles[0].link == "https://html.fixture.test/blog/201")
        #expect(result.articles[1].link == "https://html.fixture.test/blog/202")
        #expect(result.articles[0].description == "CSS 选择器与 JSONPath 的组合。")
        #expect(result.articles[0].pubDate == "2026-12-23")
    }

    @Test("订阅搜索：searchUrl 模板 {{key}} 与结果解析")
    func searchFeed() async throws {
        let (context, client) = await makeContext()
        let rss = RssWebBook(context: context)
        let articles = try await rss.search(source: rss2Source(), key: "Swift 6")
        #expect(articles.count == 1)
        #expect(articles[0].title == "Swift 6 并发模型入门")
        #expect(articles[0].sort == "搜索")
        let requests = await client.recordedRequests()
        #expect(requests.contains { ($0.url?.absoluteString ?? "").hasPrefix("https://rss.fixture.test/search?q=Swift") })
        await #expect(throws: LegadoError.self) {
            try await rss.search(source: htmlSource(), key: "x")
        }
    }

    @Test("正文抓取：ruleContent、黑名单、白名单、nextContentUrl 与空正文回退")
    func contentFetching() async throws {
        let (context, _) = await makeContext()
        let rss = RssWebBook(context: context)
        var source = rss2Source()
        source.ruleContent = "class.article-content@html"
        source.contentBlacklist = "<p class=\"ad\">[\\s\\S]*?</p>\n<script>[\\s\\S]*?</script>"
        let article = RssArticle(
            origin: source.sourceUrl, sort: "全部", title: "无正文文章", link: "https://rss.fixture.test/post/3",
            description: "仅摘要"
        )
        let html = try await rss.content(source: source, article: article)
        #expect(html.contains("Swift 6 的并发模型以数据隔离为核心。"))
        #expect(html.contains("第二条正文，介绍 actor 与任务组。"))
        #expect(!html.contains("赞助商广告"))
        #expect(!html.contains("window.__ads"))
        #expect(!html.contains("相关阅读"))
        #expect(!html.contains("版权所有"))

        // 已有正文直接返回，不再请求
        var cached = article
        cached.content = "<p>已缓存正文</p>"
        let cachedResult = try await rss.content(source: source, article: cached)
        #expect(cachedResult == "<p>已缓存正文</p>")

        // 白名单：仅保留命中片段
        let whitelisted = RssWebBook.sanitizeContent(
            "<p>第一段</p><p>保留：关键句</p><p>第三段</p>", whitelist: "保留：[^<]+", blacklist: nil
        )
        #expect(whitelisted == "保留：关键句")
        // 白名单无命中时保留原文
        let untouched = RssWebBook.sanitizeContent("<p>原文</p>", whitelist: "不存在", blacklist: nil)
        #expect(untouched == "<p>原文</p>")

        // ruleContent 为空：取整页
        var wholePage = source
        wholePage.ruleContent = nil
        wholePage.contentBlacklist = nil
        let page = try await rss.content(source: wholePage, article: article)
        #expect(page.contains("<!DOCTYPE html>"))
        #expect(page.contains("post-title"))

        // 规则无命中时回退到 description
        var missing = source
        missing.ruleContent = "class.not-exists@html"
        let fallback = try await rss.content(source: missing, article: article)
        #expect(fallback.contains("Swift 6 的并发模型以数据隔离为核心。") || fallback == "仅摘要")
    }

    @Test("JS 规则：@js 中使用 result 与 RSS 源上下文 source；jsLib 与 source.getLoginInfo 可用")
    func jsRulesWithRssSource() async throws {
        let (context, _) = await makeContext()
        let rss = RssWebBook(context: context)
        var source = rss2Source()
        source.sourceName = "示例科技周刊"
        source.jsLib = "function decorate(t) { return t + '｜' + source.sourceName; }"
        source.ruleTitle = "tag.title@text@js:decorate(result)"
        source.ruleLink = "tag.link@text"
        let result = try await rss.fetchArticles(source: source, maxPages: 1)
        #expect(result.articles.first?.title == "Swift 6 并发模型入门｜示例科技周刊")

        // 订阅源变量/登录信息：同一 runtime 内 put/get 与 source.getLoginInfo 往返
        let runtime = context.runtime(for: source)
        runtime.variables.put("loginInfo:\(source.sourceUrl)", "{\"token\":\"abc\"}")
        let value = runtime.evaluateSync("source.getLoginInfo() + '|' + source.getKey()")
        #expect(AnalyzeRule.stringify(value) == "{\"token\":\"abc\"}|\(source.sourceUrl)")

        // 订阅源 header 参与请求（新 context 便于读取请求头）
        var withHeader = source
        withHeader.header = "{\"X-RSS-Token\":\"t-1\"}"
        let (ctx2, client2) = await makeContext()
        _ = try await RssWebBook(context: ctx2).fetch(ruleUrl: withHeader.sourceUrl, baseUrl: nil, source: withHeader)
        let headers = await client2.recordedRequests().first?.allHTTPHeaderFields ?? [:]
        #expect(headers["X-RSS-Token"] == "t-1")
    }

    @Test("分类解析、日期解析与 HTML 转纯文本")
    func helpers() {
        var source = RssSource(sourceUrl: "https://rss.fixture.test/feed", sourceName: "源")
        #expect(RssWebBook.parseSorts(source: source) == [RssSort(name: "全部", url: source.sourceUrl)])
        source.sortUrl = "全部::https://rss.fixture.test/feed&&科技::/tech\n随笔::https://rss.fixture.test/notes"
        let sorts = RssWebBook.parseSorts(source: source)
        #expect(sorts.map(\.name) == ["全部", "科技", "随笔"])
        #expect(sorts.map(\.url) == ["https://rss.fixture.test/feed", "https://rss.fixture.test/tech", "https://rss.fixture.test/notes"])

        #expect(RssWebBook.parseDateMillis("Wed, 23 Dec 2026 08:30:00 +0800") == RssWebBook.parseDateMillis("2026-12-23T00:30:00Z"))
        #expect(RssWebBook.parseDateMillis("2026-12-23") == 1_797_984_000_000)
        #expect(RssWebBook.parseDateMillis("1798000000") == 1_798_000_000_000)
        #expect(RssWebBook.parseDateMillis("1798000000000") == 1_798_000_000_000)
        #expect(RssWebBook.parseDateMillis("不是日期") == nil)

        let text = RssWebBook.htmlToPlainText("<p>第一段<br>换行</p><script>x()</script><p>第二段 &amp; 实体</p>")
        #expect(text == "第一段\n换行\n第二段 & 实体")
    }
}
