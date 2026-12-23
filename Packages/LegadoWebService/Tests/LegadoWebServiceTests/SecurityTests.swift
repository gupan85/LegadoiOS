import Foundation
import Testing
@testable import LegadoWebService
import LegadoCore
import LegadoNetwork

@Suite("Web / MCP 访问防护与工具函数")
struct SecurityTests {
    @Test("Host 白名单：回环与局域网地址允许，其他拒绝")
    func hostAllowList() {
        let policy = WebSecurityPolicy(token: "t", allowedHosts: ["192.168.1.20"])
        #expect(policy.rejection(for: makeRequest("GET", "/getBookshelf", token: "t", host: "localhost:1122"), requireToken: true) == nil)
        #expect(policy.rejection(for: makeRequest("GET", "/getBookshelf", token: "t", host: "127.0.0.1"), requireToken: true) == nil)
        #expect(policy.rejection(for: makeRequest("GET", "/getBookshelf", token: "t", host: "[::1]:1122"), requireToken: true) == nil)
        #expect(policy.rejection(for: makeRequest("GET", "/getBookshelf", token: "t", host: "192.168.1.20:1122"), requireToken: true) == nil)
        let rejected = policy.rejection(for: makeRequest("GET", "/getBookshelf", token: "t", host: "evil.com"), requireToken: true)
        #expect(rejected?.status == 403)
        let missing = policy.rejection(for: HTTPServerRequest(method: "GET", target: "/x"), requireToken: false)
        #expect(missing?.status == 403)
    }

    @Test("Origin 校验：允许列表内通过，外部与 null 拒绝")
    func originCheck() {
        let policy = WebSecurityPolicy(token: "t", allowedHosts: ["192.168.1.20"])
        let ok = makeRequest("POST", "/saveBookSource", token: "t", headers: ["origin": "http://192.168.1.20:1122"])
        #expect(policy.rejection(for: ok, requireToken: true) == nil)
        let bad = makeRequest("POST", "/saveBookSource", token: "t", headers: ["origin": "http://evil.com"])
        #expect(policy.rejection(for: bad, requireToken: true)?.status == 403)
        let nullOrigin = makeRequest("POST", "/saveBookSource", token: "t", headers: ["origin": "null"])
        #expect(policy.rejection(for: nullOrigin, requireToken: true)?.status == 403)
        let originWithoutScheme = makeRequest("GET", "/getBookshelf", token: "t", headers: ["origin": "localhost"])
        #expect(policy.rejection(for: originWithoutScheme, requireToken: true)?.status == 403)
    }

    @Test("令牌校验：X-Legado-Token / Bearer / 查询参数；空令牌不启用保护")
    func tokenCheck() {
        let policy = WebSecurityPolicy(token: "s3cret", allowedHosts: [])
        let header = makeRequest("GET", "/getBookSources", token: "s3cret")
        #expect(policy.rejection(for: header, requireToken: true) == nil)

        let bearer = HTTPServerRequest(method: "GET", target: "/getBookSources", headers: ["host": "localhost", "authorization": "Bearer s3cret"])
        #expect(policy.rejection(for: bearer, requireToken: true) == nil)

        let query = makeRequest("GET", "/getBookSources?token=s3cret", token: nil)
        #expect(policy.rejection(for: query, requireToken: true) == nil)

        let wrong = makeRequest("GET", "/getBookSources", token: "wrong")
        #expect(policy.rejection(for: wrong, requireToken: true)?.status == 401)

        let missing = makeRequest("GET", "/getBookSources", token: nil)
        #expect(policy.rejection(for: missing, requireToken: true)?.status == 401)

        #expect(policy.rejection(for: missing, requireToken: false) == nil)

        let open = WebSecurityPolicy(token: "", allowedHosts: [])
        #expect(open.rejection(for: missing, requireToken: true) == nil)
        #expect(WebSecurityPolicy.secureEquals("abc", "abc"))
        #expect(!WebSecurityPolicy.secureEquals("abc", "abd"))
        #expect(!WebSecurityPolicy.secureEquals("abc", "abcd"))
    }

    @Test("Cookie 解析、合并与域名归类")
    func cookieJar() {
        #expect(CookieJar.host(from: "https://www.Example.com/path") == "www.example.com")
        #expect(CookieJar.host(from: "example.com:8080") == "example.com")
        #expect(CookieJar.host(from: "  ") == nil)
        #expect(CookieJar.registrableDomain("www.example.com") == "example.com")
        #expect(CookieJar.registrableDomain("example.com") == "example.com")
        #expect(CookieJar.registrableDomain("a.b.c.example.com") == "example.com")
        let merged = CookieJar.merge(["a=1; b=2", "b=3; c=4", "a=5"])
        #expect(merged == "a=5; b=3; c=4")
        let pairs = CookieJar.pairs(from: "x=1; broken; y=2=3")
        #expect(pairs.map(\.name) == ["x", "y"])
        #expect(pairs[1].value == "2=3")
    }

    @Test("HTTP 日志正文脱敏与截断")
    func logSanitizer() {
        let body = #"{"user":"a","password":"p@ss","token":"abc123","api_key":"k"}"#
        let redacted = HTTPLogSanitizer.redactBody(body)
        #expect(!redacted.contains("p@ss"))
        #expect(!redacted.contains("abc123"))
        #expect(redacted.contains("••••••"))
        #expect(redacted.contains("\"user\":\"a\""))
        #expect(HTTPLogSanitizer.redactBody("plain text") == "plain text")

        let headers = HTTPLogStore.redactHeaders(["Authorization": "Bearer x", "Cookie": "a=b", "Accept": "*/*"])
        #expect(headers["Authorization"] == "••••••")
        #expect(headers["Cookie"] == "••••••")
        #expect(headers["Accept"] == "*/*")

        let long = String(repeating: "x", count: HTTPLogStore.maxBodyBytes + 100)
        let truncated = HTTPLogStore.truncate(long)
        #expect(truncated.contains("截断"))
        #expect(truncated.count < long.count + 40)
    }

    @Test("本机地址枚举包含回环")
    func networkAddresses() {
        let hosts = NetworkAddresses.allowedHosts()
        #expect(hosts.contains("localhost"))
        #expect(hosts.contains("127.0.0.1"))
        #expect(hosts.contains("::1"))
        let urls = NetworkAddresses.endpointURLs(scheme: "http", port: 1122, path: "/mcp")
        #expect(!urls.isEmpty)
        #expect(urls.allSatisfy { $0.hasPrefix("http://") && $0.hasSuffix(":1122/mcp") })
    }
}
