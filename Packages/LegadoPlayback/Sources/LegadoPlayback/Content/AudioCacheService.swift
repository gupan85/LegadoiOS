import Foundation
import CryptoKit
import LegadoCore
import LegadoNetwork

public enum AudioCacheError: Error, LocalizedError, Equatable {
    case emptyAudio
    case invalidAudio(String)
    case invalidRequest(String)

    public var errorDescription: String? {
        switch self {
        case .emptyAudio: return "TTS 返回的音频为空"
        case .invalidAudio(let message): return "TTS 返回的内容不是有效音频：\(message)"
        case .invalidRequest(let message): return "TTS 请求无效：\(message)"
        }
    }
}

/// 音频缓存服务（对齐 Android `HttpTtsFileCache` / `AudioCacheService` 的下载与校验）：
/// - 按引擎 + 文本生成稳定的缓存文件名；合并同一句并发下载（防重复请求）。
/// - 命中缓存先校验（大小/音频魔数/错误页识别），损坏则删除并回源。
/// - 下载模式写入持久缓存；流式模式不落盘（`useCache: false`），数据直接交给播放器。
public actor AudioCacheService {
    public typealias Loader = @Sendable (HTTPRequest) async throws -> HTTPResponse

    public struct LoadResult: Sendable {
        public var data: Data
        public var fileURL: URL?
        public var fromCache: Bool

        public init(data: Data, fileURL: URL?, fromCache: Bool) {
            self.data = data
            self.fileURL = fileURL
            self.fromCache = fromCache
        }
    }

    public let directory: URL
    private let loader: Loader
    private let fileManager = FileManager.default
    private var inFlight: [String: Task<LoadResult, Error>] = [:]
    private var policy: AudioCachePolicy

    public init(directory: URL? = nil, loader: @escaping Loader, policy: AudioCachePolicy = .default) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.directory = base.appendingPathComponent("legado-tts", isDirectory: true)
        }
        self.loader = loader
        self.policy = policy
    }

    // MARK: - Policy / stats

    public func currentPolicy() -> AudioCachePolicy { policy }

    /// 更新上限策略（调用后可按需 `enforceLimit()` 立即生效）。
    public func updatePolicy(_ newPolicy: AudioCachePolicy) {
        policy = newPolicy
    }

    public func stats() -> AudioCacheStats {
        let snapshot = cacheEntries()
        let bytes = snapshot.reduce(Int64(0)) { $0 + Int64($1.size) }
        return AudioCacheStats(totalBytes: bytes, fileCount: snapshot.count, policy: policy)
    }

    /// 按「总字节数 + 文件数」双上限执行 LRU 淘汰（最久未修改/访问的文件先删），返回删除文件数。
    /// 在写入缓存后、启动时（App bootstrap）与手动清理时调用。
    @discardableResult
    public func enforceLimit() -> Int {
        var entries = cacheEntries()
        var total = entries.reduce(Int64(0)) { $0 + Int64($1.size) }
        guard entries.count > policy.maxFiles || total > policy.maxTotalBytes else { return 0 }
        // 最旧在前；同时间按文件名稳定排序。
        entries.sort {
            if $0.modified != $1.modified { return $0.modified < $1.modified }
            return $0.url.lastPathComponent < $1.url.lastPathComponent
        }
        var removed = 0
        for entry in entries {
            if entries.count - removed <= policy.maxFiles && total <= policy.maxTotalBytes { break }
            if (try? fileManager.removeItem(at: entry.url)) != nil {
                removed += 1
                total -= Int64(entry.size)
            }
        }
        return removed
    }

    private func cacheEntries() -> [(url: URL, size: Int, modified: Date)] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        ) else { return [] }
        return urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile != false else { return nil }
            return (url, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
        }
    }

    /// 访问命中时刷新修改时间，作为 LRU 的「最近使用」依据。
    private func touch(_ url: URL) {
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    // MARK: - Naming

    public nonisolated static func fileName(engineID: Int64, text: String, contentType: String?) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let ext = fileExtension(for: contentType)
        return "\(engineID)-\(hex.prefix(32)).\(ext)"
    }

    public nonisolated static func fileExtension(for contentType: String?) -> String {
        let lower = (contentType ?? "").lowercased()
        if lower.contains("wav") || lower.contains("wave") { return "wav" }
        if lower.contains("mpeg") || lower.contains("mp3") { return "mp3" }
        if lower.contains("ogg") || lower.contains("opus") { return "ogg" }
        if lower.contains("aac") || lower.contains("m4a") || lower.contains("mp4") { return "m4a" }
        if lower.contains("flac") { return "flac" }
        if lower.contains("amr") { return "amr" }
        return "audio"
    }

    public nonisolated func fileURL(engineID: Int64, text: String, contentType: String?) -> URL {
        directory.appendingPathComponent(Self.fileName(engineID: engineID, text: text, contentType: contentType))
    }

    // MARK: - Validation

    /// 校验音频数据：非空、非 HTML/JSON 错误页，并尽量匹配常见音频魔数。
    /// - Parameters:
    ///   - data: 音频字节。
    ///   - expectedContentType: 引擎配置的 Content-Type（可空）。
    ///   - responseContentType: 响应实际返回的 Content-Type（可空）。
    public nonisolated func validate(data: Data, expectedContentType: String?, responseContentType: String?) -> Bool {
        AudioCacheValidation.validate(
            data: data, expectedContentType: expectedContentType, responseContentType: responseContentType
        )
    }

    // MARK: - Cache operations

    public func cachedData(engineID: Int64, text: String, contentType: String?) -> Data? {
        let url = fileURL(engineID: engineID, text: text, contentType: contentType)
        guard fileManager.fileExists(atPath: url.path), let data = try? Data(contentsOf: url) else { return nil }
        guard validate(data: data, expectedContentType: contentType, responseContentType: nil) else {
            try? fileManager.removeItem(at: url)
            return nil
        }
        touch(url)
        return data
    }

    public func isCacheValid(engineID: Int64, text: String, contentType: String?) -> Bool {
        cachedData(engineID: engineID, text: text, contentType: contentType) != nil
    }

    /// 读取缓存；未命中或损坏则通过 `loader` 回源下载并（`useCache` 时）写入缓存。
    /// 同一缓存键的并发请求合并为一次下载。
    public func loadOrFetch(
        engineID: Int64,
        text: String,
        request: HTTPRequest,
        contentType: String?,
        useCache: Bool = true
    ) async throws -> LoadResult {
        let url = fileURL(engineID: engineID, text: text, contentType: contentType)
        let key = url.lastPathComponent
        if useCache {
            if let data = cachedData(engineID: engineID, text: text, contentType: contentType) {
                return LoadResult(data: data, fileURL: url, fromCache: true)
            }
            if let existing = inFlight[key] {
                return try await existing.value
            }
        }
        let task = Task<LoadResult, Error> {
            let response = try await self.loader(request)
            let headerCT = response.headers.first { $0.key.lowercased() == "content-type" }?.value
            guard !response.data.isEmpty else { throw AudioCacheError.emptyAudio }
            guard AudioCacheValidation.validate(data: response.data, expectedContentType: contentType, responseContentType: headerCT) else {
                throw AudioCacheError.invalidAudio("响应头 \(headerCT ?? "未知")")
            }
            var savedURL: URL?
            if useCache {
                do {
                    try self.fileManager.createDirectory(at: self.directory, withIntermediateDirectories: true)
                    try response.data.write(to: url, options: .atomic)
                    self.touch(url)
                    self.enforceLimit()
                    savedURL = url
                } catch {
                    savedURL = nil
                }
            }
            return LoadResult(data: response.data, fileURL: savedURL, fromCache: false)
        }
        if !useCache {
            return try await task.value
        }
        inFlight[key] = task
        defer { inFlight.removeValue(forKey: key) }
        return try await task.value
    }

    public func totalBytes() -> Int64 {
        guard let urls = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for url in urls {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }

    public func cachedFileCount() -> Int {
        (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).count) ?? 0
    }

    public func clear() {
        try? fileManager.removeItem(at: directory)
        inFlight.removeAll()
    }
}

/// 非隔离的音频校验逻辑（供 actor 内外复用）。
enum AudioCacheValidation {
    static func validate(data: Data, expectedContentType: String?, responseContentType: String?) -> Bool {
        guard !data.isEmpty else { return false }
        if let responseCT = responseContentType?.lowercased() {
            if responseCT.contains("json") || responseCT.contains("html") { return false }
            if responseCT.contains("text/") {
                let expected = (expectedContentType ?? "").lowercased()
                if !expected.contains("text") { return false }
            }
        }
        let headString = String(decoding: data.prefix(16), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = headString.first, first == "{" || first == "[" || first == "<" { return false }
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 4 {
            if bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46 { return true }
            if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 { return true }
            if bytes[0] == 0x4F, bytes[1] == 0x67, bytes[2] == 0x67, bytes[3] == 0x53 { return true }
            if bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 { return true }
            if bytes[0] == 0x23, bytes[1] == 0x21, bytes[2] == 0x41, bytes[3] == 0x4D, bytes[4] == 0x52 { return true }
            if bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 { return true }
        }
        if bytes.count >= 8, bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 { return true }
        if let responseCT = responseContentType?.lowercased(), responseCT.contains("audio") {
            return data.count >= 128
        }
        return false
    }
}
