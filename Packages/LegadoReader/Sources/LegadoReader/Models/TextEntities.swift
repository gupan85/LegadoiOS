import Foundation
import CoreGraphics

// MARK: - Columns

/// 文本列：行内字符区间（UTF-16，相对所在 `TextLine.text`）。
public struct TextColumn: Sendable, Hashable {
    public var start: Int
    public var end: Int
    public init(start: Int = 0, end: Int = 0) { self.start = start; self.end = end }
}

/// 图片列：src 原样保留，尺寸由排版阶段按列宽计算。
public struct ImageColumn: Sendable, Hashable {
    public var src: String
    public var width: CGFloat
    public var height: CGFloat
    public init(src: String, width: CGFloat, height: CGFloat) { self.src = src; self.width = width; self.height = height }
}

/// 段评列占位（Phase 9 接入真实数据）；排版阶段预留行尾空间。
public struct ReviewColumn: Sendable, Hashable {
    public var count: Int
    public var start: Int
    public var end: Int
    public init(count: Int, start: Int, end: Int) { self.count = count; self.start = start; self.end = end }
}

/// 按钮列（章节末「下一章」等）；文本占位可点击。
public struct ButtonColumn: Sendable, Hashable {
    public var label: String
    public var start: Int
    public var end: Int
    public init(label: String = "", start: Int = 0, end: Int = 0) { self.label = label; self.start = start; self.end = end }
}

/// 行内列类型，对应 Android `Column` 继承体系。
public enum ReaderColumn: Sendable, Hashable {
    case text(TextColumn)
    case image(ImageColumn)
    case review(ReviewColumn)
    case button(ButtonColumn)
}

/// 行使用的字体角色（渲染阶段据此选字体；排版阶段决定）。
public enum TextFontRole: String, Sendable, Hashable {
    case body, title, titleNumber
}

// MARK: - TextLine

/// 行内字距微调：`location` 为行文本内 UTF-16 下标，`kern` 为叠加在基准字距上的增量（标点挤压为负值）。
public struct TextKernAdjustment: Sendable, Hashable {
    public var location: Int
    public var kern: CGFloat

    public init(location: Int, kern: CGFloat) {
        self.location = location
        self.kern = kern
    }
}

/// 排版后的一行。坐标以内容区左上角为原点，单位为 point。
public struct TextLine: Sendable, Hashable {
    /// 行文本（已 trim 尾部空白；图片行为空串）。
    public var text: String
    public var columns: [ReaderColumn]
    /// 该行首个字符在章节 `plainText` 中的 UTF-16 偏移；标题/图片行为所在插槽偏移。
    public var chapterPosition: Int
    /// 本行字符数（UTF-16）；图片行为 0。
    public var charLength: Int
    /// 本行文本在该页 `TextPage.text` 中的起始偏移。
    public var pagePosition: Int
    /// 段落序号（1 起）；标题行与图片段为 0 或按段落计。
    public var paragraphNum: Int
    /// 行首 x（相对内容区左边）：首行缩进行为 indentWidth，标题按对齐偏移。
    public var startX: CGFloat
    public var lineTop: CGFloat
    public var lineBottom: CGFloat
    /// 行首缩进字符数（首行 > 0）。
    public var indentSize: Int
    /// 该行可用文本宽度（扣除缩进后的列宽）。
    public var indentWidth: CGFloat
    /// 该行自然排版宽度（不含缩进）。
    public var lineWidth: CGFloat
    public var isImage: Bool
    public var isTitle: Bool
    public var isLeftLine: Bool
    public var isParagraphEnd: Bool
    /// 额外字距（em），两端对齐时由渲染阶段计算，不参与分页。
    public var extraLetterSpacing: CGFloat
    /// 字体角色：正文 / 标题 / 章节号。
    public var fontRole: TextFontRole
    /// 标点挤压字距微调（行内相对 UTF-16 下标）；无挤压时为空。
    public var punctuationKerns: [TextKernAdjustment]

    public init(
        text: String,
        columns: [ReaderColumn] = [],
        chapterPosition: Int = 0,
        charLength: Int = 0,
        pagePosition: Int = 0,
        paragraphNum: Int = 0,
        startX: CGFloat = 0,
        lineTop: CGFloat = 0,
        lineBottom: CGFloat = 0,
        indentSize: Int = 0,
        indentWidth: CGFloat = 0,
        lineWidth: CGFloat = 0,
        isImage: Bool = false,
        isTitle: Bool = false,
        isLeftLine: Bool = false,
        isParagraphEnd: Bool = false,
        extraLetterSpacing: CGFloat = 0,
        fontRole: TextFontRole = .body,
        punctuationKerns: [TextKernAdjustment] = []
    ) {
        self.text = text
        self.columns = columns
        self.chapterPosition = chapterPosition
        self.charLength = charLength
        self.pagePosition = pagePosition
        self.paragraphNum = paragraphNum
        self.startX = startX
        self.lineTop = lineTop
        self.lineBottom = lineBottom
        self.indentSize = indentSize
        self.indentWidth = indentWidth
        self.lineWidth = lineWidth
        self.isImage = isImage
        self.isTitle = isTitle
        self.isLeftLine = isLeftLine
        self.isParagraphEnd = isParagraphEnd
        self.extraLetterSpacing = extraLetterSpacing
        self.fontRole = fontRole
        self.punctuationKerns = punctuationKerns
    }
}

// MARK: - TextPage

/// 排版后的一页（单列）。双页模式下两页按顺序成对展示。
public struct TextPage: Sendable, Hashable, Identifiable {
    public var index: Int
    /// 页面正文文本（不含标题行，按行以 `\n` 连接），用于预览与检索。
    public var text: String
    public var title: String
    public var chapterIndex: Int
    /// 已使用的内容高度（point）。
    public var height: CGFloat
    public var leftLineSize: Int
    public var lines: [TextLine]
    public var doublePage: Bool
    public var isChapterEnd: Bool

    public var id: Int { index }

    public init(
        index: Int = 0,
        text: String = "",
        title: String = "",
        chapterIndex: Int = 0,
        height: CGFloat = 0,
        leftLineSize: Int = 0,
        lines: [TextLine] = [],
        doublePage: Bool = false,
        isChapterEnd: Bool = false
    ) {
        self.index = index
        self.text = text
        self.title = title
        self.chapterIndex = chapterIndex
        self.height = height
        self.leftLineSize = leftLineSize
        self.lines = lines
        self.doublePage = doublePage
        self.isChapterEnd = isChapterEnd
    }

    /// 本页首个正文行（无正文行时回退到图片行）的章节偏移。
    public var chapterPosition: Int {
        lines.first(where: { !$0.isTitle && !$0.isImage })?.chapterPosition
            ?? lines.first(where: { !$0.isTitle })?.chapterPosition
            ?? 0
    }

    /// 本页最后一个正文行的章节结束偏移（不含）。
    public var chapterPositionEnd: Int {
        guard let last = lines.last(where: { !$0.isTitle && !$0.isImage }) else { return chapterPosition }
        return last.chapterPosition + last.charLength
    }

    public var bodyLines: [TextLine] { lines.filter { !$0.isTitle } }
}
