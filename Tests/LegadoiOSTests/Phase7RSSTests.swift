import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine
import LegadoStorage

private final class Phase7FixtureToken {}

enum Phase7Fixtures {
    static func text(_ name: String, _ ext: String) -> String {
        let bundle = Bundle(for: Phase7FixtureToken.self)
        let candidates: [URL?] = [
            bundle.url(forResource: name, withExtension: ext),
            bundle.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/rss"),
            bundle.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/dict")
        ]
        for case let url? in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        }
        let folder = ext == "html" ? "dict" : "rss"
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(folder)/\(name).\(ext)")
        return (try? String(contentsOf: path, encoding: .utf8)) ?? ""
    }
}

@Suite("Phase 7 RSS 订阅体系", .serialized)
@MainActor
struct Phase7RSSTests {

    // MARK: - Setup helpers

    private func makeEnvironment(client: HTTPClient? = nil) async throws -> (app: AppEnvironment, path: String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-phase7-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("test.db").path
        let store = try LegadoStore(path: path)
        let app = AppEnvironment(store: store, http: client ?? MockHTTPClient())
        return (app, path)
    }

    private func rss2Source() -> RssSource {
        var source = RssSource(
            sourceUrl: "https://rss.fixture.test/feed", sourceName: "示例科技周刊", sourceGroup: "科技",
            ruleArticles: "tag.item", ruleTitle: "tag.title@text", ruleLink: "tag.link@text",
            ruleContent: "tag.content:encoded@text", ruleImage: "tag.enclosure@url",
            ruleDescription: "tag.description@text", rulePubDate: "tag.pubDate@text",
            ruleNextPage: "tag.atom:link@href"
        )
        source.contentBlacklist = "<p class=\"ad\">[\\s\\S]*?</p>"
        source.searchUrl = "https://rss.fixture.test/search?q={{key}}"
        return source
    }

    private func atomSource() -> RssSource {
        var source = RssSource(
            sourceUrl: "https://atom.fixture.test/feed", sourceName: "Atom 示例博客",
            ruleArticles: "tag.entry", ruleTitle: "tag.title@text", ruleLink: "tag.link@href",
            ruleContent: "tag.content@text", ruleDescription: "tag.summary@text", rulePubDate: "tag.published@text"
        )
        source.sourceGroup = "博客"
        return source
    }

    private func jsonSource() -> RssSource {
        var source = RssSource(
            sourceUrl: "https://json.fixture.test/feed.json", sourceName: "JSON Feed 示例",
            ruleArticles: "$.data.items[*]", ruleTitle: "$.title", ruleLink: "$.url",
            ruleContent: "$.content", ruleDescription: "$.summary", rulePubDate: "$.published"
        )
        source.ruleImage = "$.cover"
        source.sourceGroup = "JSON"
        return source
    }

    private func htmlSource() -> RssSource {
        var source = RssSource(
            sourceUrl: "https://html.fixture.test/list", sourceName: "HTML 列表页",
            ruleArticles: "class.post", ruleTitle: "class.title@text", ruleLink: "tag.a@href",
            ruleDescription: "class.desc@text", rulePubDate: "class.date@text"
        )
        source.sourceGroup = "HTML"
        return source
    }

    private func mockRSSClient() async -> MockHTTPClient {
        let client = MockHTTPClient()
        await client.add(urlPrefix: "https://rss.fixture.test/feed?page=2", headers: ["Content-Type": "application/rss+xml; charset=utf-8"], body: Phase7Fixtures.text("feed_rss2_page2", "xml"))
        await client.add(urlPrefix: "https://rss.fixture.test/feed", headers: ["Content-Type": "application/rss+xml; charset=utf-8"], body: Phase7Fixtures.text("feed_rss2", "xml"))
        await client.add(urlPrefix: "https://rss.fixture.test/search", headers: ["Content-Type": "application/rss+xml; charset=utf-8"], body: Phase7Fixtures.text("search_feed", "xml"))
        await client.add(urlPrefix: "https://rss.fixture.test/post/1", body: Phase7Fixtures.text("article_1", "html"))
        await client.add(urlPrefix: "https://rss.fixture.test/post/2", body: Phase7Fixtures.text("article_1", "html"))
        await client.add(urlPrefix: "https://rss.fixture.test/post/3", body: Phase7Fixtures.text("article_1", "html"))
        await client.add(urlPrefix: "https://atom.fixture.test/feed", headers: ["Content-Type": "application/atom+xml; charset=utf-8"], body: Phase7Fixtures.text("feed_atom", "xml"))
        await client.add(urlPrefix: "https://json.fixture.test/feed.json", headers: ["Content-Type": "application/json; charset=utf-8"], body: Phase7Fixtures.text("feed_json", "json"))
        await client.add(urlPrefix: "https://html.fixture.test/list", body: Phase7Fixtures.text("feed_html", "html"))
        return client
    }

    private func fullRssSource() -> RssSource {
        var s = RssSource(
            sourceUrl: "https://full.test/feed", sourceName: "全字段源", sourceGroup: "科技,资讯", enabled: true,
            ruleArticles: "tag.item", ruleTitle: "tag.title@text", ruleLink: "tag.link@text",
            ruleContent: "tag.content:encoded@text", ruleImage: "tag.enclosure@url",
            ruleDescription: "tag.description@text", rulePubDate: "tag.pubDate@text",
            ruleNextPage: "tag.atom:link@href"
        )
        s.sourceIcon = "https://full.test/icon.png"
        s.sourceComment = "备注"
        s.enableReadRecord = false
        s.jsLib = "function f(){}"
        s.enabledCookieJar = false
        s.concurrentRate = "3/1"
        s.header = "{\"X-Test\":\"1\"}"
        s.loginUrl = "https://full.test/login"
        s.loginUi = "[]"
        s.loginCheckJs = "result = 'ok'"
        s.sortUrl = "全部::https://full.test/feed\n分类::https://full.test/cat"
        s.singleUrl = true
        s.contentWhitelist = "保留.*"
        s.contentBlacklist = "广告.*"
        s.style = ".x{}"
        s.enableJs = false
        s.loadWithBaseUrl = false
        s.injectJs = "inject"
        s.preloadJs = "preload"
        s.startHtml = "<div>"
        s.startStyle = "body{}"
        s.startJs = "1"
        s.showWebLog = true
        s.lastUpdateTime = 1_700_000_000_000
        s.type = 1
        s.preload = true
        s.cacheFirst = true
        s.searchUrl = "https://full.test/search?q={{key}}"
        s.articleStyle = 1
        s.coverDecodeJs = "cover"
        s.variableComment = "变量"
        s.shouldOverrideUrlLoading = "true"
        s.nextContentUrl = "class.next@href"
        return s
    }

