import Foundation
import Observation
import SwiftUI
import LegadoCore
import LegadoStorage
import LegadoNetwork
import LegadoRuleEngine
import LegadoUI
import LegadoPlayback
import LegadoTransfer

/// 应用级依赖容器：设置、数据库、网络、规则引擎上下文。
/// UI 只通过它取依赖，不直接创建存储或网络对象。
@MainActor
@Observable
final class AppEnvironment {
    private(set) var settings: AppSettings
    private(set) var store: LegadoStore?
    private(set) var storeError: String?
    private(set) var bookCount: Int = 0
    private(set) var bookSourceCount: Int = 0
    private(set) var isBootstrapping: Bool = false
    /// 首次启动引导（含首屏分组数据加载）是否已结束；供书架页在冷启动时应用默认显示分组。
    private(set) var hasBootstrapped: Bool = false
    private(set) var bookSources: [BookSource] = []
    /// 可用的发现书源（启用 + 允许发现 + 配置 exploreUrl），随书源列表一次性派生缓存。
    private(set) var exploreSources: [BookSource] = []
    /// 书源列表的轻量版本号：发现页用它触发源列表同步，避免每次按键都遍历全部 1800+ 源拼签名。
    private(set) var bookSourceRevision = 0
    @ObservationIgnored private var bookSourceLookup: [String: BookSource] = [:]
    private(set) var books: [Book] = []
    private(set) var bookGroups: [BookGroup] = []
    /// 全局替换净化规则（含本书手动规则；手动规则通过 book.readConfig.manualReplaceRuleIds 关联）。
    /// 写入统一走 `AppEnvironment+Replace.swift`。
    var replaceRules: [ReplaceRule] = []
    /// 全局自动高亮规则；写入统一走 `AppEnvironment+Highlights.swift`。
    var highlightRules: [HighlightRule] = []
    /// HTTP 朗读引擎（`httpTTS` 表）；写入统一走 `AppEnvironment+Speech.swift`。
    var httpTTSEngines: [HttpTTS] = []
    /// 全局朗读控制器（后台播放在阅读器退出后继续；Phase 5）。
    let readAloud = ReadAloudController()
    /// Phase 7：RSS 订阅源/文章缓存/收藏/阅读记录与规则数据（写入统一走 `AppEnvironment+RSS*.swift`）。
    var rssSources: [RssSource] = []
    var rssArticles: [RssArticle] = []
    var rssStars: [RssStar] = []
    var rssReadRecords: [RssReadRecord] = []
    var ruleSubs: [RuleSub] = []
    var dictRules: [DictRule] = []
    var txtTocRules: [TxtTocRule] = []
    /// HTTP TTS 音频缓存（下载模式持久化；流式模式不落盘）。
    let audioCache: AudioCacheService
    /// 系统朗读桥（Audio Session / Now Playing / 远程控制 / 中断与耳机事件）。
    @ObservationIgnored var readAloudBridge: ReadAloudSystemBridge?
    /// 退出阅读器后的朗读进度落盘器（合并连续片段切换的写库，停止朗读时冲刷）。
    @ObservationIgnored var readAloudProgressSaver: ReadAloudProgressSaver?
    /// 正文/规则引擎专用并发队列：替换净化正则内部用信号量做超时看门狗，会阻塞执行线程，
    /// 不能占用主线程或 Swift 并发协作线程池，否则多条慢规则可能把主线程一起饿死。
    @ObservationIgnored private let engineWorkQueue = DispatchQueue(
        label: "app.legado.reader.engine", qos: .userInitiated, attributes: .concurrent
    )
    /// 阅读器全局排版/主题配置（UserDefaults 持久化，Phase 3 起使用）。
    private(set) var readerConfig: ReadConfig = ReadConfig()
    /// 全屏阅读器呈现请求（由根视图以 `fullScreenCover` 承载，覆盖底栏与附属条）。
    var readerPresentation: ReaderPresentation?
    /// Phase 6：离线章节缓存统计（缓存管理页 / 筛选条展示）。
    var chapterCacheStats: ChapterCacheStats?
    var chapterCacheSummaries: [ChapterCacheBookSummary] = []
    /// Phase 6：音频缓存统计快照（按设置中的上限自动淘汰）。
    var audioCacheSnapshot: AudioCacheStats?
    /// Phase 6：章节缓存任务进度。
    var chapterCacheProgress: ChapterCacheProgress?
    var chapterCacheRunning = false
    var chapterCacheLastResult: ChapterCacheRunResult?
    @ObservationIgnored var activeChapterCacheService: ChapterCacheService?
    /// 阅读时预下载：当前书/章的后台任务与状态。与手动章节缓存任务相互独立。
    @ObservationIgnored var autoPreDownloadTask: Task<Void, Never>?
    @ObservationIgnored var autoPreDownloadKey: String?
    @ObservationIgnored var autoPreDownloadGeneration = 0
    @ObservationIgnored var activeAutoPreDownloadService: ChapterCacheService?
    /// Phase 6：导出任务进度与结果。
    var exportProgress: ExportProgress?
    var exportRunning = false
    var exportResult: ExportResult?
    var exportURLs: [URL] = []
    var exportError: String?
    /// Phase 6：自动任务 / WebDAV 状态。
    var autoTaskRules: [AutoTaskRule] = []
    var autoTaskLogs: [AutoTaskLog] = []
    var autoTaskLastResults: [AutoTaskExecutionResult] = []
    var webDavServers: [Server] = []
    var webDavRemoteBackups: [WebDAVResource] = []
    var webDavRemoteProgress: ProgressSyncDocument?
    var webDavBusy = false
    var transferMessage: String?

