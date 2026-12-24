import Foundation
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine
import LegadoStorage

// MARK: - 纯值类型（排序 / 刷新 / 导入结果）

/// 文章列表排序方式（订阅页排序菜单）。
enum RssArticleSort: String, CaseIterable, Identifiable, Sendable {
    case newest, oldest, title

    var id: String { rawValue }

    var label: String {
        switch self {
        case .newest: "最新优先"
        case .oldest: "最早优先"
        case .title: "标题排序"
        }
    }

    var systemImage: String {
        switch self {
        case .newest: "arrow.down.to.line"
        case .oldest: "arrow.up.to.line"
        case .title: "textformat.abc"
        }
    }
}

/// 单个订阅源刷新结果。
struct RssRefreshSourceResult: Sendable, Identifiable {
    var id: String { sourceUrl }
    var sourceUrl: String
    var sourceName: String
    var fetched: Int
    var added: Int
    var pages: Int
    var prunedArticles: Int
    var prunedBytes: Int
    var error: String?
}

/// 一次「刷新全部/所选订阅源」的汇总。
struct RssRefreshSummary: Sendable {
    var results: [RssRefreshSourceResult] = []
    var prunedReadRecords: Int = 0

    var successCount: Int { results.filter { $0.error == nil }.count }
    var failureCount: Int { results.filter { $0.error != nil }.count }
    var addedCount: Int { results.reduce(0) { $0 + $1.added } }
    var fetchedCount: Int { results.reduce(0) { $0 + $1.fetched } }
    var prunedArticles: Int { results.reduce(0) { $0 + $1.prunedArticles } }
    var prunedBytes: Int { results.reduce(0) { $0 + $1.prunedBytes } }

    var summaryText: String {
        if results.isEmpty { return "没有启用的订阅源" }
        var text = "刷新 \(results.count) 个源：成功 \(successCount)"
        if failureCount > 0 { text += "，失败 \(failureCount)" }
        text += "；抓取 \(fetchedCount) 篇，新增 \(addedCount) 篇"
        if prunedArticles > 0 || prunedReadRecords > 0 {
            text += "；清理 \(prunedArticles) 篇缓存 / \(prunedReadRecords) 条记录"
        }
        if let firstError = results.first(where: { $0.error != nil }) {
            text += "\n失败：\(firstError.sourceName)：\(firstError.error ?? "")"
        }
        return text
    }
}

/// 订阅源 JSON 导入结果。
struct RssImportResult: Sendable, Equatable {
    var added: Int
    var updated: Int
    var invalid: Int

    var summary: String {
        "导入完成：新增 \(added) 个，更新 \(updated) 个" + (invalid > 0 ? "，忽略无效 \(invalid) 个" : "")
    }
}

// MARK: - RSS 数据与缓存

@MainActor
extension AppEnvironment {
    var rssCachePolicy: RssCachePolicy {
        RssCachePolicy.from(settings: settings)
    }

    static func nowMillis() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    /// 刷新 RSS 相关内存快照（源、文章缓存、收藏、阅读记录）。
    func refreshRss() async {
        guard let store else { return }
        rssSources = (try? await store.rssSources()) ?? []
        rssArticles = (try? await store.rssArticles()) ?? []
        rssStars = (try? await store.rssStars()) ?? []
        rssReadRecords = (try? await store.rssReadRecords()) ?? []
    }

    func rssSource(for url: String) -> RssSource? {
        rssSources.first { $0.sourceUrl == url }
    }

    var enabledRssSources: [RssSource] {
        rssSources.filter(\.enabled)
    }

    // MARK: 源 CRUD

    @discardableResult
    func saveRssSource(_ source: RssSource) async throws -> RssSource {
        let store = try requireStore()
        var target = source
        if target.customOrder == 0, !rssSources.contains(where: { $0.sourceUrl == target.sourceUrl }) {
            target.customOrder = (rssSources.map(\.customOrder).max() ?? 0) + 1
        }
        try await store.saveRssSource(target)
        ruleContext.invalidateRuntime(for: target)
        await refreshRss()
        return target
    }

    func deleteRssSources(_ urls: [String]) async throws {
        guard !urls.isEmpty else { return }
        let store = try requireStore()
        try await store.deleteRssSources(urls)
        for url in urls {
            ruleContext.invalidateRuntime(for: RssSource(sourceUrl: url, sourceName: ""))
        }
        await refreshRss()
    }

