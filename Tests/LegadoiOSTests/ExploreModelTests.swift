import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoRuleEngine
import LegadoNetwork

@MainActor
struct ExploreModelTests {

    private static let searchHTML = """
    <html><body>
    <div class="book-item"><a href="/book/1"><h3>斗破苍穹</h3></a><span class="author">作者：天蚕土豆</span></div>
    <div class="book-item"><a href="/book/2"><h3>凡人修仙传</h3></a><span class="author">作者：忘语</span></div>
    </body></html>
    """

    private static func searchSource(url: String, name: String) -> BookSource {
        BookSource(
            bookSourceUrl: url,
            bookSourceName: name,
            searchUrl: "\(url)/search?q={{key}}&page={{page}}",
            ruleSearch: SearchRule(
                bookList: "class.book-item",
                name: "tag.h3@text",
                author: "class.author@text##作者：##",
                bookUrl: "tag.a@href"
            )
        )
    }

    @Test("多源搜索按 5 秒批量汇总结果，不等所有书源结束")
    func incrementalSearchResults() async throws {
        let searchData = Data(Self.searchHTML.utf8)
        let client = MockHTTPClient()
        await client.add(handler: { request in
            if request.url?.absoluteString.contains("slow.test") == true {
                try await Task.sleep(for: .seconds(7))
            }
            return HTTPResponse(url: request.url!, statusCode: 200, data: searchData)
        })
        let store = try LegadoStore.inMemory()
        try await store.saveBookSources([
            Self.searchSource(url: "https://fast.test", name: "快源"),
            Self.searchSource(url: "https://slow.test", name: "慢源")
        ])
        let app = AppEnvironment(store: store, http: client)
        await app.refreshSources()
        let model = ExploreModel()
        model.submitSearch("斗破", app: app)

        // 快源已经完成，但结果先进入 5 秒缓冲，不会每来一个源就刷新整个列表。
        let fastDeadline = Date().addingTimeInterval(3)
        while (model.progress?.completed ?? 0) == 0 && Date() < fastDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.progress?.completed == 1)
        #expect(model.isSearching)
        #expect(model.outcomes.isEmpty)
        #expect(model.resultBooks.isEmpty)

