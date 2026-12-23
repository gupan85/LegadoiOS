import Foundation
import Testing
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

@Suite("规则订阅：抓取、书源/订阅源/替换规则比对与 JS 预处理")
struct RuleSubEngineTests {

    private func mockContext(_ routes: [(String, String)]) async -> (RuleEngineContext, MockHTTPClient) {
        let client = MockHTTPClient()
        for (prefix, body) in routes {
            await client.add(urlPrefix: prefix, headers: ["Content-Type": "application/json; charset=utf-8"], body: body)
        }
        return (RuleEngineContext(http: client), client)
    }

    @Test("书源订阅：新增/更新/未变按 bookSourceUrl 比对；编码往返")
    func bookSourcePlan() async throws {
        let existingUpdated = BookSource(bookSourceUrl: "https://a.test", bookSourceName: "源 A", customOrder: 1)
        let existingSame = BookSource(bookSourceUrl: "https://same.test", bookSourceName: "源 Same", customOrder: 2)
        var changed = existingUpdated
        changed.bookSourceName = "源 A（新）"
        changed.enabledExplore = false
        let added = BookSource(bookSourceUrl: "https://new.test", bookSourceName: "新源")
        let payload = try JSONEncoder().encode([changed, existingSame, added])
        let body = String(decoding: payload, as: UTF8.self)
        let (context, client) = await mockContext([("https://sub.fixture.test/books.json", body)])
        let sub = RuleSub(id: 1, name: "书源订阅", url: "https://sub.fixture.test/books.json", type: 0)
        let plan = try await RuleSubEngine(context: context).buildPlan(
            sub: sub, existingBookSources: [existingUpdated, existingSame], existingRssSources: [], existingReplaceRules: []
        )
        #expect(plan.type == 0)
        #expect(plan.typeLabel == "书源")
        #expect(plan.items.count == 3)
        #expect(plan.addedCount == 1)
        #expect(plan.updatedCount == 1)
        #expect(plan.unchangedCount == 1)
        #expect(plan.hasChanges)
        #expect(plan.changeCount == 2)
        #expect(plan.message.contains("发现 2 项更新"))
        #expect(plan.changeSummary == "新增 1 · 更新 1 · 未变 1")
        #expect(Set(plan.bookSources.map(\.bookSourceUrl)) == ["https://a.test", "https://new.test"])
        #expect(plan.items.first(where: { $0.id == "https://a.test" })?.status == .updated)
        #expect(plan.items.first(where: { $0.id == "https://same.test" })?.status == .unchanged)
        #expect(plan.items.first(where: { $0.id == "https://new.test" })?.status == .added)
        #expect(plan.rssSources.isEmpty && plan.replaceRules.isEmpty)
        #expect(plan.fetchedBytes == payload.count)
        let requests = await client.recordedRequests()
        #expect(requests.count == 1)
        #expect(requests.first?.url?.absoluteString == "https://sub.fixture.test/books.json")
    }

    @Test("订阅源订阅：按 sourceUrl 比对；无变更时 hasChanges=false；支持单对象 JSON")
    func rssSourcePlan() async throws {
        let same = RssSource(sourceUrl: "https://rss.same.test/feed", sourceName: "同源")
        let old = RssSource(sourceUrl: "https://rss.old.test/feed", sourceName: "旧名")
        var updated = old
        updated.sourceName = "新名"
        updated.ruleTitle = "tag.title@text"
        let added = RssSource(sourceUrl: "https://rss.new.test/feed", sourceName: "新增源")
        let payload = try JSONEncoder().encode([same, updated, added])
        let (context, _) = await mockContext([("https://sub.fixture.test/rss.json", String(decoding: payload, as: UTF8.self))])
        let sub = RuleSub(id: 2, name: "订阅源订阅", url: "https://sub.fixture.test/rss.json", type: 1)
        let engine = RuleSubEngine(context: context)
        let plan = try await engine.buildPlan(
            sub: sub, existingBookSources: [], existingRssSources: [same, old], existingReplaceRules: []
        )
        #expect(plan.typeLabel == "订阅源")
        #expect(plan.addedCount == 1 && plan.updatedCount == 1 && plan.unchangedCount == 1)
        #expect(Set(plan.rssSources.map(\.sourceUrl)) == ["https://rss.old.test/feed", "https://rss.new.test/feed"])
        #expect(plan.rssSources.first(where: { $0.sourceUrl == old.sourceUrl })?.sourceName == "新名")

        // 无变更
        let unchangedPayload = try JSONEncoder().encode([same])
        let (ctx2, _) = await mockContext([("https://sub.fixture.test/only.json", String(decoding: unchangedPayload, as: UTF8.self))])
        let plan2 = try await RuleSubEngine(context: ctx2).buildPlan(
            sub: RuleSub(id: 3, name: "无变更", url: "https://sub.fixture.test/only.json", type: 1),
            existingBookSources: [], existingRssSources: [same], existingReplaceRules: []
        )
        #expect(!plan2.hasChanges)
        #expect(plan2.message.contains("已是最新"))

        // 单个对象 JSON 也接受
        let single = try JSONEncoder().encode(added)
        let (ctx3, _) = await mockContext([("https://sub.fixture.test/single.json", String(decoding: single, as: UTF8.self))])
        let plan3 = try await RuleSubEngine(context: ctx3).buildPlan(
            sub: RuleSub(id: 4, name: "单对象", url: "https://sub.fixture.test/single.json", type: 1),
            existingBookSources: [], existingRssSources: [], existingReplaceRules: []
        )
        #expect(plan3.addedCount == 1)
        #expect(plan3.rssSources.first?.sourceName == "新增源")
    }

