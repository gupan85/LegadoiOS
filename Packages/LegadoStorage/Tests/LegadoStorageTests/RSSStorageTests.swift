import Testing
import Foundation
@testable import LegadoStorage
import LegadoCore

@Suite("RSS 存储、v3 迁移与缓存治理")
struct RSSStorageTests {

    private func tempDBPath() throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-rss-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("test.db").path
    }

    private func article(
        _ origin: String, _ index: Int, savedAt: Int64, content: String? = nil, title: String? = nil
    ) -> RssArticle {
        RssArticle(
            origin: origin, sort: "全部", title: title ?? "文章\(index)", order: Int64(index),
            link: "https://\(origin)/\(index)", description: "摘要\(index)", content: content,
            savedAt: savedAt
        )
    }

    @Test("v2 旧库升级 v3：容错加列、旧文章回填 origin/savedAt、旧数据可读")
    func migrateV2ToV3() async throws {
        let path = try tempDBPath()
        // 构造 v2 旧库：rssArticles 仅 id/data，插入旧文章
        let legacyArticle = RssArticle(
            origin: "https://old.example", sort: "全部", title: "旧文章", order: 1_700_000_000_000,
            link: "https://old.example/1", description: "旧摘要", savedAt: 0
        )
        let legacyJSON = String(decoding: try JSONEncoder().encode(legacyArticle), as: UTF8.self)
        let conn = try SQLiteConnection(path: path)
        try conn.exec("""
            CREATE TABLE rssArticles (id TEXT PRIMARY KEY, data TEXT NOT NULL);
            CREATE TABLE rssSources (sourceUrl TEXT PRIMARY KEY, data TEXT NOT NULL);
            CREATE TABLE rssStars (id TEXT PRIMARY KEY, data TEXT NOT NULL);
            CREATE TABLE rssReadRecords (id TEXT PRIMARY KEY, data TEXT NOT NULL);
            CREATE TABLE ruleSubs (id INTEGER PRIMARY KEY, data TEXT NOT NULL);
            CREATE TABLE dictRules (id INTEGER PRIMARY KEY, data TEXT NOT NULL);
            CREATE TABLE txtTocRules (id INTEGER PRIMARY KEY, data TEXT NOT NULL);
            PRAGMA user_version = 2;
            """)
        try conn.run("INSERT INTO rssArticles (id, data) VALUES (?, ?);", [.text(legacyArticle.id), .text(legacyJSON)])
        // 模拟连接关闭
        let mirror = try SQLiteConnection(path: path)
        #expect(try mirror.query("PRAGMA user_version;").first?.values.first?.int == 2)

        // 打开 LegadoStore 触发 v3 迁移
        let store = try LegadoStore(path: path)
        #expect(try await store.schemaVersion() == 3)
        let articles = try await store.rssArticles()
        #expect(articles.count == 1)
        #expect(articles.first?.title == "旧文章")
        #expect(articles.first?.origin == "https://old.example")

        let columns = try await store.query("PRAGMA table_info(rssArticles);").compactMap { $0["name"]?.string }
        #expect(columns.contains("origin"))
        #expect(columns.contains("savedAt"))
        #expect(columns.contains("sizeBytes"))
        let row = try #require(try await store.query("SELECT origin, savedAt, sizeBytes FROM rssArticles;").first)
        #expect(row["origin"]?.string == "https://old.example")
        #expect(row["savedAt"]?.int == 1_700_000_000_000)
        #expect((row["sizeBytes"]?.int ?? 0) > 0)

        // 二次迁移/打开幂等
        try await store.migrate()
        #expect(try await store.schemaVersion() == 3)
        let reopened = try LegadoStore(path: path)
        #expect(try await reopened.rssArticles().count == 1)
    }

    @Test("新库 v3 建表、RSS 源 CRUD 与删除级联")
    func rssSourceCRUDAndCascade() async throws {
        let store = try LegadoStore.inMemory()
        #expect(try await store.schemaVersion() == 3)
        let tables = try await store.tableNames()
        #expect(tables.contains("rssSources"))
        #expect(tables.contains("rssArticles"))
        #expect(tables.contains("rssStars"))
        #expect(tables.contains("rssReadRecords"))

        let a = RssSource(sourceUrl: "https://a.example/rss", sourceName: "A 源", sourceGroup: "科技")
        var b = RssSource(sourceUrl: "https://b.example/rss", sourceName: "B 源")
        b.customOrder = -1
        try await store.saveRssSources([a, b])
        let loaded = try await store.rssSources()
        #expect(loaded.map(\.sourceName) == ["B 源", "A 源"])
        #expect(try await store.rssSources().first?.customOrder == -1)

        // 更新
        var updated = a
        updated.sourceName = "A 源改"
        try await store.saveRssSource(updated)
        #expect(try await store.rssSources().first { $0.sourceUrl == a.sourceUrl }?.sourceName == "A 源改")

        // 写入文章/收藏/记录后删除源 → 级联清理
        let art = article("https://a.example/rss", 1, savedAt: 1000)
        try await store.saveRssArticle(art)
        try await store.saveRssStar(art.toStar(starTime: 1000))
        try await store.saveRssReadRecord(art.toRecord(readTime: 1000))
        try await store.deleteRssSources([a.sourceUrl])
        #expect(try await store.rssSources().map(\.sourceUrl) == [b.sourceUrl])
        #expect(try await store.rssArticles(origin: a.sourceUrl).isEmpty)
        #expect(try await store.rssStars().isEmpty)
        #expect(try await store.rssReadRecords(origin: a.sourceUrl).isEmpty)
    }

    @Test("文章读写：排序、合并保留已读与正文、已读/未读与阅读记录同步")
    func articlePersistence() async throws {
        let store = try LegadoStore.inMemory()
        let origin = "https://feed.example"
        let a1 = article(origin, 1, savedAt: 1000, content: nil)
        let a2 = article(origin, 2, savedAt: 2000, content: "<p>正文2</p>")
        try await store.saveRssArticles([a1, a2])
        // order 降序
        #expect(try await store.rssArticles(origin: origin).map(\.title) == ["文章2", "文章1"])
        #expect(try await store.rssArticles(origin: origin, sort: "全部").count == 2)
        #expect(try await store.rssArticles(origin: "https://other.example").isEmpty)

        // 标记已读：文章 read=true + 写入阅读记录
        let marked = try await store.markRssRead(a1, read: true, nowMillis: 5000)
        #expect(marked.read)
        #expect(try await store.rssArticle(id: a1.id)?.read == true)
        let records = try await store.rssReadRecords(origin: origin)
        #expect(records.count == 1)
        #expect(records.first?.record == a1.link)
        #expect(records.first?.readTime == 5000)
        #expect(records.first?.title == a1.title)

        // 刷新列表再次保存（新对象 read=false / content=nil）：保留已读与已有正文
        var refreshed = a1
        refreshed.read = false
        refreshed.savedAt = 3000
        refreshed.title = "文章1-刷新"
        try await store.saveRssArticle(refreshed)
        let afterRefresh = try #require(try await store.rssArticle(id: a1.id))
        #expect(afterRefresh.read)
        #expect(afterRefresh.title == "文章1-刷新")
        #expect(afterRefresh.savedAt == 3000)

        // 正文缓存更新
        let updated = try await store.updateRssArticleContent(id: a1.id, content: "<p>新正文</p>")
        #expect(updated?.content == "<p>新正文</p>")
        #expect(try await store.rssArticle(id: a1.id)?.content == "<p>新正文</p>")
        #expect(try await store.updateRssArticleContent(id: "missing", content: "x") == nil)

        // 刷新覆盖时保留正文（新对象 content=nil）
        var refreshedAgain = a1
        refreshedAgain.content = nil
        try await store.saveRssArticle(refreshedAgain)
        #expect(try await store.rssArticle(id: a1.id)?.content == "<p>新正文</p>")

        // 标记未读：删除阅读记录
        let unread = try await store.markRssRead(a1, read: false, nowMillis: 6000)
        #expect(!unread.read)
        #expect(try await store.rssReadRecords(origin: origin).isEmpty)

        // 收藏读写
        let star = a1.toStar(starTime: 7000)
        try await store.saveRssStar(star)
        #expect(try await store.rssStar(origin: origin, link: a1.link)?.starTime == 7000)
        #expect(try await store.rssStars().count == 1)
        try await store.deleteRssStar(origin: origin, link: a1.link)
        #expect(try await store.rssStars().isEmpty)
    }

    @Test("缓存治理：超限裁剪、收藏保留、TTL、字节上限、手动清理与统计")
    func cacheGovernance() async throws {
        let store = try LegadoStore.inMemory()
        let now: Int64 = 1_800_000_000_000
        let day: Int64 = 86_400_000
        let originA = "https://a.example"
        let originB = "https://b.example"

        // 源 A 12 篇（最旧一篇收藏）；源 B 4 篇；另有过期文章 2 篇
        var articles: [RssArticle] = []
        for i in 0..<12 {
            var a = article(originA, i, savedAt: now - Int64(100 - i) * 1000, content: "正文\(i)")
            if i == 0 { a.group = "精选" }
            articles.append(a)
        }
        for i in 0..<4 {
            articles.append(article(originB, i, savedAt: now - Int64(100 - i) * 1000, content: "B\(i)"))
        }
        for i in 0..<2 {
            articles.append(article("https://old.example", i, savedAt: now - 40 * day, content: "过期\(i)"))
        }
        try await store.saveRssArticles(articles, mergeExisting: false)
        let starred = articles[0].toStar(starTime: now)
        try await store.saveRssStar(starred)
        try await store.saveRssReadRecord(articles[11].toRecord(readTime: now))
        try await store.saveRssReadRecord(articles[0].toRecord(readTime: now - 100 * day))

        let stats = try await store.rssCacheStats()
        #expect(stats.articleCount == 18)
        #expect(stats.starredCount == 1)
        #expect(stats.readRecordCount == 2)
        #expect(stats.perSourceCounts[originA] == 12)
        #expect(stats.totalBytes > 0)

        // 策略：每源 5 篇、全局 9 篇、30 天 TTL、10000 字节上限（很小以触发字节裁剪）、阅读记录保留 1 条
        let policy = RssCachePolicy(
            maxArticlesPerSource: 5, maxArticlesTotal: 9, maxTotalBytes: 100_000,
            retentionDays: 30, maxReadRecords: 1, readRecordRetentionDays: 90
        )
        let plan = try await store.pruneRssCache(policy: policy, nowMillis: now)
        // 过期 2 篇 + 源 A 超 7 篇 + 源 B 在全局上限下再裁（A 剩 5、B 4、全局 9 → 不裁 B）
        #expect(plan.articleIDsToRemove.count == 9)
        #expect(plan.remainingArticleCount == 9)
        #expect(plan.preservedStarredCount == 1)
        #expect(plan.readRecordIDsToRemove == [articles[0].link]) // 过期记录被裁
        #expect(plan.remainingReadRecordCount == 1)

        let remaining = try await store.rssArticles()
        #expect(remaining.count == 9)
        // 收藏的最旧文章保留（含收藏分组）
        let keptStar = try #require(try await store.rssArticle(id: articles[0].id))
        #expect(keptStar.group == "精选")
        #expect(try await store.rssArticles(origin: originA).count == 5)
        #expect(try await store.rssArticles(origin: "https://old.example").isEmpty)
        #expect(try await store.rssReadRecords().count == 1)
        // 收藏项不受裁剪影响
        #expect(try await store.rssStars().count == 1)

        // 字节上限：极小上限只保留收藏文章
        let tiny = RssCachePolicy(
            maxArticlesPerSource: 0, maxArticlesTotal: 0, maxTotalBytes: 1, retentionDays: 0,
            maxReadRecords: 0, readRecordRetentionDays: 0
        )
        let bytePlan = try await store.pruneRssCache(policy: tiny, nowMillis: now)
        #expect(bytePlan.remainingArticleCount == 1)
        #expect(try await store.rssArticles().map(\.id) == [articles[0].id])

        // 手动清理文章缓存：保留收藏与阅读记录
        let cleared = try await store.clearRssArticles()
        #expect(cleared == 1)
        #expect(try await store.rssArticles().isEmpty)
        #expect(try await store.rssStars().count == 1)
        #expect(try await store.rssReadRecords().count == 1)

        // 手动清空阅读记录
        let clearedRecords = try await store.clearRssReadRecords()
        #expect(clearedRecords == 1)
        #expect(try await store.rssReadRecords().isEmpty)

        // 按源清理
        try await store.saveRssArticles([
            article(originA, 50, savedAt: now), article(originB, 50, savedAt: now)
        ])
        #expect(try await store.clearRssArticles(origin: originA) == 1)
        #expect(try await store.rssArticles().map(\.origin) == [originB])
    }

    @Test("规则订阅、字典规则、TXT 目录规则 CRUD 与排序")
    func ruleCollections() async throws {
        let store = try LegadoStore.inMemory()
        // RuleSub
        let sub1 = RuleSub(id: 1, name: "订阅一", url: "https://x.example/1.json", type: 1, autoUpdate: true, updateInterval: 6, silentUpdate: true)
        var sub2 = RuleSub(id: 2, name: "订阅二", url: "https://x.example/2.json", type: 0, customOrder: -1)
        sub2.js = "result"
        try await store.saveRuleSub(sub1)
        try await store.saveRuleSub(sub2)
        let subs = try await store.ruleSubs()
        #expect(subs.map(\.id) == [2, 1])
        #expect(subs.first?.js == "result")
        #expect(subs.last?.silentUpdate == true)
        try await store.deleteRuleSub(id: 1)
        #expect(try await store.ruleSubs().map(\.id) == [2])

        // DictRule
        let dict1 = DictRule(id: 1, name: "词典一", urlRule: "https://dict.example/?q={{key}}", showRule: ".meaning@text", sortNumber: 2)
        let dict2 = DictRule(id: 2, name: "词典二", urlRule: "https://dict.example/2?q={{key}}", showRule: "", sortNumber: 1)
        try await store.saveDictRule(dict1)
        try await store.saveDictRule(dict2)
        #expect(try await store.dictRules().map(\.id) == [2, 1])
        try await store.deleteDictRule(id: 2)
        #expect(try await store.dictRules().map(\.name) == ["词典一"])

        // TxtTocRule
        let txt1 = TxtTocRule(id: 1, name: "第X章", rule: "^第.+章.*$", example: "第一章 开端", enable: true, serialNumber: 2, replacement: "result.trim()")
        let txt2 = TxtTocRule(id: 2, name: "Chapter", rule: "^Chapter \\d+.*$", enable: false, serialNumber: 1)
        try await store.saveTxtTocRule(txt1)
        try await store.saveTxtTocRule(txt2)
        let txtRules = try await store.txtTocRules()
        #expect(txtRules.map(\.id) == [2, 1])
        #expect(txtRules.last?.replacement == "result.trim()")
        try await store.deleteTxtTocRule(id: 1)
        #expect(try await store.txtTocRules().map(\.id) == [2])
    }
}
