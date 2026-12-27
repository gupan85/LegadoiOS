import Foundation
import CoreGraphics
import CoreText

public struct ReaderFontMetrics: Sendable {
    public var ascent: CGFloat
    public var descent: CGFloat
    public var leading: CGFloat
    public var lineHeight: CGFloat { ascent + descent + leading }

    public init(ascent: CGFloat, descent: CGFloat, leading: CGFloat) {
        self.ascent = ascent
        self.descent = descent
        self.leading = leading
    }
}

/// 字体构造：标题/正文渲染与排版共用，保证度量一致。
///
/// 仅使用 `ReaderFontCatalog` 中的系统字体（苹方 / 宋体 / 楷体 / 圆体）；
/// 字体尚未下载或名称未知时回退系统字体（中文由苹方承载），
/// 避免 `CTFontCreateWithName` 对缺失字体回落到 Helvetica 污染排版度量。
public enum ReaderFontFactory {
    public static func font(name: String, size: CGFloat, bold: Bool) -> CTFont {
        let pointSize = max(1, size)
        let uiType: CTFontUIFontType = bold ? .emphasizedSystem : .system
        let fallback = CTFontCreateUIFontForLanguage(uiType, pointSize, "zh-Hans" as CFString)
            ?? CTFontCreateWithName("PingFangSC-Regular" as CFString, pointSize, nil)
        // 空串 = 苹方（系统字体）：保持历史度量与 SF/PingFang 混排效果。
        guard !name.isEmpty else { return fallback }
        if let postScript = ReaderFontCatalog.postScriptName(for: name, bold: bold),
           ReaderFontCatalog.isFontActive(postScript) {
            return CTFontCreateWithName(postScript as CFString, pointSize, nil)
        }
        return fallback
    }

    public static func metrics(of font: CTFont) -> ReaderFontMetrics {
        ReaderFontMetrics(
            ascent: CTFontGetAscent(font),
            descent: CTFontGetDescent(font),
            leading: CTFontGetLeading(font)
        )
    }
}
