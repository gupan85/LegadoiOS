import Foundation
import Observation
import LegadoCore
import LegadoRuleEngine

/// 榜单页状态机：平台/榜单选择、加载状态、失败重试与按榜单的内存缓存（TTL 1 天）。
@MainActor
@Observable
final class RankingsModel {
    typealias Loader = @Sendable (BookSource, String) async throws -> [SearchBook]

    private enum LoadOutcome: Sendable {
        case success([SearchBook])
        case failure(String)
        case cancelled
    }

    struct CacheEntry {
        let books: [SearchBook]
        let fetchedAt: Date
    }

    static let cacheTTL: TimeInterval = 24 * 60 * 60
    /// 各平台榜单统一只保留前 20 名；晋江榜单页一次返回 200 条，展示与缓存都截断。
    static let topLimit = 20

    let catalog: PlatformRankingCatalog

    private(set) var selectedPlatformID: String
    private(set) var selectedRankingID: String
    private(set) var books: [SearchBook] = []
    /// 当前榜单没有可展示内容、正在首次加载/切换加载。
    private(set) var isLoading = false
    /// 已有内容时的强制刷新（下拉刷新/刷新按钮）。
    private(set) var isRefreshing = false
    private(set) var errorMessage: String?

    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var cache: [String: CacheEntry] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(catalog: PlatformRankingCatalog = .bundled, now: @escaping @Sendable () -> Date = { Date() }) {
        self.catalog = catalog
        self.now = now
        let platform = catalog.platforms.first
        selectedPlatformID = platform?.id ?? ""
        selectedRankingID = platform?.rankings.first?.id ?? ""
    }

    var platforms: [PlatformRankingPlatform] { catalog.platforms }

    var rankings: [PlatformRanking] { selectedPlatform?.rankings ?? [] }

    var selectedPlatform: PlatformRankingPlatform? {
        catalog.platforms.first { $0.id == selectedPlatformID }
    }

    var selectedRanking: PlatformRanking? {
        selectedPlatform?.rankings.first { $0.id == selectedRankingID }
    }

    private var cacheKey: String { "\(selectedPlatformID)|\(selectedRankingID)" }

    /// 首次进入页面：命中新鲜缓存直接展示，否则拉取当前榜单。
    /// 返回加载任务仅供测试等待；界面侧按 `@discardableResult` 忽略。
    @discardableResult
    func loadIfNeeded(using loader: @escaping Loader) -> Task<Void, Never>? {
        guard !platforms.isEmpty, !isLoading, !isRefreshing else { return nil }
        if let cached = freshCache() {
            books = cached.books
            errorMessage = nil
            return nil
        }
        return startLoad(loader: loader)
    }

    @discardableResult
    func selectPlatform(_ id: String, using loader: @escaping Loader) -> Task<Void, Never>? {
        guard id != selectedPlatformID, let platform = catalog.platforms.first(where: { $0.id == id }) else { return nil }
        selectedPlatformID = id
        selectedRankingID = platform.rankings.first?.id ?? ""
        return switchSelection(loader: loader)
    }

    @discardableResult
    func selectRanking(_ id: String, using loader: @escaping Loader) -> Task<Void, Never>? {
        guard id != selectedRankingID, rankings.contains(where: { $0.id == id }) else { return nil }
        selectedRankingID = id
        return switchSelection(loader: loader)
    }

    @discardableResult
    func retry(using loader: @escaping Loader) -> Task<Void, Never>? {
        startLoad(loader: loader)
    }

    /// 下拉刷新 / 刷新按钮：绕过缓存强制重拉当前榜单，失败时保留已有内容并给错误提示。
    /// 与切换榜单共用同一个可取消任务：刷新途中切榜或再次刷新会取消旧请求，不留下垃圾流量。
    func refresh(using loader: @escaping Loader) async {
        guard let platform = selectedPlatform, let ranking = selectedRanking else { return }
        loadTask?.cancel()
        generation += 1
        let gen = generation
        let key = cacheKey
        errorMessage = nil
        if books.isEmpty { isLoading = true } else { isRefreshing = true }
        let source = platform.bookSource
        let url = ranking.url
        let task = Task { [weak self] in
            let outcome = await Self.fetch(loader, source: source, url: url)
            guard let self, !Task.isCancelled, self.generation == gen else { return }
            self.finish(outcome, key: key)
        }
        loadTask = task
        await task.value
    }

    private func switchSelection(loader: @escaping Loader) -> Task<Void, Never>? {
        // 作废在途请求，避免旧榜单结果覆盖新选择。
        loadTask?.cancel()
        loadTask = nil
        generation += 1
        books = []
        errorMessage = nil
        isLoading = false
        isRefreshing = false
        if let cached = freshCache() {
            books = cached.books
            return nil
        }
        return startLoad(loader: loader)
    }

    private func freshCache() -> CacheEntry? {
        guard let entry = cache[cacheKey], now().timeIntervalSince(entry.fetchedAt) < Self.cacheTTL else { return nil }
        return entry
    }

    @discardableResult
    private func startLoad(loader: @escaping Loader) -> Task<Void, Never>? {
        guard let platform = selectedPlatform, let ranking = selectedRanking else { return nil }
        loadTask?.cancel()
        generation += 1
        let gen = generation
        let key = cacheKey
        errorMessage = nil
        isLoading = true
        isRefreshing = false
        let source = platform.bookSource
        let url = ranking.url
        let task = Task { [weak self] in
            let outcome = await Self.fetch(loader, source: source, url: url)
            guard let self, !Task.isCancelled, self.generation == gen else { return }
            self.finish(outcome, key: key)
        }
        loadTask = task
        return task
    }

    nonisolated private static func fetch(
        _ loader: Loader, source: BookSource, url: String
    ) async -> LoadOutcome {
        do {
            return .success(try await loader(source, url))
        } catch is CancellationError {
            return .cancelled
        } catch {
            if (error as? URLError)?.code == .cancelled { return .cancelled }
            let message = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            return .failure(message)
        }
    }

    private func finish(_ outcome: LoadOutcome, key: String) {
        isLoading = false
        isRefreshing = false
        switch outcome {
        case .success(let books):
            let top = Array(Self.dedupe(books).prefix(Self.topLimit))
            self.books = top
            errorMessage = nil
            cache[key] = CacheEntry(books: top, fetchedAt: now())
        case .failure(let message):
            errorMessage = message
        case .cancelled:
            break
        }
    }

    private static func dedupe(_ books: [SearchBook]) -> [SearchBook] {
        var seen = Set<String>()
        return books.filter { seen.insert($0.bookUrl).inserted }
    }
}
