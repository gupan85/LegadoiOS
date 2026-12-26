import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore

@MainActor
struct RankingsTests {
    private final class MutableClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_800_000_000)

        var now: Date {
            lock.withLock { value }
        }

        func advance(_ seconds: TimeInterval) {
            lock.withLock { value = value.addingTimeInterval(seconds) }
        }
    }

    private actor CallRecorder {
        private(set) var sources: [BookSource] = []
        private(set) var urls: [String] = []

        func record(_ source: BookSource, _ url: String) {
            sources.append(source)
            urls.append(url)
        }
    }

    private actor AttemptCounter {
        private var count = 0

        func next() -> Int {
            count += 1
            return count
        }
    }

    private actor SwitchLoader {
        private var failing = false

        func setFailing(_ failing: Bool) {
            self.failing = failing
        }

        func load(source: BookSource, url: String) throws -> [SearchBook] {
            if failing { throw StubError() }
            return [Self.book(url)]
        }

        static func book(_ url: String) -> SearchBook {
            SearchBook(
                bookUrl: url, origin: "https://stub.test", originName: "stub",
                name: String(url.suffix(2)), author: "作者"
            )
        }
    }

    private struct StubError: LocalizedError {
        var errorDescription: String? { "测试网络失败" }
    }

    private actor Gate {
        private var continuations: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            await withCheckedContinuation { continuations.append($0) }
        }

        func open() {
            let pending = continuations
            continuations.removeAll()
            pending.forEach { $0.resume() }
        }
    }

    private actor StartSignal {
        private var started = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func markStarted() {
            started = true
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume() }
        }

        func waitStarted() async {
            if started { return }
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    private func sampleCatalog() -> PlatformRankingCatalog {
        let rule = ExploreRule(bookList: "li", name: "a@text", author: "span@text", bookUrl: "a@href")
        let p1 = PlatformRankingPlatform(
            id: "p1", name: "平台一", baseUrl: "https://p1.test", header: nil, ruleExplore: rule,
            rankings: [
                PlatformRanking(id: "r1", title: "榜一", url: "https://p1.test/r1"),
                PlatformRanking(id: "r2", title: "榜二", url: "https://p1.test/r2"),
            ]
        )
        let p2 = PlatformRankingPlatform(
            id: "p2", name: "平台二", baseUrl: "https://p2.test", header: #"{"Referer":"https://p2.test"}"#,
            ruleExplore: rule,
            rankings: [PlatformRanking(id: "r3", title: "榜三", url: "https://p2.test/r3")]
        )
        return PlatformRankingCatalog(version: 1, platforms: [p1, p2])
    }

    private func stubBook(_ name: String, url: String = "") -> SearchBook {
        SearchBook(
            bookUrl: url.isEmpty ? "https://stub.test/\(name)" : url,
            origin: "https://stub.test", originName: "stub", name: name, author: "作者"
        )
    }

    @Test("内置榜单目录：包含起点与晋江及可用规则，可合成发现书源")
    func bundledCatalogContainsPlatforms() throws {
        let catalog = PlatformRankingCatalog.bundled
        #expect(catalog.version >= 1)
        let qidian = try #require(catalog.platforms.first { $0.id == "qidian" })
        let jjwxc = try #require(catalog.platforms.first { $0.id == "jjwxc" })
        #expect(qidian.name == "起点")
        #expect(jjwxc.name == "晋江")
        for platform in catalog.platforms {
            #expect(!platform.rankings.isEmpty)
            #expect(platform.rankings.allSatisfy { $0.url.hasPrefix("https://") })
            #expect(!(platform.ruleExplore.bookList ?? "").isEmpty)
            #expect(!(platform.ruleExplore.name ?? "").isEmpty)
            #expect(!(platform.ruleExplore.bookUrl ?? "").isEmpty)
            let source = platform.bookSource
            #expect(source.bookSourceUrl == platform.baseUrl)
            #expect(source.bookSourceName == platform.name)
            #expect(source.header == platform.header)
            #expect(source.ruleExplore == platform.ruleExplore)
            #expect(source.exploreUrl == platform.rankings.map(\.url).joined(separator: "\n"))
        }
    }

    @Test("榜单加载、缓存命中与切换平台/榜单")
    func loadsAndCachesRankings() async throws {
        let clock = MutableClock()
        let recorder = CallRecorder()
        let loader: RankingsModel.Loader = { source, url in
            await recorder.record(source, url)
            return [SearchBook(
                bookUrl: url + "/1", origin: source.bookSourceUrl, originName: source.bookSourceName,
                name: "书" + url.suffix(2), author: "作者"
            )]
        }
        let model = RankingsModel(catalog: sampleCatalog(), now: { clock.now })
        #expect(model.selectedPlatformID == "p1")
        #expect(model.selectedRankingID == "r1")

        await model.loadIfNeeded(using: loader)?.value
        #expect(!model.isLoading)
        #expect(model.books.map(\.name) == ["书r1"])
        let firstURLs = await recorder.urls
        #expect(firstURLs == ["https://p1.test/r1"])

        await model.selectRanking("r2", using: loader)?.value
        #expect(model.books.map(\.name) == ["书r2"])

        // 切回已缓存的 r1：不发请求，直接用缓存结果。
        _ = model.selectRanking("r1", using: loader)
        #expect(model.books.map(\.name) == ["书r1"])
        #expect(model.errorMessage == nil)
        let cachedURLs = await recorder.urls
        #expect(cachedURLs == ["https://p1.test/r1", "https://p1.test/r2"])

        // 切换到平台二：选中其首个榜单，并使用该平台合成书源（含 header）。
        await model.selectPlatform("p2", using: loader)?.value
        #expect(model.selectedPlatformID == "p2")
        #expect(model.selectedRankingID == "r3")
        #expect(model.books.map(\.name) == ["书r3"])
        let recordedSources = await recorder.sources
        let lastSource = try #require(recordedSources.last)
        #expect(lastSource.bookSourceName == "平台二")
        #expect(lastSource.header == #"{"Referer":"https://p2.test"}"#)
        let p2URLs = await recorder.urls
        #expect(p2URLs.last == "https://p2.test/r3")

        // 切回平台一：默认选中 r1，命中缓存不重拉。
        let before = await recorder.urls.count
        _ = model.selectPlatform("p1", using: loader)
        #expect(model.selectedRankingID == "r1")
        #expect(model.books.map(\.name) == ["书r1"])
        let afterReturn = await recorder.urls.count
        #expect(afterReturn == before)

        // 缓存过期后重新拉取。
        clock.advance(RankingsModel.cacheTTL + 1)
        await model.selectRanking("r2", using: loader)?.value
        let afterExpiry = await recorder.urls.count
        #expect(afterExpiry == before + 1)
        #expect(model.books.map(\.name) == ["书r2"])
    }

    @Test("榜单结果统一截断为前 20 条")
    func truncatesToTop20() async throws {
        let loader: RankingsModel.Loader = { _, url in
            (1...30).map { index in
                SearchBook(
                    bookUrl: "\(url)/\(index)", origin: "https://stub.test", originName: "stub",
                    name: "第\(index)名", author: "作者"
                )
            }
        }
        let model = RankingsModel(catalog: sampleCatalog())
        await model.loadIfNeeded(using: loader)?.value
        #expect(model.books.count == RankingsModel.topLimit)
        #expect(model.books.first?.name == "第1名")
        #expect(model.books.last?.name == "第20名")
    }

    @Test("加载失败进入错误态，重试成功后恢复")
    func failureThenRetry() async throws {
        let counter = AttemptCounter()
        let loader: RankingsModel.Loader = { source, url in
            if await counter.next() == 1 { throw StubError() }
            return [SearchBook(
                bookUrl: url + "/1", origin: source.bookSourceUrl, originName: source.bookSourceName,
                name: "恢复", author: "作者"
            )]
        }
        let model = RankingsModel(catalog: sampleCatalog())
        await model.loadIfNeeded(using: loader)?.value
        #expect(model.errorMessage == "测试网络失败")
        #expect(model.books.isEmpty)
        #expect(!model.isLoading)

        await model.retry(using: loader)?.value
        #expect(model.errorMessage == nil)
        #expect(model.books.map(\.name) == ["恢复"])
        #expect(!model.isLoading)
    }

    @Test("强制刷新失败保留已有榜单内容并提示错误")
    func refreshFailureKeepsBooks() async throws {
        let stub = SwitchLoader()
        let loader: RankingsModel.Loader = { source, url in
            try await stub.load(source: source, url: url)
        }
        let model = RankingsModel(catalog: sampleCatalog())
        await model.loadIfNeeded(using: loader)?.value
        #expect(model.books.count == 1)

        await stub.setFailing(true)
        await model.refresh(using: loader)
        #expect(model.books.count == 1)
        #expect(model.errorMessage == "测试网络失败")
        #expect(!model.isRefreshing)
        #expect(!model.isLoading)

        // 刷新成功后错误提示清除并更新内容。
        await stub.setFailing(false)
        await model.refresh(using: loader)
        #expect(model.errorMessage == nil)
        #expect(model.books.count == 1)
    }

    @Test("切换榜单后，旧榜单的迟到结果不会覆盖新选择")
    func staleResponseIsIgnored() async throws {
        let gate = Gate()
        let signal = StartSignal()
        let loader: RankingsModel.Loader = { _, url in
            if url.hasSuffix("/r1") {
                await signal.markStarted()
                await gate.wait()
                return [SearchBook(bookUrl: url, origin: "https://stub.test", originName: "stub", name: "旧榜", author: "作者")]
            }
            return [SearchBook(bookUrl: url, origin: "https://stub.test", originName: "stub", name: "新榜", author: "作者")]
        }
        let model = RankingsModel(catalog: sampleCatalog())
        let slowTask = model.loadIfNeeded(using: loader)
        await signal.waitStarted()

        await model.selectRanking("r2", using: loader)?.value
        #expect(model.books.map(\.name) == ["新榜"])

        await gate.open()
        await slowTask?.value
        #expect(model.selectedRankingID == "r2")
        #expect(model.books.map(\.name) == ["新榜"])
    }

    @Test("榜单→发现页搜索桥：只在有内容时写入，且消费一次即清空")
    func exploreSearchBridgeConsumesOnce() {
        let bridge = ExploreSearchBridge()
        #expect(bridge.pendingKeyword == nil)

        bridge.requestSearch(keyword: "   ")
        #expect(bridge.pendingKeyword == nil)

        bridge.requestSearch(keyword: "  玄鉴仙族 ")
        #expect(bridge.pendingKeyword == "玄鉴仙族")
        #expect(bridge.consumePendingKeyword() == "玄鉴仙族")
        #expect(bridge.pendingKeyword == nil)
        #expect(bridge.consumePendingKeyword() == nil)
    }
}
