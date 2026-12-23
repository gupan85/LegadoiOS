import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoReader

@Suite("Phase 4 书内搜索", .serialized)
@MainActor
struct Phase4SearchTests {

    private func makeEnvironment() async throws -> (app: AppEnvironment, path: String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-phase4search-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("test.db").path
        let store = try LegadoStore(path: path)
        let app = AppEnvironment(store: store)
        await app.refreshBooks()
        await app.refreshReplaceRules()
        return (app, path)
    }

    private func sampleBook(in app: AppEnvironment) async throws -> Book {
        try await app.importLocalBook(data: Data(LocalBookImporter.uiTestSampleText().utf8), fileName: "测试样书.txt")
    }

    private func waitUntil(timeout: TimeInterval = 8, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                Issue.record("等待条件超时")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("全书搜索、片段、跨章跳转与页内搜索高亮")
    func searchAllAndJump() async throws {
        let (app, _) = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        #expect(model.searchResultCount == 0)
        #expect(model.searchPhase == .idle)

        model.searchQuery = "薄雾"
        await model.performSearch()
        #expect(model.searchPhase == .finished)
        #expect(model.searchResultCount == 32)
        #expect(Set(model.searchResults.map(\.chapterIndex)) == Set(0..<12))
        let chapterOrder = model.searchResults.map(\.chapterIndex)
        #expect(chapterOrder == chapterOrder.sorted())
        #expect(model.searchElapsedMilliseconds >= 0)
        #expect(model.searchPhase.isSearching == false)

        let first = try #require(model.searchResults.first)
        #expect(first.chapterIndex == 0)
        #expect(first.matchedText == "薄雾")
        #expect(first.chapterTitle.contains("山雨欲来"))
        #expect((first.snippet as NSString).substring(
            with: NSRange(location: first.snippetMatchOffset, length: first.snippetMatchLength)
        ) == "薄雾")

        // 跨章跳转：到第 2 章命中位置，叠加高亮更新并切章
        let target = try #require(model.searchResults.first(where: { $0.chapterIndex == 1 }))
        let versionBefore = model.imageVersion
        model.jumpToSearchMatch(target)
        try await waitUntil { model.chapterIndex == 1 && model.state == .ready && !model.isPaginating }
        #expect(model.chapterIndex == 1)
        #expect(model.searchActiveMatch == target)
        #expect(model.imageVersion > versionBefore)
        let expectedPage = TextChapterLayout(plan: model.plan).pageIndex(forChapterPosition: target.position, in: model.pages)
        #expect(model.pageIndex == min(max(0, expectedPage), model.pages.count - 1))
        #expect(model.currentPage?.text.contains("薄雾") == true)

        // 同章跳转：跳转到本章最后一条结果所在页
        let inChapter = model.searchResults.filter { $0.chapterIndex == 1 }
        #expect(inChapter.count == 4)
        let lastInChapter = try #require(inChapter.last)
        model.jumpToSearchMatch(lastInChapter)
        let lastPage = TextChapterLayout(plan: model.plan).pageIndex(forChapterPosition: lastInChapter.position, in: model.pages)
        #expect(model.pageIndex == min(max(0, lastPage), model.pages.count - 1))
        #expect(model.searchActiveMatch == lastInChapter)

        // 清空搜索：结果/高亮一起移除
        let versionBeforeClear = model.imageVersion
        model.clearSearch()
        #expect(model.searchQuery.isEmpty)
        #expect(model.searchResults.isEmpty)
        #expect(model.searchPhase == .idle)
        #expect(model.searchActiveMatch == nil)
        #expect(model.imageVersion > versionBeforeClear)
    }

    @Test("替换净化开关、正则、范围（向后/向前）与输入校验")
    func replaceRegexScopeAndValidation() async throws {
        let (app, _) = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        _ = try await app.saveReplaceRule(ReplaceRule(
            id: 0, name: "薄雾改晨雾", pattern: "薄雾", replacement: "晨雾",
            isRegex: false, scope: "测试样书", scopeTitle: false, scopeContent: true
        ))
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)

        // 替换关：原文「晨雾」不存在；替换开：净化后命中 32 处
        model.searchQuery = "晨雾"
        model.searchUsesReplaceRule = false
        await model.performSearch()
        #expect(model.searchPhase == .finished)
        #expect(model.searchResultCount == 0)
        model.searchUsesReplaceRule = true
        await model.performSearch()
        #expect(model.searchResultCount == 32)
        #expect(model.searchResults.allSatisfy { $0.matchedText == "晨雾" })

        // 正则：薄雾后 0-25 个字符内出现「脚步」
        model.searchUsesReplaceRule = false
        model.searchIsRegex = true
        model.searchQuery = "薄雾.{0,25}脚步"
        await model.performSearch()
        #expect(model.searchPhase == .finished)
        #expect(model.searchResultCount == 32)
        #expect(model.searchResults.allSatisfy { $0.isRegex && $0.length > 2 })

        // 非法正则 → 失败提示且清空结果
        model.searchQuery = "("
        await model.performSearch()
        if case .failed(let message) = model.searchPhase {
            #expect(message.contains("正则表达式无效"))
        } else {
            Issue.record("非法正则应进入失败状态")
        }
        #expect(model.searchResults.isEmpty)

        // 空关键词 → 校验失败
        model.searchIsRegex = false
        model.searchQuery = "   "
        await model.performSearch()
        if case .failed(let message) = model.searchPhase {
            #expect(message == "请输入搜索内容")
        } else {
            Issue.record("空关键词应校验失败")
        }

        // 跳转到第 6 章正文偏移 500，固定锚点后分别向后/向前搜索
        model.searchQuery = "薄雾"
        model.searchScope = .all
        model.jumpToChapter(5, position: 500)
        try await waitUntil { model.chapterIndex == 5 && model.state == .ready && !model.isPaginating }
        let anchorPosition = model.currentAnchorPosition

        model.searchScope = .down
        await model.performSearch()
        let down = model.searchResults
        #expect(!down.isEmpty)
        #expect(down.allSatisfy {
            $0.chapterIndex > 5 || ($0.chapterIndex == 5 && $0.position >= anchorPosition)
        })
        #expect(down.map(\.chapterIndex) == down.map(\.chapterIndex).sorted())
        #expect(down.last?.chapterIndex == 11)

        model.searchScope = .up
        await model.performSearch()
        let up = model.searchResults
        #expect(!up.isEmpty)
        #expect(up.allSatisfy {
            $0.chapterIndex < 5 || ($0.chapterIndex == 5 && $0.position <= anchorPosition)
        })
        #expect(up.map(\.chapterIndex) == up.map(\.chapterIndex).sorted(by: >))
        #expect(up.last?.chapterIndex == 0)
        #expect(up.count + down.count <= 32)
    }
}
