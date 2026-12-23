import Foundation
import LegadoCore
import LegadoNetwork

/// 规则引擎运行上下文：共享 HTTP 客户端、日志、缓存与「按书源」隔离的 JS 运行时。
/// 对齐 Android：同一书源共享 Rhino 顶层作用域（变量、jsLib），不同书源互不污染。
public final class RuleEngineContext: @unchecked Sendable {
    public let http: HTTPClient
    public let logs: JSLogCollector
    public let cacheStore: JSVariableStore
    public let webJsExecutor: (@Sendable (String, String) -> String)?
    public let webViewLoader: (@Sendable (URLRequest) async throws -> (html: String, url: String))?

    private let lock = NSLock()
    private var runtimes: [String: JSRuntime] = [:]
    private var stores: [String: JSVariableStore] = [:]
    private var limiters: [String: RateLimiter] = [:]
    private var rssRuntimes: [String: JSRuntime] = [:]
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
    }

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
    public func runtime(for source: BookSource) -> JSRuntime {
        let key = source.bookSourceUrl
        if let existing = lock.withLock({ runtimes[key] }) { return existing }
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
        lock.withLock { runtimes[key] = runtime }
        return runtime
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
        lock.withLock { _ = runtimes.removeValue(forKey: source.bookSourceUrl) }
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
        if let existing = lock.withLock({ rssRuntimes[key] }) { return existing }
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
        lock.withLock { rssRuntimes[key] = runtime }
        return runtime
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
        lock.withLock { _ = rssRuntimes.removeValue(forKey: source.sourceUrl) }
    }
}