    // MARK: - 1. 订阅源 CRUD / 导入导出 / 级联删除

    @Test("订阅源 CRUD：46 字段往返、排序、启停、导入导出、删除级联与内置示例")
    func rssSourceLifecycle() async throws {
        let (app, path) = try await makeEnvironment()
        #expect(app.rssSources.isEmpty)

        var source = fullRssSource()
        #expect(source.groups == ["科技", "资讯"])
        let saved = try await app.saveRssSource(source)
        #expect(saved.customOrder == 1, "新建源自动分配排序值")
        #expect(Mirror(reflecting: saved).children.count == 46, "RssSource 应保留全部 46 个存储字段")
        source = saved
        #expect(source.sourceIcon == "https://full.test/icon.png")
        #expect(source.enableReadRecord == false)
        #expect(source.enabledCookieJar == false)
        #expect(source.header == "{\"X-Test\":\"1\"}")
        #expect(source.nextContentUrl == "class.next@href")
        #expect(app.rssSources == [source])

        // 持久化到新连接
        let reopened = try LegadoStore(path: path)
        #expect(try await reopened.rssSources() == [source])

        // 更新
        source.sourceName = "改名源"
        source.enabled = false
        _ = try await app.saveRssSource(source)
        #expect(app.rssSources.count == 1)
        #expect(app.rssSources.first?.sourceName == "改名源")
        #expect(app.rssSource(for: source.sourceUrl)?.enabled == false)

        // 第二个源自动排序 + 启停
        let second = try await app.saveRssSource(RssSource(sourceUrl: "https://second.test/feed", sourceName: "第二源"))
        #expect(second.customOrder == 2)
        try await app.setRssSourcesEnabled(["https://second.test/feed"], enabled: false)
        #expect(app.rssSource(for: second.sourceUrl)?.enabled == false)
        try await app.setRssSourcesEnabled(["https://second.test/feed"], enabled: true)
        #expect(app.rssSource(for: second.sourceUrl)?.enabled == true)

        // 导出 → 再导入：全部按 URL 覆盖更新
        let text = try app.exportRssSourcesText(app.rssSources)
        let decoded = try JSONDecoder().decode([RssSource].self, from: Data(text.utf8))
        #expect(decoded == app.rssSources)
        let reimport = try await app.importRssSources(from: Data(text.utf8))
        #expect(reimport.added == 0 && reimport.updated == 2 && reimport.invalid == 0)

        // 导入新源 + 无效条目（缺 URL / 缺名称）
        let mixed = """
        [{"sourceUrl":"https://new.test/feed","sourceName":"新源","ruleArticles":"tag.item"},
         {"sourceUrl":"","sourceName":"缺 URL"},
         {"sourceUrl":"https://bad.test/feed","sourceName":""}]
        """
        let imported = try await app.importRssSources(from: Data(mixed.utf8))
        #expect(imported.added == 1 && imported.updated == 0 && imported.invalid == 2)
        #expect(imported.summary == "导入完成：新增 1 个，更新 0 个，忽略无效 2 个")

        // 单个对象 JSON 也可导入
        let single = try await app.importRssSources(from: Data("{\"sourceUrl\":\"https://single.test/feed\",\"sourceName\":\"单对象\"}".utf8))
        #expect(single.added == 1)
        await #expect(throws: LegadoError.self) {
            _ = try await app.importRssSources(from: Data("不是 JSON".utf8))
        }

        // 删除级联：文章缓存 + 收藏 + 阅读记录一并删除，其他源不受影响
        let target = try #require(app.rssSource(for: "https://new.test/feed"))
        let article = RssArticle(
            origin: target.sourceUrl, sort: "全部", title: "待级联删除", order: 1_800_000_000_000,
            link: "https://new.test/a", group: "默认分组"
        )
        try await app.store?.saveRssArticle(article)
        _ = try await app.markRssRead(article, read: true)
        _ = try await app.toggleRssStar(article)
        await app.refreshRss()
        #expect(app.rssArticles.count == 1 && app.rssStars.count == 1 && app.rssReadRecords.count == 1)
        try await app.deleteRssSources([target.sourceUrl])
        #expect(app.rssSource(for: target.sourceUrl) == nil)
        #expect(app.rssArticles.isEmpty && app.rssStars.isEmpty && app.rssReadRecords.isEmpty)
        #expect(app.rssSources.count == 3)

