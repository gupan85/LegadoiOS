import Foundation
import LegadoNetwork

struct WebHTTPLogSummary: Codable, Sendable, Equatable {
    let id: Int64
    let time: Int64
    let method: String
    let url: String
    let statusCode: Int
    let duration: Int
    let error: String?
}

struct WebHTTPLogsPayload: Codable, Sendable, Equatable {
    let recording: Bool
    let logs: [WebHTTPLogSummary]
}

struct WebHTTPLogDetail: Codable, Sendable, Equatable {
    let id: Int64
    let time: Int64
    let method: String
    let url: String
    let statusCode: Int
    let duration: Int
    let error: String?
    let requestHeaders: [String: String]
    let requestBody: String
    let responseHeaders: [String: String]
    let responseBody: String

    /// 供 MCP `get_http_log` 与 Web 详情页展示的文本形式。
    var text: String {
        var lines: [String] = []
        lines.append("#\(id) \(Self.isoTime(time)) \(method) \(url) -> \(statusCode) \(duration)ms")
        if let error, !error.isEmpty { lines.append("error: \(error)") }
        lines.append("")
        lines.append("-- 请求头 --")
        lines.append(Self.render(headers: requestHeaders))
        lines.append("")
        lines.append("-- 请求正文 --")
        lines.append(requestBody.isEmpty ? "（空）" : requestBody)
        lines.append("")
        lines.append("-- 响应头 --")
        lines.append(Self.render(headers: responseHeaders))
        lines.append("")
        lines.append("-- 响应正文 --")
        lines.append(responseBody.isEmpty ? "（空）" : responseBody)
        return lines.joined(separator: "\n")
    }

    private static func render(headers: [String: String]) -> String {
        if headers.isEmpty { return "（空）" }
        return headers.keys.sorted().map { "\($0): \(headers[$0] ?? "")" }.joined(separator: "\n")
    }

    private static func isoTime(_ milliseconds: Int64) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }
}

/// HTTP 日志正文脱敏：屏蔽常见密钥字段（password/token/secret/authorization/cookie/apiKey 等）。
public enum HTTPLogSanitizer {
    private static let pattern = "(?i)(\"(?:password|passwd|pwd|token|access[_-]?token|refresh[_-]?token|secret|authorization|cookie|set-cookie|api[_-]?key|session[_-]?id)\"\\s*:\\s*\")[^\"]*(\")"
    private static let regex = try? NSRegularExpression(pattern: pattern)

    public static func redactBody(_ body: String) -> String {
        guard let regex, !body.isEmpty else { return body }
        let range = NSRange(body.startIndex..., in: body)
        return regex.stringByReplacingMatches(in: body, range: range, withTemplate: "$1••••••$2")
    }
}

extension LegadoWebService {
    func webHTTPLogs(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        let requested = request.queryValue("limit").flatMap(Int.init) ?? HTTPLogStore.maxEntries
        let limit = min(max(requested, 1), HTTPLogStore.maxEntries)
        let entries = await httpLogs.all()
        let catalog = await httpLogCatalog.catalog(entries)
        // 最新在前。
        let summaries = catalog.suffix(limit).reversed().map { pair in
            WebHTTPLogSummary(
                id: pair.id,
                time: Int64(pair.entry.date.timeIntervalSince1970 * 1000),
                method: pair.entry.method,
                url: pair.entry.url,
                statusCode: pair.entry.statusCode,
                duration: pair.entry.durationMilliseconds,
                error: nil
            )
        }
        let payload = WebHTTPLogsPayload(recording: isHTTPLogRecordingEnabled, logs: Array(summaries))
        return APIEnvelope.ok(payload)
    }

    func webHTTPLog(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let raw = request.queryValue("id"), let id = Int64(raw) else {
            return APIEnvelope.failure("参数id不能为空")
        }
        _ = await httpLogCatalog.catalog(await httpLogs.all())
        guard let entry = await httpLogCatalog.entry(id: id) else {
            return APIEnvelope.failure("未找到 HTTP 记录 #\(id)")
        }
        let detail = Self.detail(from: entry, id: id)
        return APIEnvelope.ok(detail)
    }

    static func detail(from entry: HTTPLogEntry, id: Int64) -> WebHTTPLogDetail {
        WebHTTPLogDetail(
            id: id,
            time: Int64(entry.date.timeIntervalSince1970 * 1000),
            method: entry.method,
            url: entry.url,
            statusCode: entry.statusCode,
            duration: entry.durationMilliseconds,
            error: nil,
            requestHeaders: HTTPLogStore.redactHeaders(entry.requestHeaders),
            requestBody: HTTPLogStore.truncate(HTTPLogSanitizer.redactBody(entry.requestBody)),
            responseHeaders: HTTPLogStore.redactHeaders(entry.responseHeaders),
            responseBody: HTTPLogStore.truncate(HTTPLogSanitizer.redactBody(entry.responseBody))
        )
    }
}
