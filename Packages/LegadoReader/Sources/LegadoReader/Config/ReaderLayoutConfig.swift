import Foundation
import CoreGraphics
import LegadoCore

// MARK: - Insets

public struct ReaderInsets: Sendable, Hashable {
    public var top: CGFloat
    public var bottom: CGFloat
    public var left: CGFloat
    public var right: CGFloat

    public init(top: CGFloat = 0, bottom: CGFloat = 0, left: CGFloat = 0, right: CGFloat = 0) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }

    public static let zero = ReaderInsets()
}

// MARK: - HeaderGuard

/// 页眉带的额外避让约束：只影响页眉区域，不收缩正文列宽。
/// 用于摄像头位于屏幕右上角的外屏设备：增大页眉带高度、右侧避让摄像头安全区，并可把文字垂直中心对齐到指定位置。
public struct ReaderHeaderGuard: Sendable, Hashable {
    public var minHeight: CGFloat
    public var leading: CGFloat
    public var trailing: CGFloat
    /// 页眉文字垂直中心（相对页面顶部）；`nil` 时在页眉带内按内边距居中。
    public var textCenterY: CGFloat?

    public init(minHeight: CGFloat = 0, leading: CGFloat = 0, trailing: CGFloat = 0, textCenterY: CGFloat? = nil) {
        self.minHeight = max(0, minHeight)
        self.leading = max(0, leading)
        self.trailing = max(0, trailing)
        self.textCenterY = textCenterY
    }
}

// MARK: - RGBA

/// 浮点 RGBA 颜色值（跨平台，渲染层再转 UIColor/CGColor）。
public struct ReaderRGBA: Sendable, Hashable {
    public var r: CGFloat
    public var g: CGFloat
    public var b: CGFloat
    public var a: CGFloat

    public init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init(_ hex: String, fallback: ReaderRGBA = ReaderRGBA(r: 0, g: 0, b: 0)) {
        guard let parsed = ReaderRGBA.parse(hex) else {
            self = fallback
            return
        }
        self = parsed
    }

    /// 解析 `#RGB` / `#ARGB` / `#RRGGBB` / `#AARRGGBB`（Android 导出格式为 AARRGGBB）。
    public static func parse(_ hex: String) -> ReaderRGBA? {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.lowercased().hasPrefix("0x") { s.removeFirst(2) }
        guard s.allSatisfy({ $0.isHexDigit }) else { return nil }
        func component(_ part: String) -> CGFloat {
            let value = UInt8(part, radix: 16) ?? 0
            return CGFloat(value) / 255
        }
        func nibbles(_ part: String) -> String {
            part.map { "\($0)\($0)" }.joined()
        }
        switch s.count {
        case 3, 4:
            let expanded = nibbles(s)
            return parse("#" + expanded)
        case 6:
            return ReaderRGBA(
                r: component(String(s.prefix(2))),
                g: component(String(s.dropFirst(2).prefix(2))),
                b: component(String(s.dropFirst(4).prefix(2))),
                a: 1
            )
        case 8:
            return ReaderRGBA(
                r: component(String(s.dropFirst(2).prefix(2))),
                g: component(String(s.dropFirst(4).prefix(2))),
                b: component(String(s.dropFirst(6).prefix(2))),
                a: component(String(s.prefix(2)))
            )
        default:
            return nil
        }
    }

    public func withAlpha(_ alpha: CGFloat) -> ReaderRGBA {
        ReaderRGBA(r: r, g: g, b: b, a: a * alpha)
    }
}

// MARK: - Scheme / Palette

public enum ReaderColorScheme: String, Sendable, Hashable, CaseIterable {
    case light, dark, eink
}

/// 阅读器配色：由 `ReadConfig` 按当前方案解析，供排版结果与渲染共用。
public struct ReaderPalette: Sendable, Hashable {
    public var background: ReaderRGBA
    public var text: ReaderRGBA
    public var title: ReaderRGBA
    public var tip: ReaderRGBA
    public var divider: ReaderRGBA
    public var accent: ReaderRGBA
    public var isDark: Bool
    public var isEInk: Bool

