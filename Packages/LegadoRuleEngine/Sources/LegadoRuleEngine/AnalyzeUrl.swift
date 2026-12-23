import Foundation
import LegadoCore

/// 解析后的请求描述，对应 Android `AnalyzeUrl` + `UrlOption`（16 个键）。
public struct AnalyzeUrlResult: Sendable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public var charset: String?
    public var retry: Int
    public var timeout: TimeInterval
    public var followRedirects: Bool
    public var webView: Bool
    public var webJs: String?
    public var js: String?
    public var bodyJs: String?
    public var origin: String?
    public var baseUrl: String?

    public init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil, charset: String? = nil, retry: Int = 0, timeout: TimeInterval = 30, followRedirects: Bool = true, webView: Bool = false, webJs: String? = nil, js: String? = nil, bodyJs: String? = nil, origin: String? = nil, baseUrl: String? = nil) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.charset = charset
        self.retry = retry
        self.timeout = timeout
        self.followRedirects = followRedirects
        self.webView = webView
        self.webJs = webJs
        self.js = js
        self.bodyJs = bodyJs
        self.origin = origin
        self.baseUrl = baseUrl
    }
}

public enum AnalyzeUrl {
    /// 将书源里的 URL 规则解析成真实请求。
    /// - Parameters:
    ///   - raw: 原始规则，可包含 `{{page}}`、`<1,2,3>`、`@js:`、`<js></js>`、`,{"method":"POST",...}`。
    ///   - baseUrl: 当前页面 URL（相对路径基准）。
    ///   - source: 当前书源，用于合并 `header`。
    ///   - page: 当前页码。
    ///   - jsEval: JS 求值闭包（URL 重写与模板用），返回字符串。
    public static func build(
        raw: String,
        baseUrl: String? = nil,
        source: BookSource? = nil,
        page: Int? = nil,
        jsEval: ((String) -> String)? = nil
    ) throws -> AnalyzeUrlResult {
        try build(raw: raw, baseUrl: baseUrl, headerText: source?.header, page: page, jsEval: jsEval)
    }

    /// RSS 订阅源版本的 URL 规则解析（合并订阅源 `header`）。
    public static func build(
        raw: String,
        baseUrl: String? = nil,
        rssSource: RssSource,
        page: Int? = nil,
        jsEval: ((String) -> String)? = nil
    ) throws -> AnalyzeUrlResult {
        try build(raw: raw, baseUrl: baseUrl, headerText: rssSource.header, page: page, jsEval: jsEval)
    }

    private static func build(
        raw: String,
        baseUrl: String?,
        headerText: String?,
        page: Int?,
        jsEval: ((String) -> String)?
    ) throws -> AnalyzeUrlResult {
        var ruleUrl = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ruleUrl.isEmpty else { throw LegadoError.rule("URL 规则为空") }

        // 1. 顶层 @js / <js> 改写
        ruleUrl = evaluateTopLevelJS(ruleUrl, jsEval: jsEval)

        // 2. {{ }} 模板
        ruleUrl = replaceTemplate(ruleUrl, jsEval: jsEval)

        // 3. 页码占位 <a,b,c>
        if let page {
            ruleUrl = replacePage(ruleUrl, page: page)
        }

        // 4. 分离 ,{...} 选项
        let (urlPart, optionPart) = splitOption(ruleUrl)
        var options: [String: Any] = [:]
        if let optionPart, let data = optionPart.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            options = obj
        }

        // 5. 绝对化
        let resolved = resolve(urlPart.trimmingCharacters(in: .whitespacesAndNewlines), baseUrl: baseUrl)
        guard var url = encodeURL(resolved) else { throw LegadoError.rule("URL 非法：\(resolved)") }

        var method = (options["method"] as? String)?.uppercased() ?? "GET"
        if !["GET", "POST", "HEAD"].contains(method) { method = "GET" }
        var headers: [String: String] = [:]
        if let headerText, !headerText.isEmpty {
            headers.merge(parseHeaders(headerText)) { _, new in new }
        }
        if let optionHeaders = options["headers"] {
            headers.merge(parseHeadersValue(optionHeaders)) { _, new in new }
        }
        let charset = options["charset"] as? String
        var body: Data?
        if let rawBody = options["body"] {
            if let dict = rawBody as? [String: Any] {
                let encoded = dict.map { "\(formEncode("\($0.key)"))=\(formEncode(JSONPath.stringValue($0.value)))" }.joined(separator: "&")
                body = encoded.data(using: charsetEncoding(charset) ?? .utf8)
                if headers.keys.first(where: { $0.lowercased() == "content-type" }) == nil {
                    headers["Content-Type"] = "application/x-www-form-urlencoded"
                }
            } else if let str = rawBody as? String {
                body = str.data(using: charsetEncoding(charset) ?? .utf8)
            } else if JSONSerialization.isValidJSONObject(rawBody), let data = try? JSONSerialization.data(withJSONObject: rawBody) {
                body = data
                if headers.keys.first(where: { $0.lowercased() == "content-type" }) == nil {
                    headers["Content-Type"] = "application/json"
                }
            }
        }
        // option.js：解析完 URL 后再执行一次，结果替换 URL
        if let js = options["js"] as? String, let jsEval, let rewritten = encodeURL(jsEval(js)) {
            url = rewritten
        }

