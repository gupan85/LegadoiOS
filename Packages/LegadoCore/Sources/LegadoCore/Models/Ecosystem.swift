import Foundation

// MARK: - 辅助键盘（对应 Android `KeyboardAssist`）

/// 规则编辑辅助按键：`key` 为触发词，`value` 为插入片段；`type` 对齐 Android（0=键盘工具栏，1=长按）。
public struct KeyboardAssist: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var type: Int
    public var key: String
    public var value: String
    public var serialNo: Int

    public init(id: Int64 = 0, type: Int = 0, key: String, value: String, serialNo: Int = 0) {
        self.id = id
        self.type = type
        self.key = key
        self.value = value
        self.serialNo = serialNo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        type = try c.decodeIfPresent(Int.self, forKey: .type) ?? 0
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        serialNo = try c.decodeIfPresent(Int.self, forKey: .serialNo) ?? 0
    }

    /// 内置默认辅助按键（对齐 APK `assets/defaultData/keyboardAssists.json` 常用项）。
    public static let defaults: [KeyboardAssist] = [
        KeyboardAssist(id: 1, key: "@css:", value: "@css:", serialNo: 0),
        KeyboardAssist(id: 2, key: "<js>", value: "<js></js>", serialNo: 1),
        KeyboardAssist(id: 3, key: "{{}}", value: "{{}}", serialNo: 2),
        KeyboardAssist(id: 4, key: "##", value: "##", serialNo: 3),
        KeyboardAssist(id: 5, key: "@XPath:", value: "@XPath:", serialNo: 4),
        KeyboardAssist(id: 6, key: "@Json:", value: "@Json:", serialNo: 5),
        KeyboardAssist(id: 7, key: "@js:", value: "@js:", serialNo: 6),
        KeyboardAssist(id: 8, key: "java.", value: "java.", serialNo: 7),
        KeyboardAssist(id: 9, key: "source.", value: "source.", serialNo: 8),
        KeyboardAssist(id: 10, key: "getString(", value: "getString(", serialNo: 9)
    ]

    /// 将 `key` 触发词替换为 `value` 片段（仅当文本以 key 结尾时生效），返回新文本与光标位置。
    public static func apply(key: String, value: String, to text: String, cursor: Int) -> (text: String, cursor: Int)? {
        guard !key.isEmpty, !value.isEmpty else { return nil }
        let ns = text as NSString
        let clamped = max(0, min(cursor, ns.length))
        let prefix = ns.substring(to: clamped)
        guard prefix.hasSuffix(key) else { return nil }
        let replaced = (prefix as NSString).replacingCharacters(
            in: NSRange(location: (prefix as NSString).length - (key as NSString).length, length: (key as NSString).length),
            with: value
        ) + ns.substring(from: clamped)
        return (replaced, (clamped - (key as NSString).length + (value as NSString).length))
    }
}

// MARK: - 底栏图集皮肤（Phase 9）

/// 底栏皮肤：以「图集」方式描述底栏/附属条的底色、渐变、纹理符号与强调色。
/// 不引入外部图片资源，全部由系统材质 + SF Symbol 纹理绘制，保证离线可用。
public struct BottomBarSkin: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var topColor: String
    public var bottomColor: String
    public var accentColor: String
    public var symbolName: String
    public var usesGlass: Bool

    public init(
        id: String, name: String, topColor: String, bottomColor: String,
        accentColor: String, symbolName: String, usesGlass: Bool = true
    ) {
        self.id = id
        self.name = name
        self.topColor = topColor
        self.bottomColor = bottomColor
        self.accentColor = accentColor
        self.symbolName = symbolName
        self.usesGlass = usesGlass
    }
}

public enum BottomBarSkinCatalog {
    public static let defaultID = "default"

    public static let all: [BottomBarSkin] = [
        BottomBarSkin(id: "default", name: "默认玻璃", topColor: "#F7F3E9", bottomColor: "#E9E4D8", accentColor: "#8B2E2E", symbolName: "sparkles"),
        BottomBarSkin(id: "ink", name: "水墨", topColor: "#F2F2F0", bottomColor: "#D8D8D4", accentColor: "#3E3D3B", symbolName: "drop"),
        BottomBarSkin(id: "paper", name: "暖纸", topColor: "#FBF3E2", bottomColor: "#EAD9BC", accentColor: "#9C6B3C", symbolName: "book.closed"),
        BottomBarSkin(id: "night", name: "星夜", topColor: "#1F2430", bottomColor: "#12151C", accentColor: "#8EA8FF", symbolName: "moon.stars", usesGlass: false),
        BottomBarSkin(id: "bamboo", name: "青竹", topColor: "#EEF5EC", bottomColor: "#D5E6D0", accentColor: "#3F7A4F", symbolName: "leaf", usesGlass: true)
    ]