        // 5 秒定时刷新后，快源的结果已显示，而慢源仍在等待。
        let flushDeadline = Date().addingTimeInterval(6)
        while model.outcomes.isEmpty && Date() < flushDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.isSearching)
        #expect(model.outcomes.count == 1)
        #expect(model.outcomes.first?.sourceName == "快源")
        #expect(model.allResultBooks.count == 2)
        #expect(model.resultBooks.count == 1)
        #expect(model.unmatchedResultCount == 1)

        let finishDeadline = Date().addingTimeInterval(5)
        while model.isSearching && Date() < finishDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.isSearching == false)
        #expect(model.outcomes.map(\.sourceName) == ["快源", "慢源"])
        #expect(model.allResultBooks.count == 4)
        #expect(model.resultBooks.count == 2)
    }

    @Test("多源搜索结束时立即补上最后一批结果")
    func finalFlushIncludesAllResults() async throws {
        let searchData = Data(Self.searchHTML.utf8)
        let client = MockHTTPClient()
        await client.add(handler: { request in
            if request.url?.absoluteString.contains("slow.test") == true {
                try await Task.sleep(for: .seconds(1))
            }
            return HTTPResponse(url: request.url!, statusCode: 200, data: searchData)
        })
        let store = try LegadoStore.inMemory()
        try await store.saveBookSources([
            Self.searchSource(url: "https://fast.test", name: "快源"),
            Self.searchSource(url: "https://slow.test", name: "慢源")
        ])
        let app = AppEnvironment(store: store, http: client)
        await app.refreshSources()
        let model = ExploreModel()
        model.submitSearch("斗破", app: app)

        let finishDeadline = Date().addingTimeInterval(4)
        while model.isSearching && Date() < finishDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.isSearching == false)
        #expect(model.outcomes.map(\.sourceName) == ["快源", "慢源"])
        #expect(model.resultBooks.count == 2)
    }

    @Test("取消搜索时保留已缓冲的结果")
    func cancelFlushesBufferedResults() async throws {
        let searchData = Data(Self.searchHTML.utf8)
        let client = MockHTTPClient()
        await client.add(handler: { request in
            if request.url?.absoluteString.contains("slow.test") == true {
                try await Task.sleep(for: .seconds(7))
            }
            return HTTPResponse(url: request.url!, statusCode: 200, data: searchData)
        })
        let store = try LegadoStore.inMemory()
        try await store.saveBookSources([
            Self.searchSource(url: "https://fast.test", name: "快源"),
            Self.searchSource(url: "https://slow.test", name: "慢源")
        ])
        let app = AppEnvironment(store: store, http: client)
        await app.refreshSources()
        let model = ExploreModel()
        model.submitSearch("斗破", app: app)

        let fastDeadline = Date().addingTimeInterval(2)
        while (model.progress?.completed ?? 0) == 0 && Date() < fastDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.outcomes.isEmpty) // 还在 5 秒缓冲内
        model.cancelSearch()
        #expect(model.isSearching == false)
        #expect(model.outcomes.count == 1)
        #expect(model.resultBooks.count == 1)
    }

    @Test("搜索结果默认按书名/作者匹配度过滤，可关闭查看全部")
    func filtersUnmatchedSearchResults() async throws {
        let searchData = Data(Self.searchHTML.utf8)
        let client = MockHTTPClient()
        await client.add(handler: { request in
            HTTPResponse(url: request.url!, statusCode: 200, data: searchData)
        })
        let store = try LegadoStore.inMemory()
        try await store.saveBookSources([Self.searchSource(url: "https://a.test", name: "测试源")])
        let app = AppEnvironment(store: store, http: client)
        await app.refreshSources()
        let model = ExploreModel()
        model.submitSearch("斗破", app: app)

        let deadline = Date().addingTimeInterval(4)
        while model.isSearching && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.allResultBooks.count == 2)
        #expect(model.resultBooks.map(\.name) == ["斗破苍穹"])
        #expect(model.unmatchedResultCount == 1)

        model.filtersUnmatchedResults = false
        #expect(model.resultBooks.count == 2)
        #expect(model.unmatchedResultCount == 0)

        model.filtersUnmatchedResults = true
        model.submitSearch("忘语", app: app)
        let authorDeadline = Date().addingTimeInterval(4)
        while model.isSearching && Date() < authorDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.resultBooks.map(\.name) == ["凡人修仙传"])
        #expect(ExploreModel.normalizedSearchText(" 斗 破 ") == "斗破")
    }

    @Test("无可用书源时提交搜索给出提示且不进入搜索态")
    func searchWithoutSourcesShowsNotice() async throws {
        let app = AppEnvironment(store: try LegadoStore.inMemory())
        let model = ExploreModel()
        model.submitSearch("斗破苍穹", app: app)
        #expect(model.submittedQuery.isEmpty)
        #expect(model.isSearching == false)
        #expect(model.outcomes.isEmpty)
        #expect(model.searchNotice?.contains("书源") == true)
    }

    @Test("发现书源筛选：启用 + 允许发现 + 有 exploreUrl（Phase 9 起含 JS 单文件源）")
    func exploreSourceFiltering() {
        let good = BookSource(bookSourceUrl: "https://a.test", bookSourceName: "可用", exploreUrl: "玄幻::/x")
        let disabled = BookSource(bookSourceUrl: "https://b.test", bookSourceName: "禁用", enabled: false, exploreUrl: "玄幻::/x")
        let noExplore = BookSource(bookSourceUrl: "https://c.test", bookSourceName: "无发现")
        let jsSource = BookSource(bookSourceUrl: "https://d.test", bookSourceName: "JS", exploreUrl: "玄幻::/x", mainJs: "function search(){}")
        let notAllowed = BookSource(bookSourceUrl: "https://e.test", bookSourceName: "禁发现", enabledExplore: false, exploreUrl: "玄幻::/x")
        let result = ExploreModel.exploreSources(from: [good, disabled, noExplore, jsSource, notAllowed])
        #expect(result.map(\.bookSourceName) == ["可用", "JS"])
    }

    @Test("搜索历史写入、读取与清除")
    func searchHistoryRoundTrip() async throws {
        let store = try LegadoStore.inMemory()
        let app = AppEnvironment(store: store)
        let model = ExploreModel()
        try await store.addSearchHistory("凡人修仙传")
        try await store.addSearchHistory("  斗破苍穹  ")
        await model.loadHistory(app: app)
        #expect(Set(model.history) == ["凡人修仙传", "斗破苍穹"])
        await model.clearHistory(app: app)
        #expect(model.history.isEmpty)
        let remaining = try await store.searchHistory()
        #expect(remaining.isEmpty)
    }

    @Test("重置搜索会清空提交词与结果")
    func resetSearchClearsState() async throws {
        let app = AppEnvironment(store: try LegadoStore.inMemory())
        let model = ExploreModel()
        model.submittedQuery = "旧关键词"
        model.searchNotice = "已取消搜索"
        model.searchFilter = .failed
        model.resetSearch()
        #expect(model.submittedQuery.isEmpty)
        #expect(model.searchNotice == nil)
        #expect(model.outcomes.isEmpty)
        #expect(model.searchFilter == .results)
    }
}
