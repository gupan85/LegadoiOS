import Testing
import Foundation
@testable import LegadoRuleEngine
import LegadoCore

@Suite("AnalyzeUrl URL 规则")
struct AnalyzeUrlTests {
    private let jsEval: (String) -> String = { expr in
        switch expr {
        case "key": return "斗破苍穹"
        case "page": return "2"
        case "'https://x.test/' + (1+1)": return "https://x.test/2"
        case "'https://x.test/rewritten'": return "https://x.test/rewritten"
        default: return expr
        }
    }

    @Test("模板 {{key}}/{{page}} 与 URL 编码")
    func templateAndEncode() throws {
        let result = try AnalyzeUrl.build(raw: "https://x.test/s?q={{key}}&page={{page}}", baseUrl: "https://x.test", page: 2, jsEval: jsEval)
        #expect(result.url.absoluteString == "https://x.test/s?q=%E6%96%97%E7%A0%B4%E8%8B%8D%E7%A9%B9&page=2")
        #expect(result.method == "GET")
    }

    @Test("页码占位符 <1,2,3> 按页取对应值，越界取最后一个")
    func pagePlaceholder() throws {
        let page2 = try AnalyzeUrl.build(raw: "https://x.test/list/<1,2,3>.html", page: 2)
        #expect(page2.url.absoluteString == "https://x.test/list/2.html")
        let page9 = try AnalyzeUrl.build(raw: "https://x.test/list/<1,2,3>.html", page: 9)
        #expect(page9.url.absoluteString == "https://x.test/list/3.html")
        let noPage = try AnalyzeUrl.build(raw: "https://x.test/list/<1,2,3>.html")
        #expect(noPage.url.absoluteString != page2.url.absoluteString)
    }

    @Test("相对地址与协议相对地址基于 baseUrl 绝对化")
    func resolve() throws {
        let relative = try AnalyzeUrl.build(raw: "/book/1", baseUrl: "https://x.test/search?q=a")
        #expect(relative.url.absoluteString == "https://x.test/book/1")
        let schemeRelative = try AnalyzeUrl.build(raw: "//cdn.test/a.jpg", baseUrl: "https://x.test/search")
        #expect(schemeRelative.url.absoluteString == "https://cdn.test/a.jpg")
    }

    @Test("选项 JSON：method/headers/body/charset/retry/timeout/followRedirects")
    func options() throws {
        let raw = "https://x.test/api,{\"method\":\"POST\",\"body\":{\"a\":\"1\",\"b\":\"中文\"},\"headers\":{\"X-Test\":\"1\"},\"charset\":\"gbk\",\"retry\":2,\"timeout\":5000,\"followRedirects\":false}"
        let result = try AnalyzeUrl.build(raw: raw, baseUrl: "https://x.test")
        #expect(result.method == "POST")
        #expect(result.url.absoluteString == "https://x.test/api")
        #expect(result.headers["X-Test"] == "1")
        #expect(result.headers["Content-Type"] == "application/x-www-form-urlencoded")
        let bodyText = String(data: result.body ?? Data(), encoding: AnalyzeUrl.charsetEncoding("gbk") ?? .utf8) ?? ""
        let bodyParts = Set(bodyText.split(separator: "&").map(String.init))
        #expect(bodyParts == ["a=1", "b=%E4%B8%AD%E6%96%87"])
        #expect(result.charset == "gbk")
        #expect(result.retry == 2)
        #expect(result.timeout == 5)
        #expect(result.followRedirects == false)
        #expect(result.webView == false)
    }

    @Test("选项 JSON：body 为字符串/JSON 对象")
    func optionBodies() throws {
        let rawBody = try AnalyzeUrl.build(raw: "https://x.test/api,{\"method\":\"POST\",\"body\":\"raw=1&x=2\"}")
        #expect(String(data: rawBody.body ?? Data(), encoding: .utf8) == "raw=1&x=2")
        #expect(rawBody.headers["Content-Type"] == nil)

        let jsonBody = try AnalyzeUrl.build(raw: "https://x.test/api,{\"method\":\"POST\",\"body\":[1,2,3]}")
        #expect(String(data: jsonBody.body ?? Data(), encoding: .utf8) == "[1,2,3]")
        #expect(jsonBody.headers["Content-Type"] == "application/json")
    }

    @Test("书源 header 合并，选项 headers 覆盖同名键")
    func sourceHeaderMerge() throws {
        let source = BookSource(bookSourceUrl: "https://x.test", header: "{\"User-Agent\":\"UA/1\",\"X-Source\":\"legado\"}")
        let plain = try AnalyzeUrl.build(raw: "https://x.test/a", source: source)
        #expect(plain.headers["User-Agent"] == "UA/1")
        #expect(plain.headers["X-Source"] == "legado")
        let override = try AnalyzeUrl.build(raw: "https://x.test/a,{\"headers\":{\"User-Agent\":\"UA/2\"}}", source: source)
        #expect(override.headers["User-Agent"] == "UA/2")
        #expect(override.headers["X-Source"] == "legado")
    }

    @Test("非 JSON 格式的 header 文本也能解析")
    func textHeaders() {
        let headers = AnalyzeUrl.parseHeaders("User-Agent: UA/1\nReferer: https://x.test\nX-A: 1:2")
        #expect(headers["User-Agent"] == "UA/1")
        #expect(headers["Referer"] == "https://x.test")
        #expect(headers["X-A"] == "1:2")
    }

    @Test("@js: 顶层改写与 @result 回填")
    func jsRewrite() throws {
        let js = try AnalyzeUrl.build(raw: "@js:'https://x.test/rewritten'", jsEval: jsEval)
        #expect(js.url.absoluteString == "https://x.test/rewritten")
        let block = try AnalyzeUrl.build(raw: "https://x.test/path/<js>'x'</js>", jsEval: { code in code == "'x'" ? "x" : code })
        #expect(block.url.absoluteString == "https://x.test/path/x")
        let wrap = try AnalyzeUrl.build(raw: "<js>'https://x.test/rewritten'</js>", jsEval: jsEval)
        #expect(wrap.url.absoluteString == "https://x.test/rewritten")
    }

    @Test("选项 js 在 URL 解析后再次改写")
    func optionJS() throws {
        let result = try AnalyzeUrl.build(raw: "https://x.test/old,{\"js\":\"'https://x.test/' + (1+1)\"}", jsEval: jsEval)
        #expect(result.url.absoluteString == "https://x.test/2")
        #expect(result.js == "'https://x.test/' + (1+1)")
    }

    @Test("URL 非法/为空抛出规则错误")
    func invalid() {
        #expect(throws: LegadoError.self) { try AnalyzeUrl.build(raw: "   ") }
    }

    @Test("字符集映射")
    func charsets() {
        #expect(AnalyzeUrl.charsetEncoding("utf-8") == .utf8)
        #expect(AnalyzeUrl.charsetEncoding("GBK") != nil)
        #expect(AnalyzeUrl.charsetEncoding("big5") != nil)
        #expect(AnalyzeUrl.charsetEncoding("unknown") == nil)
    }

    @Test("form 编码保留中文并转义保留字符")
    func formEncode() {
        #expect(AnalyzeUrl.formEncode("a b&c=d") == "a%20b%26c%3Dd")
        #expect(AnalyzeUrl.formEncode("中文") == "%E4%B8%AD%E6%96%87")
    }
}
