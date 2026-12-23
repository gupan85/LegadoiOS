import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoNetwork
import LegadoRuleEngine

private enum Phase2Fixtures {
    static let searchHTML = """
    <html><body>
    <div class="book-item"><a href="/book/1"><h3>斗破苍穹</h3></a><span class="author">作者：天蚕土豆</span><span class="kind">玄幻</span><span class="latest">第1623章 大结局</span><img src="/cover/1.jpg"/></div>
    <div class="book-item"><a href="/book/2"><h3>凡人修仙传</h3></a><span class="author">作者：忘语</span><span class="kind">仙侠</span><span class="latest">第2446章</span><img src="/cover/2.jpg"/></div>
    </body></html>
    """

    static let infoHTML = """
    <html><body>
    <div class="book-name">斗破苍穹</div>
    <div class="book-author">天蚕土豆</div>
    <div class="tags"><a>玄幻</a><a>热血</a></div>
    <div class="count">字数：446万字</div>
    <div class="latest-chapter">第1623章 大结局</div>
    <div id="intro"><p>这里是简介。</p></div>
    <div class="cover"><img src="/cover/1.jpg"></div>
    <a class="toc-link" href="/toc/1">目录</a>
    </body></html>
    """

    static let tocHTML = """
    <html><body><ul id="chapters">
    <li><a href="/chapter/1">第一章 陨落的天才</a></li>
    <li class="vip"><a href="/chapter/2">第二章 斗气大陆</a></li>
    </ul></body></html>
    """

    static let chapterHTML = """
    <html><body>
    <h1 class="chapter-title">第一章 陨落的天才</h1>
    <div id="content"><p>萧炎，萧家历史上空前绝后的斗气修炼天才。</p><p>四年时间，萧炎从天才沦为废柴。</p></div>
    </body></html>
    """

    static func source(url: String = "https://debug.test", name: String = "调试源") -> BookSource {
        BookSource(
            bookSourceUrl: url,
            bookSourceName: name,
            exploreUrl: "玄幻::/explore/xuanhuan?page={{page}}",
            ruleExplore: ExploreRule(
                bookList: "class.book-item", name: "tag.h3@text", author: "class.author@text##作者：##",
                kind: "class.kind@text", lastChapter: "class.latest@text", bookUrl: "tag.a@href", coverUrl: "tag.img@src"
            ),
            searchUrl: "\(url)/search?q={{key}}&page={{page}}",
            ruleSearch: SearchRule(
                bookList: "class.book-item", name: "tag.h3@text", author: "class.author@text##作者：##",
                kind: "class.kind@text", lastChapter: "class.latest@text", bookUrl: "tag.a@href", coverUrl: "tag.img@src"
            ),
            ruleBookInfo: BookInfoRule(
                name: "class.book-name@text", author: "class.book-author@text", intro: "id.intro@html",
                kind: "class.tags@tag.a@text", lastChapter: "class.latest-chapter@text",
                coverUrl: "class.cover@tag.img@src", tocUrl: "class.toc-link@href", wordCount: "class.count@text##字数：##"
            ),
            ruleToc: TocRule(
                chapterList: "id.chapters@tag.li", chapterName: "tag.a@text", chapterUrl: "tag.a@href",
                isVip: "class.vip@text##.+##true##"
            ),
            ruleContent: ContentRule(
                content: "id.content@html", title: "class.chapter-title@text"
            )
        )
    }

    static func client() async -> MockHTTPClient {
        let client = MockHTTPClient()
        await client.add(urlPrefix: "https://debug.test/toc/1", body: tocHTML)
        await client.add(urlPrefix: "https://debug.test/book/1", body: infoHTML)
        await client.add(urlPrefix: "https://debug.test/chapter/1", body: chapterHTML)
        await client.add(urlPrefix: "https://debug.test/explore/xuanhuan", body: searchHTML)
        await client.add(urlPrefix: "https://debug.test/search", body: searchHTML)
        await client.add(urlPrefix: "https://s1.test/search", body: searchHTML)
        await client.add(urlPrefix: "https://s2.test/search", body: searchHTML)
        await client.add(urlPrefix: "https://s3.test/search", statusCode: 500, body: "server error")
        return client
    }
}

