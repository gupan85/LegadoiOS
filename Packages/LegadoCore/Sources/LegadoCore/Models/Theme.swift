import Foundation

/// 对应 Android `themeConfig.json` 中的主题条目。
public struct ThemeConfig: Codable, Sendable, Hashable, Identifiable {
    public var themeName: String
    public var isNightTheme: Bool
    public var primaryColor: String
    public var accentColor: String
    public var backgroundColor: String
    public var bottomBackground: String

    public var id: String { themeName }

    public init(
        themeName: String, isNightTheme: Bool = false, primaryColor: String, accentColor: String,
        backgroundColor: String, bottomBackground: String
    ) {
        self.themeName = themeName
        self.isNightTheme = isNightTheme
        self.primaryColor = primaryColor
        self.accentColor = accentColor
        self.backgroundColor = backgroundColor
        self.bottomBackground = bottomBackground
    }

    public static let defaults: [ThemeConfig] = [
        ThemeConfig(themeName: "默认", primaryColor: "#795548", accentColor: "#E53935", backgroundColor: "#F5F5F5", bottomBackground: "#EEEEEE"),
        ThemeConfig(themeName: "典雅蓝", primaryColor: "#03A9F4", accentColor: "#AD1457", backgroundColor: "#F5F5F5", bottomBackground: "#EEEEEE"),
        ThemeConfig(themeName: "黑白", isNightTheme: true, primaryColor: "#303030", accentColor: "#E0E0E0", backgroundColor: "#424242", bottomBackground: "#424242"),
        ThemeConfig(themeName: "A屏黑", isNightTheme: true, primaryColor: "#000000", accentColor: "#FFFFFF", backgroundColor: "#000000", bottomBackground: "#000000"),
        ThemeConfig(themeName: "莫奈亮光", primaryColor: "#5B6C8F", accentColor: "#C96F5B", backgroundColor: "#F4F1EA", bottomBackground: "#E9E4D8"),
        ThemeConfig(themeName: "莫奈柔光", isNightTheme: true, primaryColor: "#8C9BB8", accentColor: "#E2A08F", backgroundColor: "#1C1E24", bottomBackground: "#262932")
    ]
}

/// 外观模式：白天 / 夜间 / 跟随系统 / 墨水屏。
public enum AppearanceMode: Int, Codable, Sendable, CaseIterable, Identifiable {
    case light = 0
    case dark = 1
    case system = 2
    case eink = 3

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .light: "白天"
        case .dark: "夜间"
        case .system: "跟随系统"
        case .eink: "墨水屏"
        }
    }

    public var systemImage: String {
        switch self {
        case .light: "sun.max"
        case .dark: "moon.stars"
        case .system: "circle.lefthalf.filled"
        case .eink: "textformat.alt"
        }
    }
}

