import Testing
import Foundation
@testable import LegadoCore

@Suite("RSS 模型、设置与缓存裁剪")
struct RSSModelTests {

    // MARK: - RssSource

    @Test("RssSource 全字段宽容解码：Android JSON 往返、未知字段忽略、缺省默认")
    func rssSourceDecoding() throws {
        let json = """
        {
          "sourceUrl": "https://feed.example/rss",
          "sourceName": "示例订阅",
          "sourceIcon": "https://feed.example/icon.png",
          "sourceGroup": "科技,资讯",
          "sourceComment": "注释",
          "enabled": true,
          "enableReadRecord": true,
          "variableComment": "变量说明",
          "jsLib": "function f(){}",
          "enabledCookieJar": true,
          "concurrentRate": "3/1",
          "header": "{\\"User-Agent\\":\\"UA\\"}",
          "loginUrl": "https://feed.example/login",
          "loginUi": "[{\\"name\\":\\"账号\\"}]",
          "loginCheckJs": "result",
          "coverDecodeJs": "result",
          "sortUrl": "全部::https://feed.example/rss",
          "singleUrl": false,
          "articleStyle": 2,
          "ruleArticles": "item",
          "ruleNextPage": "PAGE",
          "ruleTitle": "title",
          "rulePubDate": "pubDate",
          "ruleDescription": "description",
          "ruleImage": "image",
          "ruleLink": "link",
          "ruleContent": "content",
          "nextContentUrl": "a.next@href",
          "contentWhitelist": "feed\\\\.example",
          "contentBlacklist": "ads\\\\.example",
          "shouldOverrideUrlLoading": "result",
          "style": "body{}",
          "enableJs": true,
          "loadWithBaseUrl": true,
          "injectJs": "console.log(1)",
          "preloadJs": "window.x=1",
          "startHtml": "<html></html>",
          "startStyle": "css",
          "startJs": "js",
          "showWebLog": false,
          "lastUpdateTime": 1700000000000,
          "customOrder": 3,
          "type": 0,
          "preload": true,
          "cacheFirst": true,
          "searchUrl": "https://feed.example/search?q={{key}}",
          "unknownFutureField": "ignored"
        }
        """
        let source = try JSONDecoder().decode(RssSource.self, from: Data(json.utf8))
        #expect(source.sourceUrl == "https://feed.example/rss")
        #expect(source.sourceName == "示例订阅")
        #expect(source.sourceIcon == "https://feed.example/icon.png")
        #expect(source.groups == ["科技", "资讯"])
        #expect(source.displayNameGroup == "示例订阅 (科技,资讯)")
        #expect(source.variableComment == "变量说明")
        #expect(source.enabledCookieJar == true)
        #expect(source.concurrentRate == "3/1")
        #expect(source.loginUrl == "https://feed.example/login")
        #expect(source.loginUi == "[{\"name\":\"账号\"}]")
        #expect(source.loginCheckJs == "result")
        #expect(source.coverDecodeJs == "result")
        #expect(source.sortUrl == "全部::https://feed.example/rss")
        #expect(source.articleStyle == 2)
        #expect(source.ruleArticles == "item")
        #expect(source.ruleNextPage == "PAGE")
        #expect(source.ruleTitle == "title")
        #expect(source.rulePubDate == "pubDate")
        #expect(source.ruleDescription == "description")
        #expect(source.ruleImage == "image")
        #expect(source.ruleLink == "link")
        #expect(source.ruleContent == "content")
        #expect(source.nextContentUrl == "a.next@href")
        #expect(source.contentWhitelist == "feed\\.example")
        #expect(source.contentBlacklist == "ads\\.example")
        #expect(source.shouldOverrideUrlLoading == "result")
        #expect(source.style == "body{}")
        #expect(source.enableJs)
        #expect(source.loadWithBaseUrl)
        #expect(source.injectJs == "console.log(1)")
        #expect(source.preloadJs == "window.x=1")
        #expect(source.startHtml == "<html></html>")
        #expect(source.startStyle == "css")
        #expect(source.startJs == "js")
        #expect(source.showWebLog == false)
        #expect(source.lastUpdateTime == 1_700_000_000_000)
        #expect(source.customOrder == 3)
        #expect(source.type == 0)
        #expect(source.preload)
        #expect(source.cacheFirst)
        #expect(source.searchUrl == "https://feed.example/search?q={{key}}")
        #expect(source.enabled)
        #expect(source.enableReadRecord)
        #expect(source.id == source.sourceUrl)

        // 编码 → 解码往返（编码字段名与 Android 一致，供导入导出/备份使用）
        let encoded = try JSONEncoder().encode(source)
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["sourceUrl"] as? String == "https://feed.example/rss")
        #expect(object["ruleArticles"] as? String == "item")
        #expect(object["nextContentUrl"] as? String == "a.next@href")
        let decoded = try JSONDecoder().decode(RssSource.self, from: encoded)
        #expect(decoded == source)

