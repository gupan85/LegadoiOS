import Foundation
import LegadoCore

/// 页眉网络图标类型：Wi-Fi / 移动数据（统一显示 5G）/ 无网络。
public enum ReaderNetworkKind: String, Sendable, Hashable {
    case none
    case wifi
    case cellular

    /// 根据路径可用性与接口类型归纳网络类型（Wi-Fi 优先于蜂窝）。
    public static func resolve(satisfied: Bool, usesWiFi: Bool, usesCellular: Bool) -> ReaderNetworkKind {
        guard satisfied else { return .none }
        if usesWiFi { return .wifi }
        if usesCellular { return .cellular }
        return .none
    }
}

/// 页眉/页脚模板变量值（对齐 Android `ReaderInfoValues`）。
public struct ReaderInfoValues: Sendable, Hashable {
    public var bookName: String
    public var chapterTitle: String
    public var time: String
    /// 0...100 的电量百分比。
    public var battery: Int
    /// 当前页序号（已格式化为字符串，通常从 1 开始）。
    public var page: String
    public var totalPages: String
    /// 全书阅读进度（如 `12.3%`）。
    public var readProgress: String
    /// 当前章节序号（通常从 1 开始）。
    public var chapter: String
    public var totalChapters: String
    /// 当前网络类型（绘制 Wi-Fi / 5G 图标）。
    public var network: ReaderNetworkKind

    public init(
        bookName: String = "",
        chapterTitle: String = "",
        time: String = "",
        battery: Int = 0,
        page: String = "",
        totalPages: String = "",
        readProgress: String = "",
        chapter: String = "",
        totalChapters: String = "",
        network: ReaderNetworkKind = .none
    ) {
        self.bookName = bookName
        self.chapterTitle = chapterTitle
        self.time = time
        self.battery = battery
        self.page = page
        self.totalPages = totalPages
        self.readProgress = readProgress
        self.chapter = chapter
        self.totalChapters = totalChapters
        self.network = network
    }
}

/// 模板解析后的片段：普通文本、内联电量图标或内联网络图标。
public enum ReaderInfoPart: Sendable, Hashable {
    case text(String)
    /// 电量图标；`showLevel == true` 时在电池框内绘制百分比数字（对应 `{电量图标数值}`）。
    case batteryIcon(level: Int, showLevel: Bool)
    /// 网络图标（对应 `{网络图标}`）；`none` 时绘制层跳过不占宽度。
    case networkIcon(ReaderNetworkKind)
}

/// 页眉/页脚槽位模板：`{变量}` 占位符解析，对齐 Android `ReaderInfoTemplate`。
///
/// 支持变量：`{书名} {章节} {时间} {电量} {电量图标} {电量图标数值} {页码} {总页数} {阅读进度} {章节序号} {章节总数} {网络图标}`。
/// 未知 `{...}` 按字面量保留；嵌套花括号不会被当作变量；未闭合的 `{` 原样输出。
public enum ReaderInfoTemplate {
    public static let bookName = "{书名}"
    public static let chapterTitle = "{章节}"
    public static let time = "{时间}"
    public static let battery = "{电量}"
    public static let batteryIcon = "{电量图标}"
    public static let batteryNumberIcon = "{电量图标数值}"
    public static let page = "{页码}"
    public static let totalPages = "{总页数}"
    public static let readProgress = "{阅读进度}"
    public static let chapter = "{章节序号}"
    public static let totalChapters = "{章节总数}"
    public static let networkIcon = "{网络图标}"

    public static let placeholders: [String] = [
        bookName, chapterTitle, time, battery, batteryIcon, batteryNumberIcon,
        page, totalPages, readProgress, chapter, totalChapters, networkIcon
    ]

    /// 隐藏系统状态栏（iPhone Duo 内屏/外屏）时的默认页眉：左章节、右「时间 · 网络 · 电量」。
    public static let defaultSystemHeaderTemplates: [String] = [
        chapterTitle,
        "",
        "\(time)  \(networkIcon)  \(batteryIcon)"
    ]

    /// 按设备是否隐藏系统状态栏给出默认页眉槽位：
    /// - 用户开启页眉（`headerMode != 2`）时始终使用用户配置的 3 槽位；
    /// - 用户关闭页眉时，仅在系统状态栏被隐藏（Duo 沉浸阅读）由 App 自绘页眉承载时间/网络/电量，其余设备保持隐藏。
    public static func defaultHeaderTemplates(for config: ReadConfig, hidesSystemStatusBar: Bool) -> [String] {
        if config.headerMode != 2 {
            return slots(for: config).header
        }
        return hidesSystemStatusBar ? defaultSystemHeaderTemplates : []
    }

