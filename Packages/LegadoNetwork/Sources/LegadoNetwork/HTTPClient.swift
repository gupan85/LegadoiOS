import Foundation
import LegadoCore

public struct HTTPRequest: Sendable, Hashable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval
    public var followRedirects: Bool
    /// 响应体最大字节数；设置后超限会尽早中止下载，避免大文件占满内存。
    public var maxResponseBytes: Int?

    public init(
        url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
        timeout: TimeInterval = 30, followRedirects: Bool = true, maxResponseBytes: Int? = nil
    ) {
        self.url = url
        self.method = method.uppercased()
        self.headers = headers
        self.body = body
        self.timeout = timeout
        self.followRedirects = followRedirects
        self.maxResponseBytes = maxResponseBytes
    }
}

public struct HTTPResponse: Sendable, Hashable {
    public var url: URL
    public var finalURL: URL
    public var statusCode: Int
    public var headers: [String: String]
    public var data: Data
    public var durationMilliseconds: Int

    public init(url: URL, finalURL: URL? = nil, statusCode: Int, headers: [String: String] = [:], data: Data = Data(), durationMilliseconds: Int = 0) {
        self.url = url
        self.finalURL = finalURL ?? url
        self.statusCode = statusCode
        self.headers = headers
        self.data = data
        self.durationMilliseconds = durationMilliseconds
    }

    public var text: String {
        String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    public var isSuccess: Bool { (200..<400).contains(statusCode) }
}

public protocol HTTPClient: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// 基于 URLSession 的默认实现；不跟随重定向由 `URLSessionTaskDelegate` 处理。
/// 与 Android Legado 一致默认忽略 HTTPS 证书错误（大量书源站点证书过期/自签），
/// 可通过 `allowInsecureTLS: false` 恢复系统默认校验。
public final class URLSessionHTTPClient: NSObject, HTTPClient, URLSessionTaskDelegate, URLSessionDelegate, @unchecked Sendable {
    private var session: URLSession!
    private let allowInsecureTLS: Bool
    private let lock = NSLock()
    private var redirectPolicy: [Int: Bool] = [:]

    public init(configuration: URLSessionConfiguration = .ephemeral, allowInsecureTLS: Bool = true) {
        let config = configuration
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        // 与 WKWebView 登录共享同一 Cookie 存储（Phase 7 WebView 登录与 Cookie 同步）：
        // ephemeral 会话默认使用私有存储，显式绑定 HTTPCookieStorage.shared 后原生请求可携带 WebView 登录 Cookie。
        config.httpCookieStorage = .shared
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.allowInsecureTLS = allowInsecureTLS
        super.init()
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard allowInsecureTLS,
              challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let start = Date()
        let urlRequest = makeURLRequest(request)
        if let maxBytes = request.maxResponseBytes {
            return try await sendLimited(urlRequest: urlRequest, request: request, maxBytes: maxBytes, start: start)
        }
        let taskID = Int.random(in: 0..<Int.max)
        lock.withLock { redirectPolicy[taskID] = request.followRedirects }
        defer { lock.withLock { _ = redirectPolicy.removeValue(forKey: taskID) } }

        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw LegadoError.network("非 HTTP 响应")
            }
            return makeResponse(request: request, http: http, data: data, start: start)
        } catch let error as LegadoError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw LegadoError.timeout(request.url.absoluteString)
        } catch let error as URLError where error.code == .cancelled {
            throw LegadoError.cancelled
        } catch {
            throw LegadoError.network(error.localizedDescription)
        }
    }

    /// 带上限的流式下载：逐字节累计，超过 `maxBytes` 立即停止读取并抛错。
    private func sendLimited(urlRequest: URLRequest, request: HTTPRequest, maxBytes: Int, start: Date) async throws -> HTTPResponse {
        do {
            let (bytes, response) = try await session.bytes(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw LegadoError.network("非 HTTP 响应")
            }
            var data = Data()
            data.reserveCapacity(min(maxBytes, 256 * 1024))
            for try await byte in bytes {
                guard data.count < maxBytes else {
                    throw LegadoError.network("响应内容超过大小限制（\(maxBytes / 1024 / 1024)MB）")
                }
                data.append(byte)
            }
            return makeResponse(request: request, http: http, data: data, start: start)
        } catch let error as LegadoError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw LegadoError.timeout(request.url.absoluteString)
        } catch let error as URLError where error.code == .cancelled {
            throw LegadoError.cancelled
        } catch {
            throw LegadoError.network(error.localizedDescription)
        }
    }

    private func makeURLRequest(_ request: HTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        if urlRequest.value(forHTTPHeaderField: "User-Agent") == nil {
            urlRequest.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 LegadoiOS/1.0", forHTTPHeaderField: "User-Agent")
        }
        return urlRequest
    }

    private func makeResponse(request: HTTPRequest, http: HTTPURLResponse, data: Data, start: Date) -> HTTPResponse {
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        let duration = Int(Date().timeIntervalSince(start) * 1000)
        return HTTPResponse(
            url: request.url, finalURL: http.url ?? request.url,
            statusCode: http.statusCode, headers: headers, data: data, durationMilliseconds: duration
        )
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let allowed = lock.withLock { redirectPolicy[task.taskIdentifier] ?? true }
        completionHandler(allowed ? request : nil)
    }
}