@Suite("Phase 2 书源导入导出")
struct SourceImportExportTests {
    private func encode(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    @Test("解析数组：合法项与无效项分离")
    func parseArray() throws {
        let data = try encode([
            ["bookSourceUrl": "https://a.test", "bookSourceName": "A"],
            ["bookSourceName": "缺 URL"],
            "not-an-object"
        ])
        let parsed = try SourceImportExport.parse(data: data)
        #expect(parsed.sources.map(\.bookSourceUrl) == ["https://a.test"])
        #expect(parsed.invalid.count == 2)
    }

    @Test("解析单对象与错误输入")
    func parseSingleAndErrors() throws {
        let single = try encode(["bookSourceUrl": "https://b.test", "bookSourceName": "B", "bookSourceType": 2])
        let parsed = try SourceImportExport.parse(data: single)
        #expect(parsed.sources.count == 1)
        #expect(parsed.sources[0].bookSourceType == .manga)

        #expect(throws: SourceImportError.emptyInput) { try SourceImportExport.parse(data: Data()) }
        #expect(throws: SourceImportError.self) { try SourceImportExport.parse(data: Data("not json".utf8)) }
        #expect(throws: SourceImportError.noValidSources) { try SourceImportExport.parse(data: Data("[{\"bookSourceName\":\"x\"}]".utf8)) }
    }

    @Test("合并：新增 / 更新 / 跳过 / 重复项")
    func merge() {
        let existing = [
            BookSource(bookSourceUrl: "https://same.test", bookSourceName: "Same"),
            BookSource(bookSourceUrl: "https://changed.test", bookSourceName: "Old", customOrder: 5)
        ]
        let imported = [
            BookSource(bookSourceUrl: "https://same.test", bookSourceName: "Same"),
            BookSource(bookSourceUrl: "https://changed.test", bookSourceName: "New"),
            BookSource(bookSourceUrl: "https://new.test", bookSourceName: "NewOne"),
            BookSource(bookSourceUrl: "https://new.test", bookSourceName: "Dup")
        ]
        let merged = SourceImportExport.merge(imported: imported, existing: existing)
        #expect(merged.result.added == 1)
        #expect(merged.result.updated == 1)
        #expect(merged.result.skipped == 2)
        #expect(merged.toSave.count == 2)
        let updated = merged.toSave.first { $0.bookSourceUrl == "https://changed.test" }
        #expect(updated?.bookSourceName == "New")
        #expect(updated?.customOrder == 5) // 保留原排序
    }

    @Test("导出后可重新解析且字段不丢")
    func exportRoundTrip() throws {
        var source = Phase2Fixtures.source(url: "https://round.test", name: "往返源")
        source.bookSourceGroup = "分组A,分组B"
        source.concurrentRate = "5/1"
        source.ruleReview = ReviewRule()
        let data = try SourceImportExport.export([source])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("https://round.test/search?q={{key}}&page={{page}}")) // 不转义斜杠
        let parsed = try SourceImportExport.parse(data: data)
        #expect(parsed.sources.first?.bookSourceGroup == "分组A,分组B")
        #expect(parsed.sources.first?.concurrentRate == "5/1")
        #expect(parsed.sources.first?.ruleSearch?.bookList == "class.book-item")
        #expect(parsed.sources.first?.ruleReview != nil)
    }
}

