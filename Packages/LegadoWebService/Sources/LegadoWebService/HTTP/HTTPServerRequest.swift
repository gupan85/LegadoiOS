import Foundation

// MARK: - JSON value

/// 轻量、严格并发的 JSON 值模型：用于 MCP 协议与 Web 接口的请求/响应组装。
public enum JSONValue: Sendable, Equatable, Hashable {
    case null
    case bool(Bool)
    case int(Int64)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer() {
            if single.decodeNil() { self = .null; return }
            if let value = try? single.decode(Bool.self) { self = .bool(value); return }
            if let value = try? single.decode(Int64.self) { self = .int(value); return }
            if let value = try? single.decode(Double.self) { self = .number(value); return }
            if let value = try? single.decode(String.self) { self = .string(value); return }
        }
        if let keyed = try? decoder.container(keyedBy: DynamicCodingKey.self) {
            var object: [String: JSONValue] = [:]
            for key in keyed.allKeys {
                object[key.stringValue] = try keyed.decode(JSONValue.self, forKey: key)
            }
            self = .object(object)
            return
        }
        if var unkeyed = try? decoder.unkeyedContainer() {
            var array: [JSONValue] = []
            while !unkeyed.isAtEnd {
                array.append(try unkeyed.decode(JSONValue.self))
            }
            self = .array(array)
            return
        }
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "不支持的 JSON 值"))
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .null:
            var container = encoder.singleValueContainer()
            try container.encodeNil()
        case .bool(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .int(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .number(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .string(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .array(let value):
            var container = encoder.unkeyedContainer()
            for item in value { try container.encode(item) }
        case .object(let value):
            var container = encoder.container(keyedBy: DynamicCodingKey.self)
            for key in value.keys.sorted() {
                try container.encode(value[key]!, forKey: DynamicCodingKey(stringValue: key)!)
            }
        }
    }
}

extension JSONValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int64) { self = .int(value) }
}

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .number(value) }
}

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        var object: [String: JSONValue] = [:]
        for (key, value) in elements { object[key] = value }
        self = .object(object)
    }
}

public extension JSONValue {
    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .int(let value): return Int(value)
        case .number(let value): return Int(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .number(let value): return value
        default: return nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    /// 紧凑 JSON 字符串（对象按键排序）。
    func encodedString(sortedKeys: Bool = true) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = sortedKeys ? [.sortedKeys, .withoutEscapingSlashes] : [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }

    /// 美化 JSON 字符串（2 空格缩进、键排序、不转义斜杠）。
    func prettyString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }

    static func parse(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    static func parse(_ text: String) -> JSONValue? {
        parse(Data(text.utf8))
    }
}

struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
    init?(intValue: Int) { self.stringValue = "\(intValue)"; self.intValue = intValue }
    init?(_ stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
}

// MARK: - HTTP request

/// 服务端解析得到的 HTTP/1.1 请求（头名统一小写，查询参数已解码）。
public struct HTTPServerRequest: Sendable {
    public let method: String
    public let target: String
    public let path: String
    public let query: [String: String]
    public let headers: [String: String]
    public let body: Data

    public init(
        method: String, target: String, path: String? = nil, query: [String: String] = [:],
        headers: [String: String] = [:], body: Data = Data()
    ) {
        self.method = method.uppercased()
        self.target = target
        let parsed = Self.parseTarget(target)
        self.path = path ?? parsed.path
        self.query = query.isEmpty ? parsed.query : query
        var normalized: [String: String] = [:]
        for (key, value) in headers { normalized[key.lowercased()] = value }
        self.headers = normalized
        self.body = body
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    public var contentType: String? { header("content-type") }

    public var bodyText: String { String(decoding: body, as: UTF8.self) }

    public func queryValue(_ name: String) -> String? {
        guard let value = query[name], !value.isEmpty else { return nil }
        return value
    }

    /// 解析 target（可含绝对 URL / 查询串）为路径与查询字典。
    static func parseTarget(_ target: String) -> (path: String, query: [String: String]) {
        var raw = target
        if let schemeRange = raw.range(of: "://") {
            // 绝对 URL：跳过 scheme://host[:port]
            let afterScheme = raw[schemeRange.upperBound...]
            if let slash = afterScheme.firstIndex(of: "/") {
                raw = String(afterScheme[slash...])
            } else if let question = afterScheme.firstIndex(of: "?") {
                raw = "/" + String(afterScheme[question...])
            } else {
                raw = "/"
            }
        }
        var pathPart = raw
        var queryPart = ""
        if let hash = pathPart.firstIndex(of: "#") { pathPart = String(pathPart[..<hash]) }
        if let question = pathPart.firstIndex(of: "?") {
            queryPart = String(pathPart[pathPart.index(after: question)...])
            pathPart = String(pathPart[..<question])
        }
        let path = pathPart.removingPercentEncoding ?? pathPart
        var query: [String: String] = [:]
        for pair in queryPart.split(separator: "&", omittingEmptySubsequences: true) {
            let text = String(pair)
            let key: String
            let value: String
            if let eq = text.firstIndex(of: "=") {
                key = String(text[..<eq])
                value = String(text[text.index(after: eq)...])
            } else {
                key = text
                value = ""
            }
            let decodedKey = decodeFormComponent(key)
            let decodedValue = decodeFormComponent(value)
            if !decodedKey.isEmpty, query[decodedKey] == nil { query[decodedKey] = decodedValue }
        }
        return (path.isEmpty ? "/" : path, query)
    }

    private static func decodeFormComponent(_ value: String) -> String {
        let plus = value.replacingOccurrences(of: "+", with: " ")
        return plus.removingPercentEncoding ?? plus
    }
}

// MARK: - HTTP response

public struct HTTPServerResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int = 200, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func jsonValue(_ value: JSONValue, status: Int = 200, headers: [String: String] = [:]) -> HTTPServerResponse {
        var all = headers
        all["Content-Type"] = "application/json; charset=utf-8"
        return HTTPServerResponse(status: status, headers: all, body: Data(value.encodedString().utf8))
    }

