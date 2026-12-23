import Testing
import Foundation
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

@Suite("ExploreKind 发现分类解析")
struct ExploreKindTests {
    @Test("文本格式：&& 与换行分隔、URL 可省略、去重")
    func textFormat() {
        let kinds = ExploreKind.parseList("玄幻::/xuanhuan?page={{page}}&&都市::/dushi\n历史::/lishi?page={{page}}\n玄幻::/xuanhuan?page={{page}}")
        #expect(kinds.map(\.title) == ["玄幻", "都市", "历史"])
        #expect(kinds[0].url == "/xuanhuan?page={{page}}")
        #expect(kinds[1].url == "/dushi")
        #expect(kinds.allSatisfy { $0.type == "url" })
    }

    @Test("文本格式：URL 内含 :: 与空白行")
    func urlWithColons() {
        let kinds = ExploreKind.parseList("  分类A :: https://a.test/list?q=x::y  \n\n")
        #expect(kinds.count == 1)
        #expect(kinds[0].title == "分类A")
        #expect(kinds[0].url == "https://a.test/list?q=x::y")
    }

    @Test("JSON 数组格式：读取 title/url/type/action")
    func jsonFormat() {
        let json = """
        [{"title":"排行榜","url":"/rank","type":"url"},{"title":"搜索","type":"text","action":"search"},{"title":"","url":"/skip"}]
        """
        let kinds = ExploreKind.parseList(json)
        #expect(kinds.count == 2)
        #expect(kinds[0].title == "排行榜")
        #expect(kinds[0].url == "/rank")
        #expect(kinds[1].type == "text")
        #expect(kinds[1].action == "search")
    }

    @Test("空内容返回空数组")
    func empty() {
        #expect(ExploreKind.parseList("").isEmpty)
        #expect(ExploreKind.parseList("  \n  ").isEmpty)
    }

    @Test("WebBook.exploreKinds：@js: 动态生成分类")
    func jsGenerated() {
        let source = BookSource(
            bookSourceUrl: "https://fixture.test",
            exploreUrl: "@js:'热门::/hot?page={{page}}&&' + '新书::/new'"
        )
        let book = WebBook(context: RuleEngineContext(http: MockHTTPClient()))
        let kinds = book.exploreKinds(source: source)
        #expect(kinds.map(\.title) == ["热门", "新书"])
        #expect(kinds[0].url == "/hot?page={{page}}")
        #expect(kinds[1].url == "/new")
    }

    @Test("WebBook.exploreKinds：<js> 包裹与夹具书源文本格式")
    func jsTagAndFixture() throws {
        let jsSource = BookSource(bookSourceUrl: "https://fixture.test", exploreUrl: "<js>'分类::/list?p={{page}}'</js>")
        let book = WebBook(context: RuleEngineContext(http: MockHTTPClient()))
        #expect(book.exploreKinds(source: jsSource).first?.title == "分类")

        let fixture = try Fixtures.source("sources/fixture_source.json")
        let kinds = book.exploreKinds(source: fixture)
        #expect(kinds.count == 1)
        #expect(kinds[0].title == "玄幻")
        #expect(kinds[0].url == "/explore/xuanhuan?page={{page}}")

        let empty = BookSource(bookSourceUrl: "https://x.test", exploreUrl: nil)
        #expect(book.exploreKinds(source: empty).isEmpty)
    }
}