    public static func skin(id: String) -> BottomBarSkin {
        all.first { $0.id == id } ?? all[0]
    }
}

// MARK: - 主题导出 / 导入（Phase 9）

/// 主题导出包：单主题、主题数组或完整导出包均可导入；`version` 预留升级空间。
public struct ThemeArchive: Codable, Sendable, Hashable {
    public var version: Int
    public var exportedAt: Int64
    public var selectedThemeName: String?
    public var themes: [ThemeConfig]

    public init(version: Int = 1, exportedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000), selectedThemeName: String? = nil, themes: [ThemeConfig]) {
        self.version = version
        self.exportedAt = exportedAt
        self.selectedThemeName = selectedThemeName
        self.themes = themes
    }
}

public enum ThemeArchiveError: Error, LocalizedError, Equatable {
    case empty
    case invalidJSON
    case noThemes

    public var errorDescription: String? {
        switch self {
        case .empty: "主题内容为空"
        case .invalidJSON: "主题 JSON 无法解析"
        case .noThemes: "未找到有效主题（需要 themeName 与颜色字段）"
        }
    }
}

public enum ThemeArchiveCodec {
    /// 导出为格式化 JSON（UTF-8）。
    public static func export(themes: [ThemeConfig], selectedThemeName: String? = nil) throws -> Data {
        let archive = ThemeArchive(selectedThemeName: selectedThemeName, themes: themes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(archive)
    }

    public static func exportString(themes: [ThemeConfig], selectedThemeName: String? = nil) throws -> String {
        String(decoding: try export(themes: themes, selectedThemeName: selectedThemeName), as: UTF8.self)
    }

    /// 导入：兼容导出包、主题数组、单主题对象。
    public static func decode(_ data: Data) throws -> ThemeArchive {
        guard !data.isEmpty else { throw ThemeArchiveError.empty }
        let decoder = JSONDecoder()
        if let archive = try? decoder.decode(ThemeArchive.self, from: data), !archive.themes.isEmpty {
            return archive
        }
        if let list = try? decoder.decode([ThemeConfig].self, from: data) {
            guard !list.isEmpty else { throw ThemeArchiveError.noThemes }
            return ThemeArchive(themes: list)
        }
        if let single = try? decoder.decode(ThemeConfig.self, from: data) {
            return ThemeArchive(themes: [single])
        }
        throw ThemeArchiveError.invalidJSON
    }

    public static func decode(_ string: String) throws -> ThemeArchive {
        try decode(Data(string.utf8))
    }

    /// 校验单个主题：名称非空、颜色可解析。
    public static func validate(_ theme: ThemeConfig) -> String? {
        if theme.themeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "主题名称不能为空" }
        for (label, hex) in [("主色", theme.primaryColor), ("强调色", theme.accentColor), ("背景色", theme.backgroundColor), ("底栏色", theme.bottomBackground)] {
            if RGBA(hex: hex) == nil { return "\(label)不是合法颜色：\(hex)" }
        }
        return nil
    }
}

// MARK: - 多图标目录（Phase 9）

/// 应用图标选项：空 `alternateName` 表示主图标（Phase 5.5「讀」字图标）。
public struct AppIconOption: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var alternateName: String?
    public var detail: String

    public init(id: String, name: String, alternateName: String?, detail: String) {
        self.id = id
        self.name = name
        self.alternateName = alternateName
        self.detail = detail
    }
}

public enum AppIconCatalog {
    public static let all: [AppIconOption] = [
        AppIconOption(id: "primary", name: "经典「讀」", alternateName: nil, detail: "米白底暗红「讀」字（默认）"),
        AppIconOption(id: "night", name: "夜读", alternateName: "AppIconNight", detail: "墨蓝底暖金字"),
        AppIconOption(id: "jade", name: "青竹", alternateName: "AppIconJade", detail: "竹青底白字")
    ]

    public static func option(id: String) -> AppIconOption {
        all.first { $0.id == id } ?? all[0]
    }

    public static func option(alternateName: String?) -> AppIconOption {
        guard let alternateName, !alternateName.isEmpty else { return all[0] }
        return all.first { $0.alternateName == alternateName } ?? all[0]
    }
}
