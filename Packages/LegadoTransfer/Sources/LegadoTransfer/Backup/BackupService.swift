import Foundation
import LegadoCore
import LegadoStorage
import LegadoReader

/// 本地备份/恢复服务：
/// - 备份包为 ZIP：`manifest.json` + `tables/<表名>.json`（`TableSnapshot`）+ `settings.json` + `covers/...`、`background/...` 原始文件。
/// - 可选加密：整包经 `BackupCrypto`（PBKDF2-HMAC-SHA256 + AES-GCM）加密为 `LGDBK1` 容器。
/// - 恢复时可按类别忽略（`selectedKeys` 为需要恢复的类别集合）。
public struct BackupService: Sendable {
    public static let formatName = "legado-ios-backup"
    public static let formatVersion = 1
    public static let manifestPath = "manifest.json"
    public static let settingsPath = "settings.json"
    public static let tablesDirectory = "tables/"

    public init() {}

    // MARK: - Create

    public func createBackup(
        store: LegadoStore,
        appSettings: AppSettings,
        readConfig: ReadConfig?,
        files: [BackupFile] = [],
        config: BackupConfig = BackupConfig(),
        appVersion: String = "0.1.0",
        now: Date = Date()
    ) async throws -> Data {
        let keys = BackupContentKey.allCases.filter { config.includedKeys.contains($0) }
        var items: [TransferZip.Item] = []
        var manifest = BackupManifest(
            createdAt: Int64(now.timeIntervalSince1970 * 1000),
            appVersion: appVersion,
            encrypted: config.password?.isEmpty == false,
            contentKeys: keys.map(\.rawValue)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        for key in keys {
            for table in key.tables {
                let snapshot = try await store.dumpTable(table)
                manifest.tables.append(table)
                manifest.rowCounts[table] = snapshot.rows.count
                items.append(.init(path: Self.tablesDirectory + table + ".json", data: try encoder.encode(snapshot)))
            }
            if key == .settings {
                let payload = BackupSettingsPayload(appSettings: appSettings, readConfig: readConfig)
                items.append(.init(path: Self.settingsPath, data: try encoder.encode(payload)))
                manifest.settingsIncluded = true
            }
        }

        // 附加文件：仅包含所选类别对应的文件
        for file in files.sorted(by: { $0.path < $1.path }) {
            guard let key = BackupContentKey.forFilePath(file.path), config.includedKeys.contains(key) else { continue }
            guard !file.path.contains(".."), !file.path.hasPrefix("/") else { continue }
            items.append(.init(path: file.path, data: file.data))
            manifest.files.append(file.path)
        }

        items.insert(.init(path: Self.manifestPath, data: try encoder.encode(manifest)), at: 0)
        let archive = try TransferZip.write(items, date: now)
        if let password = config.password, !password.isEmpty {
            return try BackupCrypto.encrypt(archive, password: password, iterations: config.iterations)
        }
        return archive
    }

    // MARK: - Inspect

    /// 读取备份清单（加密包需提供密码）。
    public func inspect(_ data: Data, password: String? = nil) throws -> BackupManifest {
        guard !data.isEmpty else { throw BackupError.emptyBackup }
        let archiveData = try Self.unwrap(data, password: password)
        let archive = try TransferZip.read(archiveData)
        guard archive.contains(Self.manifestPath) else { throw BackupError.missingManifest }
        let manifestData = try archive.data(for: Self.manifestPath)
        let manifest: BackupManifest
        do {
            manifest = try JSONDecoder().decode(BackupManifest.self, from: manifestData)
        } catch {
            throw BackupError.invalidArchive("manifest.json 无法解析")
        }
        guard manifest.format == Self.formatName else { throw BackupError.unsupportedFormat(manifest.format) }
        guard manifest.version <= Self.formatVersion else { throw BackupError.unsupportedVersion(manifest.version) }
        return manifest
    }

    /// 是否加密备份包。
    public func isEncrypted(_ data: Data) -> Bool {
        BackupCrypto.isEncrypted(data)
    }

    // MARK: - Restore

    /// 按类别恢复备份到数据库：返回需要调用方落盘的文件与设置载荷。
    /// - Parameters:
    ///   - selectedKeys: 需要恢复的类别；nil 表示恢复备份中全部类别。
    public func restore(
        _ data: Data,
        password: String? = nil,
        into store: LegadoStore,
        selectedKeys: Set<BackupContentKey>? = nil
    ) async throws -> BackupRestoreResult {
        guard !data.isEmpty else { throw BackupError.emptyBackup }
        let archiveData = try Self.unwrap(data, password: password)
        let archive = try TransferZip.read(archiveData)
        guard archive.contains(Self.manifestPath) else { throw BackupError.missingManifest }
        let manifestData = try archive.data(for: Self.manifestPath)
        let manifest: BackupManifest
        do {
            manifest = try JSONDecoder().decode(BackupManifest.self, from: manifestData)
        } catch {
            throw BackupError.invalidArchive("manifest.json 无法解析")
        }
        guard manifest.format == Self.formatName else { throw BackupError.unsupportedFormat(manifest.format) }
        guard manifest.version <= Self.formatVersion else { throw BackupError.unsupportedVersion(manifest.version) }

        let manifestKeys = manifest.contentKeys.compactMap(BackupContentKey.init(rawValue:))
        var restoredKeys: [BackupContentKey] = []
        var skippedKeys: [BackupContentKey] = []
        var restoredTables: [String] = []
        var restoredFiles: [BackupFile] = []
        var settingsPayload: BackupSettingsPayload?
        var rowCounts: [String: Int] = [:]

        for key in manifestKeys {
            guard selectedKeys == nil || selectedKeys!.contains(key) else {
                skippedKeys.append(key)
                continue
            }
            var didRestore = false
            for table in key.tables where manifest.tables.contains(table) {
                let path = Self.tablesDirectory + table + ".json"
                guard archive.contains(path) else { continue }
                let snapshotData = try archive.data(for: path)
                let snapshot: TableSnapshot
                do {
                    snapshot = try JSONDecoder().decode(TableSnapshot.self, from: snapshotData)
                } catch {
                    throw BackupError.invalidArchive("表 \(table) 快照无法解析")
                }
                try await store.restoreTable(snapshot)
                restoredTables.append(table)
                rowCounts[table] = snapshot.rows.count
                didRestore = true
            }
            if key == .settings, manifest.settingsIncluded, archive.contains(Self.settingsPath) {
                let payloadData = try archive.data(for: Self.settingsPath)
                guard let payload = try? JSONDecoder().decode(BackupSettingsPayload.self, from: payloadData) else {
                    throw BackupError.invalidSettings
                }
                settingsPayload = payload
                didRestore = true
            }
            if key.isFileContent {
                for path in manifest.files where BackupContentKey.forFilePath(path) == key {
                    guard archive.contains(path) else { continue }
                    let fileData = try archive.data(for: path)
                    restoredFiles.append(BackupFile(path: path, data: fileData))
                    didRestore = true
                }
            }
            if didRestore { restoredKeys.append(key) }
        }
        if !restoredTables.isEmpty {
            try await store.rebuildFTSIndexes()
        }
        return BackupRestoreResult(
            manifest: manifest, restoredKeys: restoredKeys, skippedKeys: skippedKeys,
            restoredTables: restoredTables, restoredFiles: restoredFiles,
            settings: settingsPayload, rowCounts: rowCounts
        )
    }

    // MARK: - Helpers

    static func unwrap(_ data: Data, password: String?) throws -> Data {
        guard BackupCrypto.isEncrypted(data) else { return data }
        guard let password, !password.isEmpty else { throw BackupError.passwordRequired }
        return try BackupCrypto.decrypt(data, password: password)
    }
}