/// 测试/演示用传输层：按 URL 前缀返回固定响应，并可记录收到的请求。
public actor MockHTTPClient: HTTPClient {
    public struct Route: Sendable {
        public let match: @Sendable (URLRequest) -> Bool
        public let handler: @Sendable (URLRequest) async throws -> HTTPResponse
    }

    private var routes: [Route] = []
    public private(set) var requests: [URLRequest] = []

    public init() {}

    public func add(urlPrefix: String, statusCode: Int = 200, headers: [String: String] = ["Content-Type": "text/html; charset=utf-8"], body: String) {
        let prefix = urlPrefix
        routes.append(Route(match: { ($0.url?.absoluteString ?? "").hasPrefix(prefix) }, handler: { request in
            HTTPResponse(url: request.url!, statusCode: statusCode, headers: headers, data: Data(body.utf8))
        }))
    }

    public func add(handler: @escaping @Sendable (URLRequest) async throws -> HTTPResponse) {
        routes.append(Route(match: { _ in true }, handler: handler))
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (k, v) in request.headers { urlRequest.setValue(v, forHTTPHeaderField: k) }
        requests.append(urlRequest)
        for route in routes where route.match(urlRequest) {
            return try await route.handler(urlRequest)
        }
        throw LegadoError.network("Mock 未配置路由：\(request.url.absoluteString)")
    }

    public func recordedRequests() -> [URLRequest] { requests }
}

// MARK: - HTTP log ring buffer

public struct HTTPLogEntry: Identifiable, Sendable, Codable {
    public let id: UUID
    public let date: Date
    public let method: String
    public let url: String
    public let statusCode: Int
    public let durationMilliseconds: Int
    public let requestHeaders: [String: String]
    public let requestBody: String
    public let responseHeaders: [String: String]
    public let responseBody: String

    public init(date: Date = Date(), method: String, url: String, statusCode: Int, durationMilliseconds: Int, requestHeaders: [String: String] = [:], requestBody: String = "", responseHeaders: [String: String] = [:], responseBody: String = "") {
        self.id = UUID()
        self.date = date
        self.method = method
        self.url = url
        self.statusCode = statusCode
        self.durationMilliseconds = durationMilliseconds
        self.requestHeaders = requestHeaders
        self.requestBody = requestBody
        self.responseHeaders = responseHeaders
        self.responseBody = responseBody
    }
}

/// 脱敏 + 50 条环形缓冲，对齐 Android 的 HTTP 日志能力。
public actor HTTPLogStore {
    public static let shared = HTTPLogStore()
    public static let maxEntries = 50
    public static let maxBodyBytes = 8 * 1024

    private var entries: [HTTPLogEntry] = []

    public init() {}

    public func record(_ entry: HTTPLogEntry) {
        entries.append(entry)
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
    }

    public func all() -> [HTTPLogEntry] { entries }
    public func clear() { entries.removeAll() }

    public static func redactHeaders(_ headers: [String: String]) -> [String: String] {
        let sensitive: Set<String> = ["authorization", "cookie", "set-cookie", "proxy-authorization", "x-token"]
        var out: [String: String] = [:]
        for (k, v) in headers {
            out[k] = sensitive.contains(k.lowercased()) ? "••••••" : v
        }
        return out
    }

    public static func truncate(_ body: String) -> String {
        let data = Data(body.utf8)
        guard data.count > maxBodyBytes else { return body }
        let prefix = String(decoding: data.prefix(maxBodyBytes), as: UTF8.self)
        return prefix + "\n…[截断，共 \(data.count) 字节]"
    }
}

/// 简易令牌桶，按 `concurrentRate` 文本（如 "3/1" 表示每秒 3 次）限流。
public actor RateLimiter {
    private let capacity: Double
    private let refillPerSecond: Double
    private var tokens: Double
    private var lastRefill: Date

    public init(rate: Double, capacity: Double? = nil) {
        self.capacity = max(1, capacity ?? rate)
        self.refillPerSecond = max(0.01, rate)
        self.tokens = self.capacity
        self.lastRefill = Date()
    }

    /// 解析 Android `concurrentRate` 格式："3/1"（次数/秒）或 "500"（毫秒间隔）。
    public static func from(concurrentRate: String?) -> RateLimiter? {
        guard let raw = concurrentRate?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let parts = raw.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, let count = Double(parts[0]), let seconds = Double(parts[1]), count > 0, seconds > 0 {
            return RateLimiter(rate: count / seconds)
        }
        if let ms = Double(raw), ms > 0 {
            return RateLimiter(rate: 1000 / ms, capacity: 1)
        }
        return nil
    }

    public func acquire() async {
        while true {
            refill()
            if tokens >= 1 {
                tokens -= 1
                return
            }
            let wait = (1 - tokens) / refillPerSecond
            try? await Task.sleep(for: .milliseconds(max(10, Int(wait * 1000))))
        }
    }

    private func refill() {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastRefill)
        tokens = min(capacity, tokens + elapsed * refillPerSecond)
        lastRefill = now
    }
}