@Suite("Phase 2 多源并发搜索")
struct SearchServiceTests {
    @Test("并发搜索：成功/失败/超时隔离，结果按书源顺序，进度完整")
    func concurrentSearch() async {
        let client = await Phase2Fixtures.client()
        await client.add { request in
            try await Task.sleep(for: .seconds(2))
            return HTTPResponse(url: request.url!, statusCode: 200, data: Data(Phase2Fixtures.searchHTML.utf8))
        }
        let web = WebBook(context: RuleEngineContext(http: client))
        var disabled = Phase2Fixtures.source(url: "https://disabled.test", name: "禁用源")
        disabled.enabled = false
        let sources = [
            Phase2Fixtures.source(url: "https://s1.test", name: "源1"),
            Phase2Fixtures.source(url: "https://s3.test", name: "源3失败"),
            Phase2Fixtures.source(url: "https://slow.test", name: "源4超时"),
            Phase2Fixtures.source(url: "https://s2.test", name: "源2"),
            disabled
        ]
        let progressLog = ProgressBox()
        let started = Date()
        let outcomes = await SearchService.search(
            keyword: "斗破", sources: sources, webBook: web, maxConcurrency: 2, perSourceTimeout: 0.3,
            onProgress: { progress in
                progressLog.append(progress)
            }
        )
        let elapsed = Date().timeIntervalSince(started)

        #expect(outcomes.map(\.sourceName) == ["源1", "源3失败", "源4超时", "源2"])
        #expect(outcomes[0].books.count == 2)
        #expect(outcomes[0].books[0].name == "斗破苍穹")
        #expect(outcomes[0].books[0].author == "天蚕土豆")
        #expect(outcomes[0].books[0].coverUrl == "https://s1.test/cover/1.jpg")
        #expect(outcomes[0].isSuccess)
        #expect(!outcomes[1].isSuccess)
        #expect(outcomes[1].errorMessage?.contains("500") == true)
        #expect(!outcomes[2].isSuccess)
        #expect(outcomes[2].errorMessage?.contains("超时") == true)
        #expect(outcomes[3].books.count == 2)

        let last = progressLog.snapshot().last
        #expect(last?.completed == 4)
        #expect(last?.total == 4)
        #expect(last?.found == 4)
        #expect(progressLog.snapshot().count == 4)
        #expect(elapsed < 2.0) // 超时源没有拖慢整体
    }

    @Test("取消搜索会尽快返回并标记已取消")
    func cancelSearch() async {
        let client = await Phase2Fixtures.client()
        await client.add { request in
            try await Task.sleep(for: .seconds(3))
            return HTTPResponse(url: request.url!, statusCode: 200, data: Data(Phase2Fixtures.searchHTML.utf8))
        }
        let web = WebBook(context: RuleEngineContext(http: client))
        let sources = [Phase2Fixtures.source(url: "https://slow.test", name: "慢源")]
        let started = Date()
        let task = Task {
            await SearchService.search(keyword: "斗破", sources: sources, webBook: web, maxConcurrency: 1, perSourceTimeout: 10)
        }
        try? await Task.sleep(for: .milliseconds(120))
        task.cancel()
        let outcomes = await task.value
        #expect(Date().timeIntervalSince(started) < 1.5)
        #expect(outcomes.count == 1)
        #expect(outcomes[0].errorMessage == "已取消")
    }

    @Test("搜索每完成一个书源就回调 outcome，无需等待全部完成")
    func incrementalOutcomeCallback() async {
        let client = await Phase2Fixtures.client()
        await client.add { request in
            if request.url?.absoluteString.contains("slow.test") == true {
                try await Task.sleep(for: .seconds(2))
            }
            return HTTPResponse(url: request.url!, statusCode: 200, data: Data(Phase2Fixtures.searchHTML.utf8))
        }
        let web = WebBook(context: RuleEngineContext(http: client))
        let sources = [
            Phase2Fixtures.source(url: "https://s1.test", name: "快源"),
            Phase2Fixtures.source(url: "https://slow.test", name: "慢源")
        ]
        let arrivals = OutcomeArrivalBox()
        let started = Date()
        let outcomes = await SearchService.search(
            keyword: "斗破", sources: sources, webBook: web, maxConcurrency: 2, perSourceTimeout: 5,
            onOutcome: { outcome in arrivals.append(outcome, elapsed: Date().timeIntervalSince(started)) }
        )

        let recorded = arrivals.snapshot()
        #expect(recorded.count == 2)
        #expect(recorded.first?.name == "快源")
        #expect(recorded.first?.elapsed ?? 99 < 1.0) // 快源回调时慢源还在等
        #expect(outcomes.map(\.sourceName) == ["快源", "慢源"])
    }

