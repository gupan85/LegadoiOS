import Foundation
import LegadoCore
import LegadoStorage

/// 现有表的最小直接读写（rssSources / rssArticles / bookSourceCheckStates / cookies）。
enum WebStore {
    static func saveRssSource(_ source: RssSource, store: LegadoStore) async throws {
        let data = try JSONEncoder().encode(source)
        let json = String(decoding: data, as: UTF8.self)
        try await store.execute(
            "INSERT INTO rssSources (sourceUrl, data) VALUES (?, ?) ON CONFLICT(sourceUrl) DO UPDATE SET data=excluded.data;",
            [.text(source.sourceUrl), .text(json)]
        )
    }

    static func deleteRssSources(urls: [String], store: LegadoStore) async throws {
        for url in urls {
            try await store.execute("DELETE FROM rssSources WHERE sourceUrl = ?;", [.text(url)])
        }
    }

    /// 读取 rssArticles 原始 JSON 对象（Phase 7 模型未合并时保持字段透传）。
    static func rssArticles(store: LegadoStore, sourceUrl: String? = nil) async throws -> [JSONValue] {
        let rows = try await store.query("SELECT data FROM rssArticles ORDER BY id ASC;")
        var results: [JSONValue] = []
        for row in rows {
            guard let text = row["data"]?.string, let value = JSONValue.parse(text) else { continue }
            if let sourceUrl, !sourceUrl.isEmpty {
                let origin = value["origin"]?.stringValue ?? value["sourceUrl"]?.stringValue ?? ""
                if origin != sourceUrl { continue }
            }
            results.append(value)
        }
        return results
    }

    static func saveCheckState(_ result: SourceCheckResult, store: LegadoStore) async throws {
        let data = try JSONEncoder().encode(result)
        try await store.execute(
            "INSERT INTO bookSourceCheckStates (bookSourceUrl, data) VALUES (?, ?) ON CONFLICT(bookSourceUrl) DO UPDATE SET data=excluded.data;",
            [.text(result.bookSourceUrl), .text(String(decoding: data, as: UTF8.self))]
        )
    }

    static func checkStates(store: LegadoStore) async throws -> [SourceCheckResult] {
        try await store.loadJSON(SourceCheckResult.self, table: "bookSourceCheckStates")
    }

    static func cookies(store: LegadoStore) async throws -> [CookieRecord] {
        try await store.loadJSON(CookieRecord.self, table: "cookies")
    }

    static func saveCookie(_ record: CookieRecord, store: LegadoStore) async throws {
        let data = try JSONEncoder().encode(record)
        try await store.execute(
            "INSERT INTO cookies (url, cookie, data) VALUES (?, ?, ?) ON CONFLICT(url) DO UPDATE SET cookie=excluded.cookie, data=excluded.data;",
            [.text(record.url), .text(record.cookie), .text(String(decoding: data, as: UTF8.self))]
        )
    }

    static func deleteCookies(urls: [String], store: LegadoStore) async throws {
        for url in urls {
            try await store.execute("DELETE FROM cookies WHERE url = ?;", [.text(url)])
        }
    }
}

/// Cookie 文本解析、合并与域名归类。
public enum CookieJar {
    /// 规范化输入（URL 或域名）为主机名；非法返回 nil。
    public static func host(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let components = URLComponents(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)"), let host = components.host {
            return normalizeHost(host)
        }
        let raw = trimmed.split(separator: "/").first.map(String.init) ?? trimmed
        let host = raw.split(separator: ":").first.map(String.init) ?? raw
        let normalized = normalizeHost(host)
        return normalized.isEmpty ? nil : normalized
    }

    static func normalizeHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix(".") { host.removeFirst() }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return host
    }

    /// 粗略二级域名：取最后两段（如 `www.example.com` → `example.com`）。
    public static func registrableDomain(_ host: String) -> String {
        let parts = normalizeHost(host).split(separator: ".").map(String.init)
        guard parts.count > 2 else { return parts.joined(separator: ".") }
        return parts.suffix(2).joined(separator: ".")
    }

    /// 解析 `a=1; b=2` 为有序键值对；无效片段被忽略。
    public static func pairs(from cookie: String) -> [(name: String, value: String)] {
        var result: [(name: String, value: String)] = []
        for part in cookie.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            result.append((name: name, value: value))
        }
        return result
    }

    /// 按名称合并多段 Cookie 文本：同名后者覆盖前者，保留首次出现顺序。
    public static func merge(_ cookies: [String]) -> String {
        var order: [String] = []
        var values: [String: String] = [:]
        for cookie in cookies {
            for pair in pairs(from: cookie) {
                if values[pair.name] == nil { order.append(pair.name) }
                values[pair.name] = pair.value
            }
        }
        return order.map { "\($0)=\(values[$0] ?? "")" }.joined(separator: "; ")
    }
}