    public static func jsonObject(_ object: Any, status: Int = 200) -> HTTPServerResponse {
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        guard JSONSerialization.isValidJSONObject(object), let data = try? JSONSerialization.data(withJSONObject: object, options: options) else {
            return .jsonValue(["isSuccess": false, "errorMsg": "响应序列化失败", "data": nil], status: 500)
        }
        return HTTPServerResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: data)
    }

    public static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPServerResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else {
            return .jsonValue(["isSuccess": false, "errorMsg": "响应序列化失败", "data": nil], status: 500)
        }
        return HTTPServerResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: data)
    }

    public static func text(_ text: String, status: Int = 200, contentType: String = "text/plain; charset=utf-8") -> HTTPServerResponse {
        HTTPServerResponse(status: status, headers: ["Content-Type": contentType], body: Data(text.utf8))
    }

    public static func html(_ html: String, status: Int = 200) -> HTTPServerResponse {
        HTTPServerResponse(status: status, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
    }

    public static func empty(status: Int = 204, headers: [String: String] = [:]) -> HTTPServerResponse {
        HTTPServerResponse(status: status, headers: headers, body: Data())
    }

    public func serialized() -> Data {
        var lines = ["HTTP/1.1 \(status) \(Self.reason(for: status))"]
        var merged = headers
        merged["Content-Length"] = "\(body.count)"
        merged["Connection"] = "close"
        merged["Cache-Control"] = merged["Cache-Control"] ?? "no-store"
        merged["X-Content-Type-Options"] = "nosniff"
        for key in merged.keys.sorted() {
            lines.append("\(key): \(merged[key] ?? "")")
        }
        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        data.append(body)
        return data
    }

    public static func reason(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 201: "Created"
        case 202: "Accepted"
        case 204: "No Content"
        case 301: "Moved Permanently"
        case 302: "Found"
        case 304: "Not Modified"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 408: "Request Timeout"
        case 411: "Length Required"
        case 413: "Payload Too Large"
        case 415: "Unsupported Media Type"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        default: "Status"
        }
    }
}

// MARK: - HTTP request parser

public enum HTTPParseResult: Sendable {
    case needMore(expectContinue: Bool)
    case request(HTTPServerRequest)
    case invalid(HTTPServerResponse)
}

/// 极简 HTTP/1.1 请求解析器：仅支持 Content-Length 请求体（不支持 chunked），单连接单请求。
public enum HTTPRequestParser {
    public static let maxHeaderBytes = 64 * 1024
    private static let headerSeparator = Data([13, 10, 13, 10])

