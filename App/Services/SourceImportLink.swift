import Foundation

/// 书源导入来源：远程 URL 或直接粘贴/扫描到的 JSON/JS 文本。
enum SourceImportLink: Equatable, Sendable {
    case remote(URL)
    case inline(String)
}

enum SourceImportLinkError: LocalizedError, Equatable {
    case empty
    case unsupported(String)
    case invalidURL(String)

    var errorDescription: String? {
        switch self {
        case .empty: "请输入书源链接"
        case .unsupported(let message): message
        case .invalidURL(let message): message
        }
    }
}

/// 统一解析网络导入、二维码导入与 Android Legado 唤起链接（`legado://import/bookSource?src=...`）。
enum SourceImportLinkParser {
    static func parse(_ raw: String) throws -> SourceImportLink {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SourceImportLinkError.empty }

        // 先识别 JSON / JS 单文件书源，避免被 URL 解析误判。
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") || SourceImportExport.looksLikeJsSource(trimmed) {
            return .inline(trimmed)
        }

        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() {
            switch scheme {
            case "http", "https":
                return .remote(try validatedHTTPURL(url))
            case "legado", "yuedu":
                return try parseDeepLink(url)
            default:
                throw SourceImportLinkError.unsupported("不支持 \(scheme):// 链接，仅支持 http/https 书源链接")
            }
        }

        // 容错：用户省略协议时按 https 补全（仅限不含空白的域名/路径形式）。
        if !trimmed.contains(where: \.isWhitespace),
           let url = URL(string: "https://\(trimmed)"),
           let host = url.host, host.contains(".") {
            return .remote(try validatedHTTPURL(url))
        }
        throw SourceImportLinkError.invalidURL("请输入 http:// 或 https:// 开头的书源链接，或粘贴书源 JSON/JS")
    }

    private static func validatedHTTPURL(_ url: URL) throws -> URL {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            throw SourceImportLinkError.invalidURL("请输入有效的 http:// 或 https:// 书源链接")
        }
        return url
    }

    private static func parseDeepLink(_ url: URL) throws -> SourceImportLink {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == "import",
              components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() == "booksource" else {
            throw SourceImportLinkError.unsupported("仅支持 legado://import/bookSource?src=... 书源导入链接")
        }
        guard let src = components.queryItems?
            .first(where: { ["src", "url"].contains($0.name.lowercased()) })?
            .value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !src.isEmpty else {
            throw SourceImportLinkError.invalidURL("导入链接缺少 src 参数")
        }
        guard src.lowercased().hasPrefix("http://") || src.lowercased().hasPrefix("https://"),
              let inner = URL(string: src) else {
            throw SourceImportLinkError.invalidURL("导入链接的 src 参数必须是 http/https 地址")
        }
        return .remote(try validatedHTTPURL(inner))
    }
}

/// 最近成功导入过的网络书源地址（仅保存链接，不保存响应内容），对齐 Android Legado 的最近使用记录。
struct SourceImportHistory {
    static let storageKey = "legado.source.import.recentURLs.v1"
    static let maxCount = 8

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func urls() -> [String] {
        defaults.stringArray(forKey: Self.storageKey) ?? []
    }

    func record(_ url: URL) {
        let value = url.absoluteString
        guard value.lowercased().hasPrefix("http://") || value.lowercased().hasPrefix("https://") else { return }
        var list = urls().filter { $0 != value }
        list.insert(value, at: 0)
        if list.count > Self.maxCount { list = Array(list.prefix(Self.maxCount)) }
        defaults.set(list, forKey: Self.storageKey)
    }

    func clear() {
        defaults.removeObject(forKey: Self.storageKey)
    }
}
