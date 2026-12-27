import Foundation

/// 阅读器全局排版/主题配置，字段名与 Android `ReadBookConfig.Config` 对齐。
/// 采用宽容解码：缺失字段使用 Android 默认值，未知字段忽略。
public struct ReadConfig: Codable, Sendable, Hashable {
    public var name: String
    public var bgStr: String
    public var bgStrNight: String
    public var bgStrEInk: String
    public var bgType: Int
    public var bgTypeNight: Int
    public var bgTypeEInk: Int
    public var bgAlpha: Int
    public var darkStatusIcon: Bool
    public var darkStatusIconNight: Bool
    public var darkStatusIconEInk: Bool
    /// 显示 iOS 原生状态栏（时间/网络/电量）；关闭后恢复全屏沉浸阅读。
    public var showSystemStatusBar: Bool
    /// 横屏时开启双页排版（关闭后横屏仍为单页；竖屏始终单页）。
    public var landscapeDoublePage: Bool
    public var textColor: String
    public var textColorNight: String
    public var textColorEInk: String
    public var textAccentColor: String
    public var textAccentColorNight: String
    public var textAccentColorEInk: String
    public var textSize: Int
    public var letterSpacing: Float
    public var lineSpacingExtra: Int
    public var paragraphSpacing: Int
    public var paragraphIndent: String
    public var textBold: Int
    public var textFont: String
    public var titleFont: String
    public var titleBold: Int
    public var titleMode: Int
    public var titleSize: Int
    public var titleColor: String
    public var titleTopSpacing: Int
    public var titleBottomSpacing: Int
    public var splitChapterTitle: Bool
    public var underlineMode: Int
    public var underlineWidth: Float
    public var underlineDistance: Float
    public var paddingTop: Int
    public var paddingBottom: Int
    public var paddingLeft: Int
    public var paddingRight: Int
    /// 正文上下边距联动（修改上边距时同步修改下边距），对齐 Android `paddingTopBottomLinked`。
    public var paddingTopBottomLinked: Bool
    public var headerMode: Int
    public var footerMode: Int
    public var headerPaddingTop: Int
    public var headerPaddingBottom: Int
    public var headerPaddingLeft: Int
    public var headerPaddingRight: Int
    public var footerPaddingTop: Int
    public var footerPaddingBottom: Int
    public var footerPaddingLeft: Int
    public var footerPaddingRight: Int
    public var showHeaderLine: Bool
    public var showFooterLine: Bool
    public var tipHeaderLeft: Int
    public var tipHeaderMiddle: Int
    public var tipHeaderRight: Int
    public var tipFooterLeft: Int
    public var tipFooterMiddle: Int
    public var tipFooterRight: Int
    /// 页眉/页脚槽位模板（`: nil` 时回退到旧版 `tip*` 枚举；空字符串表示隐藏该槽位）。
    /// 变量：`{书名} {章节} {时间} {电量} {电量图标} {电量图标数值} {页码} {总页数} {阅读进度} {章节序号} {章节总数}`。
    public var tipHeaderLeftTemplate: String?
    public var tipHeaderMiddleTemplate: String?
    public var tipHeaderRightTemplate: String?
    public var tipFooterLeftTemplate: String?
    public var tipFooterMiddleTemplate: String?
    public var tipFooterRightTemplate: String?
    public var tipTextSize: Int
    public var tipColor: String
    public var tipDividerColor: String
    public var tipColorNight: String
    public var tipDividerColorNight: String
    public var pageAnim: Int
    public var pageAnimEInk: Int
    /// 自动翻页间隔（秒）。
    public var autoPageInterval: Int
    /// 音量键翻页（音量上=上一页，音量下=下一页）。
    public var volumeKeyPage: Bool
    /// 禁用点击翻页（仍可点击中间区域打开菜单与命中标注）。
    public var disableTapTurn: Bool
    public var textFullJustify: Bool
    public var textBottomJustify: Bool
    public var punctuationCompress: String
    public var hangingPunctuation: Bool
    /// 段评图标缩放百分比（50–200，默认 100；Phase 9）。
    public var reviewIconScale: Int
    /// 段评图标 SVG 模板（空串=内置气泡图标；`{{count}}` 为评论数占位符）。
    public var reviewIconSvg: String
    /// 段评图标颜色（空串/`#RRGGBB`；空=跟随主题）。
    public var reviewIconColor: String

