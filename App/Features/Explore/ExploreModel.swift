import Foundation
import Observation
import LegadoCore
import LegadoRuleEngine

/// 发现页状态机：多源并发搜索（进度/取消/失败重试/历史）+ 分类发现（分页）。
@MainActor
@Observable
final class ExploreModel {
    enum SearchFilter: String, CaseIterable, Identifiable {
        case results, failed

        var id: String { rawValue }
    }

    // MARK: - 搜索状态

    var query = ""
    var submittedQuery = ""
    var isSearching = false
    var isRetrying = false
    var progress: SearchProgress?
    var outcomes: [SourceSearchOutcome] = [] {
        didSet { outcomeRevision &+= 1 }
    }
    var searchFilter: SearchFilter = .results
    /// 只显示书名或作者包含搜索词的条目（部分书源搜不到时会返回推荐/模糊列表）。
    var filtersUnmatchedResults = true
    var history: [String] = []
    /// 搜索未能开始/被取消时的提示文案。
    var searchNotice: String?

    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var outcomeFlushTask: Task<Void, Never>?
    @ObservationIgnored private var progressTickTask: Task<Void, Never>?
    @ObservationIgnored private let searchBackgroundKeeper: SearchBackgroundTaskKeeper
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var outcomeInbox: SearchOutcomeInbox?
    @ObservationIgnored private var progressMailbox: SearchProgressMailbox?
    @ObservationIgnored private var currentSearchMode: SearchMode = .replace
    @ObservationIgnored private var currentSourceOrder: [String: Int] = [:]

    @ObservationIgnored private var outcomeRevision = 0
    @ObservationIgnored private var resultCache: ResultCache?
    private struct ResultCache {
        let key: String
        let all: [SearchBook]
        let filtered: [SearchBook]
    }

    // MARK: - 发现状态

    var selectedSourceUrl: String?
    var kinds: [ExploreKind] = []
    var selectedKind: ExploreKind?
    var books: [SearchBook] = []
    var page = 0
    var isLoading = false
    var isLoadingMore = false
    var hasMore = true
    var exploreError: String?
    var loadMoreError: String?

    @ObservationIgnored private var exploreTask: Task<Void, Never>?
    @ObservationIgnored private var exploreGeneration = 0

    init(searchBackgroundKeeper: SearchBackgroundTaskKeeper = SearchBackgroundTaskKeeper()) {
        self.searchBackgroundKeeper = searchBackgroundKeeper
    }

    // MARK: - 派生数据

    var allResultBooks: [SearchBook] { cachedResults.all }
    var resultBooks: [SearchBook] { cachedResults.filtered }
    var unmatchedResultCount: Int { cachedResults.all.count - cachedResults.filtered.count }

    /// 结果列表每次界面刷新都会被重新读取（进度更新也会触发 body 重算），
    /// 所以过滤/合并结果必须缓存，不能每次刷新都遍历上万个 SearchBook。
    private var cachedResults: ResultCache {
        _ = outcomes // 注册 Observation 依赖，结果变化时界面才会重读
        let key = "\(outcomeRevision)#\(filtersUnmatchedResults)#\(submittedQuery)"
        if let cache = resultCache, cache.key == key { return cache }
        let books = outcomes.flatMap(\.books)
        let query = Self.normalizedSearchText(submittedQuery)
        let all = Self.mergedResults(from: books, query: query, includeOther: true)
        let filtered: [SearchBook]
        if filtersUnmatchedResults, !query.isEmpty {
            // mergedResults(includeOther:true) 的前三档与 includeOther:false 完全一致且顺序相同，
            // 直接去掉「其它」档即可，省掉第二次全量分桶/折叠计算。
            filtered = all.filter { Self.matchBucket(for: $0, query: query) != .other }
        } else {
            filtered = all
        }
        let cache = ResultCache(key: key, all: all, filtered: filtered)
        resultCache = cache
        return cache
    }
    var successCount: Int { outcomes.filter(\.isSuccess).count }
    var failedOutcomes: [SourceSearchOutcome] { outcomes.filter { !$0.isSuccess } }