public struct AppSettings: Codable, Sendable, Hashable {
    public var appearanceMode: AppearanceMode
    public var selectedThemeName: String
    public var showExploreTab: Bool
    public var showRssTab: Bool
    public var defaultSourceType: SourceType
    public var searchThreadCount: Int
    public var replaceEnableDefault: Bool
    public var coverRule: String
    public var logHTTPRequests: Bool
    public var showReadingProgressInTabBar: Bool
    public var disclaimerAccepted: Bool
    public var customTheme: ThemeConfig?
    // 听书 / 朗读设置（Phase 5；全局，按书可在 BookReadConfig.ttsEngine 覆盖）
    /// 当前朗读引擎：空串=系统 TTS；否则为 HTTP 引擎 id 字符串（`httpTTS` 表）。
    public var ttsEngine: String
    /// 语速 0–10（对应 0.5–1.5 倍，默认 5 → 1.0x）。
    public var ttsSpeechRate: Int
    /// HTTP TTS 流式模式（不落持久缓存，即下即播）。
    public var ttsUseStream: Bool
    /// HTTP TTS 下载模式是否写入音频缓存（离线回放）。
    public var ttsCacheEnabled: Bool
    /// 手动翻页时是否从当前可见页重新开始朗读（默认关：脱离跟随）。
    public var ttsFollowManualPage: Bool
    // 缓存治理（Phase 6）
    /// 音频缓存总字节上限（默认 200MB）。
    public var audioCacheMaxBytes: Int64
    /// 音频缓存文件数上限（默认 500）。
    public var audioCacheMaxFiles: Int
    /// 每本书章节缓存章节数上限（默认 200）。
    public var chapterCacheMaxChaptersPerBook: Int
    /// 每本书章节缓存总字节上限（默认 20MB）。
    public var chapterCacheMaxBytesPerBook: Int64
    /// 阅读时自动预下载章数（Android `AppConfig.preDownloadNum` 对齐；默认 2，小于 2 关闭额外范围）。
    public var preDownloadNum: Int
    // 备份 / WebDAV / 同步 / 自动任务（Phase 6）
    public var autoBackupEnabled: Bool
    public var autoBackupIntervalDays: Int
    public var backupMaxKeepCount: Int
    public var backupMaxKeepDays: Int
    public var backupOnlyWifi: Bool
    public var backupEncrypt: Bool
    public var webDavServerId: Int64
    public var webDavDirectory: String
    public var webDavAutoBackup: Bool
    public var webDavAutoUploadBook: Bool
    public var webDavAutoRestoreBook: Bool
    public var syncBookProgress: Bool
    public var syncBookProgressPlus: Bool
    public var autoTaskEnabled: Bool
    // RSS 文章缓存治理（Phase 7；刷新/启动时裁剪，收藏文章优先保留）
    /// 每个订阅源最多保留文章数（默认 200）。
    public var rssMaxArticlesPerSource: Int
    /// 全局最多保留文章数（默认 2000）。
    public var rssMaxArticlesTotal: Int
    /// 文章缓存总字节上限（默认 50 MB）。
    public var rssMaxCacheBytes: Int
    /// 文章保留天数（默认 30 天）。
    public var rssCacheRetentionDays: Int
    // 生态增强设置（Phase 9）
    /// 底栏图集皮肤 id（`BottomBarSkinCatalog.defaultID` 为默认）。
    public var bottomBarSkin: String
    /// 应用图标：空串=主图标（「讀」字），否则为 alternate icon 名称（见 `AppIconCatalog`）。
    public var appIconName: String
    /// 规则编辑辅助键盘开关（开启时在书源/JS 编辑页显示辅助按键条）。
    public var keyboardAssistEnabled: Bool
    /// 搜索结果是否默认隐藏书名、作者和分类都不含关键词的条目（Android 精准搜索对齐；默认开）。
    public var searchFilterUnmatchedResults: Bool

