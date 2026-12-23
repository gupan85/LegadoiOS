import Foundation
import CryptoKit
import LegadoCore

/// WebDAV 备份/恢复、进度同步与远程书籍上传服务（目录结构：`<dir>/backup/`、`<dir>/sync/`、`<dir>/books/`）。
public struct WebDAVBackupService: Sendable {
    public static let backupPrefix = "legado-backup-"
    public static let progressFileName = "progress.json"
    public static let progressPlusFileName = "progress_plus.json"

    public let client: WebDAVClient
    public let directory: String

    public init(client: WebDAVClient, directory: String = "legado") {
        self.client = client
        let trimmed = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        self.directory = trimmed.isEmpty ? "legado" : trimmed
    }

    public var backupDirectory: String { "\(directory)/backup" }
    public var syncDirectory: String { "\(directory)/sync" }
    public var booksDirectory: String { "\(directory)/books" }

    // MARK: - Backup

    /// 上传备份包到 `<dir>/backup/<fileName>`，返回远端路径。
    @discardableResult
    public func uploadBackup(_ data: Data, fileName: String? = nil, date: Date = Date()) async throws -> String {
        let name = fileName ?? BackupRetention.fileName(date: date)
        let path = "\(backupDirectory)/\(name)"
        try await client.put(path: path, data: data, contentType: "application/zip")
        return path
    }

    /// 列出远端备份（按时间/名称倒序，最新在前）。
    public func listBackups() async throws -> [WebDAVResource] {
        let resources = try await client.list(path: backupDirectory, depth: 1)
        return resources
            .filter { !$0.isDirectory && $0.name.hasPrefix(Self.backupPrefix) && $0.name.hasSuffix(".zip") }
            .sorted { lhs, rhs in
                let left = lhs.modifiedAt ?? .distantPast
                let right = rhs.modifiedAt ?? .distantPast
                if left != right { return left > right }
                return lhs.name > rhs.name
            }
    }

    public func downloadBackup(named name: String) async throws -> Data {
        guard let data = try await client.get(path: "\(backupDirectory)/\(name)") else {
            throw WebDAVError.notFound(path: "\(backupDirectory)/\(name)")
        }
        return data
    }

    /// 按保留策略删除远端旧备份，返回被删除的文件名。
    @discardableResult
    public func pruneRemoteBackups(maxKeepCount: Int, maxKeepDays: Int, now: Date = Date()) async throws -> [String] {
        let backups = try await listBackups()
        let infos = backups.map { BackupFileInfo(name: $0.name, size: $0.size, date: $0.modifiedAt ?? .distantPast) }
        let doomed = BackupRetention.filesToDelete(infos, maxKeepCount: maxKeepCount, maxKeepDays: maxKeepDays, now: now)
        for name in doomed {
            try await client.delete(path: "\(backupDirectory)/\(name)")
        }
        return doomed
    }

    // MARK: - Progress sync

    /// 上传进度文档（普通同步 `progress.json`；增强同步 `progress_plus.json`）。
    public func uploadProgress(_ document: ProgressSyncDocument) async throws {
        let data = try ProgressSync.encode(document)
        let name = document.enhanced ? Self.progressPlusFileName : Self.progressFileName
        try await client.put(path: "\(syncDirectory)/\(name)", data: data, contentType: "application/json")
    }

    /// 下载进度文档；远端不存在时返回 nil。
    public func downloadProgress(enhanced: Bool = false) async throws -> ProgressSyncDocument? {
        let name = enhanced ? Self.progressPlusFileName : Self.progressFileName
        guard let data = try await client.get(path: "\(syncDirectory)/\(name)", optional: true) else { return nil }
        return try ProgressSync.decode(data)
    }

    // MARK: - Remote books

    /// 远程书籍快照文件名：`<SHA256(bookUrl) 前 32 位>.json`。
    public static func bookFileName(bookUrl: String) -> String {
        let digest = SHA256.hash(data: Data(bookUrl.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    @discardableResult
    public func uploadBookSnapshot(bookUrl: String, data: Data) async throws -> String {
        let path = "\(booksDirectory)/\(Self.bookFileName(bookUrl: bookUrl))"
        try await client.put(path: path, data: data, contentType: "application/json")
        return path
    }

    public func downloadBookSnapshot(bookUrl: String) async throws -> Data? {
        try await client.get(path: "\(booksDirectory)/\(Self.bookFileName(bookUrl: bookUrl))", optional: true)
    }
}
