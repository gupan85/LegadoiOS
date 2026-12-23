import Foundation
import LegadoCore

/// 备份内容类别（对齐 Android `BackupConfig.contentKeys` 的 12 类内容）。
public enum BackupContentKey: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case bookshelf
    case highlights
    case sources
    case rules
    case readRecord
    case readRecordCovers
    case settings
    case persistentCovers
    case otherCovers
    case background
    case cookies
    case sourceVariables

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bookshelf: return "书架"
        case .highlights: return "标注（书签/高亮/笔记）"
        case .sources: return "书源与订阅源"
        case .rules: return "净化/高亮规则"
        case .readRecord: return "阅读记录与搜索历史"
        case .readRecordCovers: return "阅读记录封面"
        case .settings: return "设置与服务器/自动任务"
        case .persistentCovers: return "持久化封面"
        case .otherCovers: return "其他封面"
        case .background: return "背景图"
        case .cookies: return "Cookies"
        case .sourceVariables: return "源变量缓存"
        }
    }

    public var systemImage: String {
        switch self {
        case .bookshelf: return "books.vertical"
        case .highlights: return "highlighter"
        case .sources: return "square.stack.3d.up"
        case .rules: return "wand.and.stars"
        case .readRecord: return "clock.arrow.circlepath"
        case .readRecordCovers: return "photo.on.rectangle"
        case .settings: return "gearshape"
        case .persistentCovers: return "photo"
        case .otherCovers: return "photo.stack"
        case .background: return "paintpalette"
        case .cookies: return "key"
        case .sourceVariables: return "xmark.bin"
        }
    }

    /// 该类别对应的数据库表（按恢复顺序排列）。
    public var tables: [String] {
        switch self {
        case .bookshelf: return ["books", "book_groups", "chapters", "local_contents"]
        case .highlights: return ["highlights", "bookmarks", "book_memos"]
        case .sources: return ["book_sources", "ruleSubs", "httpTTS", "rssSources", "rssArticles", "rssReadRecords", "rssStars"]
        case .rules: return ["replace_rules", "highlight_rules", "txtTocRules", "dictRules", "keyboardAssists"]
        case .readRecord: return ["readRecord", "search_keywords"]
        case .readRecordCovers: return []
        case .settings: return ["servers", "auto_task_rules"]
        case .persistentCovers: return []
        case .otherCovers: return []
        case .background: return []
        case .cookies: return ["cookies"]
        case .sourceVariables: return ["source_variables"]
        }
    }

    /// 是否为文件类内容（封面/背景）。
    public var isFileContent: Bool {
        self == .readRecordCovers || self == .persistentCovers || self == .otherCovers || self == .background
    }

    /// 由备份包内文件路径推断所属类别；未知路径返回 nil。
    public static func forFilePath(_ path: String) -> BackupContentKey? {
        if path.hasPrefix("covers/persistent/") { return .persistentCovers }
        if path.hasPrefix("covers/other/") { return .otherCovers }
        if path.hasPrefix("covers/readrecord/") { return .readRecordCovers }
        if path.hasPrefix("background/") { return .background }
        return nil
    }
}

/// 备份配置：包含类别、可选加密密码与 PBKDF2 迭代次数。
public struct BackupConfig: Sendable, Equatable {
    public var includedKeys: Set<BackupContentKey>
    /// 非空时使用 PBKDF2-HMAC-SHA256 + AES-GCM 加密整个备份包。
    public var password: String?
    public var iterations: Int

    public init(includedKeys: Set<BackupContentKey> = Set(BackupContentKey.allCases), password: String? = nil, iterations: Int = BackupCrypto.defaultIterations) {
        self.includedKeys = includedKeys
        self.password = password
        self.iterations = iterations
    }
}

/// 备份包内附加文件（封面/背景图等）。
public struct BackupFile: Sendable, Hashable {
    /// 备份包内相对路径（如 `covers/persistent/cover.jpg`、`background/bg.png`）。
    public var path: String
    public var data: Data

    public init(path: String, data: Data) {
        self.path = path
        self.data = data
    }
}

/// 备份包清单（`manifest.json`）。
public struct BackupManifest: Codable, Sendable, Equatable {
    public var format: String
    public var version: Int
    public var createdAt: Int64
    public var appVersion: String
    public var encrypted: Bool
    public var contentKeys: [String]
    public var tables: [String]
    public var files: [String]
    public var rowCounts: [String: Int]
    public var settingsIncluded: Bool

