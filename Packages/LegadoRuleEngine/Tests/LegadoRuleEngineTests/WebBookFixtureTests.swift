import Testing
import Foundation
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    var value: Int {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

@Suite("WebBook 夹具全链路")
struct WebBookFixtureTests {
    private func makeWebBook() async throws -> (WebBook, MockHTTPClient, BookSource) {
        let client = await Fixtures.mockClient()
        let context = RuleEngineContext(http: client)
        let source = try Fixtures.source("sources/fixture_source.json")
        return (WebBook(context: context), client, source)
    }

    @Test("搜索：字段解析、相对地址绝对化、格式化")
    func search() async throws {
        let (web, client, source) = try await makeWebBook()
        let results = try await web.search(source: source, key: "斗破苍穹", page: 1)
        #expect(results.count == 2)

        let first = results[0]
        #expect(first.name == "斗破苍穹")
        #expect(first.author == "天蚕土豆")
        #expect(first.kind == "玄幻")
        #expect(first.bookUrl == "https://fixture.test/book/1001")
        #expect(first.coverUrl == "https://fixture.test/cover/1001.jpg")
        #expect(first.lastChapter == "第一千六百二十三章 结束")
        #expect(first.wordCount == "530万字")
        #expect(first.intro == "这里是属于斗气的世界，没有花俏艳丽的魔法。")
        #expect(first.origin == "https://fixture.test")
        #expect(first.originName == "夹具书源")

        let second = results[1]
        #expect(second.name == "武动乾坤")
        #expect(second.author == "天蚕土豆")
        #expect(second.bookUrl == "https://fixture.test/book/1002")
        #expect(second.coverUrl == "https://fixture.test/cover/1002.jpg")
        #expect(second.wordCount == "3万字")

        // 请求 URL 含编码后的关键词与页码，且带上了书源 header
        let request = await client.recordedRequests().first
        let url = request?.url?.absoluteString ?? ""
        #expect(url.contains("https://fixture.test/search?q="))
        #expect(url.contains("page=1"))
        #expect(url.contains("%E6%96%97%E7%A0%B4%E8%8B%8D%E7%A9%B9"))
        #expect(request?.value(forHTTPHeaderField: "X-Source") == "legado")
    }

    @Test("完全声明式的搜索不创建 JS 运行时（按需才加载 JSContext）")
    func declarativeSearchDoesNotCreateRuntime() async throws {
        let client = await Fixtures.mockClient()
        let context = RuleEngineContext(http: client)
        let web = WebBook(context: context)
        var source = try Fixtures.source("sources/fixture_source.json")
        source.searchUrl = "https://fixture.test/search?q=fixed&page=1"
        let results = try await web.search(source: source, key: "斗破苍穹", page: 1)
        #expect(results.count == 2)
        #expect(context.cachedRuntimeCount == 0)
    }

    @Test("搜索：filter 过滤与 shouldBreak 提前结束")
    func searchFilter() async throws {
        let (web, _, source) = try await makeWebBook()
        let filtered = try await web.search(source: source, key: "斗破", filter: { name, _, _ in name.contains("武动") })
        #expect(filtered.map(\.name) == ["武动乾坤"])

        let stopped = try await web.search(source: source, key: "斗破", shouldBreak: { $0 >= 1 })
        #expect(stopped.count == 1)
    }

    @Test("搜索：未配置 searchUrl 抛规则错误")
    func searchMissingURL() async throws {
        let (web, _, _) = try await makeWebBook()
        let source = BookSource(bookSourceUrl: "https://empty.test", bookSourceName: "空源")
        await #expect(throws: LegadoError.self) {
            _ = try await web.search(source: source, key: "x")
        }
    }

    @Test("发现：exploreUrl 规则 + 页码")
    func explore() async throws {
        let (web, client, source) = try await makeWebBook()
        let results = try await web.explore(source: source, url: "/explore/xuanhuan?page={{page}}", page: 1)
        #expect(results.map(\.name) == ["斗破苍穹", "武动乾坤"])
        let url = await client.recordedRequests().last?.url?.absoluteString ?? ""
        #expect(url == "https://fixture.test/explore/xuanhuan?page=1")
    }

    @Test("详情：bookInfo 解析全部字段")
    func bookInfo() async throws {
        let (web, _, source) = try await makeWebBook()
        let book = try await web.bookInfo(source: source, book: Book(bookUrl: "https://fixture.test/book/1001", name: "", author: ""))
        #expect(book.name == "斗破苍穹")
        #expect(book.author == "天蚕土豆")
        #expect(book.kind == "玄幻,热血")
        #expect(book.wordCount == "530万字")
        #expect(book.latestChapterTitle == "最新：第一千六百二十三章 结束")
        #expect(book.intro == "这里是属于斗气的世界，没有花俏艳丽的魔法。\n新书《元尊》已发布。")
        #expect(book.coverUrl == "https://fixture.test/cover/1001.jpg")
        #expect(book.tocUrl == "https://fixture.test/toc/1001")
        #expect(book.origin == "https://fixture.test")
        #expect(book.originName == "夹具书源")
        #expect(book.type == 0)
        // tocUrl 与详情页不同，不应缓存 tocHtml
        #expect(book.tocHtml == nil)
    }

    @Test("详情：bookInfo 传入 html 时不再发请求")
    func bookInfoFromHTML() async throws {
        let (web, client, source) = try await makeWebBook()
        let before = await client.recordedRequests().count
        let book = try await web.bookInfo(source: source, book: Book(bookUrl: "https://fixture.test/book/1001", name: "", author: ""), html: Fixtures.text("info.html"))
        #expect(book.name == "斗破苍穹")
        let after = await client.recordedRequests().count
        #expect(after == before)
    }

    @Test("详情：canReName=false 且已有书名作者时保留原值")
    func bookInfoNoRename() async throws {
        let (web, _, source) = try await makeWebBook()
        let existing = Book(bookUrl: "https://fixture.test/book/1001", origin: source.bookSourceUrl, name: "旧书名", author: "旧作者")
        let book = try await web.bookInfo(source: source, book: existing, canReName: false)
        #expect(book.name == "旧书名")
        #expect(book.author == "旧作者")
        #expect(book.kind == "玄幻,热血")
    }

    @Test("目录：分页 nextTocUrl 合并、去重、排序与 VIP 标记")
    func chapterList() async throws {
        let (web, client, source) = try await makeWebBook()
        var book = try await web.bookInfo(source: source, book: Book(bookUrl: "https://fixture.test/book/1001", name: "", author: ""))
        let chapters = try await web.chapterList(source: source, book: book)
        #expect(chapters.count == 3)
        #expect(chapters.map(\.index) == [0, 1, 2])
        #expect(chapters.map(\.title) == ["第一章 陨落的天才", "第二章 斗气大陆", "第三章 客人"])
        #expect(chapters.map(\.url) == ["/chapter/1", "/chapter/2", "/chapter/3"])
        #expect(chapters[1].isVip == true)
        #expect(chapters[0].isVip == false)
        #expect(chapters.allSatisfy { $0.bookUrl == book.bookUrl })

        let urls = await client.recordedRequests().compactMap { $0.url?.absoluteString }
        #expect(urls.contains("https://fixture.test/toc/1001"))
        #expect(urls.contains("https://fixture.test/toc/1001?page=2"))

        // 目录 HTML 已缓存（tocUrl == bookUrl）时不再请求
        book.tocUrl = book.bookUrl
        book.tocHtml = Fixtures.text("toc.html")
        let cached = try await web.chapterList(source: source, book: book)
        #expect(cached.count == 3)
    }

    @Test("正文：正文规则 + 下一页合并 + 替换净化 + 标题")
    func content() async throws {
        let (web, client, source) = try await makeWebBook()
        let book = try await web.bookInfo(source: source, book: Book(bookUrl: "https://fixture.test/book/1001", name: "", author: ""))
        let chapters = try await web.chapterList(source: source, book: book)
        let result = try await web.content(source: source, book: book, chapter: chapters[0])
        #expect(result.title == "第一章 陨落的天才")
        #expect(result.text.contains("斗之力，三段！"))
        #expect(result.text.contains("望着测验魔石碑上面闪亮得甚至有些刺眼的五个大字。"))
        #expect(result.text.contains("少年缓缓抬起头来，露出一张有些清秀的稚嫩脸庞。"))
        #expect(!result.text.contains("广告"))
        let urls = await client.recordedRequests().compactMap { $0.url?.absoluteString }
        #expect(urls.contains("https://fixture.test/chapter/1"))
        #expect(urls.contains("https://fixture.test/chapter/1?page=2"))

        let second = try await web.content(source: source, book: book, chapter: chapters[1])
        #expect(second.text.contains("斗气大陆，强者为尊"))
    }

    @Test("正文：内容为空抛解析错误")
    func contentEmpty() async throws {
        let (web, client, source) = try await makeWebBook()
        await client.add(urlPrefix: "https://fixture.test/empty/1", body: "<html><body><div id=\"content\"></div></body></html>")
        let book = Book(bookUrl: "https://fixture.test/book/1001", tocUrl: "https://fixture.test/toc/1001", origin: source.bookSourceUrl, originName: source.bookSourceName, name: "斗破苍穹")
        let chapter = BookChapter(bookUrl: book.bookUrl, index: 0, title: "空章", url: "/empty/1")
        await #expect(throws: LegadoError.self) {
            _ = try await web.content(source: source, book: book, chapter: chapter)
        }
    }

    @Test("精准搜索：按书名作者精确命中")
    func preciseSearch() async throws {
        let (web, _, source) = try await makeWebBook()
        let book = try await web.preciseSearch(source: source, name: "武动乾坤", author: "天蚕土豆")
        #expect(book.name == "武动乾坤")
        #expect(book.bookUrl == "https://fixture.test/book/1002")
        #expect(book.author == "天蚕土豆")
        await #expect(throws: LegadoError.self) {
            _ = try await web.preciseSearch(source: source, name: "不存在的书", author: "无名")
        }
    }

    @Test("JSON 书源：$.JSONPath 列表 + 插值 bookUrl + 嵌套规则")
    func jsonSource() async throws {
        let client = await Fixtures.mockClient()
        let web = WebBook(context: RuleEngineContext(http: client))
        let source = try Fixtures.source("sources/json_source.json")
        let results = try await web.search(source: source, key: "诡秘", page: 1)
        #expect(results.count == 2)
        let first = results[0]
        #expect(first.name == "诡秘之主")
        #expect(first.author == "爱潜水的乌贼")
        #expect(first.kind == "奇幻")
        #expect(first.intro == "蒸汽与机械的浪潮中，谁能触及非凡？")
        #expect(first.coverUrl == "https://img.fixture.test/2001.jpg")
        #expect(first.bookUrl == "https://json.fixture.test/book/2001")
        #expect(first.lastChapter == "第一千三百九十四章 新的旅程")
        #expect(first.wordCount == "446万字")

        let second = results[1]
        #expect(second.name == "凡人修仙传")
        #expect(second.coverUrl == "https://json.fixture.test/img/2002.jpg")
        #expect(second.wordCount == "771万")
        let url = await client.recordedRequests().first?.url?.absoluteString ?? ""
        #expect(url.hasPrefix("https://json.fixture.test/api/search?q="))
    }

    @Test("HTTP 非 2xx 抛出网络错误并可按 retry 重试")
    func retryOnFailure() async throws {
        let client = MockHTTPClient()
        let counter = Counter()
        await client.add { request in
            counter.value += 1
            if counter.value == 1 {
                return HTTPResponse(url: request.url!, statusCode: 500, data: Data("err".utf8))
            }
            return HTTPResponse(url: request.url!, statusCode: 200, data: Data(Fixtures.text("search.html").utf8))
        }
        let web = WebBook(context: RuleEngineContext(http: client))
        let source = try Fixtures.source("sources/fixture_source.json")
        var failing = source
        failing.searchUrl = "https://fixture.test/search?q={{key}},{\"retry\":1}"
        let results = try await web.search(source: failing, key: "斗破", page: 1)
        #expect(results.count == 2)
        #expect(counter.value == 2)
    }

    @Test("批量正文上下文：逐章绑定 chapter/index/gInt，互不串值")
    func batchContentContext() async throws {
        let (web, _, source) = try await makeWebBook()
        var jsSource = source
        jsSource.ruleContent?.content = "id.content@html@js:result + '|' + chapter.index + '|' + index + '|' + gInt"
        let book = Book(
            bookUrl: "https://fixture.test/book/1001", tocUrl: "https://fixture.test/toc/1001",
            origin: source.bookSourceUrl, originName: source.bookSourceName, name: "斗破苍穹", author: "天蚕土豆"
        )
        let chapters = try await web.chapterList(source: jsSource, book: book)
        #expect(chapters.count >= 2)
        let c0 = try await web.content(source: jsSource, book: book, chapter: chapters[0])
        let c1 = try await web.content(source: jsSource, book: book, chapter: chapters[1])
        #expect(c0.text.contains("|0|0|0"))
        #expect(c1.text.contains("|1|1|0"))
        #expect(!c0.text.contains("|1|1|0"))
    }

    @Test("目录 formatJs：逐章绑定 index/title/chapter/book")
    func tocFormatJs() async throws {
        let (web, _, source) = try await makeWebBook()
        var jsSource = source
        jsSource.ruleToc?.formatJs = "index + '.' + title + '@' + book.name"
        let book = Book(bookUrl: "https://fixture.test/book/1001", tocUrl: "https://fixture.test/toc/1001", origin: source.bookSourceUrl, name: "斗破苍穹")
        let chapters = try await web.chapterList(source: jsSource, book: book)
        #expect(chapters[0].title.hasPrefix("1."))
        #expect(chapters[0].title.hasSuffix("@斗破苍穹"))
        #expect(chapters[1].title.hasPrefix("2."))
    }
}
