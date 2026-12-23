import Foundation

/// 音频缓存上限策略（Phase 6 缓存治理）：总字节数与文件数双上限，超出按最久未使用（修改时间）淘汰。
public struct AudioCachePolicy: Sendable, Equatable, Hashable, Codable {
    /// 缓存目录总字节上限（默认 200MB）。
    public var maxTotalBytes: Int64
    /// 缓存文件数上限（默认 500）。
    public var maxFiles: Int

    public static let `default` = AudioCachePolicy(maxTotalBytes: 200 * 1024 * 1024, maxFiles: 500)

    public init(maxTotalBytes: Int64 = 200 * 1024 * 1024, maxFiles: Int = 500) {
        self.maxTotalBytes = max(0, maxTotalBytes)
        self.maxFiles = max(0, maxFiles)
    }
}

/// 音频缓存统计快照。
public struct AudioCacheStats: Sendable, Equatable {
    public var totalBytes: Int64
    public var fileCount: Int
    public var policy: AudioCachePolicy

    public init(totalBytes: Int64, fileCount: Int, policy: AudioCachePolicy) {
        self.totalBytes = totalBytes
        self.fileCount = fileCount
        self.policy = policy
    }

    public var isOverLimit: Bool {
        totalBytes > policy.maxTotalBytes || fileCount > policy.maxFiles
    }
}