    let httpClient: URLSessionHTTPClient
    /// 书源网络导入专用客户端：与规则引擎共用可注入 transport 与日志装饰器，单测可注入 Mock。
    @ObservationIgnored private let sourceImportClient: HTTPClient
    let logs: JSLogCollector
    let ruleContext: RuleEngineContext
    let webBook: WebBook
    /// RSS 订阅源解析编排（Phase 7，与 `webBook` 共用 `ruleContext`；单测可注入 mock HTTP）。
    let rssWebBook: RssWebBook
    /// Phase 10：HTTP 日志环形缓冲（50 条，脱敏/截断）与记录器（见 `HTTPLogRecorder.swift`）。
    let httpLogStore: HTTPLogStore
    let httpLogRecorder: HTTPLogRecorder
    /// Phase 10：崩溃与诊断日志（见 `CrashReporter.swift`）。
    let crashReporter: CrashReporter
    /// Phase 10：Web / MCP 服务控制器（见 `WebServiceHub.swift`）。
    let webHub: WebServiceHub

    private static let settingsKey = "legado.app.settings.v1"
    private static let readerConfigKey = "legado.reader.config.v1"
    /// 旧版本默认开启底部对齐并把整个配置写进 UserDefaults；升级后一次性关闭这一旧默认值，之后仍尊重用户手动开关。
    private static let bottomJustifyDefaultOffMigrationKey = "legado.reader.config.bottomJustifyDefaultOff.v1"
    /// 旧版默认页眉只显示时间与电量；显示原生状态栏后一次性关闭这类默认页眉，自定义页眉不受影响。
    private static let systemStatusBarHeaderMigrationKey = "legado.reader.config.systemStatusBarHeader.v1"
    private static let bookSystemStatusBarHeaderMigrationKey = "legado.reader.config.systemStatusBarHeader.books.v1"
    /// 旧版默认页脚中间槽位为空；现默认显示书名，一次性迁移旧默认值，自定义页脚不受影响。
    private static let footerMiddleBookNameMigrationKey = "legado.reader.config.footerMiddleBookName.v1"
    private static let bookFooterMiddleBookNameMigrationKey = "legado.reader.config.footerMiddleBookName.books.v1"
    /// UI 测试用启动参数：清空本地数据库与设置，保证用例从干净状态开始。
    static let uiTestResetArgument = "--uitest-reset"
    private var didHandleLaunchArguments = false
    /// 非首屏必需的启动预热（书源/规则/RSS/传输/Web 服务）；让书架先显示，再在后台补齐。
    @ObservationIgnored private var startupWarmupTask: Task<Void, Never>?