    func setRssSourcesEnabled(_ urls: Set<String>, enabled: Bool) async throws {
        guard !urls.isEmpty else { return }
        let store = try requireStore()
        var changed: [RssSource] = []
        for var source in rssSources where urls.contains(source.sourceUrl) {
            source.enabled = enabled
            changed.append(source)
        }
        guard !changed.isEmpty else { return }
        try await store.saveRssSources(changed)
        await refreshRss()
    }

    /// 解析订阅源 JSON（数组或单对象）；空字段条目计为无效并忽略。
    static func parseRssSources(data: Data) throws -> (sources: [RssSource], invalid: Int) {
        let decoder = JSONDecoder()
        var decoded: [RssSource]
        if let list = try? decoder.decode([RssSource].self, from: data) {
            decoded = list
        } else if let single = try? decoder.decode(RssSource.self, from: data) {
            decoded = [single]
        } else {
            throw LegadoError.parse("订阅源 JSON 解析失败：需要对象数组或单个订阅源对象")
        }
        var valid: [RssSource] = []
        var invalid = 0
        for var source in decoded {
            source.sourceUrl = source.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            source.sourceName = source.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
            if source.sourceUrl.isEmpty || source.sourceName.isEmpty {
                invalid += 1
            } else {
                valid.append(source)
            }
        }
        return (valid, invalid)
    }

    @discardableResult
    func importRssSources(from data: Data) async throws -> RssImportResult {
        let store = try requireStore()
        let parsed = try Self.parseRssSources(data: data)
        let existing = Dictionary(uniqueKeysWithValues: rssSources.map { ($0.sourceUrl, $0) })
        var added = 0
        var updated = 0
        for var source in parsed.sources {
            if let old = existing[source.sourceUrl] {
                updated += 1
                if source.customOrder == 0 { source.customOrder = old.customOrder }
                if source.lastUpdateTime == 0 { source.lastUpdateTime = old.lastUpdateTime }
            } else {
                added += 1
                if source.customOrder == 0 { source.customOrder = (rssSources.map(\.customOrder).max() ?? 0) + 1 }
            }
            try await store.saveRssSource(source)
            ruleContext.invalidateRuntime(for: source)
        }
        await refreshRss()
        return RssImportResult(added: added, updated: updated, invalid: parsed.invalid)
    }

    @discardableResult
    func importBundledRssSources() async throws -> RssImportResult {
        guard let url = Bundle.main.url(forResource: "rssSources", withExtension: "json") else {
            throw LegadoError.parse("缺少内置默认订阅源数据")
        }
        return try await importRssSources(from: Data(contentsOf: url))
    }

