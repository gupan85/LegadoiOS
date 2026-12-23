import Foundation
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine
import LegadoStorage

/// 本地 Web 服务 / WebSocket / MCP 服务门面。
/// - Web：`NWListener` HTTP + WebSocket（端口 +1），仅前台使用；
/// - MCP：JSON-RPC 2.0 over HTTP（Streamable HTTP），端点 `/mcp`；
/// - 两个服务共享同一访问令牌与 Host/Origin 白名单。
public final class LegadoWebService: @unchecked Sendable {
    public let store: LegadoStore
    public let webBook: WebBook
    public let ruleContext: RuleEngineContext
    public let httpLogs: HTTPLogStore
    public let hooks: WebServiceHooks
    let debugGate = DebugGate()
    let sourceCheckCenter = SourceCheckCenter()
    let httpLogCatalog = HTTPLogCatalog()

    private let lock = NSLock()
    private var configuration: WebServiceConfiguration
    private var recordingEnabled = false
    private var httpServer: WebServer?
    private var wsServer: WebSocketServer?
    private var mcpServer: WebServer?
    private var activeWebPort: UInt16 = 0
    private var activeWebSocketPort: UInt16 = 0
    private var activeMCPPort: UInt16 = 0
    private var webRunning = false
    private var mcpRunning = false

    public init(
        store: LegadoStore,
        webBook: WebBook,
        ruleContext: RuleEngineContext? = nil,
        httpLogs: HTTPLogStore = .shared,
        configuration: WebServiceConfiguration,
        hooks: WebServiceHooks = WebServiceHooks()
    ) {
        self.store = store
        self.webBook = webBook
        self.ruleContext = ruleContext ?? webBook.context
        self.httpLogs = httpLogs
        self.hooks = hooks
        self.configuration = configuration
    }

    deinit {
        httpServer?.stop()
        wsServer?.stop()
        mcpServer?.stop()
    }

    // MARK: - Configuration

    public var currentConfiguration: WebServiceConfiguration {
        lock.withLock { configuration }
    }

    /// 运行时更新访问令牌（无需重启服务）。
    public func updateToken(_ token: String) {
        lock.withLock { configuration.token = token }
    }

    public func updateImportDirectory(_ directory: URL) {
        lock.withLock { configuration.importDirectory = directory }
    }

    public var status: WebServiceStatus {
        lock.withLock {
            WebServiceStatus(
                webRunning: webRunning, webPort: activeWebPort,
                webSocketRunning: wsServer != nil, webSocketPort: activeWebSocketPort,
                mcpRunning: mcpRunning, mcpPort: activeMCPPort,
                tokenConfigured: !configuration.token.isEmpty
            )
        }
    }

    func securityPolicy() -> WebSecurityPolicy {
        let config = currentConfiguration
        return WebSecurityPolicy(token: config.token, allowedHosts: config.allowedHosts)
    }

    // MARK: - Shared runtime state

    /// HTTP 日志记录开关（与 App 设置同步，切换不清空已有记录）。
    public var isHTTPLogRecordingEnabled: Bool {
        lock.withLock { recordingEnabled }
    }

    public func setHTTPLogRecording(_ enabled: Bool) async {
        lock.withLock { recordingEnabled = enabled }
        await hooks.setHTTPLogRecording?(enabled)
    }

    func notifyChange(_ mutation: WebMutation) async {
        await hooks.onDataChanged?(mutation)
    }

    // MARK: - Web lifecycle