    public static func parse(_ data: Data, maxBodyBytes: Int = 128 * 1024 * 1024) -> HTTPParseResult {
        guard let separatorRange = data.range(of: headerSeparator) else {
            if data.count > maxHeaderBytes {
                return .invalid(.text("请求头过大", status: 431))
            }
            return .needMore(expectContinue: false)
        }
        let headerData = data.subdata(in: data.startIndex..<separatorRange.lowerBound)
        let headerText = String(decoding: headerData, as: UTF8.self)
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .invalid(.text("请求行缺失", status: 400))
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/") else {
            return .invalid(.text("请求行格式错误", status: 400))
        }
        let method = parts[0].uppercased()
        guard !method.isEmpty, method.allSatisfy({ $0.isLetter }) else {
            return .invalid(.text("请求方法非法", status: 400))
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                return .invalid(.text("请求头格式错误", status: 400))
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return .invalid(.text("请求头名称缺失", status: 400)) }
            if headers[name] == nil { headers[name] = value }
        }
        if let encoding = headers["transfer-encoding"]?.lowercased(), encoding.contains("chunked") {
            return .invalid(.text("不支持分块传输编码，请提供 Content-Length", status: 411))
        }
        var contentLength = 0
        if let rawLength = headers["content-length"] {
            guard let parsed = Int(rawLength.trimmingCharacters(in: .whitespaces)), parsed >= 0 else {
                return .invalid(.text("Content-Length 非法", status: 400))
            }
            contentLength = parsed
        }
        if contentLength > maxBodyBytes {
            return .invalid(.text("请求体超过上限（\(maxBodyBytes) 字节）", status: 413))
        }
        let bodyStart = separatorRange.upperBound
        let available = data.count - bodyStart
        if available < contentLength {
            let expect = headers["expect"]?.lowercased().contains("100-continue") ?? false
            return .needMore(expectContinue: expect)
        }
        let body = data.subdata(in: bodyStart..<(bodyStart + contentLength))
        let request = HTTPServerRequest(
            method: method, target: parts[1], headers: headers, body: body
        )
        return .request(request)
    }
}

// MARK: - Multipart form-data

public struct MultipartPart: Sendable, Equatable {
    public let name: String
    public let filename: String?
    public let contentType: String?
    public let data: Data

    public init(name: String, filename: String? = nil, contentType: String? = nil, data: Data) {
        self.name = name
        self.filename = filename
        self.contentType = contentType
        self.data = data
    }
}

public enum MultipartFormData {
    /// 从 `multipart/form-data; boundary=xxx` 提取 boundary。
    public static func boundary(from contentType: String) -> String? {
        for component in contentType.split(separator: ";") {
            let trimmed = component.trimmingCharacters(in: .whitespaces)
            let lower = trimmed.lowercased()
            guard lower.hasPrefix("boundary=") else { continue }
            var value = String(trimmed.dropFirst("boundary=".count))
            if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            return value.isEmpty ? nil : value
        }
        return nil
    }

    public static func parse(body: Data, boundary: String) -> [MultipartPart] {
        let bytes = [UInt8](body)
        let delimiter = Array("--\(boundary)".utf8)
        guard !delimiter.isEmpty else { return [] }
        var positions: [Int] = []
        var searchStart = 0
        while let found = find(delimiter, in: bytes, from: searchStart) {
            positions.append(found)
            searchStart = found + delimiter.count
        }
        guard !positions.isEmpty else { return [] }
        var parts: [MultipartPart] = []
        for (index, position) in positions.enumerated() {
            var start = position + delimiter.count
            if start + 1 < bytes.count, bytes[start] == 45, bytes[start + 1] == 45 { break } // 结束标记 --
            if start + 1 < bytes.count, bytes[start] == 13, bytes[start + 1] == 10 { start += 2 } else if start < bytes.count, bytes[start] == 10 { start += 1 }
            let end = index + 1 < positions.count ? positions[index + 1] : bytes.count
            guard end > start else { continue }
            var partBytes = Array(bytes[start..<end])
            while partBytes.count >= 2, partBytes[partBytes.count - 2] == 13, partBytes[partBytes.count - 1] == 10 {
                partBytes.removeLast(2)
            }
            guard let headerEnd = find([13, 10, 13, 10], in: partBytes, from: 0) else { continue }
            let headerText = String(decoding: partBytes[0..<headerEnd], as: UTF8.self)
            let contentBytes = Array(partBytes[(headerEnd + 4)...])
            var name: String?
            var filename: String?
            var partContentType: String?
            for line in headerText.components(separatedBy: "\r\n") {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let headerName = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let headerValue = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if headerName == "content-disposition" {
                    let params = parseParameters(headerValue)
                    name = params["name"]
                    filename = params["filename"]
                } else if headerName == "content-type" {
                    partContentType = headerValue
                }
            }
            guard let partName = name, !partName.isEmpty else { continue }
            parts.append(MultipartPart(name: partName, filename: filename, contentType: partContentType, data: Data(contentBytes)))
        }
        return parts
    }

    /// 解析 `form-data; name="file"; filename="a.txt"` 形式的参数。
    static func parseParameters(_ value: String) -> [String: String] {
        var result: [String: String] = [:]
        for component in value.split(separator: ";").dropFirst() {
            let trimmed = component.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }
            result[key] = val
        }
        return result
    }

    private static func find(_ pattern: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard !pattern.isEmpty, bytes.count >= pattern.count, start >= 0, start <= bytes.count - pattern.count else { return nil }
        var index = start
        let limit = bytes.count - pattern.count
        while index <= limit {
            if bytes[index] == pattern[0] {
                var matched = true
                var offset = 1
                while offset < pattern.count {
                    if bytes[index + offset] != pattern[offset] { matched = false; break }
                    offset += 1
                }
                if matched { return index }
            }
            index += 1
        }
        return nil
    }
}