    public init(
        name: String = "默认",
        bgStr: String = "#EEEEEE",
        bgStrNight: String = "#000000",
        bgStrEInk: String = "#FFFFFF",
        bgType: Int = 0,
        bgTypeNight: Int = 0,
        bgTypeEInk: Int = 0,
        bgAlpha: Int = 100,
        darkStatusIcon: Bool = true,
        darkStatusIconNight: Bool = false,
        darkStatusIconEInk: Bool = true,
        showSystemStatusBar: Bool = true,
        landscapeDoublePage: Bool = true,
        textColor: String = "#3E3D3B",
        textColorNight: String = "#ADADAD",
        textColorEInk: String = "#000000",
        textAccentColor: String = "#E53935",
        textAccentColorNight: String = "#FE4D55",
        textAccentColorEInk: String = "#000000",
        textSize: Int = 20,
        letterSpacing: Float = 0.1,
        lineSpacingExtra: Int = 12,
        paragraphSpacing: Int = 2,
        paragraphIndent: String = "　　",
        textBold: Int = 0,
        textFont: String = "",
        titleFont: String = "",
        titleBold: Int = -1,
        titleMode: Int = 0,
        titleSize: Int = 0,
        titleColor: String = "",
        titleTopSpacing: Int = 0,
        titleBottomSpacing: Int = 0,
        splitChapterTitle: Bool = false,
        underlineMode: Int = 0,
        underlineWidth: Float = 1.5,
        underlineDistance: Float = 3,
        paddingTop: Int = 6,
        paddingBottom: Int = 6,
        paddingLeft: Int = 20,
        paddingRight: Int = 20,
        paddingTopBottomLinked: Bool = true,
        headerMode: Int = 2,
        footerMode: Int = 0,
        headerPaddingTop: Int = 0,
        headerPaddingBottom: Int = 0,
        headerPaddingLeft: Int = 16,
        headerPaddingRight: Int = 16,
        footerPaddingTop: Int = 6,
        footerPaddingBottom: Int = 6,
        footerPaddingLeft: Int = 16,
        footerPaddingRight: Int = 16,
        showHeaderLine: Bool = false,
        showFooterLine: Bool = true,
        tipHeaderLeft: Int = 2,
        tipHeaderMiddle: Int = 0,
        tipHeaderRight: Int = 3,
        tipFooterLeft: Int = 1,
        tipFooterMiddle: Int = ReadTip.bookName.rawValue,
        tipFooterRight: Int = 6,
        tipHeaderLeftTemplate: String? = nil,
        tipHeaderMiddleTemplate: String? = nil,
        tipHeaderRightTemplate: String? = nil,
        tipFooterLeftTemplate: String? = nil,
        tipFooterMiddleTemplate: String? = nil,
        tipFooterRightTemplate: String? = nil,
        tipTextSize: Int = 12,
        tipColor: String = "#5C5C5C",
        tipDividerColor: String = "#BDBDBD",
        tipColorNight: String = "#8A8A8A",
        tipDividerColorNight: String = "#3A3A3A",
        pageAnim: Int = 0,
        pageAnimEInk: Int = 4,
        autoPageInterval: Int = 15,
        volumeKeyPage: Bool = false,
        disableTapTurn: Bool = false,
        textFullJustify: Bool = true,
        textBottomJustify: Bool = false,
        punctuationCompress: String = "none",
        hangingPunctuation: Bool = false,
        reviewIconScale: Int = 100,
        reviewIconSvg: String = "",
        reviewIconColor: String = ""
    ) {
        self.name = name
        self.bgStr = bgStr
        self.bgStrNight = bgStrNight
        self.bgStrEInk = bgStrEInk
        self.bgType = bgType
        self.bgTypeNight = bgTypeNight
        self.bgTypeEInk = bgTypeEInk
        self.bgAlpha = bgAlpha
        self.darkStatusIcon = darkStatusIcon
        self.darkStatusIconNight = darkStatusIconNight
        self.darkStatusIconEInk = darkStatusIconEInk
        self.showSystemStatusBar = showSystemStatusBar
        self.landscapeDoublePage = landscapeDoublePage
        self.textColor = textColor
        self.textColorNight = textColorNight
        self.textColorEInk = textColorEInk
        self.textAccentColor = textAccentColor
        self.textAccentColorNight = textAccentColorNight
        self.textAccentColorEInk = textAccentColorEInk
        self.textSize = textSize
        self.letterSpacing = letterSpacing
        self.lineSpacingExtra = lineSpacingExtra
        self.paragraphSpacing = paragraphSpacing
        self.paragraphIndent = paragraphIndent
        self.textBold = textBold
        self.textFont = textFont
        self.titleFont = titleFont
        self.titleBold = titleBold
        self.titleMode = titleMode
        self.titleSize = titleSize
        self.titleColor = titleColor
        self.titleTopSpacing = titleTopSpacing
        self.titleBottomSpacing = titleBottomSpacing
        self.splitChapterTitle = splitChapterTitle
        self.underlineMode = underlineMode
        self.underlineWidth = underlineWidth
        self.underlineDistance = underlineDistance
        self.paddingTop = paddingTop
        self.paddingBottom = paddingBottom
        self.paddingLeft = paddingLeft
        self.paddingRight = paddingRight
        self.paddingTopBottomLinked = paddingTopBottomLinked
        self.headerMode = headerMode
        self.footerMode = footerMode
        self.headerPaddingTop = headerPaddingTop
        self.headerPaddingBottom = headerPaddingBottom
        self.headerPaddingLeft = headerPaddingLeft
        self.headerPaddingRight = headerPaddingRight
        self.footerPaddingTop = footerPaddingTop
        self.footerPaddingBottom = footerPaddingBottom
        self.footerPaddingLeft = footerPaddingLeft
        self.footerPaddingRight = footerPaddingRight
        self.showHeaderLine = showHeaderLine
        self.showFooterLine = showFooterLine
        self.tipHeaderLeft = tipHeaderLeft
        self.tipHeaderMiddle = tipHeaderMiddle
        self.tipHeaderRight = tipHeaderRight
        self.tipFooterLeft = tipFooterLeft
        self.tipFooterMiddle = tipFooterMiddle
        self.tipFooterRight = tipFooterRight
        self.tipHeaderLeftTemplate = tipHeaderLeftTemplate
        self.tipHeaderMiddleTemplate = tipHeaderMiddleTemplate
        self.tipHeaderRightTemplate = tipHeaderRightTemplate
        self.tipFooterLeftTemplate = tipFooterLeftTemplate
        self.tipFooterMiddleTemplate = tipFooterMiddleTemplate
        self.tipFooterRightTemplate = tipFooterRightTemplate
        self.tipTextSize = tipTextSize
        self.tipColor = tipColor
        self.tipDividerColor = tipDividerColor
        self.tipColorNight = tipColorNight
        self.tipDividerColorNight = tipDividerColorNight
        self.pageAnim = pageAnim
        self.pageAnimEInk = pageAnimEInk
        self.autoPageInterval = autoPageInterval
        self.volumeKeyPage = volumeKeyPage
        self.disableTapTurn = disableTapTurn
        self.textFullJustify = textFullJustify
        self.textBottomJustify = textBottomJustify
        self.punctuationCompress = punctuationCompress
        self.hangingPunctuation = hangingPunctuation
        self.reviewIconScale = reviewIconScale
        self.reviewIconSvg = reviewIconSvg
        self.reviewIconColor = reviewIconColor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReadConfig()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        bgStr = try c.decodeIfPresent(String.self, forKey: .bgStr) ?? d.bgStr
        bgStrNight = try c.decodeIfPresent(String.self, forKey: .bgStrNight) ?? d.bgStrNight
        bgStrEInk = try c.decodeIfPresent(String.self, forKey: .bgStrEInk) ?? d.bgStrEInk
        bgType = try c.decodeIfPresent(Int.self, forKey: .bgType) ?? d.bgType
        bgTypeNight = try c.decodeIfPresent(Int.self, forKey: .bgTypeNight) ?? d.bgTypeNight
        bgTypeEInk = try c.decodeIfPresent(Int.self, forKey: .bgTypeEInk) ?? d.bgTypeEInk
        bgAlpha = try c.decodeIfPresent(Int.self, forKey: .bgAlpha) ?? d.bgAlpha
        darkStatusIcon = try c.decodeIfPresent(Bool.self, forKey: .darkStatusIcon) ?? d.darkStatusIcon
        darkStatusIconNight = try c.decodeIfPresent(Bool.self, forKey: .darkStatusIconNight) ?? d.darkStatusIconNight
        darkStatusIconEInk = try c.decodeIfPresent(Bool.self, forKey: .darkStatusIconEInk) ?? d.darkStatusIconEInk
        showSystemStatusBar = try c.decodeIfPresent(Bool.self, forKey: .showSystemStatusBar) ?? d.showSystemStatusBar
        landscapeDoublePage = try c.decodeIfPresent(Bool.self, forKey: .landscapeDoublePage) ?? d.landscapeDoublePage
        textColor = try c.decodeIfPresent(String.self, forKey: .textColor) ?? d.textColor
        textColorNight = try c.decodeIfPresent(String.self, forKey: .textColorNight) ?? d.textColorNight
        textColorEInk = try c.decodeIfPresent(String.self, forKey: .textColorEInk) ?? d.textColorEInk
        textAccentColor = try c.decodeIfPresent(String.self, forKey: .textAccentColor) ?? d.textAccentColor
        textAccentColorNight = try c.decodeIfPresent(String.self, forKey: .textAccentColorNight) ?? d.textAccentColorNight
        textAccentColorEInk = try c.decodeIfPresent(String.self, forKey: .textAccentColorEInk) ?? d.textAccentColorEInk
        textSize = try c.decodeIfPresent(Int.self, forKey: .textSize) ?? d.textSize
        letterSpacing = try c.decodeIfPresent(Float.self, forKey: .letterSpacing) ?? d.letterSpacing
        lineSpacingExtra = try c.decodeIfPresent(Int.self, forKey: .lineSpacingExtra) ?? d.lineSpacingExtra
        paragraphSpacing = try c.decodeIfPresent(Int.self, forKey: .paragraphSpacing) ?? d.paragraphSpacing
        paragraphIndent = try c.decodeIfPresent(String.self, forKey: .paragraphIndent) ?? d.paragraphIndent
        textBold = try c.decodeIfPresent(Int.self, forKey: .textBold) ?? d.textBold
        textFont = try c.decodeIfPresent(String.self, forKey: .textFont) ?? d.textFont
        titleFont = try c.decodeIfPresent(String.self, forKey: .titleFont) ?? d.titleFont
        titleBold = try c.decodeIfPresent(Int.self, forKey: .titleBold) ?? d.titleBold
        titleMode = try c.decodeIfPresent(Int.self, forKey: .titleMode) ?? d.titleMode
        titleSize = try c.decodeIfPresent(Int.self, forKey: .titleSize) ?? d.titleSize
        titleColor = try c.decodeIfPresent(String.self, forKey: .titleColor) ?? d.titleColor
        titleTopSpacing = try c.decodeIfPresent(Int.self, forKey: .titleTopSpacing) ?? d.titleTopSpacing
        titleBottomSpacing = try c.decodeIfPresent(Int.self, forKey: .titleBottomSpacing) ?? d.titleBottomSpacing
        splitChapterTitle = try c.decodeIfPresent(Bool.self, forKey: .splitChapterTitle) ?? d.splitChapterTitle
        underlineMode = try c.decodeIfPresent(Int.self, forKey: .underlineMode) ?? d.underlineMode
        underlineWidth = try c.decodeIfPresent(Float.self, forKey: .underlineWidth) ?? d.underlineWidth
        underlineDistance = try c.decodeIfPresent(Float.self, forKey: .underlineDistance) ?? d.underlineDistance
        paddingTop = try c.decodeIfPresent(Int.self, forKey: .paddingTop) ?? d.paddingTop
        paddingBottom = try c.decodeIfPresent(Int.self, forKey: .paddingBottom) ?? d.paddingBottom
        paddingLeft = try c.decodeIfPresent(Int.self, forKey: .paddingLeft) ?? d.paddingLeft
        paddingRight = try c.decodeIfPresent(Int.self, forKey: .paddingRight) ?? d.paddingRight
        paddingTopBottomLinked = try c.decodeIfPresent(Bool.self, forKey: .paddingTopBottomLinked) ?? d.paddingTopBottomLinked
        headerMode = try c.decodeIfPresent(Int.self, forKey: .headerMode) ?? d.headerMode
        footerMode = try c.decodeIfPresent(Int.self, forKey: .footerMode) ?? d.footerMode
        headerPaddingTop = try c.decodeIfPresent(Int.self, forKey: .headerPaddingTop) ?? d.headerPaddingTop
        headerPaddingBottom = try c.decodeIfPresent(Int.self, forKey: .headerPaddingBottom) ?? d.headerPaddingBottom
        headerPaddingLeft = try c.decodeIfPresent(Int.self, forKey: .headerPaddingLeft) ?? d.headerPaddingLeft
        headerPaddingRight = try c.decodeIfPresent(Int.self, forKey: .headerPaddingRight) ?? d.headerPaddingRight
        footerPaddingTop = try c.decodeIfPresent(Int.self, forKey: .footerPaddingTop) ?? d.footerPaddingTop
        footerPaddingBottom = try c.decodeIfPresent(Int.self, forKey: .footerPaddingBottom) ?? d.footerPaddingBottom
        footerPaddingLeft = try c.decodeIfPresent(Int.self, forKey: .footerPaddingLeft) ?? d.footerPaddingLeft
        footerPaddingRight = try c.decodeIfPresent(Int.self, forKey: .footerPaddingRight) ?? d.footerPaddingRight
        showHeaderLine = try c.decodeIfPresent(Bool.self, forKey: .showHeaderLine) ?? d.showHeaderLine
        showFooterLine = try c.decodeIfPresent(Bool.self, forKey: .showFooterLine) ?? d.showFooterLine
        tipHeaderLeft = try c.decodeIfPresent(Int.self, forKey: .tipHeaderLeft) ?? d.tipHeaderLeft
        tipHeaderMiddle = try c.decodeIfPresent(Int.self, forKey: .tipHeaderMiddle) ?? d.tipHeaderMiddle
        tipHeaderRight = try c.decodeIfPresent(Int.self, forKey: .tipHeaderRight) ?? d.tipHeaderRight
        tipFooterLeft = try c.decodeIfPresent(Int.self, forKey: .tipFooterLeft) ?? d.tipFooterLeft
        tipFooterMiddle = try c.decodeIfPresent(Int.self, forKey: .tipFooterMiddle) ?? d.tipFooterMiddle
        tipFooterRight = try c.decodeIfPresent(Int.self, forKey: .tipFooterRight) ?? d.tipFooterRight
        tipHeaderLeftTemplate = try c.decodeIfPresent(String.self, forKey: .tipHeaderLeftTemplate) ?? d.tipHeaderLeftTemplate
        tipHeaderMiddleTemplate = try c.decodeIfPresent(String.self, forKey: .tipHeaderMiddleTemplate) ?? d.tipHeaderMiddleTemplate
        tipHeaderRightTemplate = try c.decodeIfPresent(String.self, forKey: .tipHeaderRightTemplate) ?? d.tipHeaderRightTemplate
        tipFooterLeftTemplate = try c.decodeIfPresent(String.self, forKey: .tipFooterLeftTemplate) ?? d.tipFooterLeftTemplate
        tipFooterMiddleTemplate = try c.decodeIfPresent(String.self, forKey: .tipFooterMiddleTemplate) ?? d.tipFooterMiddleTemplate
        tipFooterRightTemplate = try c.decodeIfPresent(String.self, forKey: .tipFooterRightTemplate) ?? d.tipFooterRightTemplate
        tipTextSize = try c.decodeIfPresent(Int.self, forKey: .tipTextSize) ?? d.tipTextSize
        tipColor = try c.decodeIfPresent(String.self, forKey: .tipColor) ?? d.tipColor
        tipDividerColor = try c.decodeIfPresent(String.self, forKey: .tipDividerColor) ?? d.tipDividerColor
        tipColorNight = try c.decodeIfPresent(String.self, forKey: .tipColorNight) ?? d.tipColorNight
        tipDividerColorNight = try c.decodeIfPresent(String.self, forKey: .tipDividerColorNight) ?? d.tipDividerColorNight
        pageAnim = try c.decodeIfPresent(Int.self, forKey: .pageAnim) ?? d.pageAnim
        pageAnimEInk = try c.decodeIfPresent(Int.self, forKey: .pageAnimEInk) ?? d.pageAnimEInk
        autoPageInterval = try c.decodeIfPresent(Int.self, forKey: .autoPageInterval) ?? d.autoPageInterval
        volumeKeyPage = try c.decodeIfPresent(Bool.self, forKey: .volumeKeyPage) ?? d.volumeKeyPage
        disableTapTurn = try c.decodeIfPresent(Bool.self, forKey: .disableTapTurn) ?? d.disableTapTurn
        textFullJustify = try c.decodeIfPresent(Bool.self, forKey: .textFullJustify) ?? d.textFullJustify
        textBottomJustify = try c.decodeIfPresent(Bool.self, forKey: .textBottomJustify) ?? d.textBottomJustify
        punctuationCompress = try c.decodeIfPresent(String.self, forKey: .punctuationCompress) ?? d.punctuationCompress
        hangingPunctuation = try c.decodeIfPresent(Bool.self, forKey: .hangingPunctuation) ?? d.hangingPunctuation
        reviewIconScale = try c.decodeIfPresent(Int.self, forKey: .reviewIconScale) ?? d.reviewIconScale
        reviewIconSvg = try c.decodeIfPresent(String.self, forKey: .reviewIconSvg) ?? d.reviewIconSvg
        reviewIconColor = try c.decodeIfPresent(String.self, forKey: .reviewIconColor) ?? d.reviewIconColor
    }