    public init(
        format: String = BackupService.formatName,
        version: Int = BackupService.formatVersion,
        createdAt: Int64 = 0,
        appVersion: String = "",
        encrypted: Bool = false,
        contentKeys: [String] = [],
        tables: [String] = [],
        files: [String] = [],
        rowCounts: [String: Int] = [:],
        settingsIncluded: Bool = false
    ) {
        self.format = format
        self.version = version
        self.createdAt = createdAt
        self.appVersion = appVersion
        self.encrypted = encrypted
        self.contentKeys = contentKeys
        self.tables = tables
        self.files = files
        self.rowCounts = rowCounts
        self.settingsIncluded = settingsIncluded
    }
}

/// 备份中的设置载荷（`settings.json`）。
public struct BackupSettingsPayload: Codable, Sendable, Equatable {
    public var appSettings: AppSettings
    public var readConfig: ReadConfig?

    public init(appSettings: AppSettings, readConfig: ReadConfig? = nil) {
        self.appSettings = appSettings
        self.readConfig = readConfig
    }
}

/// 恢复结果。
public struct BackupRestoreResult: Sendable {
    public var manifest: BackupManifest
    public var restoredKeys: [BackupContentKey]
    public var skippedKeys: [BackupContentKey]
    public var restoredTables: [String]
    public var restoredFiles: [BackupFile]
    public var settings: BackupSettingsPayload?
    public var rowCounts: [String: Int]

    public init(
        manifest: BackupManifest, restoredKeys: [BackupContentKey], skippedKeys: [BackupContentKey],
        restoredTables: [String], restoredFiles: [BackupFile], settings: BackupSettingsPayload?,
        rowCounts: [String: Int]
    ) {
        self.manifest = manifest
        self.restoredKeys = restoredKeys
        self.skippedKeys = skippedKeys
        self.restoredTables = restoredTables
        self.restoredFiles = restoredFiles
        self.settings = settings
        self.rowCounts = rowCounts
    }
}

public enum BackupError: Error, LocalizedError, Sendable, Equatable {
    case emptyBackup
    case invalidArchive(String)
    case missingManifest
    case unsupportedFormat(String)
    case unsupportedVersion(Int)
    case passwordRequired
    case wrongPasswordOrCorrupt
    case invalidSettings
    case archiveTooLarge

    public var errorDescription: String? {
        switch self {
        case .emptyBackup: return "备份内容为空"
        case .invalidArchive(let detail): return "备份包已损坏：\(detail)"
        case .missingManifest: return "备份包缺少 manifest.json"
        case .unsupportedFormat(let format): return "不是有效的 LegadoiOS 备份包：\(format)"
        case .unsupportedVersion(let version): return "不支持的备份包版本：\(version)"
        case .passwordRequired: return "该备份已加密，请输入密码"
        case .wrongPasswordOrCorrupt: return "密码错误或备份包已损坏"
        case .invalidSettings: return "备份中的设置无法解析"
        case .archiveTooLarge: return "备份包超过 ZIP 大小上限"
        }
    }
}

/// 备份文件元数据（用于本地/远程保留策略）。
public struct BackupFileInfo: Sendable, Hashable {
    public var name: String
    public var size: Int64
    public var date: Date

    public init(name: String, size: Int64 = 0, date: Date = Date()) {
        self.name = name
        self.size = size
        self.date = date
    }
}

/// 备份保留策略：按份数与天数淘汰旧备份（新备份永远保留）。
public enum BackupRetention {

    /// 返回应当删除的备份文件名；`files` 可包含非备份文件（调用方应先过滤）。
    public static func filesToDelete(_ files: [BackupFileInfo], maxKeepCount: Int, maxKeepDays: Int, now: Date = Date()) -> [String] {
        let sorted = files.sorted { $0.date > $1.date }
        let keepCount = max(0, maxKeepCount)
        var toDelete: [String] = []
        for (index, file) in sorted.enumerated() {
            if index >= keepCount {
                toDelete.append(file.name)
                continue
            }
            if maxKeepDays > 0 {
                let age = now.timeIntervalSince(file.date)
                if age > Double(maxKeepDays) * 86_400 {
                    toDelete.append(file.name)
                }
            }
        }
        return toDelete
    }

    /// 自动备份是否到期：从未备份或距上次备份达到间隔天数。
    public static func shouldAutoBackup(lastBackup: Date?, now: Date = Date(), intervalDays: Int) -> Bool {
        guard let lastBackup else { return true }
        let interval = max(1, intervalDays)
        return now.timeIntervalSince(lastBackup) >= Double(interval) * 86_400
    }

    /// 备份文件名：`legado-backup-yyyyMMdd-HHmmss.zip`。
    public static func fileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "legado-backup-\(formatter.string(from: date)).zip"
    }
}
