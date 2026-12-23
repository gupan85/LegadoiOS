import Foundation

/// cURL 与 Legado URL 规则（`url,{"method":...}`）互转失败的原因。
public enum CurlConversionError: Error, LocalizedError, Equatable, Sendable {
    case emptyInput
    case invalidCurl(String)
    case missingURL
    case invalidURL(String)
    case unsupportedOption(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput: "请输入 cURL 命令"
        case .invalidCurl(let detail): "无法解析 cURL：\(detail)"
        case .missingURL: "cURL 中缺少 URL"
        case .invalidURL(let url): "URL 不合法：\(url)"
        case .unsupportedOption(let name): "暂不支持该选项：\(name)"
        }
    }
}

/// cURL 命令 ⇄ URL 规则 转换，对齐 Android `CurlAnalyzeUrlConverter` 的常用能力。
/// 支持：-X/--request、-I/--head、-H/--header、-A/--user-agent、-e/--referer、
/// -d/--data/--data-raw/--data-binary、--json、-b/--cookie、--url、-L/--location、-g；
/// 忽略 -s/-S/-f/-k/-i/-v/--compressed 等仅影响 curl 输出的选项。
public enum CurlConverter {

    public static func looksLikeCurl(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: #"^curl(\.exe)?(\s|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - cURL → URL 规则

    public static func curlToAnalyzeUrl(_ text: String) throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CurlConversionError.emptyInput }
        let tokens = tokenize(text)
        guard let first = tokens.first else { throw CurlConversionError.emptyInput }
        guard first.lowercased() == "curl" || first.lowercased() == "curl.exe" else {
            throw CurlConversionError.invalidCurl("命令必须以 curl 开头")
        }

        var request = Request()
        var endOfOptions = false
        var index = 1

        func nextValue() throws -> String {
            guard index + 1 < tokens.count else {
                throw CurlConversionError.invalidCurl("选项 \(tokens[index]) 缺少参数")
            }
            index += 1
            return tokens[index]
        }

        while index < tokens.count {
            let token = tokens[index]
            if endOfOptions {
                setURL(&request, token)
                index += 1
                continue
            }
            switch token {
            case "--":
                endOfOptions = true
            case "-X", "--request":
                request.customMethod = try nextValue()
            case _ where token.hasPrefix("--request="):
                request.customMethod = String(token.dropFirst("--request=".count))
            case _ where token.hasPrefix("-X") && token.count > 2:
                request.customMethod = String(token.dropFirst(2))
            case "-I", "--head":
                request.head = true
            case "-H", "--header":
                try addHeader(&request, try nextValue())
            case _ where token.hasPrefix("--header="):
                try addHeader(&request, String(token.dropFirst("--header=".count)))
            case _ where token.hasPrefix("-H") && token.count > 2:
                try addHeader(&request, String(token.dropFirst(2)))
            case "-A", "--user-agent":
                try putHeader(&request, "User-Agent", try nextValue())
            case _ where token.hasPrefix("--user-agent="):
                try putHeader(&request, "User-Agent", String(token.dropFirst("--user-agent=".count)))
            case _ where token.hasPrefix("-A") && token.count > 2:
                try putHeader(&request, "User-Agent", String(token.dropFirst(2)))
            case "-e", "--referer":
                try addReferer(&request, try nextValue())
            case _ where token.hasPrefix("--referer="):
                try addReferer(&request, String(token.dropFirst("--referer=".count)))
            case _ where token.hasPrefix("-e") && token.count > 2:
                try addReferer(&request, String(token.dropFirst(2)))
            case "-d", "--data", "--data-raw", "--data-binary", "--data-ascii", "--data-urlencode":
                request.bodyParts.append(try nextValue())
            case _ where token.hasPrefix("--data="):
                request.bodyParts.append(String(token.dropFirst("--data=".count)))
            case _ where token.hasPrefix("--data-raw="):
                request.bodyParts.append(String(token.dropFirst("--data-raw=".count)))
            case _ where token.hasPrefix("--data-binary="):
                request.bodyParts.append(String(token.dropFirst("--data-binary=".count)))
            case _ where token.hasPrefix("--data-ascii="):
                request.bodyParts.append(String(token.dropFirst("--data-ascii=".count)))
            case _ where token.hasPrefix("--data-urlencode="):
                request.bodyParts.append(String(token.dropFirst("--data-urlencode=".count)))
            case _ where token.hasPrefix("-d") && token.count > 2:
                request.bodyParts.append(String(token.dropFirst(2)))
            case "--json":
                request.bodyParts.append(try nextValue())
                request.jsonBody = true
            case _ where token.hasPrefix("--json="):
                request.bodyParts.append(String(token.dropFirst("--json=".count)))
                request.jsonBody = true
            case "-b", "--cookie":
                try addCookie(&request, try nextValue())
            case _ where token.hasPrefix("--cookie="):
                try addCookie(&request, String(token.dropFirst("--cookie=".count)))
            case _ where token.hasPrefix("-b") && token.count > 2:
                try addCookie(&request, String(token.dropFirst(2)))
            case "--url":
                setURL(&request, try nextValue())
            case _ where token.hasPrefix("--url="):
                setURL(&request, String(token.dropFirst("--url=".count)))
            case "-L", "--location":
                request.followRedirects = true
            case "--no-location":
                request.followRedirects = false
            case "-g", "--globoff", "--no-globoff":
                break
            case "-s", "--silent", "-S", "--show-error", "-sS", "-Ss",
                 "-f", "--fail", "--fail-with-body", "--compressed",
                 "-k", "--insecure", "-i", "--include", "-v", "--verbose",
                 "--http1.1", "--http2", "--http2-prior-knowledge",
                 "--no-progress-meter", "--progress-bar":
                break
            case "-o", "--output", "-w", "--write-out", "-m", "--max-time", "--connect-timeout":
                _ = try nextValue()
            case _ where token.hasPrefix("--output=") || token.hasPrefix("--write-out=")
                        || token.hasPrefix("--max-time=") || token.hasPrefix("--connect-timeout="):
                break
            case _ where (token.hasPrefix("-o") || token.hasPrefix("-w")) && token.count > 2:
                break
            case _ where token.hasPrefix("-"):
                throw CurlConversionError.unsupportedOption(token)
            default:
                setURL(&request, token)
            }
            index += 1
        }

