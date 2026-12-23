import Foundation
import CryptoKit
import Security

/// 备份包加解密：PBKDF2-HMAC-SHA256 派生 256 位密钥 + AES-GCM 认证加密。
///
/// 容器格式（大端）：
/// `magic "LGDBK1"(6) | version(1) | iterations(4) | salt(16) | nonce(12) + ciphertext + tag(16)`
public enum BackupCrypto {
    public static let defaultIterations = 10_000
    static let magic: [UInt8] = Array("LGDBK1".utf8)
    static let version: UInt8 = 1
    static let saltLength = 16
    static let headerLength = 6 + 1 + 4 + saltLength

    public static func isEncrypted(_ data: Data) -> Bool {
        data.count >= headerLength && Array(data.prefix(6)) == magic
    }

    public static func encrypt(_ plaintext: Data, password: String, iterations: Int = defaultIterations) throws -> Data {
        let rounds = max(1, iterations)
        var salt = Data(count: saltLength)
        _ = salt.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, saltLength, buffer.baseAddress!)
        }
        let key = deriveKey(password: password, salt: salt, iterations: rounds)
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        guard let combined = sealed.combined else { throw BackupError.invalidArchive("AES-GCM 加密失败") }
        var output = Data(magic)
        output.append(version)
        var bigIterations = UInt32(rounds).bigEndian
        withUnsafeBytes(of: &bigIterations) { output.append(contentsOf: $0) }
        output.append(salt)
        output.append(combined)
        return output
    }

    public static func decrypt(_ data: Data, password: String) throws -> Data {
        guard isEncrypted(data), data.count > headerLength else { throw BackupError.wrongPasswordOrCorrupt }
        let bytes = [UInt8](data)
        guard bytes[6] == version else { throw BackupError.unsupportedVersion(Int(bytes[6])) }
        let iterations = Int(bytes[7]) << 24 | Int(bytes[8]) << 16 | Int(bytes[9]) << 8 | Int(bytes[10])
        let salt = Data(bytes[11..<11 + saltLength])
        let combined = Data(bytes[(11 + saltLength)...])
        guard combined.count >= 12 + 16 else { throw BackupError.wrongPasswordOrCorrupt }
        do {
            let key = deriveKey(password: password, salt: salt, iterations: max(1, iterations))
            let nonceBytes = combined.prefix(12)
            let ciphertext = combined.dropFirst(12).dropLast(16)
            let tag = combined.suffix(16)
            let nonce = try AES.GCM.Nonce(data: Data(nonceBytes))
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: Data(ciphertext), tag: Data(tag))
            return try AES.GCM.open(box, using: key)
        } catch {
            throw BackupError.wrongPasswordOrCorrupt
        }
    }

    /// PBKDF2-HMAC-SHA256（纯 Swift 实现，避免 CommonCrypto 模块差异）。
    public static func deriveKey(password: String, salt: Data, iterations: Int) -> SymmetricKey {
        let passwordKey = SymmetricKey(data: Data(password.utf8))
        var block = salt
        block.append(contentsOf: [0, 0, 0, 1])
        var u = Data(HMAC<SHA256>.authenticationCode(for: block, using: passwordKey))
        var derived = u
        if iterations > 1 {
            for _ in 1..<iterations {
                u = Data(HMAC<SHA256>.authenticationCode(for: u, using: passwordKey))
                for index in 0..<derived.count {
                    derived[index] ^= u[index]
                }
            }
        }
        return SymmetricKey(data: derived)
    }
}