    func exportRssSourcesText(_ sources: [RssSource]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(sources)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: 刷新 / 搜索 / 正文

    /// 刷新单个订阅源：抓取（可多页）→ 合并写入缓存（保留已读/正文/分组）→ 按策略裁剪（收藏优先保留）。
    @discardableResult
    func refreshRssSource(_ source: RssSource, sort: RssSort? = nil, maxPages: Int = 1) async throws -> RssRefreshSourceResult {
        let store = try requireStore()
        guard source.enabled else { throw LegadoError.rule("订阅源「\(source.sourceName)」已停用") }
        let now = Self.nowMillis()
        let existingIDs = Set(rssArticles.filter { $0.origin == source.sourceUrl }.map(\.id))
        let fetched = try await rssWebBook.fetchArticles(source: source, sort: sort, maxPages: maxPages, nowMillis: now)
        let addedIDs = Set(fetched.articles.map(\.id)).subtracting(existingIDs)
        try await store.saveRssArticles(fetched.articles, mergeExisting: true)
        var updatedSource = source
        updatedSource.lastUpdateTime = now
        try await store.saveRssSource(updatedSource)
        let plan = try await store.pruneRssCache(policy: RssCachePolicy.from(settings: settings), nowMillis: now)
        await refreshRss()
        return RssRefreshSourceResult(
            sourceUrl: source.sourceUrl, sourceName: source.sourceName,
            fetched: fetched.articles.count, added: addedIDs.count, pages: fetched.pagesFetched,
            prunedArticles: plan.articleIDsToRemove.count, prunedBytes: plan.removedBytes, error: nil
        )
    }

    /// 刷新全部启用源（或指定源）：逐源容错，单源失败不影响其他源。
    @discardableResult
    func refreshRssAll(origin: String? = nil, maxPages: Int = 1) async -> RssRefreshSummary {
        guard store != nil else { return RssRefreshSummary() }
        let targets = rssSources.filter { $0.enabled && (origin == nil || $0.sourceUrl == origin) }
        var summary = RssRefreshSummary()
        for source in targets {
            do {
                let result = try await refreshRssSource(source, maxPages: maxPages)
                summary.results.append(result)
            } catch is CancellationError {
                break
            } catch {
                summary.results.append(RssRefreshSourceResult(
                    sourceUrl: source.sourceUrl, sourceName: source.sourceName,
                    fetched: 0, added: 0, pages: 0, prunedArticles: 0, prunedBytes: 0,
                    error: (error as? LegadoError)?.userMessage ?? error.localizedDescription
                ))
            }
        }
        if !targets.isEmpty {
            let plan = (try? await store?.pruneRssCache(policy: rssCachePolicy, nowMillis: Self.nowMillis())) ?? nil
            summary.prunedReadRecords = plan?.readRecordIDsToRemove.count ?? 0
            await refreshRss()
        }
        return summary
    }

    /// 在线搜索（`searchUrl` 模板，`{{key}}` 替换）并把结果写入文章缓存（分类名「搜索」）。
    @discardableResult
    func searchRss(source: RssSource, key: String) async throws -> [RssArticle] {
        let store = try requireStore()
        let now = Self.nowMillis()
        let results = try await rssWebBook.search(source: source, key: key)
        guard !results.isEmpty else {
            await refreshRss()
            return []
        }
        try await store.saveRssArticles(results, mergeExisting: true)
        _ = try? await store.pruneRssCache(policy: rssCachePolicy, nowMillis: now)
        await refreshRss()
        return results
    }

    /// 抓取并缓存文章正文（已有正文直接返回）。
    @discardableResult
    func loadRssArticleContent(_ article: RssArticle) async throws -> RssArticle {
        if let cached = article.content?.trimmingCharacters(in: .whitespacesAndNewlines), !cached.isEmpty {
            return article
        }
        guard let source = rssSource(for: article.origin) else {
            throw LegadoError.rule("未找到订阅源，无法抓取正文；可在网页中打开原文链接")
        }
        let store = try requireStore()
        let html = try await rssWebBook.content(source: source, article: article)
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LegadoError.parse("文章正文为空") }
        if let updated = try await store.updateRssArticleContent(id: article.id, content: trimmed) {
            await refreshRss()
            return updated
        }
        var saved = article
        saved.content = trimmed
        saved.savedAt = saved.savedAt > 0 ? saved.savedAt : Self.nowMillis()
        try await store.saveRssArticle(saved, mergeExisting: true)
        await refreshRss()
        return saved
    }

    // MARK: 已读 / 收藏 / 记录

    /// 标记已读/未读：已读时写入（或更新）阅读记录，未读时删除对应记录。
    @discardableResult
    func markRssRead(_ article: RssArticle, read: Bool = true) async throws -> RssArticle {
        let store = try requireStore()
        let recordEnabled = rssSource(for: article.origin)?.enableReadRecord ?? true
        let updated = try await store.markRssRead(article, read: read, nowMillis: Self.nowMillis(), record: recordEnabled)
        await refreshRss()
        return updated
    }

    @discardableResult
    func markAllRssRead(origin: String? = nil) async throws -> Int {
        let store = try requireStore()
        let now = Self.nowMillis()
        let targets = rssArticles.filter { !$0.read && (origin == nil || $0.origin == origin) }
        guard !targets.isEmpty else { return 0 }
        let recordEnabled = origin.flatMap { rssSource(for: $0)?.enableReadRecord } ?? true
        for article in targets {
            let record = rssSource(for: article.origin)?.enableReadRecord ?? recordEnabled
            _ = try await store.markRssRead(article, read: true, nowMillis: now, record: record)
        }
        await refreshRss()
        return targets.count
    }

    func isRssStarred(_ article: RssArticle) -> Bool {
        rssStars.contains { $0.starKey == article.starKey }
    }

    /// 收藏/取消收藏；返回最新收藏状态。收藏文章在缓存裁剪时永不删除。
    @discardableResult
    func toggleRssStar(_ article: RssArticle) async throws -> Bool {
        let store = try requireStore()
        if isRssStarred(article) {
            try await store.deleteRssStar(origin: article.origin, link: article.link)
            await refreshRss()
            return false
        }
        try await store.saveRssStar(article.toStar(starTime: Self.nowMillis()))
        await refreshRss()
        return true
    }

    func removeRssStar(_ star: RssStar) async throws {
        let store = try requireStore()
        try await store.deleteRssStar(origin: star.origin, link: star.link)
        await refreshRss()
    }

