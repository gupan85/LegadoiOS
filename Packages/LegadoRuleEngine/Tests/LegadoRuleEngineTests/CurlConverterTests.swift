import Testing
import Foundation
@testable import LegadoRuleEngine

@Suite("cURL ⇄ URL 规则 转换")
struct CurlConverterTests {
    private func parse(_ result: String) throws -> (url: String, options: [String: Any]) {
        let parts = result.components(separatedBy: ",{")
        guard parts.count == 2, let data = "{\(parts[1])".data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (result, [:])
        }
        return (parts[0], obj)
    }

    @Test("识别 cURL 命令")
    func looksLike() {
        #expect(CurlConverter.looksLikeCurl("curl 'https://a.test'"))
        #expect(CurlConverter.looksLikeCurl("  CURL.exe -X POST https://a.test"))
        #expect(!CurlConverter.looksLikeCurl("https://a.test"))
    }

    @Test("GET：默认不跟随重定向，--location 时不输出 followRedirects")
    func simpleGet() throws {
        #expect(try CurlConverter.curlToAnalyzeUrl("curl 'https://a.test/search?q=1'") == "https://a.test/search?q=1,{\"followRedirects\":false}")
        #expect(try CurlConverter.curlToAnalyzeUrl("curl -L https://a.test/search") == "https://a.test/search")
        #expect(try CurlConverter.curlToAnalyzeUrl("curl -sS -L --compressed 'https://a.test/search'") == "https://a.test/search")
    }

    @Test("POST：-X 与 -d 合并 body、保留请求头、默认表单 Content-Type")
    func postForm() throws {
        let curl = """
        curl 'https://a.test/api' \\
          -H 'Content-Type: application/x-www-form-urlencoded' \\
          -H 'X-Token: abc' \\
          --data-raw 'a=1&b=2'
        """
        let (url, options) = try parse(try CurlConverter.curlToAnalyzeUrl(curl))
        #expect(url == "https://a.test/api")
        #expect(options["method"] as? String == "POST")
        #expect(options["body"] as? String == "a=1&b=2")
        #expect(options["followRedirects"] as? Bool == false)
        let headers = options["headers"] as? [String: String] ?? [:]
        #expect(headers["Content-Type"] == "application/x-www-form-urlencoded")
        #expect(headers["X-Token"] == "abc")
    }

    @Test("-d 自动推断 POST 并补 Content-Type；多段 -d 用 & 连接")
    func dataParts() throws {
        let (url, options) = try parse(try CurlConverter.curlToAnalyzeUrl("curl https://a.test/api -d 'a=1' -d 'b=2' -L"))
        #expect(url == "https://a.test/api")
        #expect(options["method"] as? String == "POST")
        #expect(options["body"] as? String == "a=1&b=2")
        #expect(options["followRedirects"] == nil)
        #expect((options["headers"] as? [String: String])?["Content-Type"] == "application/x-www-form-urlencoded")
    }

    @Test("--json 自动补 JSON 头；--data-binary 保留 JSON 原文")
    func jsonBody() throws {
        let (url, options) = try parse(try CurlConverter.curlToAnalyzeUrl(#"curl -X POST https://a.test/api --json '{"k":"v"}'"#))
        #expect(url == "https://a.test/api")
        #expect(options["method"] as? String == "POST")
        #expect(options["body"] as? String == #"{"k":"v"}"#)
        let headers = options["headers"] as? [String: String] ?? [:]
        #expect(headers["Content-Type"] == "application/json")
        #expect(headers["Accept"] == "application/json")

        let binary = try CurlConverter.curlToAnalyzeUrl(#"curl https://a.test/api -H 'Content-Type: application/json' --data-binary '{"x":1}'"#)
        #expect(binary.contains(#""body":"{\"x\":1}""#))
        #expect(binary.contains(#""Content-Type":"application/json""#))
    }

    @Test("-A/-e/-b 与 HEAD、--url、引号转义")
    func miscOptions() throws {
        let curl = #"curl -I -A 'UA/1.0' -e 'https://ref.test' -b 'sid=1; a=2' --url "https://a.test/p""#
        let (url, options) = try parse(try CurlConverter.curlToAnalyzeUrl(curl))
        #expect(url == "https://a.test/p")
        #expect(options["method"] as? String == "HEAD")
        let headers = options["headers"] as? [String: String] ?? [:]
        #expect(headers["User-Agent"] == "UA/1.0")
        #expect(headers["Referer"] == "https://ref.test")
        #expect(headers["Cookie"] == "sid=1; a=2")

        // 单引号内的转义写法 '\''
        let tokens = CurlConverter.tokenize(#"curl -d 'it'\''s ok' https://a.test"#)
        #expect(tokens == ["curl", "-d", "it's ok", "https://a.test"])
        // $'...' ANSI-C 转义与双引号转义
        let tokens2 = CurlConverter.tokenize(#"curl -d $'a\nb' -H "X: \"q\"" https://a.test"#)
        #expect(tokens2 == ["curl", "-d", "a\nb", "-H", "X: \"q\"", "https://a.test"])
        // 反斜杠续行与 Windows ^ 续行
        let tokens3 = CurlConverter.tokenize("curl \\\n  -L ^\n  https://a.test")
        #expect(tokens3 == ["curl", "-L", "https://a.test"])
    }

    @Test("错误：空输入、非 curl、缺 URL、不支持的选项、非法协议")
    func errors() {
        #expect(throws: CurlConversionError.emptyInput) { try CurlConverter.curlToAnalyzeUrl("   ") }
        #expect(throws: CurlConversionError.self) { try CurlConverter.curlToAnalyzeUrl("wget https://a.test") }
        #expect(throws: CurlConversionError.missingURL) { try CurlConverter.curlToAnalyzeUrl("curl -L -s") }
        #expect(throws: CurlConversionError.self) { try CurlConverter.curlToAnalyzeUrl("curl -X DELETE https://a.test") }
        #expect(throws: CurlConversionError.self) { try CurlConverter.curlToAnalyzeUrl("curl https://a.test --foo") }
        #expect(throws: CurlConversionError.self) { try CurlConverter.curlToAnalyzeUrl("curl ftp://a.test") }
        #expect(throws: CurlConversionError.self) { try CurlConverter.curlToAnalyzeUrl("curl https://a.test -b cookies.txt") }
        #expect(throws: CurlConversionError.self) { try CurlConverter.curlToAnalyzeUrl("curl https://a.test -H 'BadHeader'") }
    }

    @Test("URL 规则 → cURL 并可与 curlToAnalyzeUrl 往返")
    func reverse() throws {
        let curl = try CurlConverter.analyzeUrlToCurl(#"https://a.test/api,{"method":"POST","headers":{"X-Token":"abc","Content-Type":"application/json"},"body":"{\"k\":1}","followRedirects":false}"#)
        #expect(curl.hasPrefix("curl -g 'https://a.test/api'"))
        #expect(curl.contains("-H 'X-Token: abc'"))
        #expect(curl.contains("--data-raw '{\"k\":1}'"))
        #expect(!curl.contains("-L"))

        let (url, options) = try parse(try CurlConverter.curlToAnalyzeUrl(curl))
        #expect(url == "https://a.test/api")
        #expect(options["method"] as? String == "POST")
        #expect(options["body"] as? String == #"{"k":1}"#)
        #expect(options["followRedirects"] as? Bool == false)
        let headers = options["headers"] as? [String: String] ?? [:]
        #expect(headers["X-Token"] == "abc")
        #expect(headers["Content-Type"] == "application/json")

        #expect(try CurlConverter.analyzeUrlToCurl("https://a.test/list") == "curl -g -L 'https://a.test/list'")
        #expect(throws: CurlConversionError.self) { try CurlConverter.analyzeUrlToCurl(#"https://a.test,{"method":"PUT"}"#) }
        #expect(throws: CurlConversionError.self) { try CurlConverter.analyzeUrlToCurl("") }
    }
}
