import Testing
import Foundation
import UIKit
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoRuleEngine
import LegadoNetwork

@MainActor
private final class BackgroundTaskProbe {
    var begins = 0
    var ends = 0
    var expiration: (() -> Void)?
}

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
        // 两个源返回同名同作者的书，按 Android 的 mergeItems 合并为 1 条。
        #expect(model.allResultBooks.count == 2)
        #expect(model.resultBooks.count == 1)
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
        #expect(model.resultBooks.count == 1)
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

    @Test("清空搜索词才退出搜索态，非空输入不重置")
    func queryDidChangeResetsOnlyWhenCleared() {
        let model = ExploreModel()
        model.query = "斗破"
        model.submittedQuery = "斗破"
        model.queryDidChange()
        #expect(model.submittedQuery == "斗破")

        model.query = "   "
        model.queryDidChange()
        #expect(model.submittedQuery.isEmpty)
        #expect(model.outcomes.isEmpty)
        #expect(!model.isSearching)
    }

    @Test("与安卓对齐：精准搜分四档排序并跨源合并同名同作者")
    func androidAlignedBucketsSortAndMerge() {
        let a = "https://a.test"
        let b = "https://b.test"
        func book(_ name: String, _ author: String, _ kind: String?, _ origin: String) -> SearchBook {
            SearchBook(
                bookUrl: "\(origin)/\(name)", origin: origin,
                originName: origin == a ? "A源" : "B源",
                name: name, author: author, kind: kind
            )
        }
        let model = ExploreModel()
        model.submittedQuery = "斗破"
        model.outcomes = [
            SourceSearchOutcome(
                sourceUrl: a, sourceName: "A源",
                books: [
                    book("斗破", "作者甲", nil, a),
                    book("斗破苍穹", "天蚕土豆", "玄幻", a),
                    book("天外飞仙", "某作者", "斗破同人", a),
                    book("斗破残卷", "某乙", nil, a),
                    book("凡人修仙传", "忘语", nil, a)
                ],
                errorMessage: nil, durationMilliseconds: 1
            ),
            SourceSearchOutcome(
                sourceUrl: b, sourceName: "B源",
                books: [
                    book("斗破", "作者甲", nil, b),
                    book("斗破苍穹", "天蚕土豆", "玄幻", b)
                ],
                errorMessage: nil, durationMilliseconds: 1
            )
        ]

        // 完全相等 → 分类含关键词 → 书名/作者含关键词；同一档内来源数多的排前面。
        #expect(model.resultBooks.map(\.name) == ["斗破", "天外飞仙", "斗破苍穹", "斗破残卷"])
        #expect(model.resultBooks[0].originCount == 2)
        #expect(model.resultBooks[0].origins == [a, b])
        #expect(model.resultBooks[2].originCount == 2)
        #expect(model.resultBooks[2].origins == [a, b])
        #expect(model.resultBooks[3].originCount == 1)
        // 「其它」档不参与精准过滤，但关闭过滤后按原顺序放在最后。
        #expect(model.allResultBooks.count == 5)
        #expect(model.allResultBooks.last?.name == "凡人修仙传")
        #expect(model.unmatchedResultCount == 1)
        model.filtersUnmatchedResults = false
        #expect(model.resultBooks.count == 5)
    }

    @Test("搜索过滤开关写入 AppSettings 并可跨启动解码")
    func filterPreferenceRoundTrip() throws {
        #expect(AppSettings().searchFilterUnmatchedResults)
        var settings = AppSettings()
        settings.searchFilterUnmatchedResults = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(decoded.searchFilterUnmatchedResults == false)

        // 旧版本 settings JSON 里没有该字段时取默认值 true。
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as! [String: Any]
        object.removeValue(forKey: "searchFilterUnmatchedResults")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(AppSettings.self, from: legacyData).searchFilterUnmatchedResults)
    }

    @Test("搜索期间申请后台执行时间，额度耗尽后可重新申请，结束后释放")
    func searchBackgroundKeeperLifecycle() async throws {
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

        let probe = BackgroundTaskProbe()
        let keeper = SearchBackgroundTaskKeeper(
            begin: { _, handler in
                probe.begins += 1
                probe.expiration = handler
                return UIBackgroundTaskIdentifier(rawValue: 5_000 + probe.begins)
            },
            end: { _ in probe.ends += 1 }
        )
        let model = ExploreModel(searchBackgroundKeeper: keeper)
        model.submitSearch("斗破", app: app)

        #expect(probe.begins == 1)
        #expect(keeper.isActive)

        // 模拟系统后台额度即将耗尽：必须调用 endBackgroundTask，否则 App 会被强杀。
        probe.expiration?()
        #expect(!keeper.isActive)
        #expect(probe.ends == 1)
        #expect(keeper.expirationCount == 1)

        // 回前台且搜索仍在进行 → 重新申请后台额度。
        model.renewSearchBackgroundTaskIfNeeded()
        #expect(probe.begins == 2)
        #expect(keeper.isActive)

        let finishDeadline = Date().addingTimeInterval(4)
        while model.isSearching && Date() < finishDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!model.isSearching)
        #expect(probe.ends == 2)
        #expect(!keeper.isActive)
    }

    @Test("取消搜索会立即释放后台执行时间")
    func cancelSearchStopsBackgroundKeeper() async throws {
        let searchData = Data(Self.searchHTML.utf8)
        let client = MockHTTPClient()
        await client.add(handler: { request in
            if request.url?.absoluteString.contains("slow.test") == true {
                try await Task.sleep(for: .seconds(5))
            }
            return HTTPResponse(url: request.url!, statusCode: 200, data: searchData)
        })
        let store = try LegadoStore.inMemory()
        try await store.saveBookSources([
            Self.searchSource(url: "https://slow.test", name: "慢源")
        ])
        let app = AppEnvironment(store: store, http: client)
        await app.refreshSources()

        let probe = BackgroundTaskProbe()
        let keeper = SearchBackgroundTaskKeeper(
            begin: { _, handler in
                probe.begins += 1
                probe.expiration = handler
                return UIBackgroundTaskIdentifier(rawValue: 6_000 + probe.begins)
            },
            end: { _ in probe.ends += 1 }
        )
        let model = ExploreModel(searchBackgroundKeeper: keeper)
        model.submitSearch("斗破", app: app)
        #expect(keeper.isActive)
        model.cancelSearch()
        #expect(!keeper.isActive)
        #expect(probe.ends == 1)
    }
}