    public init(
        appearanceMode: AppearanceMode = .system,
        selectedThemeName: String = "默认",
        showExploreTab: Bool = true,
        showRssTab: Bool = true,
        defaultSourceType: SourceType = .text,
        searchThreadCount: Int = 6,
        replaceEnableDefault: Bool = true,
        coverRule: String = "",
        logHTTPRequests: Bool = true,
        showReadingProgressInTabBar: Bool = true,
        disclaimerAccepted: Bool = false,
        customTheme: ThemeConfig? = nil,
        ttsEngine: String = "",
        ttsSpeechRate: Int = 5,
        ttsUseStream: Bool = false,
        ttsCacheEnabled: Bool = true,
        ttsFollowManualPage: Bool = false,
        audioCacheMaxBytes: Int64 = 200 * 1024 * 1024,
        audioCacheMaxFiles: Int = 500,
        chapterCacheMaxChaptersPerBook: Int = 200,
        chapterCacheMaxBytesPerBook: Int64 = 20 * 1024 * 1024,
        preDownloadNum: Int = 2,
        autoBackupEnabled: Bool = false,
        autoBackupIntervalDays: Int = 7,
        backupMaxKeepCount: Int = 5,
        backupMaxKeepDays: Int = 30,
        backupOnlyWifi: Bool = true,
        backupEncrypt: Bool = false,
        webDavServerId: Int64 = 0,
        webDavDirectory: String = "legado",
        webDavAutoBackup: Bool = false,
        webDavAutoUploadBook: Bool = false,
        webDavAutoRestoreBook: Bool = false,
        syncBookProgress: Bool = false,
        syncBookProgressPlus: Bool = false,
        autoTaskEnabled: Bool = true,
        rssMaxArticlesPerSource: Int = 200,
        rssMaxArticlesTotal: Int = 2000,
        rssMaxCacheBytes: Int = 50 * 1024 * 1024,
        rssCacheRetentionDays: Int = 30,
        bottomBarSkin: String = BottomBarSkinCatalog.defaultID,
        appIconName: String = "",
        keyboardAssistEnabled: Bool = true,
        searchFilterUnmatchedResults: Bool = true
    ) {
        self.appearanceMode = appearanceMode
        self.selectedThemeName = selectedThemeName
        self.showExploreTab = showExploreTab
        self.showRssTab = showRssTab
        self.defaultSourceType = defaultSourceType
        self.searchThreadCount = searchThreadCount
        self.replaceEnableDefault = replaceEnableDefault
        self.coverRule = coverRule
        self.logHTTPRequests = logHTTPRequests
        self.showReadingProgressInTabBar = showReadingProgressInTabBar
        self.disclaimerAccepted = disclaimerAccepted
        self.customTheme = customTheme
        self.ttsEngine = ttsEngine
        self.ttsSpeechRate = ttsSpeechRate
        self.ttsUseStream = ttsUseStream
        self.ttsCacheEnabled = ttsCacheEnabled
        self.ttsFollowManualPage = ttsFollowManualPage
        self.audioCacheMaxBytes = audioCacheMaxBytes
        self.audioCacheMaxFiles = audioCacheMaxFiles
        self.chapterCacheMaxChaptersPerBook = chapterCacheMaxChaptersPerBook
        self.chapterCacheMaxBytesPerBook = chapterCacheMaxBytesPerBook
        self.preDownloadNum = preDownloadNum
        self.autoBackupEnabled = autoBackupEnabled
        self.autoBackupIntervalDays = autoBackupIntervalDays
        self.backupMaxKeepCount = backupMaxKeepCount
        self.backupMaxKeepDays = backupMaxKeepDays
        self.backupOnlyWifi = backupOnlyWifi
        self.backupEncrypt = backupEncrypt
        self.webDavServerId = webDavServerId
        self.webDavDirectory = webDavDirectory
        self.webDavAutoBackup = webDavAutoBackup
        self.webDavAutoUploadBook = webDavAutoUploadBook
        self.webDavAutoRestoreBook = webDavAutoRestoreBook
        self.syncBookProgress = syncBookProgress
        self.syncBookProgressPlus = syncBookProgressPlus
        self.autoTaskEnabled = autoTaskEnabled
        self.rssMaxArticlesPerSource = rssMaxArticlesPerSource
        self.rssMaxArticlesTotal = rssMaxArticlesTotal
        self.rssMaxCacheBytes = rssMaxCacheBytes
        self.rssCacheRetentionDays = rssCacheRetentionDays
        self.bottomBarSkin = bottomBarSkin
        self.appIconName = appIconName
        self.keyboardAssistEnabled = keyboardAssistEnabled
        self.searchFilterUnmatchedResults = searchFilterUnmatchedResults
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        appearanceMode = (try? c.decodeIfPresent(AppearanceMode.self, forKey: .appearanceMode)) ?? d.appearanceMode
        selectedThemeName = try c.decodeIfPresent(String.self, forKey: .selectedThemeName) ?? d.selectedThemeName
        showExploreTab = try c.decodeIfPresent(Bool.self, forKey: .showExploreTab) ?? d.showExploreTab
        showRssTab = try c.decodeIfPresent(Bool.self, forKey: .showRssTab) ?? d.showRssTab
        defaultSourceType = SourceTypeCoding.decode(c, key: .defaultSourceType)
        searchThreadCount = try c.decodeIfPresent(Int.self, forKey: .searchThreadCount) ?? d.searchThreadCount
        replaceEnableDefault = try c.decodeIfPresent(Bool.self, forKey: .replaceEnableDefault) ?? d.replaceEnableDefault
        coverRule = try c.decodeIfPresent(String.self, forKey: .coverRule) ?? d.coverRule
        logHTTPRequests = try c.decodeIfPresent(Bool.self, forKey: .logHTTPRequests) ?? d.logHTTPRequests
        showReadingProgressInTabBar = try c.decodeIfPresent(Bool.self, forKey: .showReadingProgressInTabBar) ?? d.showReadingProgressInTabBar
        disclaimerAccepted = try c.decodeIfPresent(Bool.self, forKey: .disclaimerAccepted) ?? d.disclaimerAccepted
        customTheme = try c.decodeIfPresent(ThemeConfig.self, forKey: .customTheme)
        ttsEngine = try c.decodeIfPresent(String.self, forKey: .ttsEngine) ?? d.ttsEngine
        ttsSpeechRate = try c.decodeIfPresent(Int.self, forKey: .ttsSpeechRate) ?? d.ttsSpeechRate
        ttsUseStream = try c.decodeIfPresent(Bool.self, forKey: .ttsUseStream) ?? d.ttsUseStream
        ttsCacheEnabled = try c.decodeIfPresent(Bool.self, forKey: .ttsCacheEnabled) ?? d.ttsCacheEnabled
        ttsFollowManualPage = try c.decodeIfPresent(Bool.self, forKey: .ttsFollowManualPage) ?? d.ttsFollowManualPage
        audioCacheMaxBytes = try c.decodeIfPresent(Int64.self, forKey: .audioCacheMaxBytes) ?? d.audioCacheMaxBytes
        audioCacheMaxFiles = try c.decodeIfPresent(Int.self, forKey: .audioCacheMaxFiles) ?? d.audioCacheMaxFiles
        chapterCacheMaxChaptersPerBook = try c.decodeIfPresent(Int.self, forKey: .chapterCacheMaxChaptersPerBook) ?? d.chapterCacheMaxChaptersPerBook
        chapterCacheMaxBytesPerBook = try c.decodeIfPresent(Int64.self, forKey: .chapterCacheMaxBytesPerBook) ?? d.chapterCacheMaxBytesPerBook
        preDownloadNum = try c.decodeIfPresent(Int.self, forKey: .preDownloadNum) ?? d.preDownloadNum
        autoBackupEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoBackupEnabled) ?? d.autoBackupEnabled
        autoBackupIntervalDays = try c.decodeIfPresent(Int.self, forKey: .autoBackupIntervalDays) ?? d.autoBackupIntervalDays
        backupMaxKeepCount = try c.decodeIfPresent(Int.self, forKey: .backupMaxKeepCount) ?? d.backupMaxKeepCount
        backupMaxKeepDays = try c.decodeIfPresent(Int.self, forKey: .backupMaxKeepDays) ?? d.backupMaxKeepDays
        backupOnlyWifi = try c.decodeIfPresent(Bool.self, forKey: .backupOnlyWifi) ?? d.backupOnlyWifi
        backupEncrypt = try c.decodeIfPresent(Bool.self, forKey: .backupEncrypt) ?? d.backupEncrypt
        webDavServerId = try c.decodeIfPresent(Int64.self, forKey: .webDavServerId) ?? d.webDavServerId
        webDavDirectory = try c.decodeIfPresent(String.self, forKey: .webDavDirectory) ?? d.webDavDirectory
        webDavAutoBackup = try c.decodeIfPresent(Bool.self, forKey: .webDavAutoBackup) ?? d.webDavAutoBackup
        webDavAutoUploadBook = try c.decodeIfPresent(Bool.self, forKey: .webDavAutoUploadBook) ?? d.webDavAutoUploadBook
        webDavAutoRestoreBook = try c.decodeIfPresent(Bool.self, forKey: .webDavAutoRestoreBook) ?? d.webDavAutoRestoreBook
        syncBookProgress = try c.decodeIfPresent(Bool.self, forKey: .syncBookProgress) ?? d.syncBookProgress
        syncBookProgressPlus = try c.decodeIfPresent(Bool.self, forKey: .syncBookProgressPlus) ?? d.syncBookProgressPlus
        autoTaskEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoTaskEnabled) ?? d.autoTaskEnabled
        rssMaxArticlesPerSource = try c.decodeIfPresent(Int.self, forKey: .rssMaxArticlesPerSource) ?? d.rssMaxArticlesPerSource
        rssMaxArticlesTotal = try c.decodeIfPresent(Int.self, forKey: .rssMaxArticlesTotal) ?? d.rssMaxArticlesTotal
        rssMaxCacheBytes = try c.decodeIfPresent(Int.self, forKey: .rssMaxCacheBytes) ?? d.rssMaxCacheBytes
        rssCacheRetentionDays = try c.decodeIfPresent(Int.self, forKey: .rssCacheRetentionDays) ?? d.rssCacheRetentionDays
        bottomBarSkin = try c.decodeIfPresent(String.self, forKey: .bottomBarSkin) ?? d.bottomBarSkin
        appIconName = try c.decodeIfPresent(String.self, forKey: .appIconName) ?? d.appIconName
        keyboardAssistEnabled = try c.decodeIfPresent(Bool.self, forKey: .keyboardAssistEnabled) ?? d.keyboardAssistEnabled
        searchFilterUnmatchedResults = try c.decodeIfPresent(Bool.self, forKey: .searchFilterUnmatchedResults) ?? d.searchFilterUnmatchedResults
    }
}

// MARK: - Color hex parsing (shared by UI and reader)

public struct RGBA: Sendable, Hashable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let value = UInt64(s, radix: 16) else { return nil }
        if s.count == 6 {
            red = Double((value >> 16) & 0xFF) / 255
            green = Double((value >> 8) & 0xFF) / 255
            blue = Double(value & 0xFF) / 255
            alpha = 1
        } else {
            red = Double((value >> 24) & 0xFF) / 255
            green = Double((value >> 16) & 0xFF) / 255
            blue = Double((value >> 8) & 0xFF) / 255
            alpha = Double(value & 0xFF) / 255
        }
    }

    public var hexString: String {
        let r = Int((red * 255).rounded()), g = Int((green * 255).rounded()), b = Int((blue * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
