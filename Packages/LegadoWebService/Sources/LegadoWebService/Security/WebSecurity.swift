import Foundation
import LegadoCore

/// Web / MCP 共用的访问防护：Host 白名单、Origin 校验、访问令牌（Bearer / X-Legado-Token / 查询参数）。
public struct WebSecurityPolicy: Sendable, Equatable {
    public static let tokenHeader = "X-Legado-Token"
    public static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

    public let token: String
    public let allowedHosts: Set<String>

    public init(token: String, allowedHosts: [String]) {
        self.token = token
        var hosts = Self.loopbackHosts
        for host in allowedHosts { hosts.insert(Self.normalizeHost(host)) }
        hosts.remove("")
        self.allowedHosts = hosts
    }

    /// 规范化主机名：小写、去空白、去 IPv6 方括号。
    public static func normalizeHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        return host
    }

    /// 从 Host 头提取主机名（去端口）。
    public static func host(fromHostHeader value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("[") {
            guard let end = trimmed.firstIndex(of: "]") else { return nil }
            return normalizeHost(String(trimmed[...end]))
        }
        let host = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        return host.isEmpty ? nil : host
    }

    /// 提取 Origin 头的主机名；非法 Origin 返回 nil。
    public static func host(fromOrigin origin: String) -> String? {
        let trimmed = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty else {
            return nil
        }
        return normalizeHost(host)
    }

    /// 校验请求；通过返回 nil，否则返回应直接回复的拒绝响应。
    public func rejection(for request: HTTPServerRequest, requireToken: Bool) -> HTTPServerResponse? {
        guard let hostHeader = request.header("host"), let host = Self.host(fromHostHeader: hostHeader) else {
            return Self.error("缺少或非法的 Host 请求头", status: 403)
        }
        guard allowedHosts.contains(host) else {
            return Self.error("Host 不在允许列表内：\(host)", status: 403)
        }
        if let origin = request.header("origin"), !origin.isEmpty {
            guard let originHost = Self.host(fromOrigin: origin), allowedHosts.contains(originHost) else {
                return Self.error("Origin 不在允许列表内", status: 403)
            }
        }
        if requireToken && !token.isEmpty {
            guard let provided = Self.providedToken(in: request), Self.secureEquals(provided, token) else {
                return Self.error("访问令牌无效或缺失", status: 401)
            }
        }
        return nil
    }

    /// 提取请求携带的令牌：`X-Legado-Token`、`Authorization: Bearer`、查询参数 `token`。
    public static func providedToken(in request: HTTPServerRequest) -> String? {
        if let value = request.header(tokenHeader), !value.isEmpty { return value }
        if let authorization = request.header("authorization") {
            let trimmed = authorization.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("bearer ") {
                let value = String(trimmed.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { return value }
            }
        }
        if let value = request.query["token"], !value.isEmpty { return value }
        return nil
    }

    /// 常量时间字符串比较，避免令牌比较泄露时序。
    public static func secureEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for index in 0..<a.count { diff |= a[index] ^ b[index] }
        return diff == 0
    }

    public static func error(_ message: String, status: Int) -> HTTPServerResponse {
        .jsonValue(["isSuccess": .bool(false), "errorMsg": .string(message), "data": .null], status: status)
    }
}
