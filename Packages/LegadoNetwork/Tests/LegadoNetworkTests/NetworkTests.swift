import Testing
import Foundation
@testable import LegadoNetwork
import LegadoCore

@Suite("LegadoNetwork")
struct NetworkTests {
    @Test("Mock 传输层按前缀路由并记录请求")
    func mockRouting() async throws {
        let client = MockHTTPClient()
        await client.add(urlPrefix: "https://example.com/search", body: "<html>ok</html>")
        let response = try await client.send(HTTPRequest(url: URL(string: "https://example.com/search?q=1")!, headers: ["X-Test": "1"]))
        #expect(response.statusCode == 200)
        #expect(response.text == "<html>ok</html>")
        let recorded = await client.recordedRequests()
        #expect(recorded.count == 1)
        #expect(recorded.first?.value(forHTTPHeaderField: "X-Test") == "1")
    }

    @Test("HTTP 日志脱敏与截断")
    func logRedaction() async {
        let headers = HTTPLogStore.redactHeaders(["Authorization": "Bearer secret", "Cookie": "a=b", "X-Trace": "ok"])
        #expect(headers["Authorization"] == "••••••")
        #expect(headers["Cookie"] == "••••••")
        #expect(headers["X-Trace"] == "ok")
        let long = String(repeating: "a", count: 9000)
        let truncated = HTTPLogStore.truncate(long)
        #expect(truncated.contains("截断"))
        let store = HTTPLogStore()
        for i in 0..<60 { await store.record(HTTPLogEntry(method: "GET", url: "https://e.com/\(i)", statusCode: 200, durationMilliseconds: 1)) }
        #expect(await store.all().count == 50)
        #expect(await store.all().first?.url == "https://e.com/10")
    }

    @Test("并发率解析")
    func rateLimiterParsing() async throws {
        let limiter = try #require(RateLimiter.from(concurrentRate: "2/1"))
        await limiter.acquire()
        #expect(RateLimiter.from(concurrentRate: nil) == nil)
        #expect(RateLimiter.from(concurrentRate: "bad") == nil)
    }
}
