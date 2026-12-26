import Foundation
import LegadoCore
import LegadoNetwork

/// 有界 LRU：每个 JSRuntime 独占一个 JSContext（约 0.6 MB）与串行队列，不能按书源无限常驻。
private struct RuntimeLRU {
    private var items: [String: JSRuntime] = [:]
    private var order: [String] = []
    let capacity: Int

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    var count: Int { items.count }

    mutating func get(_ key: String) -> JSRuntime? {
        guard let runtime = items[key] else { return nil }
        touch(key)
        return runtime
    }

    /// 插入；并发创建出同 key 的重复实例时保留已缓存的那个。
    mutating func put(_ runtime: JSRuntime, for key: String) -> JSRuntime {
        if let existing = items[key] {
            touch(key)
            return existing
        }
        items[key] = runtime
        order.append(key)
        if order.count > capacity {
            let evicted = order.removeFirst()
            items.removeValue(forKey: evicted)
        }
        return runtime
    }

    mutating func remove(_ key: String) {
        guard items.removeValue(forKey: key) != nil else { return }
        order.removeAll { $0 == key }
    }

    private mutating func touch(_ key: String) {
        guard let index = order.firstIndex(of: key) else { return }
        order.remove(at: index)
        order.append(key)
    }
}

/// 规则引擎运行上下文：共享 HTTP 客户端、日志、缓存与「按书源」隔离的 JS 运行时。
/// 对齐 Android：同一书源共享 Rhino 顶层作用域（变量、jsLib），不同书源互不污染。
public final class RuleEngineContext: @unchecked Sendable {
    public let http: HTTPClient
    public let logs: JSLogCollector
    public let cacheStore: JSVariableStore
    public let webJsExecutor: (@Sendable (String, String) -> String)?
    public let webViewLoader: (@Sendable (URLRequest) async throws -> (html: String, url: String))?

    /// 每种书源/订阅源最多常驻的 JS 运行时数量（LRU 淘汰）。
    static let runtimeCacheCapacity = 16

    private let lock = NSLock()
    private var runtimes: RuntimeLRU
    private var stores: [String: JSVariableStore] = [:]
    private var limiters: [String: RateLimiter] = [:]
    private var rssRuntimes: RuntimeLRU
    private var rssStores: [String: JSVariableStore] = [:]
    private var rssLimiters: [String: RateLimiter] = [:]

    public init(
        http: HTTPClient,
        logs: JSLogCollector = JSLogCollector(),
        cacheStore: JSVariableStore = JSVariableStore(),
        webJsExecutor: (@Sendable (String, String) -> String)? = nil,
        webViewLoader: (@Sendable (URLRequest) async throws -> (html: String, url: String))? = nil
    ) {
        self.http = http
        self.logs = logs
        self.cacheStore = cacheStore
        self.webJsExecutor = webJsExecutor
        self.webViewLoader = webViewLoader
        self.runtimes = RuntimeLRU(capacity: Self.runtimeCacheCapacity)
        self.rssRuntimes = RuntimeLRU(capacity: Self.runtimeCacheCapacity)
    }

    /// 当前缓存的书源 JS 运行时数量（诊断与测试断言用）。
    var cachedRuntimeCount: Int { lock.withLock { runtimes.count } }

    public func variableStore(for source: BookSource) -> JSVariableStore {
        let key = source.bookSourceUrl
        return lock.withLock {
            if let store = stores[key] { return store }
            let store = JSVariableStore()
            stores[key] = store
            return store
        }
    }

    /// 同一书源复用同一个 JSRuntime（共享顶层作用域与变量）；首次创建时执行 jsLib。
    /// 缓存有上限：全源搜索等场景只为真正用到 JS 的书源创建运行时，并按 LRU 淘汰。
    public func runtime(for source: BookSource) -> JSRuntime {
        let key = source.bookSourceUrl
        if let existing = lock.withLock({ runtimes.get(key) }) { return existing }
        let store = variableStore(for: source)
        let runtime = JSRuntime(
            http: http,
            source: source,
            variables: store,
            cacheStore: cacheStore,
            logs: logs,
            baseUrlProvider: { source.bookSourceUrl }
        )
        if let jsLib = source.jsLib, !jsLib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = runtime.evaluateSync(jsLib)
        }
        return lock.withLock { runtimes.put(runtime, for: key) }
    }

    public func rateLimiter(for source: BookSource) -> RateLimiter? {
        let key = source.bookSourceUrl
        return lock.withLock {
            if let existing = limiters[key] { return existing }
            guard let limiter = RateLimiter.from(concurrentRate: source.concurrentRate) else { return nil }
            limiters[key] = limiter
            return limiter
        }
    }

    /// 预热/重置某书源的 JS 运行时（例如书源被编辑后）。
    public func invalidateRuntime(for source: BookSource) {
        lock.withLock { runtimes.remove(source.bookSourceUrl) }
    }

    // MARK: - RSS 订阅源（与书源命名空间隔离）

    public func variableStore(for source: RssSource) -> JSVariableStore {
        let key = source.sourceUrl
        return lock.withLock {
            if let store = rssStores[key] { return store }
            let store = JSVariableStore()
            rssStores[key] = store
            return store
        }
    }

    /// 同一订阅源复用同一个 JSRuntime（共享顶层作用域、变量与登录信息）；首次创建时执行 jsLib。
    public func runtime(for source: RssSource) -> JSRuntime {
        let key = source.sourceUrl
        if let existing = lock.withLock({ rssRuntimes.get(key) }) { return existing }
        let store = variableStore(for: source)
        let runtime = JSRuntime(
            http: http,
            rssSource: source,
            variables: store,
            cacheStore: cacheStore,
            logs: logs,
            baseUrlProvider: { source.sourceUrl }
        )
        if let jsLib = source.jsLib, !jsLib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = runtime.evaluateSync(jsLib)
        }
        return lock.withLock { rssRuntimes.put(runtime, for: key) }
    }

    public func rateLimiter(for source: RssSource) -> RateLimiter? {
        let key = source.sourceUrl
        return lock.withLock {
            if let existing = rssLimiters[key] { return existing }
            guard let limiter = RateLimiter.from(concurrentRate: source.concurrentRate) else { return nil }
            rssLimiters[key] = limiter
            return limiter
        }
    }

    /// 订阅源被编辑后重置其 JS 运行时。
    public func invalidateRuntime(for source: RssSource) {
        lock.withLock { rssRuntimes.remove(source.sourceUrl) }
    }
}