    init(store: LegadoStore? = nil, http: HTTPClient? = nil, crashReporter: CrashReporter = .shared) {
        let loadedSettings = Self.loadSettings()
        self.settings = loadedSettings
        self.readerConfig = Self.loadReaderConfig()
        let net = URLSessionHTTPClient()
        self.httpClient = net
        // 默认走 URLSession；单测可注入 Mock，UI 自动化在 `--uitest-rss-fixture` 下注入本地夹具传输层。
        let transport: HTTPClient = http ?? Self.uiTestHTTPClient() ?? net
        self.audioCache = AudioCacheService { request in
            try await transport.send(request)
        }
        let logs = JSLogCollector()
        self.logs = logs
        let logStore = HTTPLogStore()
        let logRecorder = HTTPLogRecorder(store: logStore, enabled: loadedSettings.logHTTPRequests)
        self.httpLogStore = logStore
        self.httpLogRecorder = logRecorder
        self.crashReporter = crashReporter
        self.webHub = WebServiceHub(recorder: logRecorder)
        // 所有 HTTP 请求（规则引擎、封面、图片等）统一经日志装饰器，开启记录时写入脱敏环形缓冲。
        let loggingClient = HTTPLogRecordingClient(base: transport, recorder: logRecorder)
        self.sourceImportClient = loggingClient
        let context = RuleEngineContext(http: loggingClient, logs: logs)
        self.ruleContext = context
        self.webBook = WebBook(context: context)
        self.rssWebBook = RssWebBook(context: context)
        self.store = store
        self.webHub.app = self
    }

    // MARK: - Lifecycle

    /// 打开本地数据库并刷新书架/书源计数；重复调用安全。
    func bootstrap() async {
        guard store == nil, !isBootstrapping else { return }
        isBootstrapping = true
        defer {
            isBootstrapping = false
            hasBootstrapped = true
        }
        applyLaunchArgumentsIfNeeded()
        let bootStart = CFAbsoluteTimeGetCurrent()
        func trace(_ label: String) {
            guard ProcessInfo.processInfo.arguments.contains("--startup-timing") else { return }
            print(String(format: "[startup] %7.1fms %@", (CFAbsoluteTimeGetCurrent() - bootStart) * 1000, label))
        }
        trace("bootstrap start")
        do {
            let path = try LegadoStore.defaultPath()
            store = try LegadoStore(path: path)
            storeError = nil
            trace("store open")
            // 首屏只等书架必需的数据（此前 refreshSources 会先解码 1887 条书源，拖慢首屏）。
            await refreshBooks()
            trace("refreshBooks")
            await refreshGroups()
            await refreshCounts()
            trace("first screen data ready")
            let warmStart = CFAbsoluteTimeGetCurrent()
            startupWarmupTask = Task { [weak self] in
                guard let self else { return }
                await self.loadDeferredStartupState(warmStart: warmStart)
            }
        } catch {
            storeError = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    /// RootTabView 在继续自动任务/性能探针前等待启动预热完成。
    func waitForStartupWarmup() async {
        await startupWarmupTask?.value
    }

    /// 非首屏必需的数据依次加载；延迟到书架可见之后，不阻塞启动。
    private func loadDeferredStartupState(warmStart: CFAbsoluteTime) async {
        func trace(_ label: String) {
            guard ProcessInfo.processInfo.arguments.contains("--startup-timing") else { return }
            print(String(format: "[startup] warm +%7.1fms %@", (CFAbsoluteTimeGetCurrent() - warmStart) * 1000, label))
        }
        await refreshSources()
        trace("refreshSources")
        await refreshReplaceRules()
        await refreshHighlightRules()
        await refreshHttpTTSEngines()
        trace("replace/highlight/tts")
        installReadAloudBridge()
        await seedUITestRSSFixtureIfNeeded()
        await refreshRss()
        await refreshRssRules()
        _ = await runAutoRuleSubUpdates(silentOnly: true)
        trace("rss/rules/autoRuleSub")
        await refreshTransferState()
        trace("transferState")
        await setupWebService()
        trace("webService done")
    }

    private func applyLaunchArgumentsIfNeeded() {
        guard !didHandleLaunchArguments else { return }
        didHandleLaunchArguments = true
        guard ProcessInfo.processInfo.arguments.contains(Self.uiTestResetArgument) else { return }
        if let path = try? LegadoStore.defaultPath() {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: path + suffix)
            }
        }
        UserDefaults.standard.removeObject(forKey: Self.settingsKey)
        UserDefaults.standard.removeObject(forKey: Self.readerConfigKey)
        UserDefaults.standard.removeObject(forKey: Self.bottomJustifyDefaultOffMigrationKey)
        UserDefaults.standard.removeObject(forKey: Self.systemStatusBarHeaderMigrationKey)
        UserDefaults.standard.removeObject(forKey: Self.bookSystemStatusBarHeaderMigrationKey)
        UserDefaults.standard.removeObject(forKey: Self.footerMiddleBookNameMigrationKey)
        UserDefaults.standard.removeObject(forKey: Self.bookFooterMiddleBookNameMigrationKey)
        UserDefaults.standard.removeObject(forKey: "legado.bookshelf.defaultGroup")
        UserDefaults.standard.removeObject(forKey: SourceImportHistory.storageKey)
        UserDefaults.standard.removeObject(forKey: WebServicePreferences.storageKey)
        crashReporter.clear()
        settings = Self.loadSettings()
        readerConfig = ReadConfig()
    }

