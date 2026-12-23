import Foundation
import LegadoCore
import LegadoNetwork

/// 一次选词查词的结果（`DictRule` 命中）：同时保留原始 HTML 与纯文本，便于原生展示与调试。
public struct DictLookupResult: Sendable, Hashable {
    public var ruleID: Int64
    public var ruleName: String
    public var key: String
    public var requestURL: String
    public var statusCode: Int
    public var html: String
    public var text: String
    public var durationMilliseconds: Int

    public init(
        ruleID: Int64 = 0, ruleName: String = "", key: String = "", requestURL: String = "",
        statusCode: Int = 0, html: String = "", text: String = "", durationMilliseconds: Int = 0
    ) {
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.key = key
        self.requestURL = requestURL
        self.statusCode = statusCode
        self.html = html
        self.text = text
        self.durationMilliseconds = durationMilliseconds
    }

    public var isEmpty: Bool {
        html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 字典规则执行器（对应 Android `DictRule` + `DictRefreshView` 查词）：
/// `urlRule` 生成请求（支持 `{{key}}`、`@js:`、`<js>` 与 `,{...}` URL 选项），
/// 响应正文再交给 `showRule`（CSS / XPath / JSONPath / `@js:` / `##正则##`）提取展示内容。
public enum DictLookupEngine {
    /// 构建查词请求（`{{key}}` 绑定为局部变量 `key`）。
    public static func buildRequest(
        rule: DictRule, key: String, context: RuleEngineContext
    ) throws -> (request: AnalyzeUrlResult, runtime: JSRuntime) {
        let keyword = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw LegadoError.rule("查词内容为空") }
        let raw = rule.urlRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw LegadoError.rule("字典规则「\(rule.name)」未配置 URL 规则") }

        let runtime = JSRuntime(http: context.http, logs: context.logs, baseUrlProvider: { raw })
        let analyze = AnalyzeRule(baseUrl: raw, jsRuntime: runtime, variables: runtime.variables)
        analyze.setLocal("key", keyword)
        analyze.webJsExecutor = context.webJsExecutor
        let jsEval: (String) -> String = { code in AnalyzeRule.stringify(analyze.evalJS(code)) }
        let built = try AnalyzeUrl.build(raw: raw, baseUrl: nil, page: nil, jsEval: jsEval)
        return (built, runtime)
    }

    /// 在已获取的响应正文上执行 `showRule`（空规则或结果为空时回退为整页正文）。
    public static func analyze(
        rule: DictRule, key: String, body: String, baseUrl: String, requestURL: String,
        statusCode: Int = 200, durationMilliseconds: Int = 0, context: RuleEngineContext, runtime: JSRuntime
    ) -> DictLookupResult {
        let keyword = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let analyze = AnalyzeRule(baseUrl: baseUrl, jsRuntime: runtime, variables: runtime.variables)
        analyze.setLocal("key", keyword)
        analyze.setContent(body, baseUrl: baseUrl)
        analyze.webJsExecutor = context.webJsExecutor
        let showRule = rule.showRule.trimmingCharacters(in: .whitespacesAndNewlines)
        var html: String
        if showRule.isEmpty {
            html = body
        } else {
            let extracted = analyze.getString(showRule, unescape: false).trimmingCharacters(in: .whitespacesAndNewlines)
            html = extracted.isEmpty ? body : extracted
        }
        let text = RssWebBook.htmlToPlainText(html)
        return DictLookupResult(
            ruleID: rule.id, ruleName: rule.name, key: keyword, requestURL: requestURL,
            statusCode: statusCode, html: html.trimmingCharacters(in: .whitespacesAndNewlines),
            text: text, durationMilliseconds: durationMilliseconds
        )
    }

    /// 抓取并解析一次查词请求；禁用规则/空关键词/非 2xx 抛出 `LegadoError`。
    public static func lookup(rule: DictRule, key: String, context: RuleEngineContext) async throws -> DictLookupResult {
        guard rule.enabled else { throw LegadoError.rule("字典规则「\(rule.name)」已停用") }
        let (built, runtime) = try buildRequest(rule: rule, key: key, context: context)
        let started = Date()
        let request = HTTPRequest(
            url: built.url, method: built.method, headers: built.headers, body: built.body,
            timeout: built.timeout, followRedirects: built.followRedirects
        )
        let response: HTTPResponse
        do {
            response = try await context.http.send(request)
        } catch is CancellationError {
            throw LegadoError.cancelled
        }
        guard (200..<400).contains(response.statusCode) else {
            throw LegadoError.network("HTTP \(response.statusCode)：\(built.url.absoluteString)")
        }
        let duration = Int(Date().timeIntervalSince(started) * 1000)
        let body = WebBook.decode(response: response, charset: built.charset)
        return analyze(
            rule: rule, key: key, body: body, baseUrl: response.finalURL.absoluteString,
            requestURL: request.url.absoluteString, statusCode: response.statusCode,
            durationMilliseconds: duration, context: context, runtime: runtime
        )
    }
}
