import Foundation
import Network
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine
import LegadoStorage

// MARK: - Configuration

public struct WebServiceConfiguration: Sendable {
    public var token: String
    public var allowedHosts: [String]
    public var importDirectory: URL
    public var version: String
    public var maxUploadBytes: Int
    public var webPort: UInt16
    public var webSocketPort: UInt16
    public var mcpPort: UInt16

    public init(
        token: String = "",
        allowedHosts: [String] = NetworkAddresses.allowedHosts(),
        importDirectory: URL,
        version: String = "0.1.0",
        maxUploadBytes: Int = 64 * 1024 * 1024,
        webPort: UInt16 = 1122,
        webSocketPort: UInt16 = 1123,
        mcpPort: UInt16 = 1236
    ) {
        self.token = token
        self.allowedHosts = allowedHosts
        self.importDirectory = importDirectory
        self.version = version
        self.maxUploadBytes = maxUploadBytes
        self.webPort = webPort
        self.webSocketPort = webSocketPort
        self.mcpPort = mcpPort
    }
}

// MARK: - Hooks

/// 应用状态变化类型：Web/MCP 直接写库后通知 App 刷新内存快照。
public enum WebMutation: String, Sendable, Equatable {
    case books
    case bookSources
    case replaceRules
    case rssSources
}

/// 对尚不存在业务模块（JS 单文件书源、段评、RSS 正文、应用设置等）的注入点。
/// 未注入时使用包内默认实现或返回「未接入」错误，合并 Phase 6–9 后由 App 层接线。
public struct WebServiceHooks: Sendable {
    /// 保存 JS 单文件书源（Phase 9）：传入脚本原文，返回要保存的 `BookSource`。
    public var jsSourceImporter: (@Sendable (String) async throws -> BookSource)?
    /// 书源校验（默认使用包内 `WebBookSourceChecker`）。
    public var sourceChecker: (@Sendable (BookSource) async -> SourceCheckResult)?
    /// 段评接口（Phase 9）：action + 查询参数 → (HTTP 状态码, JSON 响应体)。
    public var reviewHandler: (@Sendable (String, [String: String]) async -> (status: Int, body: Data))?
    /// RSS 文章正文（Phase 7）：文章 id → 正文 HTML/文本。
    public var rssArticleContent: (@Sendable (String) async -> String?)?
    /// RSS 订阅源调试（Phase 7）：(sourceUrl, key) → 调试日志行。
    public var rssSourceDebug: (@Sendable (_ sourceUrl: String, _ key: String) async -> [String])?
    /// 持久化 HTTP 日志记录开关（App 写回 AppSettings + HTTPLogStore）。
    public var setHTTPLogRecording: (@Sendable (Bool) async -> Void)?
    /// 数据变更通知（App 刷新书架/书源/规则内存快照）。
    public var onDataChanged: (@Sendable (WebMutation) async -> Void)?
    /// 上传文件落盘后尝试导入书架（返回是否成功导入）。
    public var onFileUploaded: (@Sendable (URL) async -> Bool)?

    public init() {}
}

// MARK: - Status

public struct WebServiceStatus: Sendable, Equatable {
    public var webRunning: Bool
    public var webPort: UInt16
    public var webSocketRunning: Bool
    public var webSocketPort: UInt16
    public var mcpRunning: Bool
    public var mcpPort: UInt16
    public var tokenConfigured: Bool

    public init(
        webRunning: Bool = false, webPort: UInt16 = 0,
        webSocketRunning: Bool = false, webSocketPort: UInt16 = 0,
        mcpRunning: Bool = false, mcpPort: UInt16 = 0,
        tokenConfigured: Bool = false
    ) {
        self.webRunning = webRunning
        self.webPort = webPort
        self.webSocketRunning = webSocketRunning
        self.webSocketPort = webSocketPort
        self.mcpRunning = mcpRunning
        self.mcpPort = mcpPort
        self.tokenConfigured = tokenConfigured
    }

    public static let stopped = WebServiceStatus()
}

// MARK: - Errors

public enum WebServiceError: Error, LocalizedError, Sendable, Equatable {
    case portInUse(UInt16)
    case startFailed(String)
    case invalidRequest(String)

    public var errorDescription: String? {
        switch self {
        case .portInUse(let port): "端口 \(port) 已被占用"
        case .startFailed(let message): "服务启动失败：\(message)"
        case .invalidRequest(let message): "请求无效：\(message)"
        }
    }

    /// 将 NWError 映射为更友好的端口占用提示。
    public static func map(_ error: Error, port: UInt16) -> WebServiceError {
        if let nwError = error as? NWError {
            switch nwError {
            case .posix(let code) where code == .EADDRINUSE:
                return .portInUse(port)
            case .posix(let code) where code == .EACCES:
                return .startFailed("没有权限监听端口 \(port)（请使用 1024–65530）")
            default:
                return .startFailed(nwError.localizedDescription)
            }
        }
        if let serverError = error as? WebServer.ServerError {
            return .startFailed(serverError.localizedDescription)
        }
        return .startFailed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }
}

// MARK: - Source check models

public enum SourceCheckStatus: String, Codable, Sendable, Hashable {
    case passed
    case failed
    case uncheckable
    case notCompleted = "not_completed"

    public var label: String {
        switch self {
        case .passed: "通过"
        case .failed: "失败"
        case .uncheckable: "无法校验"
        case .notCompleted: "未完成"
        }
    }
}

/// 单个书源的校验结果（持久化到 `bookSourceCheckStates` 表）。
public struct SourceCheckResult: Codable, Sendable, Hashable, Identifiable {
    public var bookSourceUrl: String
    public var status: SourceCheckStatus
    public var detail: String
    public var checkedAt: Int64
    public var respondTime: Int64

    public var id: String { bookSourceUrl }

    public init(bookSourceUrl: String, status: SourceCheckStatus, detail: String = "", checkedAt: Int64 = 0, respondTime: Int64 = 0) {
        self.bookSourceUrl = bookSourceUrl
        self.status = status
        self.detail = detail
        self.checkedAt = checkedAt
        self.respondTime = respondTime
    }
}

// MARK: - API envelope helpers

/// Web 接口统一返回信封 `{ isSuccess, errorMsg, data }`（对齐 Android `ReturnData`）。
public enum APIEnvelope {
    public static func ok<T: Encodable>(_ data: T, status: Int = 200) -> HTTPServerResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let dataJSON = try? encoder.encode(data),
              let value = try? JSONSerialization.jsonObject(with: dataJSON, options: [.fragmentsAllowed]) else {
            return failure("响应序列化失败", status: 500)
        }
        return .jsonObject(["isSuccess": true, "errorMsg": "", "data": value], status: status)
    }

    public static func ok(rawJSON: Data, status: Int = 200) -> HTTPServerResponse {
        guard let value = try? JSONSerialization.jsonObject(with: rawJSON, options: [.fragmentsAllowed]) else {
            return failure("响应 JSON 解析失败", status: 500)
        }
        return .jsonObject(["isSuccess": true, "errorMsg": "", "data": value], status: status)
    }

    public static func ok(status: Int = 200) -> HTTPServerResponse {
        .jsonObject(["isSuccess": true, "errorMsg": "", "data": NSNull()], status: status)
    }

    public static func failure(_ message: String, status: Int = 200) -> HTTPServerResponse {
        .jsonObject(["isSuccess": false, "errorMsg": message, "data": NSNull()], status: status)
    }
}
