import Foundation

/// 内置帮助文档（18 篇 Markdown，来自包资源 `Resources/help`）。
/// App 的帮助中心与 MCP `legado://help/*.md` 资源共用同一份目录。
public struct HelpDocument: Sendable, Hashable, Identifiable {
    /// 文档名（不含 `.md`），如 `jsHelp`。
    public let name: String
    /// 标题（取 Markdown 首个 `# ` 标题，缺省回退为文档名）。
    public let title: String
    /// 摘要（首个非标题正文行，最多 80 字）。
    public let summary: String
    /// 正文 Markdown。
    public let markdown: String

    public var id: String { name }
    /// MCP 资源 URI（对齐设计文档 `legado://help/<name>.md`）。
    public var resourceURI: String { "legado://help/\(name).md" }
}

public enum WebHelpResources {
    /// 文档展示顺序（按主题分组：基础规则 → 书源/订阅 → 其它设置）。
    public static let orderedNames: [String] = [
        "appHelp", "ruleHelp", "jsHelp", "xpathHelp", "regexHelp", "debugHelp",
        "SourceMBookHelp", "SourceMRssHelp", "rssRuleHelp", "readMenuHelp",
        "replaceRuleHelp", "txtTocRuleHelp", "dictRuleHelp", "httpTTSHelp",
        "webDavHelp", "webDavBookHelp", "autoTaskHelp", "ExtensionContentType"
    ]

    /// 全部帮助文档（按 `orderedNames` 排序，未知文件按名称追加在后）。
    public static func all() -> [HelpDocument] {
        let directory = resourceDirectory()
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var names = Set(files.filter { $0.pathExtension.lowercased() == "md" }.map { $0.deletingPathExtension().lastPathComponent })
        var ordered: [String] = []
        for name in orderedNames where names.remove(name) != nil { ordered.append(name) }
        ordered.append(contentsOf: names.sorted())
        return ordered.compactMap { document(named: $0) }
    }

    /// 按名称读取文档；名称可带或不带 `.md` 后缀。
    public static func document(named rawName: String) -> HelpDocument? {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".md") { name = String(name.dropLast(3)) }
        guard !name.isEmpty, !name.contains("/"), !name.contains("..") else { return nil }
        let url = resourceDirectory().appendingPathComponent("\(name).md")
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { return nil }
        return HelpDocument(name: name, title: title(of: text, fallback: name), summary: summary(of: text), markdown: text)
    }

    /// 解析 MCP 资源 URI（`legado://help/<name>` 或 `legado://help/<name>.md`）。
    public static func document(forResourceURI uri: String) -> HelpDocument? {
        let prefix = "legado://help/"
        guard uri.hasPrefix(prefix) else { return nil }
        return document(named: String(uri.dropFirst(prefix.count)))
    }

    public static func resourceURI(for name: String) -> String {
        "legado://help/\(name).md"
    }

    static func resourceDirectory() -> URL {
        if let url = Bundle.module.url(forResource: "help", withExtension: nil) { return url }
        return Bundle.module.bundleURL.appendingPathComponent("help", isDirectory: true)
    }

    private static func title(of markdown: String, fallback: String) -> String {
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false).prefix(12) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                let value = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { return value }
            }
        }
        return fallback
    }

    private static func summary(of markdown: String) -> String {
        var skippedTitle = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("```") || trimmed.hasPrefix("---") { continue }
            if trimmed.hasPrefix("# ") && !skippedTitle { skippedTitle = true; continue }
            let plain = trimmed
                .replacingOccurrences(of: "^#+\\s*", with: "", options: .regularExpression)
                .replacingOccurrences(of: "[*`>#]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if plain.isEmpty { continue }
            return plain.count > 80 ? String(plain.prefix(80)) + "…" : plain
        }
        return ""
    }
}