    func refreshCounts() async {
        guard let store else { return }
        bookCount = (try? await store.count(in: "books")) ?? 0
        bookSourceCount = (try? await store.count(in: "book_sources")) ?? 0
    }

    func refreshSources() async {
        guard let store else { return }
        applyBookSources((try? await store.bookSources()) ?? [])
    }

    /// 同步内存书源列表及其派生数据（发现源、url 查找表），统一维护版本号。
    private func applyBookSources(_ loaded: [BookSource]) {
        bookSources = loaded
        bookSourceLookup = Dictionary(loaded.map { ($0.bookSourceUrl, $0) }, uniquingKeysWith: { first, _ in first })
        exploreSources = loaded.filter { $0.enabled && $0.enabledExplore && $0.hasExplore }
        bookSourceRevision &+= 1
        bookSourceCount = loaded.count
    }

    func refreshBooks() async {
        guard let store else { return }
        // 历史版本允许多个不同书源的同名同作者书同时进书架；每次刷新时收敛为 Android 的约定：同一本书只留一条。
        _ = try? await store.deduplicateBooks()
        var loaded = (try? await store.books()) ?? []
        await migrateBookHeadersIfNeeded(&loaded)
        books = loaded
        bookCount = loaded.count
    }

    /// 一次性迁移旧版默认配置：关闭本书独立配置里的旧版“时间 + 电量”页眉，并把页脚中间槽位由「无」迁为书名。
    private func migrateBookHeadersIfNeeded(_ loaded: inout [Book]) async {
        let defaults = UserDefaults.standard
        let needsHeader = !defaults.bool(forKey: Self.bookSystemStatusBarHeaderMigrationKey)
        let needsFooter = !defaults.bool(forKey: Self.bookFooterMiddleBookNameMigrationKey)
        guard needsHeader || needsFooter, let store else { return }
        var changed: [Book] = []
        for index in loaded.indices {
            guard var bookConfig = loaded[index].readConfig,
                  var independent = bookConfig.independentReadConfig else { continue }
            var didChange = false
            if needsHeader, independent.disableLegacySystemInfoHeader() { didChange = true }
            if needsFooter, independent.migrateLegacyFooterMiddleToBookName() { didChange = true }
            guard didChange else { continue }
            bookConfig.independentReadConfig = independent
            loaded[index].readConfig = bookConfig
            changed.append(loaded[index])
        }
        if !changed.isEmpty {
            do { try await store.saveBooks(changed) } catch { return }
        }
        if needsHeader { defaults.set(true, forKey: Self.bookSystemStatusBarHeaderMigrationKey) }
        if needsFooter { defaults.set(true, forKey: Self.bookFooterMiddleBookNameMigrationKey) }
    }

    func refreshGroups() async {
        guard let store else { return }
        bookGroups = (try? await store.bookGroups()) ?? []
    }

    // MARK: - Book sources

    func requireStore() throws -> LegadoStore {
        guard let store else { throw LegadoError.storage(storeError ?? "数据库尚未就绪") }
        return store
    }

    func saveSource(_ source: BookSource) async throws {
        let store = try requireStore()
        try await store.saveBookSource(source)
        ruleContext.invalidateRuntime(for: source)
        await refreshSources()
    }

