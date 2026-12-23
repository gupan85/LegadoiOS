import Foundation
import Darwin

/// 本机网络地址枚举：用于生成 Web/MCP 访问地址与 Host/Origin 白名单。
public enum NetworkAddresses {
    /// 本机当前活跃的 IPv4 地址（不含回环）。
    public static func localIPv4Addresses() -> [String] {
        var results: [String] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let address = current.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(address.pointee.sa_len)
            guard getnameinfo(address, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if !ip.isEmpty, !results.contains(ip) { results.append(ip) }
        }
        return results
    }

    /// 本机可访问的主机列表：回环 + 局域网 IPv4（用于 Host/Origin 白名单）。
    public static func allowedHosts() -> [String] {
        ["localhost", "127.0.0.1", "::1"] + localIPv4Addresses()
    }

    /// 生成可访问 URL 列表：`scheme://<ip>:<port><path>`；无局域网地址时仅返回回环。
    public static func endpointURLs(scheme: String, port: UInt16, path: String = "") -> [String] {
        let addresses = localIPv4Addresses()
        let hosts = addresses.isEmpty ? ["127.0.0.1"] : addresses
        return hosts.map { "\(scheme)://\($0):\(port)\(path)" }
    }
}
