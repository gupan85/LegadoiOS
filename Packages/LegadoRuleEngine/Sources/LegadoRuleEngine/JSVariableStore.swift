import Foundation
import CryptoKit
import CommonCrypto
import LegadoCore

/// 线程安全的字符串 KV，用于书源变量与内存缓存。
public final class JSVariableStore: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var expiry: [String: Date] = [:]

    public init(initial: [String: String] = [:]) {
        self.values = initial
    }

    public func get(_ key: String) -> String {
        lock.withLock {
            if let exp = expiry[key], exp < Date() {
                values.removeValue(forKey: key)
                expiry.removeValue(forKey: key)
                return ""
            }
            return values[key] ?? ""
        }
    }

    public func put(_ key: String, _ value: String, ttlSeconds: TimeInterval? = nil) {
        lock.withLock {
            values[key] = value
            if let ttlSeconds { expiry[key] = Date().addingTimeInterval(ttlSeconds) } else { expiry.removeValue(forKey: key) }
        }
    }

    public func remove(_ key: String) {
        lock.withLock { values.removeValue(forKey: key); expiry.removeValue(forKey: key) }
    }

    public func all() -> [String: String] {
        lock.withLock { values }
    }
}

public final class JSLogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    private let limit: Int

    public init(limit: Int = 500) { self.limit = limit }

    public func append(_ message: String) {
        lock.withLock {
            entries.append(message)
            if entries.count > limit { entries.removeFirst(entries.count - limit) }
        }
    }

    public func snapshot() -> [String] { lock.withLock { entries } }
    public func clear() { lock.withLock { entries.removeAll() } }
}

enum CryptoUtils {
    static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func md5_16(_ text: String) -> String {
        let full = md5(text)
        return String(full.dropFirst(8).dropLast(8))
    }

    static func hexEncode(_ text: String) -> String {
        Data(text.utf8).map { String(format: "%02x", $0) }.joined()
    }

    static func hexDecode(_ hex: String) -> Data? {
        var data = Data()
        var chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        while !chars.isEmpty {
            let pair = String(chars.prefix(2)); chars.removeFirst(2)
            guard let byte = UInt8(pair, radix: 16) else { return nil }
            data.append(byte)
        }
        return data
    }

    static func hmac(_ algorithm: String, key: String, data: String, hex: Bool) -> String {
        let keyData = Data(key.utf8), message = Data(data.utf8)
        let mac: [UInt8]
        switch algorithm.uppercased() {
        case "SHA1": mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: keyData)))
        case "MD5": mac = Array(HMAC<Insecure.MD5>.authenticationCode(for: message, using: SymmetricKey(data: keyData)))
        default: mac = Array(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: keyData)))
        }
        if hex { return mac.map { String(format: "%02x", $0) }.joined() }
        return Data(mac).base64EncodedString()
    }

    /// AES-CBC/PKCS7，对应 Legado `aesBase64Encrypt` 等常用默认参数（key 取 UTF-8 字节，IV 取 key 前 16 字节）。
    static func aesCBC(_ operation: CCOperation, data: Data, key: String, iv: String?) -> Data? {
        let keyData = Data(key.utf8)
        var ivData: Data
        if let iv, !iv.isEmpty { ivData = Data(iv.utf8) } else { ivData = keyData }
        let ivBytes = [UInt8](ivData.prefix(kCCBlockSizeAES128))
        let padded = [UInt8](ivBytes + Array(repeating: 0, count: max(0, kCCBlockSizeAES128 - ivBytes.count)))
        let keyBytes = [UInt8](keyData.prefix(kCCKeySizeAES256))
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var moved = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { dataPtr in
                CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        keyBytes, keyBytes.count, padded,
                        dataPtr.baseAddress, data.count,
                        outPtr.baseAddress, outCapacity, &moved)
            }
        }
        guard status == kCCSuccess else { return nil }
        return out.prefix(moved)
    }
}