        let retry = max(0, intValue(options["retry"]) ?? 0)
        let timeoutMs = intValue(options["timeout"]) ?? 0
        let timeout = timeoutMs > 0 ? TimeInterval(timeoutMs) / 1000 : 30
        let follow = boolValue(options["followRedirects"]) ?? true
        let webView = boolValue(options["webView"]) ?? false

        return AnalyzeUrlResult(
            url: url,
            method: method,
            headers: headers,
            body: body,
            charset: charset,
            retry: retry,
            timeout: timeout,
            followRedirects: follow,
            webView: webView,
            webJs: options["webJs"] as? String,
            js: options["js"] as? String,
            bodyJs: options["bodyJs"] as? String,
            origin: options["origin"] as? String,
            baseUrl: baseUrl
        )
    }

    // MARK: - Steps

    static func evaluateTopLevelJS(_ input: String, jsEval: ((String) -> String)?) -> String {
        guard let jsEval else { return input }
        var result = input
        let patterns = [
            "<js>([\\s\\S]*?)</js>",
            "@js:([\\s\\S]*)"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            var output = ""
            var cursor = 0
            for match in matches {
                let before = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)).trimmingCharacters(in: .whitespacesAndNewlines)
                let group = match.numberOfRanges > 1 ? ns.substring(with: match.range(at: 1)) : ""
                let js = jsEval(group).trimmingCharacters(in: .whitespacesAndNewlines)
                if !before.isEmpty { output += before.replacingOccurrences(of: "@result", with: result) }
                output += js
                cursor = match.range.location + match.range.length
            }
            let tail = ns.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { output += tail.replacingOccurrences(of: "@result", with: result) }
            result = output
        }
        return result
    }

    static func replaceTemplate(_ input: String, jsEval: ((String) -> String)?) -> String {
        guard let jsEval, input.contains("{{"), input.contains("}}") else { return input }
        guard let regex = try? NSRegularExpression(pattern: "\\{\\{([\\s\\S]*?)\\}\\}") else { return input }
        let ns = input as NSString
        var output = ""
        var cursor = 0
        for match in regex.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
            output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let expr = ns.substring(with: match.range(at: 1))
            output += jsEval(expr)
            cursor = match.range.location + match.range.length
        }
        output += ns.substring(from: cursor)
        return output
    }

    static func replacePage(_ input: String, page: Int) -> String {
        guard let regex = try? NSRegularExpression(pattern: "<([^<>]*,[^<>]*)>") else { return input }
        let ns = input as NSString
        var output = input
        for match in regex.matches(in: input, range: NSRange(location: 0, length: ns.length)).reversed() {
            let group = ns.substring(with: match.range(at: 1))
            let pages = group.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let chosen = (page >= 1 && page <= pages.count) ? pages[page - 1] : (pages.last ?? "")
            if let range = Range(match.range, in: output) { output.replaceSubrange(range, with: chosen) }
        }
        return output
    }

    static func splitOption(_ input: String) -> (String, String?) {
        guard let regex = try? NSRegularExpression(pattern: "\\s*,\\s*(?=\\{)") else { return (input, nil) }
        let ns = input as NSString
        guard let match = regex.firstMatch(in: input, range: NSRange(location: 0, length: ns.length)) else { return (input, nil) }
        let urlPart = ns.substring(to: match.range.location)
        let optionPart = ns.substring(from: match.range.location + match.range.length)
        return (urlPart, optionPart)
    }

    static func resolve(_ raw: String, baseUrl: String?) -> String {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        if raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://") { return raw }
        guard let baseUrl, !baseUrl.isEmpty else { return raw }
        if raw.hasPrefix("//") {
            if let scheme = URL(string: baseUrl)?.scheme { return "\(scheme):\(raw)" }
            return "https:" + raw
        }
        let cleanBase = baseUrl.components(separatedBy: ",").first ?? baseUrl
        if let base = URL(string: cleanBase), let url = URL(string: raw, relativeTo: base) {
            return url.absoluteURL.absoluteString
        }
        return raw
    }

    static func encodeURL(_ raw: String) -> URL? {
        if let url = URL(string: raw) { return url }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: "#%")
        if let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed), let url = URL(string: encoded) { return url }
        return nil
    }

    static func parseHeaders(_ text: String) -> [String: String] {
        if let data = text.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj.reduce(into: [:]) { $0[$1.key] = JSONPath.stringValue($1.value) }
        }
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { out[key] = value }
        }
        return out
    }

    static func parseHeadersValue(_ value: Any) -> [String: String] {
        if let dict = value as? [String: Any] {
            return dict.reduce(into: [:]) { $0[$1.key] = JSONPath.stringValue($1.value) }
        }
        if let text = value as? String { return parseHeaders(text) }
        return [:]
    }

    static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func boolValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let s = value as? String {
            switch s.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        if let i = value as? Int { return i != 0 }
        return nil
    }

    static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    public static func charsetEncoding(_ name: String?) -> String.Encoding? {
        guard let name = name?.lowercased(), !name.isEmpty else { return nil }
        switch name {
        case "utf-8", "utf8": return .utf8
        case "gbk", "gb2312", "gb18030": return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        case "big5": return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
        default: return nil
        }
    }
}