    /// 批量保存书源排序（单事务写入 + 单次内存更新）。
    /// `ordered` 必须是全部书源的完整顺序（拖拽可见子集时由调用方与未显示书源合并）。
    /// 排序变化不影响规则运行时，因此不逐条失效运行时、也不整表回读解码。
    func reorderSources(_ ordered: [BookSource]) async throws {
        let store = try requireStore()
        var changedOrders: [String: Int] = [:]
        var normalized: [BookSource] = []
        normalized.reserveCapacity(ordered.count)
        for (index, var source) in ordered.enumerated() {
            if source.customOrder != index {
                source.customOrder = index
                changedOrders[source.bookSourceUrl] = index
            }
            normalized.append(source)
        }
        guard !changedOrders.isEmpty else { return }
        try await store.updateBookSourceOrders(changedOrders)
        applyBookSources(normalized)
    }

    func deleteSources(_ urls: [String]) async throws {
        guard !urls.isEmpty else { return }
        let store = try requireStore()
        try await store.deleteBookSources(urls)
        for url in urls {
            ruleContext.invalidateRuntime(for: BookSource(bookSourceUrl: url))
        }
        await refreshSources()
    }

    func setSourcesEnabled(_ urls: Set<String>, enabled: Bool) async throws {
        guard !urls.isEmpty else { return }
        let store = try requireStore()
        var changed: [BookSource] = []
        for var source in bookSources where urls.contains(source.bookSourceUrl) {
            source.enabled = enabled
            changed.append(source)
        }
        try await store.saveBookSources(changed)
        await refreshSources()
    }

    /// 导入书源 JSON（数组/单对象），同 URL 覆盖，返回统计结果。
    @discardableResult
    func importSources(from data: Data) async throws -> SourceImportResult {
        let store = try requireStore()
        let existing = try await store.bookSources()
        let merged = try await Task.detached(priority: .userInitiated) {
            let parsed = try SourceImportExport.parse(data: data)
            return SourceImportExport.merge(imported: parsed.sources, existing: existing, invalid: parsed.invalid)
        }.value
        if !merged.toSave.isEmpty {
            try await store.saveBookSources(merged.toSave)
            for source in merged.toSave { ruleContext.invalidateRuntime(for: source) }
        }
        await refreshSources()
        return merged.result
    }

