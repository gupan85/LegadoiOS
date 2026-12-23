import Foundation
import Testing
@testable import LegadoWebService
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine
import LegadoStorage

struct TestEnvironment {
    let service: LegadoWebService
    let store: LegadoStore
    let http: MockHTTPClient
    let logStore: HTTPLogStore
    let importDirectory: URL
    let token: String
}

func makeTemporaryDirectory(_ name: String = "legado-webservice-tests") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// 构造隔离的测试环境：内存数据库、MockHTTPClient 路由、独立 HTTPLogStore 与临时导入目录。
func makeTestEnvironment(
    token: String = "secret-token",
    routes: [(prefix: String, body: String)] = [],
    hooks: WebServiceHooks = WebServiceHooks(),
    configure: ((inout WebServiceHooks) -> Void)? = nil
) async throws -> TestEnvironment {
    let store = try LegadoStore.inMemory()
    let http = MockHTTPClient()
    for route in routes {
        await http.add(urlPrefix: route.prefix, body: route.body)
    }
    let logStore = HTTPLogStore()
    let context = RuleEngineContext(http: http)
    let webBook = WebBook(context: context)
    let importDirectory = try makeTemporaryDirectory().appendingPathComponent("Import", isDirectory: true)
    var finalHooks = hooks
    configure?(&finalHooks)
    let config = WebServiceConfiguration(
        token: token, allowedHosts: ["localhost", "127.0.0.1", "192.168.1.20"],
        importDirectory: importDirectory, version: "0.1.0"
    )
    let service = LegadoWebService(
        store: store, webBook: webBook, ruleContext: context, httpLogs: logStore,
        configuration: config, hooks: finalHooks
    )
    return TestEnvironment(
        service: service, store: store, http: http, logStore: logStore,
        importDirectory: importDirectory, token: token
    )
}

func makeRequest(
    _ method: String, _ target: String, token: String? = "secret-token",
    host: String = "localhost", headers: [String: String] = [:], body: Data = Data()
) -> HTTPServerRequest {
    var all = headers
    all["host"] = host
    if let token { all["X-Legado-Token"] = token }
    return HTTPServerRequest(method: method, target: target, headers: all, body: body)
}

func parseEnvelope(_ response: HTTPServerResponse) -> JSONValue? {
    JSONValue.parse(response.body)
}

func isSuccess(_ response: HTTPServerResponse) -> Bool {
    parseEnvelope(response)?["isSuccess"]?.boolValue ?? false
}

func dataValue(_ response: HTTPServerResponse) -> JSONValue? {
    parseEnvelope(response)?["data"]
}

func errorMessage(_ response: HTTPServerResponse) -> String? {
    parseEnvelope(response)?["errorMsg"]?.stringValue
}

/// 构造 multipart/form-data 请求体。
func multipartBody(boundary: String, parts: [(name: String, filename: String?, contentType: String?, data: Data)]) -> Data {
    var data = Data()
    for part in parts {
        data.append(Data("--\(boundary)\r\n".utf8))
        var disposition = "Content-Disposition: form-data; name=\"\(part.name)\""
        if let filename = part.filename { disposition += "; filename=\"\(filename)\"" }
        data.append(Data((disposition + "\r\n").utf8))
        if let contentType = part.contentType { data.append(Data("Content-Type: \(contentType)\r\n".utf8)) }
        data.append(Data("\r\n".utf8))
        data.append(part.data)
        data.append(Data("\r\n".utf8))
    }
    data.append(Data("--\(boundary)--\r\n".utf8))
    return data
}

// MARK: - Fixture source / pages

enum Fixtures {
    static let mockBase = "https://mock.test"

    static let searchPage = """
    <html><body>
      <div class="item"><a class="name" href="/book/1">测试书</a><span class="author">作者甲</span></div>
      <div class="item"><a class="name" href="/book/2">第二本</a><span class="author">作者乙</span></div>
    </body></html>
    """

    static let bookPage = """
    <html><body>
      <h1>测试书</h1><span class="author">作者甲</span>
      <a class="ch" href="/ch/1">第一章 起始</a>
      <a class="ch" href="/ch/2">第二章 继续</a>
    </body></html>
    """

    static let chapterOne = """
    <html><body><div id="content">正文第一段。<br>正文第二段。</div></body></html>
    """

    static let chapterTwo = """
    <html><body><div id="content">第二章正文内容。</div></body></html>
    """

    static var mockRoutes: [(prefix: String, body: String)] {
        [
            ("https://mock.test/search", searchPage),
            ("https://mock.test/book/1", bookPage),
            ("https://mock.test/ch/1", chapterOne),
            ("https://mock.test/ch/2", chapterTwo)
        ]
    }

    static func mockSource(
        name: String = "Mock 源",
        url: String = "https://mock.test/source",
        group: String? = "测试",
        enabled: Bool = true
    ) -> BookSource {
        var source = BookSource(
            bookSourceUrl: url,
            bookSourceName: name,
            bookSourceGroup: group,
            bookSourceType: .text,
            customOrder: 3,
            enabled: enabled,
            searchUrl: "https://mock.test/search?key={{key}}",
            ruleSearch: SearchRule(
                bookList: ".item", name: ".name@text", author: ".author@text", bookUrl: ".name@href"
            ),
            ruleBookInfo: BookInfoRule(name: "h1@text", author: ".author@text"),
            ruleToc: TocRule(chapterList: ".ch", chapterName: "@text", chapterUrl: "@href"),
            ruleContent: ContentRule(content: "#content@text")
        )
        source.weight = 7
        source.respondTime = 4321
        return source
    }

    static func sampleBook(bookUrl: String = "https://mock.test/book/1", name: String = "测试书") -> Book {
        Book(
            bookUrl: bookUrl, tocUrl: bookUrl, origin: "https://mock.test/source", originName: "Mock 源",
            name: name, author: "作者甲", type: 0
        )
    }
}
