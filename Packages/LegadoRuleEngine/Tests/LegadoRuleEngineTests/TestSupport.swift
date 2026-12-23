import Foundation
import Testing
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

enum Fixtures {
    static func url(_ name: String) -> URL {
        guard let url = Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil) else {
            fatalError("缺少夹具：\(name)")
        }
        return url
    }

    static func text(_ name: String) -> String {
        (try? String(contentsOf: url(name), encoding: .utf8)) ?? ""
    }

    static func source(_ name: String) throws -> BookSource {
        let data = try Data(contentsOf: url(name))
        return try JSONDecoder().decode(BookSource.self, from: data)
    }

    /// 夹具站点路由：注意 MockHTTPClient 按注册顺序取第一个前缀匹配，更长的前缀要先注册。
    static func mockClient() async -> MockHTTPClient {
        let client = MockHTTPClient()
        // 先注册更具体的地址
        await client.add(urlPrefix: "https://fixture.test/chapter/1?page=2", body: text("chapter_1_2.html"))
        await client.add(urlPrefix: "https://fixture.test/chapter/1", body: text("chapter_1.html"))
        await client.add(urlPrefix: "https://fixture.test/chapter/2", body: text("chapter_2.html"))
        await client.add(urlPrefix: "https://fixture.test/chapter/3", body: text("chapter_3.html"))
        await client.add(urlPrefix: "https://fixture.test/toc/1001?page=2", body: text("toc_2.html"))
        await client.add(urlPrefix: "https://fixture.test/toc/1001", body: text("toc.html"))
        await client.add(urlPrefix: "https://fixture.test/book/1001", body: text("info.html"))
        await client.add(urlPrefix: "https://fixture.test/search", body: text("search.html"))
        await client.add(urlPrefix: "https://fixture.test/explore/xuanhuan", body: text("search.html"))
        await client.add(urlPrefix: "https://json.fixture.test/api/search", headers: ["Content-Type": "application/json; charset=utf-8"], body: text("search.json"))
        return client
    }
}