        // 内置示例订阅源随 App 打包并可导入
        let bundled = try await app.importBundledRssSources()
        #expect(bundled.added == 4 && bundled.invalid == 0)
        #expect(app.rssSources.count == 7)
    }

    // MARK: - 2. 刷新夹具 / 持久化 / 缓存治理

    @Test("刷新 RSS 2.0/Atom/JSON/HTML 夹具：文章落库、已读/收藏/记录持久化、刷新合并与收藏免裁剪")
    func rssRefreshAndPersistence() async throws {
        let client = await mockRSSClient()
        let (app, path) = try await makeEnvironment(client: client)
        app.updateSettings {
            $0.rssMaxArticlesPerSource = 3
            $0.rssMaxArticlesTotal = 20
            $0.rssMaxCacheBytes = 1024 * 1024
            $0.rssCacheRetentionDays = 30
        }
        defer { app.updateSettings { $0 = AppSettings() } }

        let rss2 = try await app.saveRssSource(rss2Source())
        let atom = try await app.saveRssSource(atomSource())
        let json = try await app.saveRssSource(jsonSource())
        let html = try await app.saveRssSource(htmlSource())

        // RSS 2.0 两页 4 篇；每源上限 3 篇 → 最旧的第二页文章被裁掉
        let rss2Result = try await app.refreshRssSource(rss2, maxPages: 2)
        #expect(rss2Result.fetched == 4 && rss2Result.added == 4 && rss2Result.pages == 2)
        #expect(rss2Result.prunedArticles == 1)
        #expect(rss2Result.error == nil)
        let rss2Cached = app.rssArticles.filter { $0.origin == rss2.sourceUrl }
        #expect(rss2Cached.count == 3)
        #expect(!rss2Cached.contains { $0.link == "https://rss.fixture.test/post/0" })
        let rss2Reloaded = try #require(app.rssSource(for: rss2.sourceUrl))
        #expect(rss2Reloaded.lastUpdateTime > 0)

        // Atom / JSON / HTML 夹具
        let atomResult = try await app.refreshRssSource(atom)
        #expect(atomResult.fetched == 2 && atomResult.added == 2)
        let jsonResult = try await app.refreshRssSource(json)
        #expect(jsonResult.fetched == 2 && jsonResult.added == 2)
        let htmlResult = try await app.refreshRssSource(html)
        #expect(htmlResult.fetched == 2 && htmlResult.added == 2)
        #expect(app.rssArticles.count == 9)

        let atomFirst = try #require(app.rssArticles.first { $0.link == "https://atom.fixture.test/posts/101" })
        #expect(atomFirst.title == "用 SwiftUI 写一个 RSS 阅读器")
        #expect(atomFirst.order == 1_797_991_200_000)
        #expect(atomFirst.content?.contains("Atom 正文第一段。") == true)
        let jsonFirst = try #require(app.rssArticles.first { $0.link == "https://json.fixture.test/posts/j1" })
        #expect(jsonFirst.title == "JSON Feed 规范速读")
        #expect(jsonFirst.image == "https://json.fixture.test/img/j1.jpg")
        let htmlFirst = try #require(app.rssArticles.first { $0.link == "https://html.fixture.test/blog/201" })
        #expect(htmlFirst.title == "用规则引擎抓取网页")
        #expect(htmlFirst.description == "CSS 选择器与 JSONPath 的组合。")

        // RSS 2.0：未闭合 HTML 摘要、内嵌正文已按黑名单过滤
        let article = try #require(app.rssArticles.first { $0.link == "https://rss.fixture.test/post/1" })
        #expect(article.title == "Swift 6 并发模型入门")
        #expect(article.pubDate == "Wed, 23 Dec 2026 08:30:00 +0800")
        #expect(article.image == "https://rss.fixture.test/img/1.png")
        #expect(article.description == "介绍 actor 隔离与 Sendable 的基础知识。\n包含未闭合的段落标签。")
        #expect(article.content?.contains("Swift 6 的并发模型以数据隔离为核心。") == true)
        #expect(article.content?.contains("广告位") == false)
        #expect(article.read == false)
        #expect(app.rssReadRecords.isEmpty)

        // 标为已读 → 写入阅读记录并持久化
        let read = try await app.markRssRead(article, read: true)
        #expect(read.read)
        #expect(app.rssReadRecords.count == 1)
        let record = try #require(app.rssReadRecords.first)
        #expect(record.record == article.link)
        #expect(record.title == "Swift 6 并发模型入门")
        #expect(record.origin == rss2.sourceUrl)
        #expect(record.read)
        #expect(record.readTime ?? 0 > 0)

        // 收藏 → 持久化
        #expect(app.isRssStarred(article) == false)
        #expect(try await app.toggleRssStar(article) == true)
        #expect(app.isRssStarred(article))
        #expect(app.rssStars.count == 1)
        let star = try #require(app.rssStars.first)
        #expect(star.link == article.link && star.title == article.title && star.starTime > 0)

        let reopened = try LegadoStore(path: path)
        #expect(try await reopened.rssStars().count == 1)
        #expect(try await reopened.rssReadRecords().count == 1)
        let reopenedArticle = try await reopened.rssArticles(origin: rss2.sourceUrl).first { $0.link == article.link }
        #expect(reopenedArticle?.read == true)
        let reopenedStarLink = try await reopened.rssStars().first?.link
        #expect(reopenedStarLink == article.link)

        // 再次刷新：合并不覆盖已读/正文/收藏，不新增
        let again = try await app.refreshRssSource(rss2, maxPages: 1)
        #expect(again.added == 0)
        #expect(again.fetched == 3)
        #expect(app.rssArticles.first { $0.link == article.link }?.read == true)
        #expect(app.isRssStarred(article))
        #expect(app.rssArticles.first { $0.link == article.link }?.content?.contains("Swift 6 的并发模型") == true)

        // 每源上限收紧为 1：收藏文章保留（收藏优先），其余裁剪
        app.updateSettings { $0.rssMaxArticlesPerSource = 1 }
        let plan = try await app.pruneRssCacheNow()
        #expect(plan.preservedStarredCount == 1)
        #expect(plan.articleIDsToRemove.count >= 5)
        #expect(app.rssArticles.contains { $0.link == article.link }, "收藏文章不能被裁剪")
        #expect(app.rssArticles.filter { $0.origin == rss2.sourceUrl }.count == 1)
        #expect(app.isRssStarred(article))

        // 标为未读并取消收藏：记录删除、收藏移除
        let unread = try await app.markRssRead(read, read: false)
        #expect(unread.read == false)
        #expect(app.rssReadRecords.isEmpty)
        #expect(try await app.toggleRssStar(article) == false)
        #expect(app.rssStars.isEmpty)
        #expect(app.isRssStarred(article) == false)

        // 收藏文章即使 TTL 过期也不被裁剪（Core 已有纯逻辑用例，这里走持久层）
        let old = RssArticle(
            origin: rss2.sourceUrl, sort: "全部", title: "过期但收藏", order: 1_000_000_000_000,
            link: "https://rss.fixture.test/old", group: "默认分组", savedAt: 1_000_000_000_000
        )
        try await app.store?.saveRssArticle(old)
        _ = try await app.toggleRssStar(old)
        let ttlPlan = try await app.pruneRssCacheNow()
        #expect(!ttlPlan.articleIDsToRemove.contains(old.id))
        #expect(ttlPlan.preservedStarredCount >= 1)
        #expect(app.rssArticles.contains { $0.id == old.id })
    }

    // MARK: - 3. 搜索 / 正文 / 容错 / 阅读记录开关

    @Test("订阅搜索、按需正文缓存、刷新容错、关闭记录阅读与空源汇总")
    func rssSearchContentAndFaultTolerance() async throws {
        let client = await mockRSSClient()
        let (app, _) = try await makeEnvironment(client: client)

        var source = rss2Source()
        source.enableReadRecord = false
        let saved = try await app.saveRssSource(source)

        // 在线搜索：searchUrl 模板 {{key}}，结果写入缓存（排序名「搜索」）
        let hits = try await app.searchRss(source: saved, key: "Swift 6")
        #expect(hits.count == 1)
        #expect(hits.first?.title == "Swift 6 并发模型入门")
        #expect(hits.first?.sort == "搜索")
        #expect(app.rssArticles.contains { $0.sort == "搜索" && $0.link == "https://rss.fixture.test/post/1" })
        let searchRequests = await client.recordedRequests()
        #expect(searchRequests.contains { ($0.url?.absoluteString ?? "").contains("https://rss.fixture.test/search?q=Swift") })

        // 关闭「记录阅读」：打开文章仍置已读，但不写阅读记录
        let article = RssArticle(
            origin: saved.sourceUrl, sort: "全部", title: "无正文文章", order: 5_000_000_000_000,
            link: "https://rss.fixture.test/post/3"
        )
        let read = try await app.markRssRead(article, read: true)
        #expect(read.read)
        #expect(app.rssReadRecords.isEmpty, "enableReadRecord=false 时不写阅读记录")

        // 按需正文抓取：ruleContent + 黑名单过滤，缓存回写 DB
        var contentSource = rss2Source()
        contentSource.ruleContent = "class.article-content@html"
        contentSource.contentBlacklist = "<p class=\"ad\">[\\s\\S]*?</p>\n<script>[\\s\\S]*?</script>"
        _ = try await app.saveRssSource(contentSource)
        let loaded = try await app.loadRssArticleContent(article)
        #expect(loaded.content?.contains("Swift 6 的并发模型以数据隔离为核心。") == true)
        #expect(loaded.content?.contains("第二条正文，介绍 actor 与任务组。") == true)
        #expect(loaded.content?.contains("赞助商广告") == false)
        #expect(loaded.content?.contains("window.__ads") == false)
        #expect(loaded.content?.contains("相关阅读") == false)
        #expect(app.rssArticles.first { $0.link == article.link }?.content?.contains("第二条正文") == true)

        // 已缓存正文：不再发起网络请求
        let before = await client.recordedRequests().count
        let cachedAgain = try await app.loadRssArticleContent(loaded)
        let after = await client.recordedRequests().count
        #expect(after == before)
        #expect(cachedAgain.content == loaded.content)

        // 刷新全部：成功 1 / 失败 1（未配置路由的失效源被逐源容错）
        let broken = try await app.saveRssSource(RssSource(
            sourceUrl: "https://broken.fixture.test/feed", sourceName: "失效源", enabled: true, ruleArticles: "tag.item"
        ))
        let summary = await app.refreshRssAll()
        #expect(summary.results.count == 2)
        #expect(summary.successCount == 1)
        #expect(summary.failureCount == 1)
        let okResult = try #require(summary.results.first { $0.sourceUrl == saved.sourceUrl })
        #expect(okResult.fetched == 3)
        #expect(okResult.error == nil)
        let badResult = try #require(summary.results.first { $0.sourceUrl == broken.sourceUrl })
        #expect(badResult.error?.isEmpty == false)
        #expect(summary.summaryText.contains("失败 1"))
        #expect(summary.summaryText.contains("失效源"))

        // 停用源不参与刷新
        try await app.setRssSourcesEnabled([broken.sourceUrl], enabled: false)
        let onlyGood = await app.refreshRssAll()
        #expect(onlyGood.results.count == 1 && onlyGood.failureCount == 0)

        // 全部停用
        try await app.setRssSourcesEnabled(Set(app.rssSources.map(\.sourceUrl)), enabled: false)
        let none = await app.refreshRssAll()
        #expect(none.results.isEmpty)
        #expect(none.summaryText == "没有启用的订阅源")
        try await app.setRssSourcesEnabled([saved.sourceUrl], enabled: false)
        let savedSource = try #require(app.rssSource(for: saved.sourceUrl))
        await #expect(throws: LegadoError.self) {
            _ = try await app.refreshRssSource(savedSource)
        }
    }

    // MARK: - 4. 规则订阅（自动 / 静默 / 确认）

    @Test("规则订阅：静默自动更新、非静默待确认、手动应用、替换规则分配 id、自定义 JS 与时间戳")
    func ruleSubAutoAndManualFlow() async throws {
        let client = MockHTTPClient()
        let existingRSS = RssSource(sourceUrl: "https://existing.test/feed", sourceName: "旧名")
        var rssA = existingRSS
        rssA.sourceName = "新名"
        rssA.ruleTitle = "tag.title@text"
        let rssB = RssSource(sourceUrl: "https://added.test/feed", sourceName: "订阅新增源", ruleArticles: "tag.item")
        let rssPayload = try JSONEncoder().encode([rssA, rssB])
        await client.add(urlPrefix: "https://rule-sub.test/rss.json", headers: ["Content-Type": "application/json"], body: String(decoding: rssPayload, as: UTF8.self))

        let existingBook = BookSource(bookSourceUrl: "https://book.existing", bookSourceName: "旧书源", customOrder: 5)
        var bookChanged = existingBook
        bookChanged.bookSourceName = "新书源"
        let bookNew = BookSource(bookSourceUrl: "https://book.new", bookSourceName: "新增书源")
        let bookPayload = try JSONEncoder().encode([bookChanged, bookNew])
        await client.add(urlPrefix: "https://rule-sub.test/books.json", headers: ["Content-Type": "application/json"], body: String(decoding: bookPayload, as: UTF8.self))

        let replacePayload = """
        [{"id":0,"name":"订阅替换规则","pattern":"广告","replacement":"","isRegex":true,"isEnabled":true,"timeoutMillisecond":3000,"order":3}]
        """
        await client.add(urlPrefix: "https://rule-sub.test/replace.json", headers: ["Content-Type": "application/json"], body: replacePayload)
        await client.add(urlPrefix: "https://rule-sub.test/broken.json", headers: ["Content-Type": "application/json"], body: "{{{")
        await client.add(urlPrefix: "https://rule-sub.test/js.json", headers: ["Content-Type": "application/json"], body: "[]")

        let (app, path) = try await makeEnvironment(client: client)
        defer { app.updateSettings { $0 = AppSettings() } }
        _ = try await app.saveRssSource(existingRSS)
        _ = try await app.saveSource(existingBook)

        let silentSub = try await app.saveRuleSub(RuleSub(
            id: 0, name: "订阅源静默订阅", url: "https://rule-sub.test/rss.json", type: 1,
            autoUpdate: true, enabled: true, update: 0, updateInterval: 1, silentUpdate: true
        ))
        #expect(silentSub.id == 1)
        let confirmSub = try await app.saveRuleSub(RuleSub(
            id: 0, name: "书源自动订阅", url: "https://rule-sub.test/books.json", type: 0,
            autoUpdate: true, enabled: true, update: 0, updateInterval: 2, silentUpdate: false
        ))
        #expect(confirmSub.id == 2)
        let intervalZeroSub = try await app.saveRuleSub(RuleSub(
            id: 0, name: "间隔为 0", url: "https://rule-sub.test/rss.json", type: 1,
            autoUpdate: true, enabled: true, update: 0, updateInterval: 0, silentUpdate: true
        ))
        let manualSub = try await app.saveRuleSub(RuleSub(
            id: 0, name: "替换规则订阅", url: "https://rule-sub.test/replace.json", type: 2,
            autoUpdate: false, enabled: true, update: 0, updateInterval: 12, silentUpdate: false
        ))
        let store = try #require(app.store)
        #expect(try await store.ruleSubs().count == 4)

        // 保存校验
        await #expect(throws: LegadoError.self) {
            _ = try await app.saveRuleSub(RuleSub(id: 0, name: "  ", url: "https://x.test", type: 1))
        }
        await #expect(throws: LegadoError.self) {
            _ = try await app.saveRuleSub(RuleSub(id: 0, name: "无链接", url: " ", type: 1))
        }
        await #expect(throws: LegadoError.self) {
            _ = try await app.saveRuleSub(RuleSub(id: 0, name: "坏类型", url: "https://x.test", type: 9))
        }
        await #expect(throws: LegadoError.self) {
            _ = try await app.saveRuleSub(RuleSub(id: 0, name: "负间隔", url: "https://x.test", type: 1, updateInterval: -1))
        }

        // 自动更新扫描：静默订阅直接写入；非静默自动订阅到期只生成待确认计划（不写入）；间隔 0 / 关闭自动更新的不触发
        let outcomes = await app.runAutoRuleSubUpdates(nowMillis: AppEnvironment.nowMillis() + 60_000)
        #expect(outcomes.count == 2, "只有静默订阅和到期的非静默自动订阅参与")
        let silentOutcome = try #require(outcomes.first { $0.subID == silentSub.id })
        #expect(silentOutcome.applied && silentOutcome.silent)
        #expect(silentOutcome.message.contains("已静默更新"))
        #expect(silentOutcome.plan?.addedCount == 1 && silentOutcome.plan?.updatedCount == 1)
        #expect(app.rssSource(for: existingRSS.sourceUrl)?.sourceName == "新名")
        #expect(app.rssSource(for: rssA.sourceUrl)?.sourceName == "新名")
        #expect(app.rssSource(for: rssB.sourceUrl)?.sourceName == "订阅新增源")
        #expect(app.rssSources.count == 2)

        let confirmOutcome = try #require(outcomes.first { $0.subID == confirmSub.id })
        #expect(!confirmOutcome.applied && !confirmOutcome.silent)
        #expect(confirmOutcome.hasPendingChanges)
        #expect(confirmOutcome.plan?.addedCount == 1 && confirmOutcome.plan?.updatedCount == 1)
        #expect(app.bookSources.first { $0.bookSourceUrl == existingBook.bookSourceUrl }?.bookSourceName == "旧书源", "非静默订阅未确认前不写入")
        #expect(!app.bookSources.contains { $0.bookSourceUrl == bookNew.bookSourceUrl })
        let confirmStoredBefore = try await store.ruleSubs().first { $0.id == confirmSub.id }
        #expect(confirmStoredBefore?.update == 0)
        #expect(!outcomes.contains { $0.subID == intervalZeroSub.id || $0.subID == manualSub.id })

        // 静默订阅时间戳已更新；同一时刻再次 silentOnly 扫描不会重复触发
        let silentStoredAfter = try await store.ruleSubs().first { $0.id == silentSub.id }
        #expect((silentStoredAfter?.update ?? 0) > 0)
        let silentOnlyAgain = await app.runAutoRuleSubUpdates(nowMillis: AppEnvironment.nowMillis() + 60_000, silentOnly: true)
        #expect(silentOnlyAgain.isEmpty)

        // 确认后应用书源订阅：新增 + 更新写入
        let confirmPlan = try #require(confirmOutcome.plan)
        let applied = try await app.applyRuleSubPlan(confirmPlan, to: confirmSub)
        #expect(applied.applied && !applied.silent)
        #expect(applied.message.contains("已应用"))
        #expect(app.bookSources.first { $0.bookSourceUrl == existingBook.bookSourceUrl }?.bookSourceName == "新书源")
        #expect(app.bookSources.first { $0.bookSourceUrl == bookNew.bookSourceUrl }?.bookSourceName == "新增书源")
        let confirmStoredAfter = try await store.ruleSubs().first { $0.id == confirmSub.id }
        #expect((confirmStoredAfter?.update ?? 0) > 0)

        // 不带变更的计划也刷新时间戳并提示已是最新
        let latestSub = try #require(app.ruleSubs.first { $0.id == confirmSub.id })
        let latestPlan = try await app.checkRuleSubUpdate(latestSub)
        #expect(!latestPlan.hasChanges)
        #expect(latestPlan.message.contains("已是最新"))
        let noChangeOutcome = try await app.applyRuleSubPlan(latestPlan, to: confirmSub)
        #expect(noChangeOutcome.applied && noChangeOutcome.message == "已是最新，无需更新")

        // 手动检查替换规则订阅 → 需确认（不静默）；应用后分配新 id 并进入 replaceRules
        let manualPlan = try await app.checkRuleSubUpdate(manualSub)
        #expect(manualPlan.type == 2 && manualPlan.typeLabel == "替换规则")
        #expect(manualPlan.addedCount == 1 && manualPlan.hasChanges)
        #expect(manualPlan.replaceRules.first?.id == 0)
        #expect(!app.replaceRules.contains { $0.name == "订阅替换规则" })
        let replaceOutcome = try await app.applyRuleSubPlan(manualPlan, to: manualSub)
        #expect(replaceOutcome.message.contains("新增 1 项"))
        let savedRule = try #require(app.replaceRules.first { $0.name == "订阅替换规则" })
        #expect(savedRule.id > 0)
        #expect(savedRule.pattern == "广告" && savedRule.order == 3)
        let storedReplaceRules = try await store.replaceRules()
        #expect(storedReplaceRules.contains { $0.id == savedRule.id })

        // 后续检查：已更新规则按 id 匹配为未变
        let manualAgain = try await app.checkRuleSubUpdate(manualSub)
        #expect(!manualAgain.hasChanges)
        #expect(manualAgain.unchangedCount == 1)

        // 失效 JSON / 未知类型 / 类型不支持 与 JS 预处理
        let brokenSub = try await app.saveRuleSub(RuleSub(id: 0, name: "坏 JSON", url: "https://rule-sub.test/broken.json", type: 1))
        await #expect(throws: LegadoError.self) { _ = try await app.checkRuleSubUpdate(brokenSub) }
        let unknownType = RuleSub(id: 0, name: "未知类型", url: "https://rule-sub.test/js.json", type: 5)
        await #expect(throws: LegadoError.self) {
            _ = try await app.applyRuleSubPlan(RuleSubPlan(subID: 0, name: "x", url: "x", type: 5, items: [], bookSources: [], rssSources: [], replaceRules: [], fetchedBytes: 0), to: unknownType)
        }
        var jsSub = RuleSub(id: 0, name: "JS 直出", url: "https://rule-sub.test/js.json", type: 1, updateInterval: 1)
        jsSub.js = "JSON.stringify([{sourceUrl:'https://js.rss/feed',sourceName:'JS 订阅源'}])"
        let jsPlan = try await app.checkRuleSubUpdate(jsSub)
        #expect(jsPlan.addedCount == 1 && jsPlan.rssSources.first?.sourceName == "JS 订阅源")

        // 再次扫描：静默订阅到期（now + 2 小时）且远端无变化 → 仍写入时间戳并提示已是最新
        let laterOutcomes = await app.runAutoRuleSubUpdates(nowMillis: AppEnvironment.nowMillis() + 7_400_000)
        #expect(laterOutcomes.contains { $0.subID == silentSub.id && $0.applied && $0.message == "已是最新，无需更新" })

        // 持久化 + 删除
        let reopened = try LegadoStore(path: path)
        #expect(try await reopened.ruleSubs().count == 5)
        try await app.deleteRuleSub(id: brokenSub.id)
        #expect(!app.ruleSubs.contains { $0.id == brokenSub.id })
        #expect(try await store.ruleSubs().count == 4)
    }

    // MARK: - 5. 字典规则与选词查词

    @Test("字典规则：CRUD、内置词典导入导出、选词查词命中夹具与错误处理")
    func dictRulesAndLookup() async throws {
        let client = MockHTTPClient()
        await client.add(
            urlPrefix: "https://dict.fixture.test/lookup",
            headers: ["Content-Type": "text/html; charset=utf-8"],
            body: Phase7Fixtures.text("word", "html")
        )
        let (app, path) = try await makeEnvironment(client: client)
        #expect(app.dictRules.isEmpty)

        await #expect(throws: LegadoError.self) { _ = try await app.saveDictRule(DictRule(id: 0, name: " ", urlRule: "https://x", showRule: "")) }
        await #expect(throws: LegadoError.self) { _ = try await app.saveDictRule(DictRule(id: 0, name: "无规则", urlRule: "  ", showRule: "")) }

        var rule = DictRule(
            id: 0, name: "夹具词典", urlRule: "https://dict.fixture.test/lookup?wd={{key}}",
            showRule: "class.entry@text", enabled: true, sortNumber: 2
        )
        let saved = try await app.saveDictRule(rule)
        #expect(saved.id == 1)
        rule = saved
        #expect(app.dictRules == [saved])

        // 选词查词命中夹具
        let result = try await app.lookupDict(rule: saved, key: " 测试 ")
        #expect(result.ruleID == saved.id)
        #expect(result.ruleName == "夹具词典")
        #expect(result.key == "测试")
        #expect(result.statusCode == 200)
        #expect(result.requestURL.contains("dict.fixture.test/lookup"))
        #expect(result.text.contains("测试"))
        #expect(result.text.contains("夹具释义：考查、测验某物的性能或效果。") || result.text.contains("考查、测验某物的性能或效果"))
        #expect(result.text.contains("cè shì"))
        #expect(!result.text.contains("广告：词典会员限时优惠"))
        #expect(result.html.contains("测试"))
        #expect(result.html.contains("考查、测验某物的性能或效果"))
        #expect(result.durationMilliseconds >= 0)

        // 停用 → 拒绝查词
        var disabled = saved
        disabled.enabled = false
        let savedDisabled = try await app.saveDictRule(disabled)
        await #expect(throws: LegadoError.self) { _ = try await app.lookupDict(rule: savedDisabled, key: "测试") }
        var reEnabled = savedDisabled
        reEnabled.enabled = true
        reEnabled.name = "夹具词典改"
        _ = try await app.saveDictRule(reEnabled)
        #expect(app.dictRules.count == 1)
        #expect(app.dictRules.first?.name == "夹具词典改")

        // 空关键词 / 无路由 → 错误
        await #expect(throws: LegadoError.self) { _ = try await app.lookupDict(rule: reEnabled, key: "  ") }
        var missing = reEnabled
        missing.urlRule = "https://dict.fixture.test/missing?wd={{key}}"
        await #expect(throws: LegadoError.self) { _ = try await app.lookupDict(rule: missing, key: "测试") }

        // 导出往返
        let text = try app.exportDictRulesText(app.dictRules)
        let decoded = try JSONDecoder().decode([DictRule].self, from: Data(text.utf8))
        #expect(decoded == app.dictRules)

        // 内置示例词典：导入 5 本、重复导入幂等
        let importedCount = try await app.importBundledDictRules()
        #expect(importedCount == 5)
        #expect(app.dictRules.count == 6)
        let names = app.dictRules.map(\.name)
        #expect(names.contains("海词英文") && names.contains("海词中文") && names.contains("有道"))
        let again = try await app.importBundledDictRules()
        #expect(again == 5)
        #expect(app.dictRules.count == 6, "同名内置词典覆盖不重复创建")

        // 持久化
        let reopened = try LegadoStore(path: path)
        #expect(try await reopened.dictRules().count == 6)

        // 排序：sortNumber 升序
        #expect(app.dictRules.first?.sortNumber == 0)
        #expect(app.dictRules.map(\.sortNumber) == app.dictRules.map(\.sortNumber).sorted())

        // 删除
        try await app.deleteDictRule(id: 1)
        #expect(app.dictRules.count == 5)
        #expect(!app.dictRules.contains { $0.id == 1 })
    }

    // MARK: - 6. TXT 目录规则

    @Test("TXT 目录规则：CRUD 校验、内置规则、样本文本分章验证、示例匹配与本地导入生效")
    func txtTocRulesFlow() async throws {
        let (app, path) = try await makeEnvironment()
        let initial = await app.effectiveTxtTocRules()
        #expect(initial.usingBundledDefaults)
        #expect(initial.rules.count == 26, "内置 defaultData/txtTocRule.json 共 26 条")
        #expect(initial.rules.contains { $0.enable && $0.rule.contains("序章") })

        await app.refreshTxtTocRules()
        #expect(app.txtTocRules.isEmpty)

        // 校验
        await #expect(throws: LegadoError.self) { _ = try await app.saveTxtTocRule(TxtTocRule(id: 0, name: "  ", rule: "^第.章")) }
        await #expect(throws: LegadoError.self) { _ = try await app.saveTxtTocRule(TxtTocRule(id: 0, name: "坏正则", rule: "^第[章")) }
        await #expect(throws: LegadoError.self) { _ = try await app.saveTxtTocRule(TxtTocRule(id: 0, name: "空正则", rule: "  ")) }

        // 新增
        let saved = try await app.saveTxtTocRule(TxtTocRule(
            id: 0, name: "自定义章节", rule: "^第[一二三四五六七八九十]+章\\s+.*$", example: "第一章 晨间随笔",
            enable: true, serialNumber: -1
        ))
        #expect(saved.id == 1)
        #expect(saved.serialNumber == 0)
        #expect(app.txtTocRules == [saved])

        // 数据库规则生效，不再回退内置
        let effective = await app.effectiveTxtTocRules()
        #expect(!effective.usingBundledDefaults)
        #expect(effective.rules == [saved])

        // 分章验证（样本文本 3 章命中，尾声不命中）
        let sample = """
        书名：样书
        作者：测试作者

        第一章 晨间随笔
        清晨的薄雾还没有散去。

        第二章 夜读札记
        灯火次第亮起的时候。

        第三章 开源速览
        周末整理了几条笔记。

        尾声
        故事到这里就结束了。
        """
        let verification = await app.verifyTxtTocRules(sampleText: sample)
        #expect(verification.usingBundledDefaults == false)
        #expect(verification.enabledRuleCount == 1)
        #expect(verification.headings == ["第一章 晨间随笔", "第二章 夜读札记", "第三章 开源速览"])
        #expect(verification.chapters.map(\.title) == ["第一章 晨间随笔", "第二章 夜读札记", "第三章 开源速览"])
        #expect(verification.chapters.allSatisfy { $0.length > 0 })
        // 三章正文长度；「尾声」不命中规则，其正文归入最后一章。
        #expect(verification.chapters.map(\.length) == [11, 10, 25])

        // 示例命中测试
        #expect(AppEnvironment.txtRuleMatchesExample(saved, example: "第一章 晨间随笔"))
        #expect(AppEnvironment.txtRuleMatchesExample(saved, example: "第二章 夜读札记\n第二行忽略"))
        #expect(!AppEnvironment.txtRuleMatchesExample(saved, example: "尾声"))
        #expect(!AppEnvironment.txtRuleMatchesExample(saved, example: "清晨的薄雾还没有散去。"))

        // 修改（改名/改序号）+ 停用后分章不再命中该规则
        var modified = saved
        modified.name = "自定义章节（改）"
        modified.serialNumber = 4
        let updated = try await app.saveTxtTocRule(modified)
        #expect(updated.id == saved.id && updated.name == "自定义章节（改）" && updated.serialNumber == 4)
        var disabled = updated
        disabled.enable = false
        _ = try await app.saveTxtTocRule(disabled)
        #expect(app.txtTocRules.first?.enable == false)
        #expect(app.txtTocRules.count == 1, "更新不应新增条目")

        // 载入内置规则（保留负数 id，按序覆盖）
        let bundledCount = try await app.importBundledTxtTocRules()
        #expect(bundledCount == 26)
        #expect(app.txtTocRules.count == 27)
        #expect(app.txtTocRules.first?.serialNumber == -1 || app.txtTocRules.first?.id == -1)
        #expect(app.txtTocRules.first?.serialNumber == 0)
        let bundledFirst = try #require(app.txtTocRules.first { $0.id == -1 })
        #expect(bundledFirst.name == "目录(去空白)")
        #expect(bundledFirst.serialNumber == 0)

        // 持久化
        let reopened = try LegadoStore(path: path)
        #expect(try await reopened.txtTocRules().count == 27)

        // 删除自定义规则
        try await app.deleteTxtTocRule(id: saved.id)
        #expect(app.txtTocRules.count == 26)
        #expect(!app.txtTocRules.contains { $0.id == saved.id })

        // 启用开关：停用内置第一条（id -1）并持久化
        var firstRule = try #require(app.txtTocRules.first { $0.id == -1 })
        firstRule.enable = false
        _ = try await app.saveTxtTocRule(firstRule)
        #expect(app.txtTocRules.first { $0.id == -1 }?.enable == false)
        #expect(app.txtTocRules.first { $0.id == -2 }?.enable == true)

        // 本地 TXT 导入使用数据库规则：清空内置后写入自定义星标规则
        for rule in app.txtTocRules { try await app.deleteTxtTocRule(id: rule.id) }
        #expect(app.txtTocRules.isEmpty)
        let starRule = try await app.saveTxtTocRule(TxtTocRule(
            id: 0, name: "星标标题", rule: "^★.*$", example: "★ 起", enable: true, serialNumber: -1
        ))
        #expect(starRule.id == 1)
        let text = "★ 起\n甲乙丙丁。\n★ 落\n戊己庚辛。\n"
        let book = try await app.importLocalBook(data: Data(text.utf8), fileName: "星标样书.txt")
        let chapters = try await app.store!.chapters(bookUrl: book.bookUrl)
        #expect(chapters.map(\.title) == ["★ 起", "★ 落"])
        #expect(try await app.store!.localContent(bookUrl: book.bookUrl, index: 0)?.contains("甲乙丙丁") == true)
        #expect(try await app.store!.localContent(bookUrl: book.bookUrl, index: 1)?.contains("戊己庚辛") == true)

        // 停用全部规则后：回退内置默认规则（样本文本无「第 X 章」→ 单章兜底）
        var starDisabled = starRule
        starDisabled.enable = false
        _ = try await app.saveTxtTocRule(starDisabled)
        let starTextBook = try await app.importLocalBook(data: Data("★ 起\n内容一。\n★ 落\n内容二。\n".utf8), fileName: "星标样书二.txt")
        let starChapters = try await app.store!.chapters(bookUrl: starTextBook.bookUrl)
        #expect(starChapters.count == 1)
        // 内置默认规则仍可识别「第 X 章」
        let defaultText = "第一章 初见\n内容一。\n第二章 再会\n内容二。\n"
        let defaultBook = try await app.importLocalBook(data: Data(defaultText.utf8), fileName: "默认规则样书.txt")
        let defaultChapters = try await app.store!.chapters(bookUrl: defaultBook.bookUrl)
        #expect(defaultChapters.map(\.title) == ["第一章 初见", "第二章 再会"])
        #expect(app.txtTocRules.count == 1)
    }

    // MARK: - 7. Cookie 同步与持久化

    @Test("Cookie 同步：WebView Cookie 合并进 HTTPCookieStorage、请求头生成、过期过滤与 cookies 表持久化")
    func cookieSyncAndPersistence() async throws {
        let storage = HTTPCookieStorage.shared
        let domain = "phase7-\(UUID().uuidString.prefix(8).lowercased()).test"
        defer {
            for cookie in storage.cookies ?? [] where cookie.domain == domain {
                storage.deleteCookie(cookie)
            }
        }
        func cookie(_ name: String, _ value: String, expires: Date? = Date().addingTimeInterval(3600)) -> HTTPCookie? {
            var props: [HTTPCookiePropertyKey: Any] = [
                .domain: domain, .path: "/", .name: name, .value: value, .secure: "FALSE"
            ]
            if let expires { props[.expires] = expires }
            return HTTPCookie(properties: props)
        }
        let sid = try #require(cookie("sid", "abc"))
        let lang = try #require(cookie("lang", "zh"))
        let sidChanged = try #require(cookie("sid", "def"))
        let expired = try #require(cookie("old", "1", expires: Date().addingTimeInterval(-3600)))

        // 首次合并：2 条新增；再次合并相同 Cookie 无变化；值变化计 1
        #expect(WebCookieSync.importFromWeb([sid, lang], into: storage) == 2)
        #expect(WebCookieSync.importFromWeb([sid, lang], into: storage) == 0)
        #expect(WebCookieSync.importFromWeb([sidChanged], into: storage) == 1)

        let url = try #require(URL(string: "https://\(domain)/feed"))
        let exported = WebCookieSync.exportToWebCookies(for: url, from: storage)
        #expect(Set(exported.map(\.name)) == ["sid", "lang"])
        let header = try #require(WebCookieSync.cookieHeader(for: url, from: storage))
        #expect(Set(header.components(separatedBy: "; ")) == ["sid=def", "lang=zh"])
        #expect(WebCookieSync.cookieHeader(for: URL(string: "https://other.example/x")!, from: storage) == nil)

        // 过期 Cookie 不导出到请求头/WebView
        #expect(WebCookieSync.importFromWeb([expired], into: storage) == 1)
        let exportedAfter = WebCookieSync.exportToWebCookies(for: url, from: storage)
        #expect(!exportedAfter.contains { $0.name == "old" })
        #expect(!(WebCookieSync.cookieHeader(for: url, from: storage) ?? "").contains("old="))

        // 持久化到 cookies 表（AppEnvironment）
        let (app, path) = try await makeEnvironment()
        let persisted = await app.persistSyncedCookies(exportedAfter)
        #expect(persisted == 2)
        #expect(await app.syncedCookieCount() == 2)
        let reopened = try LegadoStore(path: path)
        #expect(try await reopened.count(in: "cookies") == 2)
        // 覆盖写入不增加条数
        let persistedAgain = await app.persistSyncedCookies(exportedAfter)
        #expect(persistedAgain == 2)
        #expect(await app.syncedCookieCount() == 2)
        try await app.clearSyncedCookies()
        #expect(await app.syncedCookieCount() == 0)
    }

    // MARK: - 8. 调试器 / 过滤排序 / HTML 包装

    @Test("订阅调试器（分类/文章/正文）、本地筛选排序与网页 HTML 包装")
    func debugAndHelpers() async throws {
        let client = await mockRSSClient()
        let (app, _) = try await makeEnvironment(client: client)
        let source = try await app.saveRssSource(rss2Source())

        let sorts = try await app.rssDebugger.run(step: .sorts, source: source, input: "")
        #expect(sorts.lines.count == 1)
        #expect(sorts.summary.contains("1 个分类"))
        #expect(sorts.lines.first?.contains("全部") == true)

        let articles = try await app.rssDebugger.run(step: .articles, source: source, input: "")
        #expect(articles.lines.count == 3)
        #expect(articles.rawHTML.contains("<rss"))
        #expect(articles.summary.contains("解析到 3 篇文章"))
        #expect(articles.lines.first?.contains("Swift 6 并发模型入门") == true)

        let content = try await app.rssDebugger.run(step: .content, source: source, input: "https://rss.fixture.test/post/3")
        #expect(content.lines.joined(separator: "\n").contains("Swift 6 的并发模型以数据隔离为核心。"))
        #expect(!content.rawHTML.isEmpty)
        #expect(content.summary.contains("正文"))
        await #expect(throws: LegadoError.self) {
            _ = try await app.rssDebugger.run(step: .content, source: source, input: "   ")
        }

        // 本地过滤 + 排序
        let list = [
            RssArticle(origin: "o1", sort: "全部", title: "Beta Article", order: 100, link: "l1", description: "关于 Swift 6"),
            RssArticle(origin: "o2", sort: "全部", title: "Alpha Article", order: 300, link: "l2"),
            RssArticle(origin: "o1", sort: "全部", title: "Gamma Article", order: 200, link: "l3", group: "科技")
        ]
        let names = ["o1": "科技周刊", "o2": "第二源"]
        #expect(AppEnvironment.filterArticles(list, query: "", sourceNames: names, sort: .newest).map(\.title) == ["Alpha Article", "Gamma Article", "Beta Article"])
        #expect(AppEnvironment.filterArticles(list, query: "", sourceNames: names, sort: .oldest).map(\.title) == ["Beta Article", "Gamma Article", "Alpha Article"])
        #expect(AppEnvironment.filterArticles(list, query: "", sourceNames: names, sort: .title).map(\.title) == ["Alpha Article", "Beta Article", "Gamma Article"])
        #expect(AppEnvironment.filterArticles(list, query: "swift", sourceNames: names, sort: .newest).map(\.title) == ["Beta Article"])
        #expect(AppEnvironment.filterArticles(list, query: "科技周刊", sourceNames: names, sort: .newest).map(\.title) == ["Gamma Article", "Beta Article"])
        // 源名「科技周刊」也参与匹配，所以 o1 的 Beta 与 group=科技 的 Gamma 同时命中。
        #expect(AppEnvironment.filterArticles(list, query: "科技", sourceNames: names).map(\.title) == ["Gamma Article", "Beta Article"])
        #expect(AppEnvironment.filterArticles(list, query: "l2", sourceNames: names).map(\.title) == ["Alpha Article"])
        #expect(AppEnvironment.filterArticles(list, query: "不存在", sourceNames: names).isEmpty)

        // 网页 HTML 包装：主题 CSS + 订阅源 style/startStyle/startHtml/startJs/injectJs
        var styled = source
        styled.style = ".entry{color:red}"
        styled.startStyle = "p{margin:0}"
        styled.startHtml = "<div id=\"start\"></div>"
        styled.startJs = "window.__start=1;"
        styled.injectJs = "window.__inject=2;"
        let dark = RssWebHTMLBuilder.document(bodyHTML: "<p>正文</p>", source: styled, isDark: true)
        #expect(dark.contains("color-scheme: dark"))
        #expect(dark.contains(".entry{color:red}"))
        #expect(dark.contains("p{margin:0}"))
        #expect(dark.contains("<div id=\"start\"></div>"))
        #expect(dark.contains("window.__start=1;"))
        #expect(dark.contains("window.__inject=2;"))
        #expect(dark.contains("<p>正文</p>"))
        let light = RssWebHTMLBuilder.document(bodyHTML: "<p>正文</p>", source: nil, isDark: false)
        #expect(light.contains("color-scheme: light"))

        // 日期展示
        #expect(RssDateFormat.display(order: 0, pubDate: "Wed, 23 Dec 2026") == "Wed, 23 Dec 2026")
        #expect(RssDateFormat.display(order: 0, pubDate: nil) == "")
        #expect(!RssDateFormat.display(order: 1_800_000_000_000, pubDate: nil).isEmpty)
    }
}