    public func with(_ mutate: (inout ReadConfig) -> Void) -> ReadConfig {
        var copy = self
        mutate(&copy)
        return copy
    }

    /// 旧版默认页眉只承载系统信息：左时间、中空、右电量图标，且未自定义任何页眉模板。
    public var usesLegacySystemInfoHeader: Bool {
        headerMode != 2
            && tipHeaderLeftTemplate == nil
            && tipHeaderMiddleTemplate == nil
            && tipHeaderRightTemplate == nil
            && tipHeaderLeft == ReadTip.time.rawValue
            && tipHeaderMiddle == ReadTip.none.rawValue
            && tipHeaderRight == ReadTip.battery.rawValue
    }

    /// 关闭旧版默认的“时间 + 电量”页眉，避免与原生状态栏重复；自定义页眉保持不变。
    /// - Returns: 配置是否发生变化。
    @discardableResult
    public mutating func disableLegacySystemInfoHeader() -> Bool {
        guard usesLegacySystemInfoHeader else { return false }
        headerMode = 2
        return true
    }

    /// 旧版默认页脚中间槽位为空；现默认显示书名。仅当中间槽位未自定义且仍为旧版默认「无」时迁移。
    /// - Returns: 配置是否发生变化。
    @discardableResult
    public mutating func migrateLegacyFooterMiddleToBookName() -> Bool {
        guard tipFooterMiddleTemplate == nil, tipFooterMiddle == ReadTip.none.rawValue else { return false }
        tipFooterMiddle = ReadTip.bookName.rawValue
        return true
    }
}