    func deleteRssArticle(_ article: RssArticle) async throws {
        let store = try requireStore()
        try await store.deleteRssArticle(id: article.id)
        await refreshRss()
    }

    func deleteRssReadRecord(_ record: RssReadRecord) async throws {
        let store = try requireStore()
        try await store.execute("DELETE FROM rssReadRecords WHERE id = ?;", [.text(record.id)])
        await refreshRss()
    }

    @discardableResult
    func clearRssReadRecords() async throws -> Int {
        let store = try requireStore()
        let count = try await store.clearRssReadRecords()
        await refreshRss()
        return count
    }

    // MARK: 列表过滤 / 排序

    /// 本地过滤 + 排序：关键词匹配标题/摘要/链接/来源名（忽略大小写）。
    nonisolated static func filterArticles(
        _ articles: [RssArticle], query: String, sourceNames: [String: String] = [:], sort: RssArticleSort = .newest
    ) -> [RssArticle] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [RssArticle]
        if keyword.isEmpty {
            filtered = articles
        } else {
            filtered = articles.filter { article in
                article.title.lowercased().contains(keyword)
                    || (article.description ?? "").lowercased().contains(keyword)
                    || article.link.lowercased().contains(keyword)
                    || article.group.lowercased().contains(keyword)
                    || (sourceNames[article.origin] ?? article.origin).lowercased().contains(keyword)
            }
        }
        switch sort {
        case .newest:
            return filtered.sorted { a, b in
                if a.order != b.order { return a.order > b.order }
                if a.savedAt != b.savedAt { return a.savedAt > b.savedAt }
                return a.title.localizedCompare(b.title) == .orderedAscending
            }
        case .oldest:
            return filtered.sorted { a, b in
                if a.order != b.order { return a.order < b.order }
                if a.savedAt != b.savedAt { return a.savedAt < b.savedAt }
                return a.title.localizedCompare(b.title) == .orderedAscending
            }
        case .title:
            return filtered.sorted { a, b in
                let order = a.title.localizedCompare(b.title)
                if order != .orderedSame { return order == .orderedAscending }
                return a.order > b.order
            }
        }
    }

    // MARK: 缓存治理

    func rssCacheStats() async -> RssCacheStats {
        guard let store else { return RssCacheStats() }
        return (try? await store.rssCacheStats()) ?? RssCacheStats()
    }

    /// 立即按策略裁剪（默认读取设置）；收藏文章永不裁剪。
    @discardableResult
    func pruneRssCacheNow(policy: RssCachePolicy? = nil) async throws -> RssCachePrunePlan {
        let store = try requireStore()
        let plan = try await store.pruneRssCache(policy: policy ?? rssCachePolicy, nowMillis: Self.nowMillis())
        await refreshRss()
        return plan
    }

    /// 手动清空文章缓存（全部或指定源）；收藏与阅读记录保留。
    @discardableResult
    func clearRssArticlesCache(origin: String? = nil) async throws -> Int {
        let store = try requireStore()
        let count = try await store.clearRssArticles(origin: origin)
        await refreshRss()
        return count
    }

    // MARK: UI 自动化夹具

    /// `--uitest-rss-fixture`：仅 Debug 构建且 UI 自动化启动时注入本地夹具传输层（不联网）。
    static func uiTestHTTPClient() -> HTTPClient? {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--uitest-rss-fixture") else { return nil }
        return RSSUITestFixture.transport()
        #else
        return nil
        #endif
    }

    /// UI 自动化下写入演示数据（测试订阅源 / 字典规则 / TXT 目录规则 / 规则订阅 / 高亮规则 / 替换净化规则），仅当库为空时执行。
    func seedUITestRSSFixtureIfNeeded() async {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--uitest-rss-fixture"), let store else { return }
        guard (try? await store.rssSources())?.isEmpty ?? false else { return }
        let fixture = RSSUITestFixture.seed()
        for source in fixture.sources { try? await store.saveRssSource(source) }
        for rule in fixture.dictRules { try? await store.saveDictRule(rule) }
        for rule in fixture.txtRules { try? await store.saveTxtTocRule(rule) }
        for sub in fixture.ruleSubs { try? await store.saveRuleSub(sub) }
        for rule in fixture.highlightRules { try? await store.saveHighlightRule(rule) }
        for rule in fixture.replaceRules { try? await store.saveReplaceRule(rule) }
        await refreshRss()
        await refreshRssRules()
        await refreshHighlightRules()
        await refreshReplaceRules()
        #endif
    }
}