    public static func resolve(config: ReadConfig, scheme: ReaderColorScheme) -> ReaderPalette {
        let bgHex: String
        let textHex: String
        let accentHex: String
        let defaultBG: String
        switch scheme {
        case .light:
            bgHex = config.bgStr
            textHex = config.textColor
            accentHex = config.textAccentColor
            defaultBG = "#EEEEEE"
        case .dark:
            bgHex = config.bgStrNight
            textHex = config.textColorNight
            accentHex = config.textAccentColorNight
            defaultBG = "#000000"
        case .eink:
            bgHex = config.bgStrEInk
            textHex = config.textColorEInk
            accentHex = config.textAccentColorEInk
            defaultBG = "#FFFFFF"
        }
        // bgType != 0 表示背景图（Phase 3 只支持纯色底，非颜色值时回退默认背景色）。
        let bgRaw = bgHex
        var background = ReaderRGBA(bgRaw, fallback: ReaderRGBA(defaultBG))
        if config.bgType != 0 && ReaderRGBA.parse(bgRaw) == nil {
            background = ReaderRGBA(defaultBG)
        }
        let alphaPercent = config.bgAlpha > 0 ? CGFloat(config.bgAlpha) / 100 : 1
        background.a = min(1, max(0, background.a * alphaPercent))
        let text = ReaderRGBA(textHex, fallback: scheme == .dark ? ReaderRGBA("#ADADAD") : ReaderRGBA("#3E3D3B"))
        let titleSource = config.titleColor.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = titleSource.isEmpty ? text : ReaderRGBA(titleSource, fallback: text)
        let tipFallback = scheme == .dark ? ReaderRGBA("#8A8A8A") : ReaderRGBA("#5C5C5C")
        let tip = ReaderRGBA(scheme == .dark ? config.tipColorNight : config.tipColor, fallback: tipFallback)
        let dividerFallback = scheme == .dark ? ReaderRGBA("#3A3A3A") : ReaderRGBA("#BDBDBD")
        let divider = ReaderRGBA(scheme == .dark ? config.tipDividerColorNight : config.tipDividerColor, fallback: dividerFallback)
        let accent = ReaderRGBA(accentHex, fallback: scheme == .eink ? ReaderRGBA("#000000") : ReaderRGBA("#E53935"))
        return ReaderPalette(
            background: background,
            text: text,
            title: title,
            tip: tip,
            divider: divider,
            accent: accent,
            isDark: scheme == .dark,
            isEInk: scheme == .eink
        )
    }
}

// MARK: - TextStyle

/// 排版参数（与颜色无关，可独立作为分页缓存键）。
public struct ReaderTextStyle: Sendable, Hashable {
    public var textSize: CGFloat
    public var titleSize: CGFloat
    /// 0 居左 / 1 居中 / 2 隐藏 / 3 居右（对齐 Android `titleMode`）。
    public var titleMode: Int
    /// 0 正常 / 非 0 加粗；-1 跟随默认（加粗）。
    public var titleBold: Int
    public var textBold: Int
    public var textFont: String
    public var titleFont: String
    /// 字间距（em）。
    public var letterSpacing: CGFloat
    /// 行距系数 = lineSpacingExtra / 10（Android 默认 12 → 1.2 倍行高）。
    public var lineSpacingFactor: CGFloat
    /// 段距系数 = paragraphSpacing / 10（相对行高）。
    public var paragraphSpacingFactor: CGFloat
    public var indentText: String
    public var indentCharCount: Int
    public var indentWidth: CGFloat
    public var textFullJustify: Bool
    public var textBottomJustify: Bool
    public var splitChapterTitle: Bool
    public var titleTopSpacing: CGFloat
    public var titleBottomSpacing: CGFloat
    public var underlineMode: Int
    public var underlineWidth: CGFloat
    public var underlineDistance: CGFloat
    /// 标点挤压模式（`ReadConfig.punctuationCompress`）。
    public var punctuationCompress: PunctuationCompressMode
    /// 段首标点悬挂。
    public var hangingPunctuation: Bool

