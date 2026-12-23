import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoRuleEngine

@MainActor
struct ExploreModelTests {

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
