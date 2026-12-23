import Foundation

/// 发现页分类项，对应 Android `ExploreKind`。
/// `exploreUrl` 的常见写法是 `分类::url` 以 `&&` 或换行分隔；也支持 JSON 数组（含 type/action 等字段）。
public struct ExploreKind: Codable, Sendable, Hashable, Identifiable {
    public var title: String
    public var url: String?
    public var type: String
    public var action: String?

    public var id: String { "\(type)|\(title)|\(url ?? "")" }

    public init(title: String = "", url: String? = nil, type: String = "url", action: String? = nil) {
        self.title = title
        self.url = url
        self.type = type
        self.action = action
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        type = (try? c.decode(String.self, forKey: .type)) ?? "url"
        action = try? c.decodeIfPresent(String.self, forKey: .action)
    }

    /// 解析 `exploreUrl` 文本为分类列表。
    public static func parseList(_ raw: String) -> [ExploreKind] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("["), let data = trimmed.data(using: .utf8),
           let list = try? JSONDecoder().decode([ExploreKind].self, from: data) {
            return dedupe(list.filter { !$0.title.isEmpty })
        }
        let parts = trimmed.components(separatedBy: .newlines)
            .flatMap { $0.components(separatedBy: "&&") }
        var result: [ExploreKind] = []
        for part in parts {
            let line = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let pieces = line.components(separatedBy: "::")
            let title = pieces[0].trimmingCharacters(in: .whitespaces)
            let url = pieces.count > 1
                ? pieces.dropFirst().joined(separator: "::").trimmingCharacters(in: .whitespaces)
                : ""
            guard !title.isEmpty else { continue }
            result.append(ExploreKind(title: title, url: url.isEmpty ? nil : url))
        }
        return dedupe(result)
    }

    private static func dedupe(_ list: [ExploreKind]) -> [ExploreKind] {
        var seen: Set<String> = []
        return list.filter { seen.insert($0.id).inserted }
    }
}
