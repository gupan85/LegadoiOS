import Foundation
import LegadoNetwork

public enum WebDAVError: Error, LocalizedError, Sendable, Equatable {
    case invalidURL(String)
    case unauthorized
    case unexpectedStatus(method: String, path: String, status: Int, body: String)
    case notFound(path: String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let value): return "WebDAV 地址无效：\(value)"
        case .unauthorized: return "WebDAV 认证失败（401），请检查用户名或密码"
        case .unexpectedStatus(let method, let path, let status, let body):
            let suffix = body.isEmpty ? "" : "：\(body.prefix(160))"
            return "WebDAV \(method) \(path) 失败（HTTP \(status)）\(suffix)"
        case .notFound(let path): return "WebDAV 文件不存在：\(path)"
        case .invalidResponse(let detail): return "WebDAV 响应无法解析：\(detail)"
        }
    }
}

/// WebDAV 资源（PROPFIND 响应条目）。
public struct WebDAVResource: Sendable, Hashable, Identifiable {
    /// 服务器返回的原始 href。
    public var href: String
    /// 解码后的末级名称。
    public var name: String
    public var isDirectory: Bool
    public var size: Int64
    public var modifiedAt: Date?

    public var id: String { href }

    public init(href: String, name: String, isDirectory: Bool = false, size: Int64 = 0, modifiedAt: Date? = nil) {
        self.href = href
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

/// 轻量 WebDAV 客户端（PUT/GET/PROPFIND/MKCOL/DELETE/HEAD，Basic 认证），基于 `HTTPClient`。
public actor WebDAVClient {
    public let baseURL: URL
    private let username: String?
    private let password: String?
    private let http: HTTPClient

    public init(baseURL: URL, username: String? = nil, password: String? = nil, http: HTTPClient) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.http = http
    }

    public init?(urlString: String, username: String? = nil, password: String? = nil, http: HTTPClient) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else {
            return nil
        }
        self.init(baseURL: url, username: username, password: password, http: http)
    }

    // MARK: - URL

    /// 把相对路径解析为完整 URL（逐段 percent-encode，保留 `/`）。
    public nonisolated func url(for path: String) -> URL? {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        let segments = path.split(separator: "/", omittingEmptySubsequences: true).map { segment -> String in
            String(segment).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? String(segment)
        }
        guard !segments.isEmpty else { return URL(string: base) }
        return URL(string: base + "/" + segments.joined(separator: "/"))
    }

    private func headers(extra: [String: String] = [:]) -> [String: String] {
        var result = extra
        if let username, !username.isEmpty {
            let raw = "\(username):\(password ?? "")"
            result["Authorization"] = "Basic " + Data(raw.utf8).base64EncodedString()
        }
        return result
    }

    private func send(method: String, path: String, body: Data? = nil, headers extra: [String: String] = [:], timeout: TimeInterval = 60) async throws -> HTTPResponse {
        guard let target = url(for: path) else { throw WebDAVError.invalidURL(path) }
        var requestHeaders = headers(extra: extra)
        if requestHeaders["Content-Type"] == nil, body != nil {
            requestHeaders["Content-Type"] = "application/octet-stream"
        }
        let request = HTTPRequest(url: target, method: method, headers: requestHeaders, body: body, timeout: timeout)
        let response = try await http.send(request)
        if response.statusCode == 401 || response.statusCode == 403 { throw WebDAVError.unauthorized }
        return response
    }

    private static func check(_ response: HTTPResponse, method: String, path: String, accepted: ClosedRange<Int>) throws {
        guard accepted.contains(response.statusCode) else {
            throw WebDAVError.unexpectedStatus(method: method, path: path, status: response.statusCode, body: response.text)
        }
    }

    // MARK: - Operations

    /// MKCOL 创建集合（目录已存在 405 视为成功）。
    public func makeCollection(path: String) async throws {
        let response = try await send(method: "MKCOL", path: path)
        if response.statusCode == 405 || response.statusCode == 301 { return }
        try Self.check(response, method: "MKCOL", path: path, accepted: 200...299)
    }

    /// 逐级创建目录（忽略已存在）。
    public func ensureDirectory(_ path: String) async throws {
        let segments = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var current = ""
        for segment in segments {
            current += (current.isEmpty ? "" : "/") + segment
            try await makeCollection(path: current)
        }
    }