    public static func resolve(config: ReadConfig) -> ReaderTextStyle {
        let size = CGFloat(max(8, config.textSize))
        let letterSpacing = CGFloat(config.letterSpacing)
        let indentText = config.paragraphIndent
        var indentWidth: CGFloat = 0
        for character in indentText {
            if character == " " {
                indentWidth += size * 0.5
            } else if character == "\t" {
                indentWidth += size
            } else {
                indentWidth += size
            }
            indentWidth += size * letterSpacing
        }
        let titleSize = size + CGFloat(max(0, config.titleSize))
        return ReaderTextStyle(
            textSize: size,
            titleSize: titleSize,
            titleMode: config.titleMode,
            titleBold: config.titleBold,
            textBold: config.textBold,
            textFont: config.textFont,
            titleFont: config.titleFont,
            letterSpacing: letterSpacing,
            lineSpacingFactor: max(0.8, CGFloat(config.lineSpacingExtra) / 10),
            paragraphSpacingFactor: max(0, CGFloat(config.paragraphSpacing) / 10),
            indentText: indentText,
            indentCharCount: indentText.count,
            indentWidth: indentWidth,
            textFullJustify: config.textFullJustify,
            textBottomJustify: config.textBottomJustify,
            splitChapterTitle: config.splitChapterTitle,
            titleTopSpacing: CGFloat(max(0, config.titleTopSpacing)),
            titleBottomSpacing: CGFloat(max(0, config.titleBottomSpacing)),
            underlineMode: config.underlineMode,
            underlineWidth: CGFloat(config.underlineWidth),
            underlineDistance: CGFloat(config.underlineDistance),
            punctuationCompress: PunctuationCompressMode(key: config.punctuationCompress),
            hangingPunctuation: config.hangingPunctuation
        )
    }
}

// MARK: - PageGeometry

/// 页面几何：页面尺寸、安全区、内边距、页眉页脚高度与内容区。
public struct ReaderPageGeometry: Sendable, Hashable {
    public var pageSize: CGSize
    public var insets: ReaderInsets
    public var headerGuard: ReaderHeaderGuard?
    public var paddingTop: CGFloat
    public var paddingBottom: CGFloat
    public var paddingLeft: CGFloat
    public var paddingRight: CGFloat
    public var headerHeight: CGFloat
    public var footerHeight: CGFloat
    public var headerPaddingTop: CGFloat
    public var headerPaddingBottom: CGFloat
    public var headerPaddingLeft: CGFloat
    public var headerPaddingRight: CGFloat
    public var footerPaddingTop: CGFloat
    public var footerPaddingBottom: CGFloat
    public var footerPaddingLeft: CGFloat
    public var footerPaddingRight: CGFloat
    public var showHeaderLine: Bool
    public var showFooterLine: Bool
    public var doublePage: Bool
    public var gutter: CGFloat
    public var tipFontSize: CGFloat

    public var headerVisible: Bool { headerHeight > 0 }
    public var footerVisible: Bool { footerHeight > 0 }

    /// 左右页边距扣除后的总宽（双页时为两列 + 中缝）。
    public var totalContentWidth: CGFloat {
        max(40, pageSize.width - insets.left - insets.right - paddingLeft - paddingRight)
    }

    /// 单列可用宽度（双页时扣除中缝后平分）。
    public var columnWidth: CGFloat {
        if doublePage {
            return max(40, (totalContentWidth - gutter) / 2)
        }
        return totalContentWidth
    }

    /// 内容区高度（扣除页眉页脚与上下页边距）。
    public var contentHeight: CGFloat {
        max(40, pageSize.height - insets.top - insets.bottom - paddingTop - paddingBottom - headerHeight - footerHeight)
    }

    public var contentOriginY: CGFloat { insets.top + paddingTop + headerHeight }

    /// 第 `column` 列的内容区（相对页面左上角）。
    public func contentRect(column: Int = 0) -> CGRect {
        let x = insets.left + paddingLeft + CGFloat(column) * (columnWidth + gutter)
        return CGRect(x: x, y: contentOriginY, width: columnWidth, height: contentHeight)
    }

    /// 整页共用一条页眉（双页跨页也只画一份），左右按 headerGuard 避让摄像头/侧边安全区。
    public func headerRect() -> CGRect {
        let leading = headerGuard?.leading ?? 0
        let trailing = headerGuard?.trailing ?? 0
        let x = insets.left + paddingLeft + leading
        return CGRect(x: x, y: insets.top, width: max(0, totalContentWidth - leading - trailing), height: headerHeight)
    }

    /// 页眉文字绘制区域：默认在页眉带内按内边距居中；guard 指定 `textCenterY` 时文字中心对齐该绝对 y。
    public func headerTextRect() -> CGRect {
        let rect = headerRect()
        let width = max(0, rect.width - headerPaddingLeft - headerPaddingRight)
        let height = max(0, rect.height - headerPaddingTop - headerPaddingBottom)
        var inner = CGRect(x: rect.minX + headerPaddingLeft, y: rect.minY + headerPaddingTop, width: width, height: height)
        if let centerY = headerGuard?.textCenterY {
            inner.origin.y = rect.minY + centerY - height / 2
        }
        return inner
    }