extension LegadoWebService {
    /// 读取指定 URL 所属域名的 Cookie（持久层 + 系统 Cookie 存储合并）。
    func mergedCookies(for input: String) async -> String {
        guard let host = CookieJar.host(from: input) else { return "" }
        let domain = CookieJar.registrableDomain(host)
        var pieces: [String] = []
        if let records = try? await WebStore.cookies(store: store) {
            for record in records {
                guard let recordHost = CookieJar.host(from: record.url) else { continue }
                if CookieJar.registrableDomain(recordHost) == domain { pieces.append(record.cookie) }
            }
        }
        let url = URL(string: "https://\(host)/")
        if let url, let stored = HTTPCookieStorage.shared.cookies(for: url) {
            for cookie in stored where CookieJar.registrableDomain(cookie.domain) == domain {
                pieces.append("\(cookie.name)=\(cookie.value)")
            }
        }
        return CookieJar.merge(pieces)
    }

    /// 合并写入持久层 Cookie（同域名同名覆盖，其余保留）。
    func writeCookie(url input: String, cookie: String) async throws {
        guard let host = CookieJar.host(from: input) else { throw LegadoError.rule("参数 url 非法") }
        let incoming = CookieJar.pairs(from: cookie)
        guard !incoming.isEmpty else { throw LegadoError.rule("参数 cookie 必须包含有效的 name=value") }
        let domain = CookieJar.registrableDomain(host)
        let existing = (try? await WebStore.cookies(store: store)) ?? []
        var pieces: [String] = []
        var staleKeys: [String] = []
        for record in existing {
            guard let recordHost = CookieJar.host(from: record.url), CookieJar.registrableDomain(recordHost) == domain else { continue }
            pieces.append(record.cookie)
            staleKeys.append(record.url)
        }
        pieces.append(cookie)
        let merged = CookieJar.merge(pieces)
        try await WebStore.deleteCookies(urls: staleKeys, store: store)
        try await WebStore.saveCookie(CookieRecord(url: domain, cookie: merged), store: store)
    }

    /// 清除指定域名在持久层与系统 Cookie 存储中的 Cookie。
    func removeCookies(for input: String) async {
        guard let host = CookieJar.host(from: input) else { return }
        let domain = CookieJar.registrableDomain(host)
        if let records = try? await WebStore.cookies(store: store) {
            let keys = records.compactMap { record -> String? in
                guard let recordHost = CookieJar.host(from: record.url) else { return nil }
                return CookieJar.registrableDomain(recordHost) == domain ? record.url : nil
            }
            try? await WebStore.deleteCookies(urls: keys, store: store)
        }
        if let cookies = HTTPCookieStorage.shared.cookies {
            for cookie in cookies where CookieJar.registrableDomain(cookie.domain) == domain {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
    }
}

// MARK: - Replace rule testing

enum ReplaceRuleTester {
    /// 对文本应用单条替换规则（正则支持 `$1` 分组引用），带超时保护。
    static func test(rule: ReplaceRule, text: String) throws -> String {
        guard !rule.pattern.isEmpty else { throw LegadoError.rule("替换规则不能为空") }
        if !rule.isRegex {
            return text.replacingOccurrences(of: rule.pattern, with: rule.replacement)
        }
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: rule.pattern)
        } catch {
            throw LegadoError.rule("正则表达式无效：\(error.localizedDescription)")
        }
        let timeout = min(max(rule.timeoutMillisecond, 100), 5000)
        let box = ResultBox<String>()
        let semaphore = DispatchSemaphore(value: 0)
        let range = NSRange(text.startIndex..., in: text)
        DispatchQueue.global(qos: .userInitiated).async {
            box.set(regex.stringByReplacingMatches(in: text, range: range, withTemplate: rule.replacement))
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + .milliseconds(Int(timeout))) == .timedOut {
            throw LegadoError.timeout("替换规则执行超过 \(timeout)ms")
        }
        guard let output = box.get() else { throw LegadoError.rule("替换规则执行失败") }
        return output
    }
}

/// 跨线程传递一次性结果的小盒子。
final class ResultBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?

    func set(_ newValue: Value) {
        lock.withLock { value = newValue }
    }

    func get() -> Value? {
        lock.withLock { value }
    }
}

// MARK: - Upload file name safety

public enum UploadFileName {
    /// 清洗上传文件名：仅保留最后一段，去除路径分隔符与控制字符，禁止 `.`/`..`，长度上限 120。
    public static func sanitize(_ raw: String) -> String? {
        var name = raw.replacingOccurrences(of: "\\", with: "/")
        name = name.split(separator: "/").last.map(String.init) ?? ""
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && scalar != ":" && scalar != "\0"
        }.map(String.init).joined()
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        if name.count > 120 {
            let ext = (name as NSString).pathExtension
            let base = (name as NSString).deletingPathExtension
            let keep = max(1, 120 - ext.count - (ext.isEmpty ? 0 : 1))
            name = String(base.prefix(keep)) + (ext.isEmpty ? "" : ".\(ext)")
        }
        return name
    }
}