    @Test("无关键词或无可搜索书源时返回空")
    func emptyInputs() async {
        let web = WebBook(context: RuleEngineContext(http: MockHTTPClient()))
        #expect(await SearchService.search(keyword: "  ", sources: [Phase2Fixtures.source()], webBook: web).isEmpty)
        #expect(await SearchService.search(keyword: "书", sources: [], webBook: web).isEmpty)
        var noSearch = Phase2Fixtures.source()
        noSearch.searchUrl = ""
        #expect(SearchService.searchableSources(from: [noSearch]).isEmpty)
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SearchProgress] = []
    func append(_ p: SearchProgress) { lock.withLock { items.append(p) } }
    func snapshot() -> [SearchProgress] { lock.withLock { items } }
}

private final class OutcomeArrivalBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(name: String, elapsed: TimeInterval)] = []
    func append(_ outcome: SourceSearchOutcome, elapsed: TimeInterval) {
        lock.withLock { items.append((outcome.sourceName, elapsed)) }
    }
    func snapshot() -> [(name: String, elapsed: TimeInterval)] { lock.withLock { items } }
}

@Suite("Phase 2 书源调试")
struct SourceDebuggerTests {
    private func makeDebugger() async -> (SourceDebugger, BookSource) {
        let client = await Phase2Fixtures.client()
        let logs = JSLogCollector()
        let web = WebBook(context: RuleEngineContext(http: client, logs: logs))
        return (SourceDebugger(webBook: web, logs: logs), Phase2Fixtures.source())
    }

    @Test("搜索步骤：返回源码、摘要与结果行")
    func searchStep() async throws {
        let (debugger, source) = await makeDebugger()
        let out = try await debugger.run(step: .search, source: source, input: "斗破")
        #expect(out.requestURL.contains("https://debug.test/search?q="))
        #expect(out.rawHTML.contains("book-item"))
        #expect(out.summary.contains("解析到 2 本"))
        #expect(out.lines.count == 2)
        #expect(out.lines[0].contains("斗破苍穹"))
        #expect(out.lines[0].contains("作者：天蚕土豆"))
    }

    @Test("发现步骤：留空使用第一个分类；空书源报错")
    func exploreStep() async throws {
        let (debugger, source) = await makeDebugger()
        let out = try await debugger.run(step: .explore, source: source, input: "")
        #expect(out.requestURL.contains("/explore/xuanhuan?page=1"))
        #expect(out.lines.count == 2)

        var empty = source
        empty.exploreUrl = nil
        await #expect(throws: LegadoError.self) {
            _ = try await debugger.run(step: .explore, source: empty, input: "")
        }
    }

    @Test("详情、目录、正文步骤")
    func infoTocContentSteps() async throws {
        let (debugger, source) = await makeDebugger()
        let info = try await debugger.run(step: .bookInfo, source: source, input: "https://debug.test/book/1")
        let infoText = info.lines.joined(separator: "\n")
        #expect(infoText.contains("书名：斗破苍穹"))
        #expect(infoText.contains("字数：446万字"))
        #expect(infoText.contains("目录：https://debug.test/toc/1"))

        let toc = try await debugger.run(step: .toc, source: source, input: "https://debug.test/book/1")
        #expect(toc.summary == "共解析到 2 章")
        #expect(toc.lines.joined(separator: "\n").contains("[VIP]"))
        #expect(toc.rawHTML.contains("chapters"))

        let content = try await debugger.run(step: .content, source: source, input: "https://debug.test/chapter/1")
        #expect(content.summary.contains("正文"))
        #expect(content.lines.joined(separator: "\n").contains("萧炎"))
        #expect(content.rawHTML.contains("chapter-title"))
    }

    @Test("缺少必要输入时抛出可读错误")
    func validation() async {
        let (debugger, source) = await makeDebugger()
        var noSearch = source
        noSearch.searchUrl = nil
        await #expect(throws: LegadoError.self) {
            _ = try await debugger.run(step: .search, source: noSearch, input: "斗破")
        }
        await #expect(throws: LegadoError.self) {
            _ = try await debugger.run(step: .content, source: source, input: "")
        }
    }
}

