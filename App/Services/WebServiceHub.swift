import Foundation
import Observation
import Security
import UIKit
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine
import LegadoStorage
import LegadoWebService

/// Web / MCP 服务偏好（UserDefaults 持久化；访问令牌单独存 Keychain）。
struct WebServicePreferences: Codable, Sendable, Equatable {
    var webPort: UInt16 = 1122
    var mcpPort: UInt16 = 1236
    /// 保持屏幕常亮（缓解 iOS 进入后台即停止监听）。
    var keepScreenAwake: Bool = false
    /// Web / MCP 是否由用户开启（回到前台自动恢复监听；进入后台停止监听但保留本标记）。
    var webAutoStart: Bool = false
    var mcpAutoStart: Bool = false

    static let validPortRange: ClosedRange<Int> = 1024...65530
    static let storageKey = "legado.web.preferences.v1"

    var webSocketPort: UInt16 { webPort &+ 1 }

    func validationError() -> String? {
        guard Self.validPortRange.contains(Int(webPort)) else { return "Web 端口需在 1024–65530 之间" }
        guard Self.validPortRange.contains(Int(mcpPort)) else { return "MCP 端口需在 1024–65530 之间" }
        guard webPort != mcpPort, webSocketPort != mcpPort else {
            return "Web（含 WebSocket 端口 +1）与 MCP 端口不能相同"
        }
        return nil
    }
}

/// 服务对外展示的访问地址。
struct WebServiceEndpoints: Sendable, Equatable {
    let web: [String]
    let webSocket: [String]
    let mcp: [String]
}

/// Web 服务 / MCP 服务控制器（Phase 10，App 层接线）：
/// 负责配置持久化、令牌（Keychain）、服务生命周期、前后台切换、App 数据变更刷新与 hooks 注入。
@MainActor
@Observable
final class WebServiceHub {
    static let tokenAccount = "web-service-token"
    static let minTokenLength = 8

    let recorder: HTTPLogRecorder
    private let defaults: UserDefaults
    private let keychainService: String

    private(set) var preferences: WebServicePreferences
    /// 访问令牌（保存在 Keychain，不进入备份）。
    private(set) var token: String
    private(set) var status: WebServiceStatus = .stopped
    private(set) var lastError: String?
    private(set) var isBusy = false

    @ObservationIgnored weak var app: AppEnvironment?
    @ObservationIgnored private(set) var service: LegadoWebService?
    @ObservationIgnored private var configured = false
    @ObservationIgnored private var observerTokens: [NSObjectProtocol] = []