    /// 整页共用一条页脚（双页跨页也只画一份），横跨整个正文宽度。
    public func footerRect() -> CGRect {
        let x = insets.left + paddingLeft
        let y = pageSize.height - insets.bottom - paddingBottom - footerHeight
        return CGRect(x: x, y: y, width: totalContentWidth, height: footerHeight)
    }
}

// MARK: - LayoutPlan

/// 一次分页/渲染的完整参数快照。
public struct ReaderLayoutPlan: Sendable, Hashable {
    public var geometry: ReaderPageGeometry
    public var style: ReaderTextStyle
    public var palette: ReaderPalette
    public var scheme: ReaderColorScheme
    /// 排版缓存键（几何 + 排版参数）。
    public var layoutKey: String
    /// 渲染缓存键（排版 + 配色）。
    public var renderKey: String

    public static func resolve(
        config: ReadConfig,
        pageSize: CGSize,
        insets: ReaderInsets = .zero,
        headerGuard: ReaderHeaderGuard? = nil,
        doublePage: Bool = false,
        scheme: ReaderColorScheme = .light,
        alignsHeaderFooterToBody: Bool = false,
        symmetricHeaderFooter: Bool = false,
        requiresSystemHeader: Bool = false
    ) -> ReaderLayoutPlan {
        let style = ReaderTextStyle.resolve(config: config)
        let tipSize = CGFloat(max(8, config.tipTextSize))
        let tipLineHeight = ceil(tipSize * 1.45)
        let headerVisible = config.headerMode != 2
        let footerVisible = config.footerMode == 0
        let baseHeaderHeight: CGFloat = headerVisible
            ? CGFloat(config.headerPaddingTop + config.headerPaddingBottom) + tipLineHeight + (config.showHeaderLine ? 1 : 0)
            : 0
        let footerBandHeight: CGFloat = footerVisible
            ? CGFloat(config.footerPaddingTop + config.footerPaddingBottom) + tipLineHeight + (config.showFooterLine ? 1 : 0)
            : 0
        // 隐藏系统状态栏（Duo 内屏/外屏）且用户未开启页眉时，仍需预留自绘系统页眉带承载时间/网络/电量。
        let systemHeaderHeight: CGFloat = requiresSystemHeader && !headerVisible
            ? CGFloat(config.headerPaddingTop + config.headerPaddingBottom) + tipLineHeight + (config.showHeaderLine ? 1 : 0)
            : 0
        // 外屏等场景即使关闭了用户页眉，也由 guard 撑出页眉带用于绘制自绘页眉（时间/电量）。
        let guardedHeaderHeight = max(baseHeaderHeight, headerGuard?.minHeight ?? 0, systemHeaderHeight)
        // Duo 内屏无需摄像头避让：页眉带与页脚带等高，使上下正文边距保持一致（页脚关闭时也保留对称留白）。
        let headerHeight: CGFloat
        let footerHeight: CGFloat
        if symmetricHeaderFooter {
            let symmetricHeight = max(guardedHeaderHeight, footerBandHeight)
            headerHeight = symmetricHeight
            footerHeight = symmetricHeight
        } else {
            headerHeight = guardedHeaderHeight
            footerHeight = footerBandHeight
        }
        // 外屏沉浸阅读时页眉页脚不再叠加隐藏的水平内边距，直接与正文共享全局「左右边距」（paddingLeft/Right）。
        let headerPadLeft: CGFloat = alignsHeaderFooterToBody ? 0 : CGFloat(config.headerPaddingLeft)
        let headerPadRight: CGFloat = alignsHeaderFooterToBody ? 0 : CGFloat(config.headerPaddingRight)
        let footerPadLeft: CGFloat = alignsHeaderFooterToBody ? 0 : CGFloat(config.footerPaddingLeft)
        let footerPadRight: CGFloat = alignsHeaderFooterToBody ? 0 : CGFloat(config.footerPaddingRight)
        let geometry = ReaderPageGeometry(
            pageSize: pageSize,
            insets: insets,
            headerGuard: headerGuard,
            paddingTop: CGFloat(max(0, config.paddingTop)),
            paddingBottom: CGFloat(max(0, config.paddingBottom)),
            paddingLeft: CGFloat(max(0, config.paddingLeft)),
            paddingRight: CGFloat(max(0, config.paddingRight)),
            headerHeight: headerHeight,
            footerHeight: footerHeight,
            headerPaddingTop: CGFloat(config.headerPaddingTop),
            headerPaddingBottom: CGFloat(config.headerPaddingBottom),
            headerPaddingLeft: headerPadLeft,
            headerPaddingRight: headerPadRight,
            footerPaddingTop: CGFloat(config.footerPaddingTop),
            footerPaddingBottom: CGFloat(config.footerPaddingBottom),
            footerPaddingLeft: footerPadLeft,
            footerPaddingRight: footerPadRight,
            showHeaderLine: config.showHeaderLine && headerHeight > 0,
            // 对称留白可能撑出页脚带高度；页脚关闭时不绘制分割线。
            showFooterLine: config.showFooterLine && footerVisible,
            doublePage: doublePage,
            gutter: 24,
            tipFontSize: tipSize
        )
        let palette = ReaderPalette.resolve(config: config, scheme: scheme)
        let layoutKey = Self.fingerprint(style: style, geometry: geometry)
        let renderKey = layoutKey + "|" + scheme.rawValue + "|" + paletteKey(palette)
        return ReaderLayoutPlan(
            geometry: geometry,
            style: style,
            palette: palette,
            scheme: scheme,
            layoutKey: layoutKey,
            renderKey: renderKey
        )
    }