    /// PUT 上传文件；自动确保父目录存在。
    public func put(path: String, data: Data, contentType: String = "application/octet-stream") async throws {
        if let slash = path.lastIndex(of: "/") {
            let parent = String(path[..<slash])
            if !parent.isEmpty { try await ensureDirectory(parent) }
        }
        let response = try await send(method: "PUT", path: path, body: data, headers: ["Content-Type": contentType])
        try Self.check(response, method: "PUT", path: path, accepted: 200...299)
    }

    /// GET 下载文件；404 返回 nil（`optional` 为 false 时抛 `notFound`）。
    public func get(path: String, optional: Bool = false) async throws -> Data? {
        let response = try await send(method: "GET", path: path)
        if response.statusCode == 404 {
            if optional { return nil }
            throw WebDAVError.notFound(path: path)
        }
        try Self.check(response, method: "GET", path: path, accepted: 200...299)
        return response.data
    }

    public func delete(path: String) async throws {
        let response = try await send(method: "DELETE", path: path)
        if response.statusCode == 404 { return }
        try Self.check(response, method: "DELETE", path: path, accepted: 200...299)
    }

    public func exists(path: String) async throws -> Bool {
        let response = try await send(method: "PROPFIND", path: path, headers: ["Depth": "0", "Content-Type": "application/xml; charset=utf-8"])
        if response.statusCode == 404 { return false }
        try Self.check(response, method: "PROPFIND", path: path, accepted: 200...299)
        return true
    }

    /// PROPFIND 列举目录（Depth: 1），自动排除目录自身条目。
    public func list(path: String, depth: Int = 1) async throws -> [WebDAVResource] {
        let response = try await send(method: "PROPFIND", path: path, headers: ["Depth": "\(depth)", "Content-Type": "application/xml; charset=utf-8"])
        if response.statusCode == 404 { return [] }
        try Self.check(response, method: "PROPFIND", path: path, accepted: 200...299)
        let parsed = WebDAVMultistatusParser.parse(response.data)
        guard depth > 0 else { return parsed }
        // 排除自身（末级名称与请求目录一致且为目录）
        let selfName = path.split(separator: "/").last.map(String.init) ?? ""
        return parsed.filter { resource in
            !(resource.isDirectory && (resource.name == selfName || resource.name.isEmpty))
        }
    }
}

/// PROPFIND multistatus XML 解析器（忽略命名空间前缀，仅按 localName 匹配）。
final class WebDAVMultistatusParser: NSObject, XMLParserDelegate {
    private var resources: [WebDAVResource] = []
    private var current: (href: String, size: Int64, modified: Date?, isDirectory: Bool)?
    private var text = ""
    private var capturing: String?
    private let dateFormatters: [DateFormatter]

    override init() {
        let formats = ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, dd MMM yyyy HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ss'Z'"]
        dateFormatters = formats.map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            return formatter
        }
        super.init()
    }

    static func parse(_ data: Data) -> [WebDAVResource] {
        let delegate = WebDAVMultistatusParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.resources
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = Self.localName(elementName)
        text = ""
        switch name {
        case "response":
            current = ("", 0, nil, false)
        case "href", "getcontentlength", "getlastmodified":
            capturing = name
        case "collection":
            if current != nil { current?.isDirectory = true }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturing != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = Self.localName(elementName)
        switch name {
        case "href":
            if capturing == "href" { current?.href = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            capturing = nil
        case "getcontentlength":
            if capturing == "getcontentlength" {
                current?.size = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            }
            capturing = nil
        case "getlastmodified":
            if capturing == "getlastmodified" {
                let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
                current?.modified = dateFormatters.compactMap { $0.date(from: raw) }.first
            }
            capturing = nil
        case "response":
            if let item = current {
                let decodedHref = item.href.removingPercentEncoding ?? item.href
                let trimmed = decodedHref.hasSuffix("/") ? String(decodedHref.dropLast()) : decodedHref
                let name = trimmed.split(separator: "/").last.map(String.init) ?? ""
                resources.append(WebDAVResource(href: item.href, name: name, isDirectory: item.isDirectory, size: item.size, modifiedAt: item.modified))
            }
            current = nil
        default:
            break
        }
    }

    private static func localName(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...]).lowercased()
        }
        return elementName.lowercased()
    }
}