    /// 可用于发现的书源：启用、允许发现且配置了 exploreUrl（Phase 9 起包含 JS 单文件源，走 `JsSourceBook.explore`）。
    static func exploreSources(from sources: [BookSource]) -> [BookSource] {
        sources.filter { $0.enabled && $0.enabledExplore && $0.hasExplore }
    }

    static func normalizedSearchText(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: .current)
            .filter { !$0.isWhitespace }
    }

    private struct MergeKey: Hashable {
        let name: String
        let author: String
    }

    private enum MatchBucket: Int {
        case equal, tag, contains, other
    }

    private static func matchBucket(for book: SearchBook, query: String) -> MatchBucket {
        let name = normalizedSearchText(book.name)
        let author = normalizedSearchText(book.author)
        if name == query || author == query { return .equal }
        if let kind = book.kind, normalizedSearchText(kind).contains(query) { return .tag }
        if name.contains(query) || author.contains(query) { return .contains }
        return .other
    }

    /// 对齐 Android `SearchModel.mergeItems`：同名同作者跨源合并 origins，
    /// 精准匹配的四档按「完全相等 → 分类 → 书名/作者包含 → 其它」排序；
    /// 前三档内按来源数稳定降序，其它档保持来源顺序。
    /// `includeOther == false` 即精准搜索（把其它档在进入合并前就丢掉）。
    static func mergedResults(from books: [SearchBook], query: String, includeOther: Bool) -> [SearchBook] {
        var buckets = Array(repeating: [SearchBook](), count: 4)
        var indexMaps = Array(repeating: [MergeKey: Int](), count: 4)
        for sourceBook in books {
            let bucket = matchBucket(for: sourceBook, query: query).rawValue
            if bucket == 3, !includeOther { continue }
            var book = sourceBook
            if book.origins.isEmpty { book.origins = [book.origin] }
            let key = MergeKey(name: book.name, author: book.author)
            if let index = indexMaps[bucket][key] {
                if !buckets[bucket][index].origins.contains(book.origin) {
                    buckets[bucket][index].origins.append(book.origin)
                }
            } else {
                indexMaps[bucket][key] = buckets[bucket].count
                buckets[bucket].append(book)
            }
        }
        var merged: [SearchBook] = []
        for bucket in 0..<3 {
            merged.append(contentsOf: sortedByOriginCount(buckets[bucket]))
        }
        if includeOther { merged.append(contentsOf: buckets[3]) }
        return merged
    }

    private static func sortedByOriginCount(_ books: [SearchBook]) -> [SearchBook] {
        books.enumerated().sorted { lhs, rhs in
            if lhs.element.originCount != rhs.element.originCount {
                return lhs.element.originCount > rhs.element.originCount
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// 把 AppSettings 中持久化的过滤开关读入当前搜索状态。
    func loadFilterPreference(app: AppEnvironment) {
        filtersUnmatchedResults = app.settings.searchFilterUnmatchedResults
    }

    /// 更新过滤开关并写回 AppSettings，跨启动保留选择。
    func setFiltersUnmatchedResults(_ enabled: Bool, app: AppEnvironment) {
        filtersUnmatchedResults = enabled
        if app.settings.searchFilterUnmatchedResults != enabled {
            app.updateSettings { $0.searchFilterUnmatchedResults = enabled }
        }
    }

    // MARK: - 搜索历史

    func loadHistory(app: AppEnvironment) async {
        history = (try? await app.store?.searchHistory()) ?? []
    }

    func clearHistory(app: AppEnvironment) async {
        try? await app.store?.clearSearchHistory()
        history = []
    }

    // MARK: - 搜索

    func submitSearch(_ keyword: String, app: AppEnvironment, recordsHistory: Bool = true) {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        query = key
        let sources = SearchService.searchableSources(from: app.bookSources)
        guard !sources.isEmpty else {
            searchNotice = "还没有可用于搜索的书源，请先在「我的 → 书源管理」导入书源。"
            return
        }
        searchNotice = nil
        submittedQuery = key
        searchFilter = .results
        if recordsHistory {
            Task { [self] in
                try? await app.store?.addSearchHistory(key)
                await self.loadHistory(app: app)
            }
        }
        runSearch(keyword: key, sources: sources, app: app, mode: .replace)
    }

    /// 仅重试失败的书源，成功结果保留。
    func retryFailed(app: AppEnvironment) {
        let failed = failedOutcomes.compactMap { app.source(for: $0.sourceUrl) }
        let sources = SearchService.searchableSources(from: failed)
        guard !sources.isEmpty, !isSearching else { return }
        runSearch(keyword: submittedQuery, sources: sources, app: app, mode: .mergeFailed)
    }

    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        outcomeFlushTask?.cancel()
        outcomeFlushTask = nil
        progressTickTask?.cancel()
        progressTickTask = nil
        searchBackgroundKeeper.stop()
        flushPendingOutcomes()
        outcomeInbox = nil
        progressMailbox = nil
        searchGeneration += 1
        isSearching = false
        isRetrying = false
        progress = nil
        if outcomes.isEmpty {
            searchNotice = "已取消搜索"
        }
    }

    /// 搜索框内容变化：清空输入即退出搜索态回到发现页（观察由独立子视图触发，避免整页随按键重算）。
    func queryDidChange() {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !submittedQuery.isEmpty else { return }
        resetSearch()
    }

    func resetSearch() {
        searchTask?.cancel()
        searchTask = nil
        outcomeFlushTask?.cancel()
        outcomeFlushTask = nil
        progressTickTask?.cancel()
        progressTickTask = nil
        searchBackgroundKeeper.stop()
        outcomeInbox?.clear()
        outcomeInbox = nil
        progressMailbox = nil
        searchGeneration += 1
        submittedQuery = ""
        outcomes = []
        progress = nil
        isSearching = false
        isRetrying = false
        searchFilter = .results
        searchNotice = nil
    }

    private enum SearchMode: Sendable { case replace, mergeFailed }

    private func runSearch(keyword: String, sources: [BookSource], app: AppEnvironment, mode: SearchMode) {
        searchTask?.cancel()
        outcomeFlushTask?.cancel()
        outcomeFlushTask = nil
        progressTickTask?.cancel()
        progressTickTask = nil
        searchBackgroundKeeper.stop()
        searchGeneration += 1
        let generation = searchGeneration
        let inbox = SearchOutcomeInbox()
        let mailbox = SearchProgressMailbox()
        outcomeInbox = inbox
        progressMailbox = mailbox
        isSearching = true
        isRetrying = mode == .mergeFailed
        searchNotice = nil
        progress = SearchProgress(completed: 0, total: sources.count, found: 0, lastSourceName: "", lastError: nil)
        if mode == .replace {
            outcomes = []
        }
        let baseOutcomes = outcomes
        let sourceOrder = Dictionary(uniqueKeysWithValues: sources.enumerated().map { ($1.bookSourceUrl, $0) })
        currentSearchMode = mode
        currentSourceOrder = sourceOrder
        let webBook = app.webBook
        // 让搜索在切到后台后还能利用系统给的临时后台时间继续跑一小段。
        searchBackgroundKeeper.start()

        searchTask = Task {
            let results = await SearchService.search(
                keyword: keyword,
                sources: sources,
                webBook: webBook,
                // 回调可能来自后台执行器：只写入线程安全信箱，不在这里创建 Task 或改 @Observable 状态。
                onOutcome: { outcome in
                    inbox.append(outcome)
                },
                onProgress: { update in
                    mailbox.set(update)
                }
            )
            guard self.searchGeneration == generation, !Task.isCancelled else { return }
            self.outcomeFlushTask?.cancel()
            self.outcomeFlushTask = nil
            self.progressTickTask?.cancel()
            self.progressTickTask = nil
            self.outcomeInbox?.clear()
            self.outcomeInbox = nil
            self.progressMailbox = nil
            switch mode {
            case .replace:
                self.outcomes = results
            case .mergeFailed:
                self.outcomes = Self.mergeRetried(base: baseOutcomes, retried: results)
            }
            self.isSearching = false
            self.isRetrying = false
            self.progress = nil
            self.searchBackgroundKeeper.stop()
        }

        // 进度每 250ms 最多发布一次：1879 个书源不会再产生 1879 次 @Observable 通知（每秒上百次 -> 每秒 4 次）。
        progressTickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                guard self.searchGeneration == generation, self.isSearching else { return }
                if let latest = mailbox.take(), latest != self.progress {
                    self.progress = latest
                }
            }
        }

        // 每 5 秒把这段时间攒下的结果批量并入界面，避免每一个书源返回都触发整个结果列表重算。
        outcomeFlushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                guard self.searchGeneration == generation, self.isSearching else { return }
                self.flushPendingOutcomes()
            }
        }
    }

    /// 把缓冲中的搜索结果并入展示；搜索结束/取消时会立即调用，保证不丢最后一批。
    private func flushPendingOutcomes() {
        guard let outcomeInbox else { return }
        let batch = outcomeInbox.drain()
        guard !batch.isEmpty else { return }
        switch currentSearchMode {
        case .replace:
            outcomes.append(contentsOf: batch)
            // 与 SearchService 的最终返回顺序（候选书源顺序）保持一致，避免完成时列表整体跳序。
            outcomes.sort { (currentSourceOrder[$0.sourceUrl] ?? Int.max) < (currentSourceOrder[$1.sourceUrl] ?? Int.max) }
        case .mergeFailed:
            for outcome in batch {
                if let index = outcomes.firstIndex(where: { $0.sourceUrl == outcome.sourceUrl }) {
                    outcomes[index] = outcome
                } else {
                    outcomes.append(outcome)
                }
            }
        }
    }

    /// 从后台回到前台且搜索还在跑时，重新申请后台额度（上次的额度可能已耗尽）。
    func renewSearchBackgroundTaskIfNeeded() {
        guard isSearching else { return }
        searchBackgroundKeeper.start()
    }

    private static func mergeRetried(base: [SourceSearchOutcome], retried: [SourceSearchOutcome]) -> [SourceSearchOutcome] {
        let byURL = Dictionary(uniqueKeysWithValues: retried.map { ($0.sourceUrl, $0) })
        var merged: [SourceSearchOutcome] = []
        var consumed = Set<String>()
        for outcome in base {
            if let replacement = byURL[outcome.sourceUrl], !outcome.isSuccess {
                merged.append(replacement)
                consumed.insert(outcome.sourceUrl)
            } else {
                merged.append(outcome)
            }
        }
        for outcome in retried where !consumed.contains(outcome.sourceUrl) {
            merged.append(outcome)
        }
        return merged
    }

    // MARK: - 发现

    /// 书源列表变化后同步发现状态：保持仍有效的选择，否则自动选第一个可用书源。
    func syncExploreSources(app: AppEnvironment) {
        let sources = app.exploreSources
        if let selected = selectedSourceUrl, let source = sources.first(where: { $0.bookSourceUrl == selected }) {
            if kinds.isEmpty && !isLoading {
                selectSource(source, app: app)
            }
            return
        }
        selectedSourceUrl = nil
        kinds = []
        selectedKind = nil
        books = []
        if let first = sources.first {
            selectSource(first, app: app)
        }
    }

    func selectSource(_ source: BookSource, app: AppEnvironment) {
        exploreTask?.cancel()
        exploreGeneration += 1
        let generation = exploreGeneration
        selectedSourceUrl = source.bookSourceUrl
        selectedKind = nil
        kinds = []
        books = []
        page = 0
        hasMore = true
        exploreError = nil
        loadMoreError = nil
        isLoading = true
        isLoadingMore = false
        let webBook = app.webBook

        exploreTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                webBook.exploreKinds(source: source)
            }.value
            guard let self, self.exploreGeneration == generation, !Task.isCancelled else { return }
            self.kinds = loaded
            if let first = loaded.first(where: { !($0.url ?? "").isEmpty }) {
                self.selectedKind = first
                self.loadExplore(reset: true, app: app)
            } else {
                self.isLoading = false
                self.exploreError = "该来源没有可用的发现分类"
            }
        }
    }

    func selectKind(_ kind: ExploreKind, app: AppEnvironment) {
        guard kind.id != selectedKind?.id else { return }
        selectedKind = kind
        loadExplore(reset: true, app: app)
    }

    func loadMore(app: AppEnvironment) {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        loadExplore(reset: false, app: app)
    }

    func retryExplore(app: AppEnvironment) {
        if let url = selectedSourceUrl, let source = app.source(for: url), kinds.isEmpty {
            selectSource(source, app: app)
        } else {
            loadExplore(reset: true, app: app)
        }
    }

    private func loadExplore(reset: Bool, app: AppEnvironment) {
        guard let sourceUrl = selectedSourceUrl,
              let source = app.source(for: sourceUrl),
              let kind = selectedKind,
              let url = kind.url, !url.isEmpty else { return }

        if reset {
            exploreTask?.cancel()
            exploreGeneration += 1
            page = 0
            books = []
            hasMore = true
            exploreError = nil
            loadMoreError = nil
            isLoading = true
            isLoadingMore = false
        } else {
            guard !isLoadingMore, hasMore else { return }
            loadMoreError = nil
            isLoadingMore = true
        }

        let generation = exploreGeneration
        let nextPage = reset ? 1 : page + 1
        let webBook = app.webBook

        exploreTask = Task { [weak self] in
            do {
                let result = try await webBook.explore(source: source, url: url, page: nextPage)
                guard let self, self.exploreGeneration == generation, !Task.isCancelled else { return }
                if reset {
                    self.books = Self.dedupe(result)
                    self.page = 1
                    self.hasMore = !result.isEmpty
                    self.isLoading = false
                } else {
                    let existing = Set(self.books.map(\.bookUrl))
                    let fresh = result.filter { !existing.contains($0.bookUrl) }
                    self.books.append(contentsOf: fresh)
                    self.page = nextPage
                    self.hasMore = !fresh.isEmpty
                    self.isLoadingMore = false
                }
            } catch {
                guard let self, self.exploreGeneration == generation, !Task.isCancelled else { return }
                if error is CancellationError { return }
                let message = (error as? LegadoError)?.userMessage ?? error.localizedDescription
                if reset {
                    self.exploreError = message
                    self.isLoading = false
                } else {
                    self.loadMoreError = message
                    self.isLoadingMore = false
                }
            }
        }
    }

    private static func dedupe(_ books: [SearchBook]) -> [SearchBook] {
        var seen = Set<String>()
        return books.filter { seen.insert($0.bookUrl).inserted }
    }
}

/// 线程安全的搜索结果信箱：SearchService 的 onOutcome 可能来自后台执行器。
/// 主线程只在每 5 秒 flush 时 drain，避免每个书源完成都创建 @MainActor Task。
final class SearchOutcomeInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SourceSearchOutcome] = []

    func append(_ outcome: SourceSearchOutcome) {
        lock.lock()
        items.append(outcome)
        lock.unlock()
    }

    func drain() -> [SourceSearchOutcome] {
        lock.lock()
        defer { lock.unlock() }
        let result = items
        items.removeAll(keepingCapacity: false)
        return result
    }

    func clear() {
        lock.lock()
        items.removeAll(keepingCapacity: false)
        lock.unlock()
    }
}

/// 线程安全的进度信箱：只保留最新一份进度，由主线程每 250ms 取一次。
final class SearchProgressMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: SearchProgress?

    func set(_ progress: SearchProgress) {
        lock.lock()
        latest = progress
        lock.unlock()
    }

    func take() -> SearchProgress? {
        lock.lock()
        defer { lock.unlock() }
        let result = latest
        latest = nil
        return result
    }
}