    private static func paletteKey(_ palette: ReaderPalette) -> String {
        func c(_ v: ReaderRGBA) -> String {
            "\(Int(v.r * 255)),\(Int(v.g * 255)),\(Int(v.b * 255)),\(Int(v.a * 255))"
        }
        return [c(palette.background), c(palette.text), c(palette.title), c(palette.tip), c(palette.divider), c(palette.accent)].joined(separator: ";")
    }

    private static func fingerprint(style: ReaderTextStyle, geometry g: ReaderPageGeometry) -> String {
        var parts: [String] = []
        parts.append("ts:\(style.textSize)")
        parts.append("tts:\(style.titleSize)")
        parts.append("tm:\(style.titleMode)")
        parts.append("tb:\(style.titleBold)")
        parts.append("b:\(style.textBold)")
        parts.append("f:\(style.textFont)")
        parts.append("tf:\(style.titleFont)")
        parts.append("ls:\(style.letterSpacing)")
        parts.append("lf:\(style.lineSpacingFactor)")
        parts.append("pf:\(style.paragraphSpacingFactor)")
        parts.append("ind:\(style.indentText.utf16.count):\(style.indentWidth)")
        parts.append("fj:\(style.textFullJustify)")
        parts.append("bj:\(style.textBottomJustify)")
        parts.append("spl:\(style.splitChapterTitle)")
        parts.append("tsp:\(style.titleTopSpacing):\(style.titleBottomSpacing)")
        parts.append("ul:\(style.underlineMode):\(style.underlineWidth):\(style.underlineDistance)")
        parts.append("pc:\(style.punctuationCompress.rawValue)")
        parts.append("hp:\(style.hangingPunctuation)")
        parts.append("ps:\(Int(g.pageSize.width.rounded()))x\(Int(g.pageSize.height.rounded()))")
        parts.append("in:\(g.insets.top),\(g.insets.bottom),\(g.insets.left),\(g.insets.right)")
        parts.append("pd:\(g.paddingTop),\(g.paddingBottom),\(g.paddingLeft),\(g.paddingRight)")
        parts.append("hf:\(g.headerHeight),\(g.footerHeight)")
        parts.append("hpad:\(g.headerPaddingLeft),\(g.headerPaddingRight),\(g.footerPaddingLeft),\(g.footerPaddingRight)")
        if let guardValue = g.headerGuard {
            parts.append("hg:\(guardValue.minHeight),\(guardValue.leading),\(guardValue.trailing),\(guardValue.textCenterY ?? -1)")
        }
        parts.append("dp:\(g.doublePage),\(g.gutter)")
        return ReaderFingerprint.fnv1a(parts.joined(separator: "|"))
    }
}

/// 稳定的 FNV-1a 64 位指纹（跨进程一致，用于缓存键）。
public enum ReaderFingerprint {
    public static func fnv1a(_ string: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        return String(hash, radix: 16)
    }
}