public enum ReaderThemeMode: Int, Codable, Sendable, CaseIterable, Identifiable {
    case light = 0
    case dark = 1
    case eink = 2

    public var id: Int { rawValue }
    public var label: String {
        switch self {
        case .light: "白天"
        case .dark: "夜间"
        case .eink: "墨水屏"
        }
    }
}

/// 页眉/页脚槽位内容，对应 Android `ReadTipConfig`。
public enum ReadTip: Int, Codable, Sendable, CaseIterable, Identifiable {
    case none = 0
    case chapterTitle = 1
    case time = 2
    case battery = 3
    case page = 4
    case totalProgress = 5
    case pageAndTotal = 6
    case bookName = 7
    case timeBattery = 8
    case timeBatteryPercentage = 9
    case batteryPercentage = 10
    case totalProgress1 = 11

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .none: "无"
        case .chapterTitle: "章节名"
        case .time: "时间"
        case .battery: "电量"
        case .page: "页码"
        case .totalProgress: "总进度"
        case .pageAndTotal: "页码/总页数"
        case .bookName: "书名"
        case .timeBattery: "时间+电量"
        case .timeBatteryPercentage: "时间+电量%"
        case .batteryPercentage: "电量%"
        case .totalProgress1: "总进度(简)"
        }
    }
}