    init(
        recorder: HTTPLogRecorder,
        userDefaults: UserDefaults = .standard,
        keychainService: String = KeychainStore.defaultService
    ) {
        self.recorder = recorder
        self.defaults = userDefaults
        self.keychainService = keychainService
        self.preferences = Self.loadPreferences(from: userDefaults)
        self.token = Self.loadOrCreateToken(service: keychainService)
        let center = NotificationCenter.default
        observerTokens = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.handleDidEnterBackground() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.handleWillEnterForeground() }
            }
        ]
    }

    // MARK: - Derived state

    var isWebRunning: Bool { status.webRunning }
    var isMCPRunning: Bool { status.mcpRunning }
    var anyRunning: Bool { status.webRunning || status.mcpRunning }
    var isConfigured: Bool { service != nil }

    var statusText: String {
        if anyRunning { return "运行中" }
        return isConfigured ? "已停止" : "数据库未就绪"
    }

    var endpoints: WebServiceEndpoints {
        let webPort = status.webRunning ? status.webPort : preferences.webPort
        let wsPort = status.webSocketRunning ? status.webSocketPort : preferences.webSocketPort
        let mcpPort = status.mcpRunning ? status.mcpPort : preferences.mcpPort
        let web = NetworkAddresses.endpointURLs(scheme: "http", port: webPort, path: "/")
        let ws = NetworkAddresses.endpointURLs(scheme: "ws", port: wsPort, path: "/")
        let mcp = NetworkAddresses.endpointURLs(scheme: "http", port: mcpPort, path: "/mcp")
        return WebServiceEndpoints(
            web: web.isEmpty ? ["http://127.0.0.1:\(webPort)/"] : web,
            webSocket: ws.isEmpty ? ["ws://127.0.0.1:\(wsPort)/"] : ws,
            mcp: mcp.isEmpty ? ["http://127.0.0.1:\(mcpPort)/mcp"] : mcp
        )
    }

    /// Claude / Cursor 等 MCP 客户端可直接粘贴的配置片段。
    func mcpClientConfigurationJSON() -> String {
        let url = endpoints.mcp.first ?? "http://127.0.0.1:\(preferences.mcpPort)/mcp"
        let object: [String: Any] = [
            "mcpServers": [
                "legado": [
                    "url": url,
                    "headers": ["X-Legado-Token": token]
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    // MARK: - Configuration

    /// 绑定依赖（数据库就绪后调用一次）：注入 hooks 并同步 HTTP 日志记录开关。
    func configure(store: LegadoStore, webBook: WebBook, ruleContext: RuleEngineContext) async {
        guard !configured else { return }
        configured = true
        var hooks = WebServiceHooks()
        hooks.onDataChanged = { [weak self] mutation in
            await self?.handleMutation(mutation)
        }
        hooks.onFileUploaded = { [weak self] url in
            await self?.handleUpload(url) ?? false
        }
        hooks.setHTTPLogRecording = { [weak self] enabled in
            await self?.applyHTTPLogRecording(enabled)
        }
        // Phase 7 / Phase 9 模块尚未合入本分支：JS 单文件书源、段评、RSS 正文/调试暂不注入，
        // 对应 Web/MCP 接口会返回明确的「尚未接入」说明。
        let configuration = makeConfiguration()
        let service = LegadoWebService(
            store: store,
            webBook: webBook,
            ruleContext: ruleContext,
            httpLogs: recorder.store,
            configuration: configuration,
            hooks: hooks
        )
        self.service = service
        self.status = service.status
        let recording: Bool
        if let app {
            recording = app.settings.logHTTPRequests
        } else {
            recording = await recorder.isEnabled()
        }
        await applyHTTPLogRecording(recording)
        await service.setHTTPLogRecording(recording)
    }

    /// 启动后恢复：自动开启上次保持的用户级开关（Web / MCP）。
    func resumeIfNeeded() async {
        guard configured else { return }
        if preferences.webAutoStart, !(service?.status.webRunning ?? false) {
            await startWeb()
        }
        if preferences.mcpAutoStart, !(service?.status.mcpRunning ?? false) {
            await startMCP()
        }
    }

    // MARK: - Lifecycle

    /// 启动 Web 服务（HTTP 端口 + WebSocket 端口 +1）。`port` 传入 0 时由系统分配临时端口（测试用）。
    func startWeb(port: UInt16? = nil) async {
        guard let service else {
            lastError = "数据库尚未就绪"
            return
        }
        let target = port ?? preferences.webPort
        if target != 0, let error = preferences.validationError() {
            lastError = error
            return
        }
        guard !isBusy else { return }
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        do {
            let newStatus = try await service.startWeb(
                port: target, token: token, allowedHosts: NetworkAddresses.allowedHosts()
            )
            status = newStatus
            if port == nil {
                preferences.webAutoStart = true
                savePreferences()
            }
            applyIdleTimer()
        } catch {
            lastError = (error as? WebServiceError)?.errorDescription ?? error.localizedDescription
            status = service.status
        }
    }

    func stopWeb() {
        service?.stopWeb()
        preferences.webAutoStart = false
        savePreferences()
        lastError = nil
        status = service?.status ?? .stopped
        applyIdleTimer()
    }

    /// 启动 MCP 服务（JSON-RPC 2.0 over HTTP，端点 `/mcp`）。`port` 传入 0 时使用临时端口（测试用）。
    func startMCP(port: UInt16? = nil) async {
        guard let service else {
            lastError = "数据库尚未就绪"
            return
        }
        let target = port ?? preferences.mcpPort
        if target != 0, let error = preferences.validationError() {
            lastError = error
            return
        }
        guard !isBusy else { return }
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        do {
            let newStatus = try await service.startMCP(
                port: target, token: token, allowedHosts: NetworkAddresses.allowedHosts()
            )
            status = newStatus
            if port == nil {
                preferences.mcpAutoStart = true
                savePreferences()
            }
            applyIdleTimer()
        } catch {
            lastError = (error as? WebServiceError)?.errorDescription ?? error.localizedDescription
            status = service.status
        }
    }

    func stopMCP() {
        service?.stopMCP()
        preferences.mcpAutoStart = false
        savePreferences()
        lastError = nil
        status = service?.status ?? .stopped
        applyIdleTimer()
    }

    func stopAll() {
        service?.stopAll()
        lastError = nil
        status = service?.status ?? .stopped
        applyIdleTimer()
    }

    // MARK: - Preferences / token

    /// 更新端口（需先停止服务）；返回校验错误或 nil。
    @discardableResult
    func updatePorts(webPort: UInt16, mcpPort: UInt16) -> String? {
        var updated = preferences
        updated.webPort = webPort
        updated.mcpPort = mcpPort
        if let error = updated.validationError() { return error }
        preferences = updated
        savePreferences()
        return nil
    }

    func setKeepScreenAwake(_ enabled: Bool) {
        preferences.keepScreenAwake = enabled
        savePreferences()
        applyIdleTimer()
    }

    /// 重新生成访问令牌并立即应用到运行中的服务（旧令牌立即失效）。
    func regenerateToken() {
        let generated = Self.generateToken()
        token = generated
        KeychainStore.save(generated, account: Self.tokenAccount, service: keychainService)
        service?.updateToken(generated)
    }

    /// 自定义令牌（8–128 位 ASCII 可见字符）；返回校验错误或 nil。
    @discardableResult
    func updateToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= Self.minTokenLength, trimmed.count <= 128,
              trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: " \t\r\n")) == nil,
              trimmed.allSatisfy({ $0.isASCII && !$0.isNewline }) else {
            return "令牌需为 8–128 位、不含空白的 ASCII 字符"
        }
        token = trimmed
        KeychainStore.save(trimmed, account: Self.tokenAccount, service: keychainService)
        service?.updateToken(trimmed)
        return nil
    }

    /// 由 `HTTPLogStore` 保存的凭据读取令牌（供测试/诊断核对；正常只使用 Keychain 副本）。
    func storedTokenInKeychain() -> String? {
        KeychainStore.read(account: Self.tokenAccount, service: keychainService)
    }

    // MARK: - HTTP log recording

    /// 诊断页 / 设置切换：同步到服务内部状态（服务同时会回调 `applyHTTPLogRecording`）。
    func setHTTPLogRecording(_ enabled: Bool) async {
        if let service {
            await service.setHTTPLogRecording(enabled)
        } else {
            await applyHTTPLogRecording(enabled)
        }
    }

    private func applyHTTPLogRecording(_ enabled: Bool) async {
        await recorder.setEnabled(enabled)
        app?.updateSettings { $0.logHTTPRequests = enabled }
    }

    // MARK: - Hooks

    private func handleMutation(_ mutation: WebMutation) async {
        guard let app else { return }
        switch mutation {
        case .books:
            await app.refreshBooks()
        case .bookSources:
            await app.refreshSources()
        case .replaceRules:
            await app.refreshReplaceRules()
        case .rssSources:
            break // Phase 7 订阅体系合入后接线
        }
    }

    /// Wi-Fi 传书落盘回调：尝试导入本地书（TXT/EPUB），成功返回 true。
    func handleUpload(_ url: URL) async -> Bool {
        guard let app else { return false }
        do {
            let data = try Data(contentsOf: url)
            _ = try await app.importLocalBook(data: data, fileName: url.lastPathComponent)
            return true
        } catch {
            return false
        }
    }

    // MARK: - App lifecycle

    private func handleDidEnterBackground() {
        guard configured else { return }
        // iOS 不允许 App 在后台长期监听端口：进入后台立即停止监听，保留用户开关用于回前台恢复。
        service?.stopWeb()
        service?.stopMCP()
        status = service?.status ?? .stopped
        applyIdleTimer()
    }

    private func handleWillEnterForeground() async {
        await resumeIfNeeded()
    }

    private func applyIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = preferences.keepScreenAwake && anyRunning
    }

    // MARK: - Private helpers

    private func makeConfiguration() -> WebServiceConfiguration {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let importDirectory = documents.appendingPathComponent("Import", isDirectory: true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        return WebServiceConfiguration(
            token: token,
            allowedHosts: NetworkAddresses.allowedHosts(),
            importDirectory: importDirectory,
            version: version,
            webPort: preferences.webPort,
            webSocketPort: preferences.webSocketPort,
            mcpPort: preferences.mcpPort
        )
    }

    private func savePreferences() {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: WebServicePreferences.storageKey)
    }

    private static func loadPreferences(from defaults: UserDefaults) -> WebServicePreferences {
        guard let data = defaults.data(forKey: WebServicePreferences.storageKey),
              let decoded = try? JSONDecoder().decode(WebServicePreferences.self, from: data),
              decoded.validationError() == nil else {
            return WebServicePreferences()
        }
        return decoded
    }

    private static func loadOrCreateToken(service: String) -> String {
        if let saved = KeychainStore.read(account: tokenAccount, service: service), !saved.isEmpty {
            return saved
        }
        let generated = generateToken()
        KeychainStore.save(generated, account: tokenAccount, service: service)
        return generated
    }

    /// 32 位十六进制随机令牌（`SecRandomCopyBytes`；失败回退 UUID）。
    static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