        guard !request.url.isEmpty else { throw CurlConversionError.missingURL }
        try validateURL(request.url)

        // 默认头（--json 优先）
        if request.jsonBody {
            putDefaultHeader(&request, "Content-Type", "application/json")
            putDefaultHeader(&request, "Accept", "application/json")
        } else if !request.bodyParts.isEmpty {
            let joined = request.bodyParts.joined(separator: "&")
            let looksJSON = (joined.hasPrefix("{") || joined.hasPrefix("["))
                && (try? JSONSerialization.jsonObject(with: Data(joined.utf8))) != nil
            putDefaultHeader(&request, "Content-Type", looksJSON ? "application/json" : "application/x-www-form-urlencoded")
        }

        let method = try resolveMethod(request)
        let body: String? = request.bodyParts.isEmpty ? nil : request.bodyParts.joined(separator: "&")
        if let body, body.isEmpty, method != "GET" {
            throw CurlConversionError.unsupportedOption("空请求体")
        }

        var optionParts: [String] = []
        if method != "GET" || body != nil {
            optionParts.append("\"method\":\(jsonString(method))")
        }
        if !request.headers.isEmpty {
            optionParts.append("\"headers\":\(jsonObject(request.headers))")
        }
        if let body {
            optionParts.append("\"body\":\(jsonString(body))")
        }
        if !request.followRedirects {
            optionParts.append("\"followRedirects\":false")
        }
        return optionParts.isEmpty ? request.url : request.url + ",{" + optionParts.joined(separator: ",") + "}"
    }

    // MARK: - URL 规则 → cURL

    public static func analyzeUrlToCurl(_ text: String) throws -> String {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw CurlConversionError.emptyInput }
        let (url, optionPart) = AnalyzeUrl.splitOption(raw)
        let urlTrimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlTrimmed.isEmpty else { throw CurlConversionError.missingURL }
        try validateURL(urlTrimmed)

        var method = "GET"
        var headers: [(String, String)] = []
        var body: String?
        var followRedirects = true

        if let optionPart, !optionPart.isEmpty {
            guard let data = optionPart.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CurlConversionError.invalidURL("选项 JSON 无法解析")
            }
            if let m = obj["method"] as? String, !m.isEmpty { method = m.uppercased() }
            if !["GET", "POST", "HEAD"].contains(method) { throw CurlConversionError.unsupportedOption(method) }
            if let h = obj["headers"] as? [String: Any] {
                headers = h.map { ($0.key, "\($0.value)") }.sorted { $0.0 < $1.0 }
            }
            if let b = obj["body"] as? String {
                body = b
            } else if let b = obj["body"], JSONSerialization.isValidJSONObject(b),
                      let d = try? JSONSerialization.data(withJSONObject: b), let s = String(data: d, encoding: .utf8) {
                body = s
            }
            if let f = obj["followRedirects"] as? Bool { followRedirects = f }
        }
        if body != nil, method != "POST" { throw CurlConversionError.unsupportedOption("\(method) 带请求体") }

        var parts: [String] = ["curl", "-g"]
        if followRedirects { parts.append("-L") }
        if method == "HEAD" { parts.append("-I") }
        parts.append(shellQuote(urlTrimmed))
        for (k, v) in headers {
            if method == "POST" && k.lowercased() == "content-type" { continue }
            parts.append("-H")
            parts.append(shellQuote("\(k): \(v)"))
        }
        if let body {
            parts.append("--data-raw")
            parts.append(shellQuote(body))
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Model

    private struct Request {
        var url = ""
        var customMethod: String?
        var headers: [(String, String)] = []
        var bodyParts: [String] = []
        var head = false
        var followRedirects = false
        var jsonBody = false
    }

    private static let supportedMethods: Set<String> = ["GET", "POST", "HEAD"]

    private static func resolveMethod(_ request: Request) throws -> String {
        if request.head { return "HEAD" }
        if let custom = request.customMethod, !custom.isEmpty {
            let upper = custom.uppercased()
            guard supportedMethods.contains(upper) else { throw CurlConversionError.unsupportedOption("-X \(custom)") }
            return upper
        }
        return request.bodyParts.isEmpty ? "GET" : "POST"
    }

    private static func setURL(_ request: inout Request, _ value: String) {
        if request.url.isEmpty { request.url = value }
    }

    private static func validateURL(_ raw: String) throws {
        guard let comps = URLComponents(string: raw), let scheme = comps.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = comps.host, !host.isEmpty else {
            throw CurlConversionError.invalidURL(raw)
        }
    }

    private static func addHeader(_ request: inout Request, _ value: String) throws {
        if value.hasPrefix("@") { throw CurlConversionError.unsupportedOption("--header @file") }
        guard let sep = value.firstIndex(of: ":"), sep != value.startIndex else {
            throw CurlConversionError.invalidCurl("请求头格式应为 Name: Value")
        }
        let name = String(value[..<sep]).trimmingCharacters(in: .whitespaces)
        let val = String(value[value.index(after: sep)...]).trimmingCharacters(in: .whitespaces)
        try putHeader(&request, name, val)
    }

    private static func addReferer(_ request: inout Request, _ value: String) throws {
        if value.lowercased().hasSuffix(";auto") { throw CurlConversionError.unsupportedOption("--referer ;auto") }
        if !value.isEmpty { try putHeader(&request, "Referer", value) }
    }

    private static func addCookie(_ request: inout Request, _ value: String) throws {
        guard !value.isEmpty, value.contains("=") else {
            throw CurlConversionError.unsupportedOption("--cookie 文件")
        }
        try putHeader(&request, "Cookie", value)
    }

    private static func putHeader(_ request: inout Request, _ name: String, _ value: String) throws {
        let normalized = normalizeHeaderName(name)
        guard !normalized.isEmpty, !value.contains("\r"), !value.contains("\n") else {
            throw CurlConversionError.unsupportedOption("非法请求头：\(name)")
        }
        let isUA = normalized.lowercased() == "user-agent"
        if value.isEmpty && !isUA { throw CurlConversionError.unsupportedOption("空请求头：\(normalized)") }
        if isUA && value == "null" { throw CurlConversionError.unsupportedOption("User-Agent: null") }
        if request.headers.contains(where: { $0.0.lowercased() == normalized.lowercased() }) {
            throw CurlConversionError.unsupportedOption("重复请求头：\(normalized)")
        }
        request.headers.append((normalized, isUA && value.isEmpty ? "null" : value))
    }

    private static func putDefaultHeader(_ request: inout Request, _ name: String, _ value: String) {
        if !request.headers.contains(where: { $0.0.lowercased() == name.lowercased() }) {
            request.headers.append((name, value))
        }
    }

    private static func normalizeHeaderName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        switch trimmed.lowercased() {
        case "content-type": return "Content-Type"
        case "cookie": return "Cookie"
        case "user-agent": return "User-Agent"
        case "referer": return "Referer"
        case "accept": return "Accept"
        default: return trimmed
        }
    }

    // MARK: - Shell tokenizer

    /// 按 POSIX shell 规则切分：单引号字面量、双引号（仅 `\"` `\\` `\$` 转义）、`$'...'` ANSI-C 转义、反斜杠转义与换行续行。
    static func tokenize(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var hasToken = false
        let chars = Array(input)
        var i = 0

        func flush() {
            if hasToken { tokens.append(current) }
            current = ""
            hasToken = false
        }

        while i < chars.count {
            let c = chars[i]
            if c == " " || c == "\t" || c == "\r" {
                flush()
                i += 1
            } else if c == "\n" {
                flush()
                i += 1
            } else if c == "\\" {
                if i + 1 < chars.count {
                    let next = chars[i + 1]
                    if next == "\n" { i += 2; continue }        // 行续接
                    if next == "\r" && i + 2 < chars.count && chars[i + 2] == "\n" { i += 3; continue }
                    current.append(next)
                    hasToken = true
                    i += 2
                } else {
                    i += 1
                }
            } else if c == "'" {
                hasToken = true
                i += 1
                while i < chars.count && chars[i] != "'" {
                    current.append(chars[i])
                    i += 1
                }
                i += 1 // 跳过结束引号
            } else if c == "\"" {
                hasToken = true
                i += 1
                while i < chars.count && chars[i] != "\"" {
                    if chars[i] == "\\", i + 1 < chars.count {
                        let next = chars[i + 1]
                        if next == "\"" || next == "\\" || next == "$" || next == "`" {
                            current.append(next)
                            i += 2
                            continue
                        }
                        if next == "\n" { i += 2; continue }
                    }
                    current.append(chars[i])
                    i += 1
                }
                i += 1
            } else if c == "$", i + 1 < chars.count, chars[i + 1] == "'" {
                hasToken = true
                i += 2
                while i < chars.count && chars[i] != "'" {
                    if chars[i] == "\\", i + 1 < chars.count {
                        let next = chars[i + 1]
                        switch next {
                        case "n": current.append("\n"); i += 2
                        case "t": current.append("\t"); i += 2
                        case "r": current.append("\r"); i += 2
                        case "\\": current.append("\\"); i += 2
                        case "'": current.append("'"); i += 2
                        case "x":
                            let hex = String(chars[(i + 2)..<min(i + 4, chars.count)])
                            if let v = UInt8(hex, radix: 16) {
                                current.append(Character(UnicodeScalar(v)))
                                i += 2 + hex.count
                            } else { i += 2 }
                        default:
                            current.append(next); i += 2
                        }
                        continue
                    }
                    current.append(chars[i])
                    i += 1
                }
                i += 1
            } else if c == "^" , i + 1 < chars.count, chars[i + 1] == "\n" {
                // Windows cmd 续行
                i += 2
            } else {
                current.append(c)
                hasToken = true
                i += 1
            }
        }
        flush()
        return tokens
    }

    // MARK: - JSON helpers

    private static func jsonString(_ s: String) -> String {
        // 不使用 JSONEncoder/JSONSerialization：它们会把 "/" 转义成 "\/"，导致 URL 规则不可读
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    private static func jsonObject(_ pairs: [(String, String)]) -> String {
        let body = pairs.map { "\(jsonString($0.0)):\(jsonString($0.1))" }.joined(separator: ",")
        return "{\(body)}"
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
