import Foundation
import LegadoCore
import LegadoNetwork

/// MCP 文本输出格式化（对齐 Android `McpFormat`）。
public enum MCPFormat {
    public static let truncateLimit = 100_000

    public struct SourceSummary: Codable, Sendable, Equatable {
        public let bookSourceName: String
        public let bookSourceUrl: String
        public let bookSourceGroup: String
        public let enabled: Bool
        public let isJsSource: Bool
    }

    /// 自动识别书源提交格式：首个非空白字符为 `{` 或 `[` 视为 JSON，否则视为 JS 脚本。
    public static func detectFormat(_ source: String) -> String {
        let first = source.first { !$0.isWhitespace && $0 != "\u{FEFF}" }
        return first == "{" || first == "[" ? "json" : "js"
    }

    public static func summarizeSources(_ sources: [BookSource], search: String?) -> [SourceSummary] {
        let summaries = sources.map {
            SourceSummary(
                bookSourceName: $0.bookSourceName, bookSourceUrl: $0.bookSourceUrl,
                bookSourceGroup: $0.bookSourceGroup ?? "", enabled: $0.enabled, isJsSource: $0.isJsSource
            )
        }
        guard let search, !search.isEmpty else { return summaries }
        return summaries.filter {
            $0.bookSourceName.localizedCaseInsensitiveContains(search) || $0.bookSourceUrl.localizedCaseInsensitiveContains(search)
        }
    }

    public static func prettyJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }

    public static func prettyJSON(raw: String) -> String {
        guard let value = JSONValue.parse(raw) else { return raw }
        return value.prettyString()
    }

    public static func truncate(_ text: String, limit: Int = truncateLimit) -> String {
        if text.count <= limit { return text }
        return String(text.prefix(limit)) + "\n…[已截断,原文 \(text.count) 字符]"
    }

    public static func renderCheckResult(_ source: BookSource, _ result: SourceCheckResult) -> String {
        let detail = result.detail.isEmpty ? "" : ":\(result.detail)"
        return "[\(result.status.label)] \(source.bookSourceName)(\(source.bookSourceUrl))\(detail)"
    }

    public static func renderCheckSummary(
        requestedSources: [BookSource],
        results: [String: SourceCheckResult],
        messages: [String: String]
    ) -> String {
        var failed: [String] = []
        var passed: [String] = []
        var uncheckable: [String] = []
        var pending: [String] = []
        for source in requestedSources {
            let result = results[source.bookSourceUrl]
            let message = messages[source.bookSourceUrl] ?? ""
            switch result?.status {
            case .failed: failed.append(renderCheckResult(source, result!))
            case .passed: passed.append(renderCheckResult(source, result!))
            case .uncheckable: uncheckable.append(renderCheckResult(source, result!))
            case .notCompleted: pending.append(renderCheckResult(source, result!))
            case .none:
                let label = "\(source.bookSourceName)(\(source.bookSourceUrl))"
                let detail = message.isEmpty ? "" : ":\(message)"
                pending.append("[未完成] \(label)\(detail)")
            }
        }
        let total = requestedSources.count
        func section(_ title: String, _ lines: [String]) -> String {
            "\(title) \(lines.count)/\(total):\n" + (lines.isEmpty ? "(无)" : lines.joined(separator: "\n"))
        }
        return [
            section("失败", failed),
            section("通过", passed),
            section("无法校验", uncheckable),
            section("未完成", pending)
        ].joined(separator: "\n\n")
    }
}