@Suite("Phase 2 AppEnvironment 书源与书架状态")
@MainActor
struct AppEnvironmentPhase2Tests {
    private func makeEnv() async throws -> AppEnvironment {
        let store = try LegadoStore.inMemory()
        let env = AppEnvironment(store: store)
        await env.refreshSources()
        await env.refreshBooks()
        return env
    }

    @Test("导入、去重、启停、导出、删除书源")
    func sourceLifecycle() async throws {
        let env = try await makeEnv()
        let data = try JSONEncoder().encode([
            Phase2Fixtures.source(url: "https://env1.test", name: "环境源1"),
            Phase2Fixtures.source(url: "https://env2.test", name: "环境源2")
        ])
        let first = try await env.importSources(from: data)
        #expect(first.added == 2)
        #expect(env.bookSources.count == 2)
        #expect(env.bookSourceCount == 2)

        let again = try await env.importSources(from: data)
        #expect(again.skipped == 2)
        #expect(again.added == 0)

        var changed = Phase2Fixtures.source(url: "https://env1.test", name: "改名源1")
        changed.enabled = false
        let update = try await env.importSources(from: try JSONEncoder().encode([changed]))
        #expect(update.updated == 1)
        #expect(env.bookSources.first { $0.bookSourceUrl == "https://env1.test" }?.enabled == false)

        try await env.setSourcesEnabled(["https://env1.test"], enabled: true)
        #expect(env.bookSources.first { $0.bookSourceUrl == "https://env1.test" }?.enabled == true)

        let exported = try env.exportSourcesText(env.bookSources)
        #expect(exported.contains("https://env1.test"))
        #expect(exported.contains("环境源2"))

        try await env.deleteSources(["https://env1.test", "https://env2.test"])
        #expect(env.bookSources.isEmpty)
        #expect(env.bookSourceCount == 0)
    }

    @Test("加入书架幂等、书架列表刷新、移除")
    func bookshelfLifecycle() async throws {
        let env = try await makeEnv()
        _ = try await env.importSources(from: try JSONEncoder().encode([Phase2Fixtures.source(url: "https://env1.test", name: "环境源1")]))
        let searchBook = SearchBook(
            bookUrl: "https://env1.test/book/1", origin: "https://env1.test", originName: "环境源1",
            name: "斗破苍穹", author: "天蚕土豆", kind: "玄幻", coverUrl: "https://env1.test/cover/1.jpg",
            lastChapter: "第1623章", wordCount: "446万字"
        )
        let added = try await env.addToBookshelf(searchBook)
        #expect(added.type == SourceType.text.rawValue)
        #expect(added.originName == "环境源1")
        #expect(env.books.count == 1)
        #expect(env.bookCount == 1)
        #expect(env.isOnBookshelf(bookUrl: searchBook.bookUrl))

        let again = try await env.addToBookshelf(searchBook)
        #expect(again.bookUrl == added.bookUrl)
        #expect(env.books.count == 1)

        try await env.removeBooks([searchBook.bookUrl])
        #expect(env.books.isEmpty)
        #expect(!env.isOnBookshelf(bookUrl: searchBook.bookUrl))
    }
}