    @Test("替换规则订阅：按 id 优先、名称+匹配内容兜底；新增规则 id 保持 0 由写入方分配")
    func replaceRulePlan() async throws {
        let same = ReplaceRule(id: 5, name: "规则甲", pattern: "广告", replacement: "", order: 1)
        let old = ReplaceRule(id: 6, name: "规则乙", pattern: "\\d+", replacement: "[数字]", order: 2)
        var updated = old
        updated.replacement = "N"
        let incomingSame = ReplaceRule(id: 0, name: "规则甲", pattern: "广告", replacement: "", order: 1)
        let incomingUpdated = ReplaceRule(id: 6, name: "规则乙", pattern: "\\d+", replacement: "N", order: 2)
        let incomingNew = ReplaceRule(id: 0, name: "规则丙", pattern: "水印", replacement: "", order: 3)
        let payload = try JSONEncoder().encode([incomingSame, incomingUpdated, incomingNew])
        let (context, _) = await mockContext([("https://sub.fixture.test/replace.json", String(decoding: payload, as: UTF8.self))])
        let plan = try await RuleSubEngine(context: context).buildPlan(
            sub: RuleSub(id: 7, name: "替换订阅", url: "https://sub.fixture.test/replace.json", type: 2),
            existingBookSources: [], existingRssSources: [], existingReplaceRules: [same, old]
        )
        #expect(plan.typeLabel == "替换规则")
        #expect(plan.addedCount == 1)
        #expect(plan.updatedCount == 1)
        #expect(plan.unchangedCount == 1)
        #expect(plan.replaceRules.map(\.name) == ["规则乙", "规则丙"])
        #expect(plan.replaceRules.first { $0.name == "规则乙" }?.id == 6)
        #expect(plan.replaceRules.first { $0.name == "规则丙" }?.id == 0)
        #expect(plan.replaceRules.first { $0.name == "规则丙" }?.replacement == "")
        #expect(plan.items.contains { $0.id == "id:5" && $0.status == .unchanged })
        #expect(plan.items.contains { $0.id == "id:6" && $0.status == .updated })
    }

    @Test("js 字段：返回 JSON 时直接作为响应（不发起请求）；返回 URL 时改写请求地址")
    func jsPreprocessing() async throws {
        let rssJSON = "[{\"sourceUrl\":\"https://js.test/feed\",\"sourceName\":\"JS 注入源\"}]"
        let (context, client) = await mockContext([])
        var sub = RuleSub(id: 8, name: "JS 内容", url: "https://placeholder.test/whatever", type: 1)
        sub.js = "JSON.stringify([{sourceUrl:'https://js.test/feed',sourceName:'JS 注入源'}])"
        let plan = try await RuleSubEngine(context: context).buildPlan(
            sub: sub, existingBookSources: [], existingRssSources: [], existingReplaceRules: []
        )
        #expect(plan.addedCount == 1)
        #expect(plan.rssSources.first?.sourceName == "JS 注入源")
        let noRequests = await client.recordedRequests()
        #expect(noRequests.isEmpty, "js 直接返回 JSON 时不应发起网络请求")

        let (ctx2, client2) = await mockContext([("https://rewritten.test/sub.json", rssJSON)])
        var sub2 = RuleSub(id: 9, name: "JS 改写 URL", url: "https://placeholder.test/whatever", type: 1)
        sub2.js = "'https://rewritten.test/sub.json'"
        let plan2 = try await RuleSubEngine(context: ctx2).buildPlan(
            sub: sub2, existingBookSources: [], existingRssSources: [], existingReplaceRules: []
        )
        #expect(plan2.rssSources.first?.sourceName == "JS 注入源")
        let requests2 = await client2.recordedRequests()
        #expect(requests2.first?.url?.absoluteString == "https://rewritten.test/sub.json")
    }

    @Test("异常：HTTP 非 2xx、非法 JSON、空 URL、未知类型、空内容")
    func errors() async throws {
        let (context, _) = await mockContext([
            ("https://sub.fixture.test/bad.json", "not-json-at-all"),
            ("https://sub.fixture.test/empty.json", "")
        ])
        let engine = RuleSubEngine(context: context)
        var sub = RuleSub(id: 10, name: "错误", url: "https://sub.fixture.test/bad.json", type: 1)
        await #expect(throws: LegadoError.self) {
            _ = try await engine.buildPlan(sub: sub, existingBookSources: [], existingRssSources: [], existingReplaceRules: [])
        }
        sub.url = "https://sub.fixture.test/missing.json"
        await #expect(throws: LegadoError.self) {
            _ = try await engine.buildPlan(sub: sub, existingBookSources: [], existingRssSources: [], existingReplaceRules: [])
        }
        sub.url = "https://sub.fixture.test/empty.json"
        await #expect(throws: LegadoError.self) {
            _ = try await engine.buildPlan(sub: sub, existingBookSources: [], existingRssSources: [], existingReplaceRules: [])
        }
        sub = RuleSub(id: 11, name: "空 URL", url: "  ", type: 1)
        await #expect(throws: LegadoError.self) {
            _ = try await engine.buildPlan(sub: sub, existingBookSources: [], existingRssSources: [], existingReplaceRules: [])
        }
        sub = RuleSub(id: 12, name: "未知类型", url: "https://sub.fixture.test/bad.json", type: 9)
        await #expect(throws: LegadoError.self) {
            _ = try await engine.buildPlan(sub: sub, existingBookSources: [], existingRssSources: [], existingReplaceRules: [])
        }
    }
}