    public static let minTextSize = 5
    public static let maxTextSize = 50
    public static let defaultTextSize = 12

    /// 解析模板为文本/电量图标片段；`battery` 会被裁剪到 0...100。
    public static func parse(_ template: String, values: ReaderInfoValues) -> [ReaderInfoPart] {
        guard !template.isEmpty else { return [] }
        var parts: [ReaderInfoPart] = []
        var text = ""
        let chars = Array(template)
        let level = min(100, max(0, values.battery))
        var index = 0

        func flushText() {
            guard !text.isEmpty else { return }
            parts.append(.text(text))
            text = ""
        }

        func appendBattery(showLevel: Bool) {
            flushText()
            parts.append(.batteryIcon(level: level, showLevel: showLevel))
        }

        while index < chars.count {
            if chars[index] != "{" {
                text.append(chars[index])
                index += 1
                continue
            }
            var depth = 0
            var close = -1
            var containsNested = false
            var cursor = index
            while cursor < chars.count {
                switch chars[cursor] {
                case "{":
                    depth += 1
                    if depth > 1 { containsNested = true }
                case "}":
                    depth -= 1
                    if depth == 0 { close = cursor }
                default:
                    break
                }
                if close >= 0 { break }
                cursor += 1
            }
            if close < 0 {
                text.append("{")
                index += 1
                continue
            }
            let token = String(chars[index...close])
            let touchesOuterBrace = (index > 0 && chars[index - 1] == "{")
                || (close + 1 < chars.count && chars[close + 1] == "}")
            if containsNested || touchesOuterBrace {
                text += token
            } else {
                switch token {
                case bookName:
                    text += values.bookName
                case chapterTitle:
                    text += values.chapterTitle
                case time:
                    text += values.time
                case battery:
                    text += "\(level)%"
                case batteryIcon:
                    appendBattery(showLevel: false)
                case batteryNumberIcon:
                    appendBattery(showLevel: true)
                case networkIcon:
                    flushText()
                    parts.append(.networkIcon(values.network))
                case page:
                    text += values.page
                case totalPages:
                    text += values.totalPages
                case readProgress:
                    text += values.readProgress
                case chapter:
                    text += values.chapter
                case totalChapters:
                    text += values.totalChapters
                default:
                    text += token
                }
            }
            index = close + 1
        }
        if !text.isEmpty { parts.append(.text(text)) }
        return parts
    }

    /// 旧版 `ReadTip` 枚举对应的默认模板（对齐 Android `fromLegacy`）。
    public static func fromLegacy(_ tip: ReadTip) -> String {
        switch tip {
        case .none:
            return ""
        case .chapterTitle:
            return chapterTitle
        case .time:
            return time
        case .battery:
            return batteryIcon
        case .batteryPercentage:
            return battery
        case .page:
            return "\(page)/\(totalPages)"
        case .totalProgress:
            return readProgress
        case .pageAndTotal:
            return "\(page)/\(totalPages)  \(readProgress)"
        case .bookName:
            return bookName
        case .timeBattery:
            return "\(time)  \(batteryIcon)"
        case .timeBatteryPercentage:
            return "\(time) \(battery)"
        case .totalProgress1:
            return "\(chapter)/\(totalChapters)"
        }
    }

    /// 模板非 nil 时优先使用（含空串用于隐藏槽位），否则回退到旧版 `ReadTip`。
    public static func effective(template: String?, legacy: ReadTip) -> String {
        template ?? fromLegacy(legacy)
    }

    /// 同上，旧版枚举以 `Int` 原始值传入（来自 `ReadConfig.tip*`）。
    public static func effective(template: String?, legacyRaw: Int) -> String {
        effective(template: template, legacy: ReadTip(rawValue: legacyRaw) ?? .none)
    }

    /// 从 `ReadConfig` 得到 6 个槽位的最终模板（页眉左/中/右、页脚左/中/右）。
    public static func slots(for config: ReadConfig) -> (header: [String], footer: [String]) {
        (
            header: [
                effective(template: config.tipHeaderLeftTemplate, legacyRaw: config.tipHeaderLeft),
                effective(template: config.tipHeaderMiddleTemplate, legacyRaw: config.tipHeaderMiddle),
                effective(template: config.tipHeaderRightTemplate, legacyRaw: config.tipHeaderRight)
            ],
            footer: [
                effective(template: config.tipFooterLeftTemplate, legacyRaw: config.tipFooterLeft),
                effective(template: config.tipFooterMiddleTemplate, legacyRaw: config.tipFooterMiddle),
                effective(template: config.tipFooterRightTemplate, legacyRaw: config.tipFooterRight)
            ]
        )
    }
}