    /// 从网络地址下载并导入书源（复用现有解析、去重合并与落库流程）。
    @discardableResult
    func importSources(fromRemote url: URL) async throws -> SourceImportResult {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            throw SourceImportLinkError.invalidURL("请输入有效的 http:// 或 https:// 书源链接")
        }
        let request = HTTPRequest(
            url: url,
            headers: ["Accept": "application/json, text/plain, */*"],
            timeout: 20,
            followRedirects: true,
            maxResponseBytes: SourceImportExport.maxRemoteBytes
        )
        let response = try await sourceImportClient.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw LegadoError.network("服务器返回 HTTP \(response.statusCode)")
        }
        guard !response.data.isEmpty else { throw SourceImportError.emptyInput }
        guard response.data.count <= SourceImportExport.maxRemoteBytes else {
            throw LegadoError.network("书源文件超过大小限制（\(SourceImportExport.maxRemoteBytes / 1024 / 1024)MB）")
        }
        return try await importSources(from: response.data)
    }

    /// 导入 App 内置的默认书源（APK `assets/defaultData/bookSources.json`）。
    @discardableResult
    func importBundledSources() async throws -> SourceImportResult {
        guard let url = Bundle.main.url(forResource: "bookSources", withExtension: "json") else {
            throw SourceImportError.emptyInput
        }
        return try await importSources(from: Data(contentsOf: url))
    }

    func exportSourcesText(_ sources: [BookSource]) throws -> String {
        try SourceImportExport.exportText(sources)
    }

    func source(for url: String) -> BookSource? {
        bookSourceLookup[url]
    }

    // MARK: - Books

    @discardableResult
    func addToBookshelf(_ searchBook: SearchBook) async throws -> Book {
        let store = try requireStore()
        if let existing = try await store.book(bookUrl: searchBook.bookUrl) { return existing }
        if let same = try await store.book(name: searchBook.name, author: searchBook.author), !same.isLocal { return same }
        let source = source(for: searchBook.origin)
        let book = Book(
            bookUrl: searchBook.bookUrl,
            tocUrl: searchBook.bookUrl,
            origin: searchBook.origin.isEmpty ? (source?.bookSourceUrl ?? "") : searchBook.origin,
            originName: searchBook.originName.isEmpty ? (source?.bookSourceName ?? "") : searchBook.originName,
            name: searchBook.name,
            author: searchBook.author,
            kind: searchBook.kind,
            coverUrl: searchBook.coverUrl,
            intro: searchBook.intro,
            type: source?.bookSourceType.rawValue ?? settings.defaultSourceType.rawValue,
            latestChapterTitle: searchBook.lastChapter,
            wordCount: searchBook.wordCount,
            order: books.count
        )
        try await store.saveBook(book)
        await refreshBooks()
        return book
    }

    @discardableResult
    func addToBookshelf(_ book: Book) async throws -> Book {
        let store = try requireStore()
        var target = book
        if let existing = try await store.book(bookUrl: book.bookUrl) {
            target.durChapterIndex = existing.durChapterIndex
            target.durChapterPos = existing.durChapterPos
            target.durChapterTitle = existing.durChapterTitle
            target.durChapterTime = existing.durChapterTime
            target.order = existing.order
        } else if !book.isLocal, let same = try await store.book(name: book.name, author: book.author), !same.isLocal {
            // 同名同作者的书已在书架（可能来自别的书源）：合并为一条，不新增重复记录。
            return same
        } else {
            target.order = books.count
        }
        try await store.saveBook(target)
        await refreshBooks()
        return target
    }

    func removeBooks(_ bookUrls: [String]) async throws {
        guard !bookUrls.isEmpty else { return }
        let store = try requireStore()
        for url in bookUrls {
            try await store.deleteBook(bookUrl: url)
            LocalBookImporter.removeLocalFiles(bookUrl: url)
        }
        await refreshBooks()
    }

    // MARK: - Book groups

    func saveBookGroup(_ group: BookGroup) async throws {
        let store = try requireStore()
        try await store.saveBookGroup(group)
        await refreshGroups()
    }

    func createBookGroup(name: String) async throws -> BookGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LegadoError.storage("分组名不能为空") }
        let nextId = (bookGroups.map(\.groupId).max() ?? 0) + 1
        let group = BookGroup(groupId: nextId, groupName: trimmed, order: bookGroups.count)
        try await saveBookGroup(group)
        return group
    }

    func deleteBookGroup(_ groupId: Int64) async throws {
        let store = try requireStore()
        try await store.deleteBookGroup(groupId: groupId)
        await refreshBooks()
        await refreshGroups()
    }

    func moveBooks(_ bookUrls: [String], toGroup groupId: Int64) async throws {
        guard !bookUrls.isEmpty else { return }
        let store = try requireStore()
        try await store.setBookGroup(bookUrls: bookUrls, groupId: groupId)
        await refreshBooks()
    }

    // MARK: - Reader config & progress

    func updateReaderConfig(_ mutate: (inout ReadConfig) -> Void) {
        var config = readerConfig
        mutate(&config)
        readerConfig = config
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.readerConfigKey)
        }
    }

    /// 保存阅读进度（数据库 + 内存书架快照），不触发整表刷新。
    func saveReadingProgress(bookUrl: String, chapterIndex: Int, chapterPos: Int, chapterTitle: String) async {
        guard let store else { return }
        do {
            try await store.updateProgress(bookUrl: bookUrl, chapterIndex: chapterIndex, chapterPos: chapterPos, chapterTitle: chapterTitle)
            if let index = books.firstIndex(where: { $0.bookUrl == bookUrl }) {
                books[index].durChapterIndex = chapterIndex
                books[index].durChapterPos = chapterPos
                books[index].durChapterTitle = chapterTitle
                books[index].durChapterTime = Int64(Date().timeIntervalSince1970 * 1000)
            }
        } catch {
            // 进度保存失败不阻塞阅读
        }
    }

    /// 把会阻塞线程的正文/规则引擎计算放到专用队列，再用 continuation 回到调用方。
    func runEngineWork<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            engineWorkQueue.async { continuation.resume(returning: work()) }
        }
    }

    func isOnBookshelf(bookUrl: String) -> Bool {
        books.contains { $0.bookUrl == bookUrl }
    }

    /// 对齐 Android：同一本书（书名+作者相同）在书架上只显示一条，即使它来自不同书源。
    func isOnBookshelf(_ book: Book) -> Bool {
        isOnBookshelf(bookUrl: book.bookUrl) || books.contains { $0.name == book.name && $0.author == book.author }
    }

    func isOnBookshelf(_ searchBook: SearchBook) -> Bool {
        isOnBookshelf(bookUrl: searchBook.bookUrl) || books.contains { $0.name == searchBook.name && $0.author == searchBook.author }
    }

    /// 返回书架上与 name+author 相同的既有书目（用于详情页/换源流程）。
    func shelfBook(sameAs name: String, author: String) -> Book? {
        books.first { $0.name == name && $0.author == author }
    }

    var debugger: SourceDebugger {
        SourceDebugger(webBook: webBook, logs: logs)
    }

    // MARK: - Settings

    func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        var updated = settings
        mutate(&updated)
        settings = updated
        Self.saveSettings(updated)
    }

    var currentThemeConfig: ThemeConfig {
        if let custom = settings.customTheme, custom.themeName == settings.selectedThemeName {
            return custom
        }
        return ThemeConfig.defaults.first { $0.themeName == settings.selectedThemeName } ?? ThemeConfig.defaults[0]
    }

    var availableThemes: [ThemeConfig] {
        var themes = ThemeConfig.defaults
        if let custom = settings.customTheme, !themes.contains(where: { $0.themeName == custom.themeName }) {
            themes.append(custom)
        }
        return themes
    }

    func theme(systemIsDark: Bool) -> LegadoTheme {
        LegadoTheme.resolve(theme: currentThemeConfig, mode: settings.appearanceMode, systemIsDark: systemIsDark)
    }

    /// 外观模式对应的系统配色；墨水屏固定亮色。
    var preferredColorScheme: ColorScheme? {
        switch settings.appearanceMode {
        case .dark: .dark
        case .light, .eink: .light
        case .system: nil
        }
    }

    private static func loadSettings() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: settingsKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    private static func loadReaderConfig() -> ReadConfig {
        let defaults = UserDefaults.standard
        let didMigrateBottomJustify = defaults.bool(forKey: bottomJustifyDefaultOffMigrationKey)
        let didMigrateStatusBarHeader = defaults.bool(forKey: systemStatusBarHeaderMigrationKey)
        let didMigrateFooterMiddle = defaults.bool(forKey: footerMiddleBookNameMigrationKey)
        guard let data = defaults.data(forKey: readerConfigKey),
              var decoded = try? JSONDecoder().decode(ReadConfig.self, from: data) else {
            defaults.set(true, forKey: bottomJustifyDefaultOffMigrationKey)
            defaults.set(true, forKey: systemStatusBarHeaderMigrationKey)
            defaults.set(true, forKey: footerMiddleBookNameMigrationKey)
            return ReadConfig()
        }
        var changed = false
        if !didMigrateBottomJustify {
            decoded.textBottomJustify = false
            defaults.set(true, forKey: bottomJustifyDefaultOffMigrationKey)
            changed = true
        }
        if !didMigrateStatusBarHeader {
            if decoded.disableLegacySystemInfoHeader() { changed = true }
            defaults.set(true, forKey: systemStatusBarHeaderMigrationKey)
        }
        if !didMigrateFooterMiddle {
            if decoded.migrateLegacyFooterMiddleToBookName() { changed = true }
            defaults.set(true, forKey: footerMiddleBookNameMigrationKey)
        }
        if changed, let migrated = try? JSONEncoder().encode(decoded) {
            defaults.set(migrated, forKey: readerConfigKey)
        }
        return decoded
    }

    private static func saveSettings(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: settingsKey)
    }
}

// MARK: - Book reading progress

extension Book {
    /// 按当前章节位置估算的阅读进度（下限 2%，上限 100%）；无有效章节信息时为 nil。
    var readingProgressFraction: Double? {
        guard durChapterTime > 0 || durChapterIndex > 0, totalChapterNum > 0 else { return nil }
        let current = Double(min(max(0, durChapterIndex), totalChapterNum - 1))
        return min(1, max(0.02, (current + 1) / Double(totalChapterNum)))
    }

    /// 阅读进度百分比文本（如 "2%"）；无有效章节信息时为 nil。
    var readingProgressPercent: String? {
        guard let fraction = readingProgressFraction else { return nil }
        return String(format: "%.0f%%", fraction * 100)
    }
}
