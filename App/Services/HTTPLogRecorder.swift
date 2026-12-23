import Foundation
import LegadoCore
import LegadoNetwork
import LegadoWebService

/// HTTP 日志记录器（Phase 10）：仅在开启时记录，环形缓冲 50 条（由 `HTTPLogStore` 维护），
/// 请求/响应正文先脱敏再截断至 8 KiB，敏感请求头统一替换为 `••••••`。
actor HTTPLogRecorder {
    let store: HTTPLogStore
    private var enabled: Bool

    init(store: HTTPLogStore = HTTPLogStore(), enabled: Bool = false) {
        self.store = store
        self.enabled = enabled
    }

    func setEnabled(_ value: Bool) {
        enabled = value
    }

    func isEnabled() -> Bool { enabled }

    func record(_ entry: HTTPLogEntry) async {
        guard enabled else { return }
        await store.record(entry)
    }

    func recordSuccess(request: HTTPRequest, response: HTTPResponse) async {
        guard enabled else { return }
        let entry = HTTPLogEntry(
            date: Date(),
            method: request.method,
            url: request.url.absoluteString,
            statusCode: response.statusCode,
            durationMilliseconds: response.durationMilliseconds,
            requestHeaders: Self.redactHeaders(request.headers),
            requestBody: Self.clip(request.body.map { String(decoding: $0, as: UTF8.self) } ?? ""),
            responseHeaders: Self.redactHeaders(response.headers),
            responseBody: Self.clip(response.text)
        )
        await store.record(entry)
    }

    func recordFailure(request: HTTPRequest, error: Error, durationMilliseconds: Int) async {
        guard enabled else { return }
        let message: String
        if let legado = error as? LegadoError {
            message = legado.userMessage
        } else {
            message = error.localizedDescription
        }
        let entry = HTTPLogEntry(
            date: Date(),
            method: request.method,
            url: request.url.absoluteString,
            statusCode: 0,
            durationMilliseconds: max(0, durationMilliseconds),
            requestHeaders: Self.redactHeaders(request.headers),
            requestBody: Self.clip(request.body.map { String(decoding: $0, as: UTF8.self) } ?? ""),
            responseHeaders: [:],
            responseBody: Self.clip("请求失败：\(message)")
        )
        await store.record(entry)
    }

    static func redactHeaders(_ headers: [String: String]) -> [String: String] {
        var result = HTTPLogStore.redactHeaders(headers)
        let extraSensitive: Set<String> = ["x-legado-token", "x-token", "authentication", "x-api-key"]
        for (key, _) in headers where extraSensitive.contains(key.lowercased()) {
            result[key] = "••••••"
        }
        return result
    }

    /// 先脱敏再截断：避免截断边界把密钥切成两半而漏过脱敏。
    static func clip(_ body: String) -> String {
        HTTPLogStore.truncate(HTTPLogSanitizer.redactBody(body))
    }
}

/// 记录 HTTP 日志的 `HTTPClient` 装饰器：增加日志能力，不改变原有网络语义与错误传递。
final class HTTPLogRecordingClient: HTTPClient, Sendable {
    let base: HTTPClient
    let recorder: HTTPLogRecorder

    init(base: HTTPClient, recorder: HTTPLogRecorder) {
        self.base = base
        self.recorder = recorder
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let started = Date()
        do {
            let response = try await base.send(request)
            await recorder.recordSuccess(request: request, response: response)
            return response
        } catch {
            let elapsed = max(0, Int(Date().timeIntervalSince(started) * 1000))
            await recorder.recordFailure(request: request, error: error, durationMilliseconds: elapsed)
            throw error
        }
    }
}