        // 最小 JSON：缺省字段取默认值
        let minimal = try JSONDecoder().decode(RssSource.self, from: Data(#"{"sourceUrl":"https://a.example","sourceName":"A"}"#.utf8))
        #expect(minimal.enabled)
        #expect(minimal.enableReadRecord)
        #expect(minimal.enableJs)
        #expect(minimal.loadWithBaseUrl)
        #expect(minimal.singleUrl == false)
        #expect(minimal.articleStyle == 0)
        #expect(minimal.groups.isEmpty)
    }

    // MARK: - RssArticle / Star / ReadRecord

    @Test("RssArticle / RssStar / RssReadRecord 宽容解码、主键与互转")
    func articleModels() throws {
        let json = """
        {"origin":"https://feed.example","sort":"全部","title":"标题","order":100,"link":"https://feed.example/a1",
         "pubDate":"2026-12-20","description":"摘要","content":"<p>正文</p>","image":"https://feed.example/1.jpg",
         "read":true,"type":0,"durPos":12,"extra":"ignored"}
        """
        let article = try JSONDecoder().decode(RssArticle.self, from: Data(json.utf8))
        #expect(article.id == "https://feed.example|https://feed.example/a1|全部")
        #expect(article.starKey == "https://feed.example|https://feed.example/a1")
        #expect(article.group == "默认分组")
        #expect(article.read)
        #expect(article.durPos == 12)
        #expect(article.savedAt == 0)
        #expect(article.cacheByteSize > 100)

        let roundTrip = try JSONDecoder().decode(RssArticle.self, from: JSONEncoder().encode(article))
        #expect(roundTrip == article)

        let star = article.toStar(starTime: 1234)
        #expect(star.id == "https://feed.example|https://feed.example/a1")
        #expect(star.starTime == 1234)
        #expect(star.toArticle().title == "标题")
        #expect(star.toArticle().content == "<p>正文</p>")

        let record = article.toRecord(readTime: 5678)
        #expect(record.id == "https://feed.example/a1")
        #expect(record.readTime == 5678)
        #expect(record.read)
        #expect(record.toArticle().title == "标题")
        #expect(record.toArticle().read)

        // 最小/缺失字段
        let minimalStar = try JSONDecoder().decode(RssStar.self, from: Data(#"{"origin":"o","link":"l"}"#.utf8))
        #expect(minimalStar.group == "默认分组")
        #expect(minimalStar.title == "")
        let minimalRecord = try JSONDecoder().decode(RssReadRecord.self, from: Data(#"{"record":"r"}"#.utf8))
        #expect(minimalRecord.read)
        #expect(minimalRecord.title == nil)
    }

    @Test("RuleSub / TxtTocRule / AppSettings 新字段宽容解码与往返")
    func ruleAndSettingsDecoding() throws {
        // RuleSub 旧 JSON（仅 iOS 旧字段）
        let legacyRuleSub = try JSONDecoder().decode(RuleSub.self, from: Data(#"{"id":7,"name":"旧订阅","url":"https://x.example/sub","type":1,"autoUpdate":true,"enabled":true}"#.utf8))
        #expect(legacyRuleSub.id == 7)
        #expect(legacyRuleSub.autoUpdate)
        #expect(legacyRuleSub.update == 0)
        #expect(legacyRuleSub.updateInterval == 0)
        #expect(legacyRuleSub.silentUpdate == false)
        #expect(legacyRuleSub.customOrder == 0)
        #expect(legacyRuleSub.js == nil)

        var sub = RuleSub(
            id: 1, name: "订阅", url: "https://x.example/sub.json", type: 1, autoUpdate: true,
            customOrder: 2, update: 1_000, updateInterval: 12, silentUpdate: true,
            js: "result", showRule: ".rule", sourceUrl: "https://x.example"
        )
        let roundTrip = try JSONDecoder().decode(RuleSub.self, from: JSONEncoder().encode(sub))
        #expect(roundTrip == sub)
        #expect(!sub.isDue(nowMillis: 1_000 + 11 * 3_600_000))
        #expect(sub.isDue(nowMillis: 1_000 + 12 * 3_600_000))
        sub.autoUpdate = false
        #expect(!sub.isDue(nowMillis: 1_000 + 100 * 3_600_000))

        // TxtTocRule：Android JSON（含 replacement）与旧 iOS JSON（无 replacement）
        let androidRule = try JSONDecoder().decode(TxtTocRule.self, from: Data(#"{"id":5,"name":"章节","rule":"^第.+章$","replacement":"result.trim()","example":"第一章","serialNumber":3,"enable":true}"#.utf8))
        #expect(androidRule.replacement == "result.trim()")
        #expect(androidRule.serialNumber == 3)
        let legacyTxtRule = try JSONDecoder().decode(TxtTocRule.self, from: Data(#"{"id":5,"name":"章节","rule":"^第.+章$"}"#.utf8))
        #expect(legacyTxtRule.replacement == "")
        #expect(legacyTxtRule.serialNumber == -1)
        #expect(legacyTxtRule.enable)

        // AppSettings：默认值、旧 JSON 解码、往返
        let defaults = AppSettings()
        #expect(defaults.rssMaxArticlesPerSource == 200)
        #expect(defaults.rssMaxArticlesTotal == 2000)
        #expect(defaults.rssMaxCacheBytes == 50 * 1024 * 1024)
        #expect(defaults.rssCacheRetentionDays == 30)
        let legacySettings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(legacySettings.rssMaxArticlesPerSource == 200)
        #expect(legacySettings.rssMaxArticlesTotal == 2000)
        #expect(legacySettings.rssMaxCacheBytes == 50 * 1024 * 1024)
        #expect(legacySettings.rssCacheRetentionDays == 30)
        var custom = AppSettings()
        custom.rssMaxArticlesPerSource = 50
        custom.rssMaxArticlesTotal = 500
        custom.rssMaxCacheBytes = 8 * 1024 * 1024
        custom.rssCacheRetentionDays = 7
        let settingsRoundTrip = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(custom))
        #expect(settingsRoundTrip == custom)
        let policy = RssCachePolicy.from(settings: custom)
        #expect(policy.maxArticlesPerSource == 50)
        #expect(policy.maxArticlesTotal == 500)
        #expect(policy.maxTotalBytes == 8 * 1024 * 1024)
        #expect(policy.retentionDays == 7)
    }

    // MARK: - Cache pruning

    private func makeArticle(
        _ origin: String, _ index: Int, savedAt: Int64, bytes: Int = 0, title: String? = nil
    ) -> RssArticle {
        RssArticle(
            origin: origin, sort: "全部", title: title ?? "文章\(index)", order: Int64(index), link: "https://\(origin)/\(index)",
            description: "摘要", content: bytes > 0 ? String(repeating: "x", count: bytes) : nil,
            savedAt: savedAt
        )
    }

    @Test("缓存裁剪：每源上限保留最新，收藏文章优先保留")
    func prunePerSourceAndStarred() {
        let now: Int64 = 1_800_000_000_000
        let day: Int64 = 86_400_000
        let articles = (1...10).map { makeArticle("a.example", $0, savedAt: now - Int64(11 - $0) * 1000) }
        let starred = Set([articles[0].starKey]) // 最旧的一篇被收藏
        let policy = RssCachePolicy(maxArticlesPerSource: 4, maxArticlesTotal: 100, maxTotalBytes: 0, retentionDays: 0)
        let plan = RssCachePruner.plan(articles: articles, starredKeys: starred, policy: policy, nowMillis: now)
        // 共 10 篇，上限 4：保留 4 篇（含最旧收藏 + 最新 3 篇）
        #expect(plan.remainingArticleCount == 4)
        #expect(plan.preservedStarredCount == 1)
        #expect(plan.articleIDsToRemove.count == 6)
        #expect(!plan.articleIDsToRemove.contains(articles[0].id))
        #expect(!plan.articleIDsToRemove.contains(articles[9].id))
        #expect(plan.articleIDsToRemove.contains(articles[1].id))
        #expect(plan.articleIDsToRemove.contains(articles[6].id))
        // 收藏文章即使超限也不被裁剪
        let allStarred = Set(articles.map(\.starKey))
        let allStarredPlan = RssCachePruner.plan(articles: articles, starredKeys: allStarred, policy: policy, nowMillis: now)
        #expect(allStarredPlan.articleIDsToRemove.isEmpty)
        #expect(allStarredPlan.remainingArticleCount == 10)
        _ = day
    }

    @Test("缓存裁剪：全局上限、总字节上限、TTL 与旧数据回退 order")
    func pruneGlobalBytesTTL() {
        let now: Int64 = 1_800_000_000_000
        let day: Int64 = 86_400_000
        // 全局上限：三个源各 5 篇，全局最多 8 篇
        var articles: [RssArticle] = []
        for s in 0..<3 {
            for i in 0..<5 {
                articles.append(makeArticle("s\(s).example", i, savedAt: now - Int64(100 - s * 10 - i) * 1000))
            }
        }
        let globalPolicy = RssCachePolicy(maxArticlesPerSource: 10, maxArticlesTotal: 8, maxTotalBytes: 0, retentionDays: 0)
        let globalPlan = RssCachePruner.plan(articles: articles, starredKeys: [], policy: globalPolicy, nowMillis: now)
        #expect(globalPlan.remainingArticleCount == 8)
        #expect(globalPlan.articleIDsToRemove.count == 7)
        // 被删的是最旧的 7 篇（s0 的全部 5 篇 + s1 最旧 2 篇）
        #expect(globalPlan.articleIDsToRemove.contains(articles[0].id))
        #expect(globalPlan.articleIDsToRemove.contains(articles[1].id))
        #expect(!globalPlan.articleIDsToRemove.contains(articles[14].id))

        // 总字节上限：每篇约 1000 字节，上限 3500 字节 → 最多 3 篇
        let bigArticles = (0..<6).map { makeArticle("b.example", $0, savedAt: now - Int64(6 - $0) * 1000, bytes: 1000) }
        let bytesPolicy = RssCachePolicy(maxArticlesPerSource: 100, maxArticlesTotal: 100, maxTotalBytes: 3500, retentionDays: 0)
        let bytesPlan = RssCachePruner.plan(articles: bigArticles, starredKeys: [], policy: bytesPolicy, nowMillis: now)
        #expect(bytesPlan.remainingBytes <= 3500)
        #expect(bytesPlan.remainingArticleCount == 3)
        #expect(bytesPlan.removedBytes > 0)
        // 收藏最大的一篇时：即使超字节也保留收藏，其余全部裁掉
        let starredBig = Set([bigArticles[5].starKey])
        let starBytesPlan = RssCachePruner.plan(articles: bigArticles, starredKeys: starredBig, policy: bytesPolicy, nowMillis: now)
        #expect(starBytesPlan.preservedStarredCount == 1)
        #expect(starBytesPlan.remainingArticleCount == 3)
        #expect(!starBytesPlan.articleIDsToRemove.contains(bigArticles[5].id))

        // TTL：31 天前过期，收藏保留；29 天前保留
        let old = makeArticle("t.example", 1, savedAt: now - 31 * day)
        let oldStarred = makeArticle("t.example", 2, savedAt: now - 40 * day)
        let recent = makeArticle("t.example", 3, savedAt: now - 29 * day)
        let legacyNoTimestamp = RssArticle(origin: "t.example", sort: "全部", title: "旧数据", order: 0, link: "l0", savedAt: 0)
        let ttlPolicy = RssCachePolicy(maxArticlesPerSource: 0, maxArticlesTotal: 0, maxTotalBytes: 0, retentionDays: 30)
        let ttlPlan = RssCachePruner.plan(
            articles: [old, oldStarred, recent, legacyNoTimestamp],
            starredKeys: Set([oldStarred.starKey]), policy: ttlPolicy, nowMillis: now
        )
        #expect(ttlPlan.articleIDsToRemove == [old.id])
        #expect(ttlPlan.remainingArticleCount == 3)
        // 旧数据 savedAt=0：时间戳回退 order
        let legacyWithOrder = RssArticle(origin: "t.example", sort: "全部", title: "旧数据", order: now - 40 * day, link: "l1", savedAt: 0)
        #expect(RssCachePruner.timestamp(of: legacyWithOrder) == now - 40 * day)
        let legacyPlan = RssCachePruner.plan(articles: [legacyWithOrder], starredKeys: [], policy: ttlPolicy, nowMillis: now)
        #expect(legacyPlan.articleIDsToRemove == [legacyWithOrder.id])
    }

    @Test("阅读记录裁剪：保留上限条数与 TTL")
    func pruneReadRecords() {
        let now: Int64 = 1_800_000_000_000
        let day: Int64 = 86_400_000
        var records: [RssReadRecord] = []
        for i in 0..<10 {
            records.append(RssReadRecord(record: "https://r.example/\(i)", title: "记录\(i)", readTime: now - Int64(10 - i) * 1000))
        }
        records.append(RssReadRecord(record: "https://r.example/old", title: "过期", readTime: now - 100 * day))
        records.append(RssReadRecord(record: "https://r.example/unknown", title: "无时间", readTime: nil))
        let policy = RssCachePolicy(maxArticlesPerSource: 100, maxArticlesTotal: 100, maxTotalBytes: 0, retentionDays: 0, maxReadRecords: 5, readRecordRetentionDays: 90)
        let plan = RssCachePruner.plan(articles: [], starredKeys: [], readRecords: records, policy: policy, nowMillis: now)
        // 过期 1 条 + 上限保留最新 5 条（无时间的旧记录按 0 视为最旧被裁）
        #expect(plan.readRecordIDsToRemove.contains("https://r.example/old"))
        #expect(plan.readRecordIDsToRemove.contains("https://r.example/unknown"))
        #expect(plan.remainingReadRecordCount == 5)
        #expect(!plan.readRecordIDsToRemove.contains("https://r.example/9"))
        #expect(plan.readRecordIDsToRemove.contains("https://r.example/0"))
    }
}