    /// 启动 Web 服务（HTTP 端口 + WebSocket 端口）。`port == 0` 时使用临时端口（测试用）。
    @discardableResult
    public func startWeb(
        port: UInt16? = nil, webSocketPort: UInt16? = nil,
        token: String? = nil, allowedHosts: [String]? = nil
    ) async throws -> WebServiceStatus {
        stopWeb()
        var config = currentConfiguration
        let targetPort = port ?? config.webPort
        let targetWSPort: UInt16
        if let webSocketPort {
            targetWSPort = webSocketPort
        } else if targetPort == 0 {
            targetWSPort = 0
        } else if targetPort != config.webPort {
            targetWSPort = targetPort &+ 1
        } else {
            targetWSPort = config.webSocketPort
        }
        if let token { config.token = token }
        if let allowedHosts { config.allowedHosts = allowedHosts }
        lock.withLock { configuration = config }

        let handler: WebServer.RequestHandler = { [weak self] request in
            guard let self else { return APIEnvelope.failure("服务已停止", status: 503) }
            return await self.handleWebRequest(request)
        }
        let httpServer = WebServer(port: targetPort, handler: handler)
        let actualPort: UInt16
        do {
            actualPort = try await httpServer.start()
        } catch {
            throw WebServiceError.map(error, port: targetPort)
        }

        let wsHandler: WebSocketServer.MessageHandler = { [weak self] text in
            guard let self else { return nil }
            return await self.handleWebSocketMessage(text)
        }
        let wsServer = WebSocketServer(port: targetWSPort, handler: wsHandler)
        let actualWSPort: UInt16
        do {
            actualWSPort = try await wsServer.start()
        } catch {
            httpServer.stop()
            throw WebServiceError.map(error, port: targetWSPort)
        }

        lock.withLock {
            self.httpServer = httpServer
            self.wsServer = wsServer
            self.activeWebPort = actualPort
            self.activeWebSocketPort = actualWSPort
            self.webRunning = true
        }
        return status
    }

    public func stopWeb() {
        let servers: (WebServer?, WebSocketServer?) = lock.withLock {
            let result = (httpServer, wsServer)
            httpServer = nil
            wsServer = nil
            webRunning = false
            activeWebPort = 0
            activeWebSocketPort = 0
            return result
        }
        servers.0?.stop()
        servers.1?.stop()
    }

    // MARK: - MCP lifecycle

    @discardableResult
    public func startMCP(
        port: UInt16? = nil, token: String? = nil, allowedHosts: [String]? = nil
    ) async throws -> WebServiceStatus {
        stopMCP()
        var config = currentConfiguration
        let targetPort = port ?? config.mcpPort
        if let token { config.token = token }
        if let allowedHosts { config.allowedHosts = allowedHosts }
        lock.withLock { configuration = config }

        let handler: WebServer.RequestHandler = { [weak self] request in
            guard let self else { return APIEnvelope.failure("服务已停止", status: 503) }
            return await self.handleMCPRequest(request)
        }
        let server = WebServer(port: targetPort, maxBodyBytes: 8 * 1024 * 1024, handler: handler)
        let actualPort: UInt16
        do {
            actualPort = try await server.start()
        } catch {
            throw WebServiceError.map(error, port: targetPort)
        }
        lock.withLock {
            mcpServer = server
            activeMCPPort = actualPort
            mcpRunning = true
        }
        return status
    }

    public func stopMCP() {
        let server: WebServer? = lock.withLock {
            let server = mcpServer
            mcpServer = nil
            mcpRunning = false
            activeMCPPort = 0
            return server
        }
        server?.stop()
    }

    public func stopAll() {
        stopWeb()
        stopMCP()
    }

    // MARK: - Request entry points (also used directly by tests)

    /// 处理一次 Web 请求：先做 Host/Origin/令牌校验，再分发到对应 Controller。
    public func handleWebRequest(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        let policy = securityPolicy()
        let path = request.path
        // 静态资源与 CORS 预检（OPTIONS）不要求令牌；Host/Origin 白名单对所有请求生效。
        let isPublicAsset = path == "/" || path == "/index.html" || path == "/api.md"
            || path == "/favicon.ico" || path.hasPrefix("/assets/")
        let requireToken = !(isPublicAsset || request.method == "OPTIONS")
        if let rejection = policy.rejection(for: request, requireToken: requireToken) {
            return rejection
        }
        return await dispatchWeb(request)
    }

    /// 处理一次 MCP HTTP 请求（`/mcp`）：Host/Origin 校验 + 令牌校验 + JSON-RPC 分发。
    public func handleMCPRequest(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        let policy = securityPolicy()
        if let rejection = policy.rejection(for: request, requireToken: true) {
            return rejection
        }
        return await MCPHTTPHandler(service: self).handle(request)
    }

    /// 处理一条 WebSocket 文本消息（返回 nil 表示不回包）。
    public func handleWebSocketMessage(_ text: String) async -> String? {
        await WebSocketMessageRouter(service: self).handle(text)
    }
}

/// 调试 / 脚本求值 / 校验互斥闸门（同一时刻只允许一个占用，避免并发调试互相干扰）。
actor DebugGate {
    private var busy = false

    func acquire() -> Bool {
        if busy { return false }
        busy = true
        return true
    }

    func release() {
        busy = false
    }
}
