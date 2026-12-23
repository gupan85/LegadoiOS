import Foundation
import Testing
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

@Suite("字典规则查词：URL 规则、showRule 与夹具结果")
struct DictLookupTests {

    private func makeContext() async -> (RuleEngineContext, MockHTTPClient) {
        let client = MockHTTPClient()
        await client.add(
            urlPrefix: "https://dict.fixture.test/lookup",
            headers: ["Content-Type": "text/html; charset=utf-8"],
            body: Fixtures.text("dict/word.html")
        )
        await client.add(
            urlPrefix: "https://dict.fixture.test/post",
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: "{\"word\":\"{{key}}\"}"
        )
        await client.add(
            urlPrefix: "https://dict.fixture.test/json",
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: "{\"data\":{\"word\":\"测试\",\"meanings\":[\"考查性能\",\"测验知识\"]}}"
        )
        return (RuleEngineContext(http: client), client)
    }

    private func htmlRule() -> DictRule {
        DictRule(
            id: 11, name: "夹具词典", urlRule: "https://dict.fixture.test/lookup?wd={{key}}",
            showRule: "class.entry@text", enabled: true, sortNumber: 1
        )
    }

    @Test("查词命中夹具：{{key}} 进入 URL、showRule 提取词条文本与 HTML")
    func lookupHit() async throws {
        let (context, client) = await makeContext()
        let result = try await DictLookupEngine.lookup(rule: htmlRule(), key: " 测试 ", context: context)
        #expect(result.ruleID == 11)
        #expect(result.ruleName == "夹具词典")
        #expect(result.key == "测试")
        #expect(result.requestURL.contains("wd="))
        #expect(result.requestURL.contains("dict.fixture.test/lookup"))
        #expect(result.statusCode == 200)
        #expect(result.html.contains("测试"))
        #expect(result.html.contains("考查、测验某物的性能或效果"))
        #expect(!result.html.contains("广告：词典会员限时优惠"), "showRule 为 class.entry@text，不应包含广告节点")
        #expect(result.text.contains("cè shì"))
        #expect(result.text.contains("旧时指考查知识或技能的方法"))
        #expect(result.durationMilliseconds >= 0)
        let requests = await client.recordedRequests()
        #expect(requests.count == 1)
    }

    @Test("showRule 为 @js: 时可二次加工（result 为命中的 HTML）")
    func lookupJSShowRule() async throws {
        let (context, _) = await makeContext()
        var rule = htmlRule()
        rule.showRule = "@js:\n'<h1>' + result.match(/<h2[^>]*>([\\s\\S]*?)<\\/h2>/)[1] + '</h1>' + '<p>释义条数=' + result.match(/<li>/g).length + '</p>';"
        let result = try await DictLookupEngine.lookup(rule: rule, key: "测试", context: context)
        #expect(result.html.contains("<h1>测试</h1>"))
        #expect(result.text.contains("释义条数=2"))
        #expect(result.text.contains("测试"))
    }

    @Test("JSON 词典：JSONPath showRule 与空 showRule 回退整页")
    func lookupJSON() async throws {
        let (context, _) = await makeContext()
        var rule = DictRule(id: 12, name: "JSON 词典", urlRule: "https://dict.fixture.test/json?q={{key}}", showRule: "$.data.meanings[*]")
        let result = try await DictLookupEngine.lookup(rule: rule, key: "测试", context: context)
        #expect(result.text.contains("考查性能"))
        #expect(result.text.contains("测验知识"))
        // 空 showRule：回退整页正文
        rule.showRule = ""
        let raw = try await DictLookupEngine.lookup(rule: rule, key: "测试", context: context)
        #expect(raw.html.contains("\"meanings\""))
        #expect(raw.text.contains("测试"))
    }

    @Test("异常：停用规则、空关键词、空 URL 规则、HTTP 非 2xx 与无 showRule 命中回退")
    func lookupErrors() async throws {
        let (context, _) = await makeContext()
        var disabled = htmlRule()
        disabled.enabled = false
        await #expect(throws: LegadoError.self) {
            _ = try await DictLookupEngine.lookup(rule: disabled, key: "测试", context: context)
        }
        await #expect(throws: LegadoError.self) {
            _ = try await DictLookupEngine.lookup(rule: htmlRule(), key: "   ", context: context)
        }
        var noURL = htmlRule()
        noURL.urlRule = "  "
        await #expect(throws: LegadoError.self) {
            _ = try await DictLookupEngine.lookup(rule: noURL, key: "测试", context: context)
        }
        var notFound = htmlRule()
        notFound.urlRule = "https://dict.fixture.test/missing?wd={{key}}"
        await #expect(throws: LegadoError.self) {
            _ = try await DictLookupEngine.lookup(rule: notFound, key: "测试", context: context)
        }
        // showRule 未命中时回退整页文本（不返回空结果）
        var miss = htmlRule()
        miss.showRule = "class.not-exist@text"
        let fallback = try await DictLookupEngine.lookup(rule: miss, key: "测试", context: context)
        #expect(fallback.text.contains("测试"))
    }

    @Test("URL 选项：POST body 使用 {{key}} 并携带 header")
    func lookupPOSTOption() async throws {
        let client = MockHTTPClient()
        await client.add(
            urlPrefix: "https://dict.fixture.test/post",
            headers: ["Content-Type": "application/json"],
            body: "{\"ok\":true}"
        )
        let context = RuleEngineContext(http: client)
        let rule = DictRule(
            id: 13, name: "POST 词典",
            urlRule: "https://dict.fixture.test/post,{\"method\":\"POST\",\"body\":\"word={{key}}\",\"headers\":{\"X-Dict\":\"legado\"}}",
            showRule: ""
        )
        let result = try await DictLookupEngine.lookup(rule: rule, key: "测试", context: context)
        #expect(result.html.contains("\"ok\":true"))
        let requests = await client.recordedRequests()
        #expect(requests.first?.httpMethod == "POST")
        #expect(requests.first?.value(forHTTPHeaderField: "X-Dict") == "legado")
        let body = String(data: requests.first?.httpBody ?? Data(), encoding: .utf8) ?? ""
        #expect(body.contains("测试") || body.contains("%E6%B5%8B%E8%AF%95"))
    }
}
