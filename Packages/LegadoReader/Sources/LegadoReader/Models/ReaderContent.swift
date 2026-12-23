import Foundation

/// 章节正文中的一个段落：纯文本或图片占位。
/// 由 `ContentProcessor.process` 产出，输入给 `TextChapterLayout` 分页。
public struct ContentParagraph: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case text
        case image(src: String, alt: String?)
    }

    public var kind: Kind
    public var text: String
    /// 该段在 `ProcessedContent.plainText` 中的 UTF-16 起始偏移；图片段占 0 个字符。
    public var utf16Offset: Int

    public init(kind: Kind = .text, text: String, utf16Offset: Int = 0) {
        self.kind = kind
        self.text = text
        self.utf16Offset = utf16Offset
    }

    public var isText: Bool {
        if case .text = kind { return true }
        return false
    }

    public var imageSource: String? {
        if case .image(let src, _) = kind { return src }
        return nil
    }

    public var imageAlt: String? {
        if case .image(_, let alt) = kind { return alt }
        return nil
    }
}

/// `ContentProcessor` 的输出：标题与正文段落，外加用于进度/书签定位的 `plainText`。
public struct ProcessedContent: Sendable, Hashable {
    /// 完整章节标题（含章节号）。
    public var title: String
    /// `ChapterTitleParser.split` 得到的章节号前缀（如「第一章」）；未拆分或未启用时为 nil。
    public var titlePrefix: String?
    /// 拆分后的标题名（不含章节号）；未拆分时为 nil。
    public var titleName: String?
    public var paragraphs: [ContentParagraph]
    /// 文本段落按 `\n` 连接得到的纯文本；图片段不占字符。
    public var plainText: String
    /// 标题在 layout 文本中的 UTF-16 长度（仅标题显示时占用，正文位置偏移不含标题）。
    public var titleLength: Int

    public init(
        title: String,
        titlePrefix: String? = nil,
        titleName: String? = nil,
        paragraphs: [ContentParagraph] = [],
        plainText: String = "",
        titleLength: Int = 0
    ) {
        self.title = title
        self.titlePrefix = titlePrefix
        self.titleName = titleName
        self.paragraphs = paragraphs
        self.plainText = plainText
        self.titleLength = titleLength
    }

    public var bodyTextLength: Int { plainText.utf16.count }
}

/// 章节标题拆分：对齐 Android `ChapterTitleParser`。
/// 例：「第一章 初入江湖」→（"第一章", "初入江湖"）；不匹配返回 nil。
public enum ChapterTitleParser {
    private static let numberPattern = "[零〇一二三四五六七八九十百千万亿两0-9]+"
    private static let pattern =
        "^((?:第\(numberPattern)卷[\\s\\p{Zs}]*)?第\(numberPattern)[章节回]|番外\(numberPattern))[\\s\\p{Zs}]+(.+)$"

    private static let regex: NSRegularExpression? = try? NSRegularExpression(pattern: pattern)

    public static func split(_ title: String) -> (prefix: String, name: String)? {
        guard !title.contains("\n"), !title.contains("\r"), let regex else { return nil }
        let ns = title as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: title, range: full), match.numberOfRanges >= 3 else { return nil }
        let prefix = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        let name = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty, !name.isEmpty else { return nil }
        return (prefix, name)
    }
}
