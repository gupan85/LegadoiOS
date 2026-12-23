import Foundation
import LegadoCore

/// 章节正文预处理：HTML → 段落列表、去重复标题、重新分段、简繁转换。
/// 对齐 Android `ContentProcessor` 的核心职责（净化规则/替换在 Phase 4 接入）。
public enum ContentProcessor {
    public struct Options: Sendable, Hashable {
        /// 重新分段：超长段落按句末标点拆成多段（Android `reSegment`）。
        public var reSegment: Bool
        /// 去掉正文开头与标题重复的段落（对齐 `ContentProcessor.removeSameTitle`）。
        public var removeDuplicateTitle: Bool
        /// 繁转简 / 简转繁（二选一，同时为 true 时 `toSimplified` 优先）。
        public var toSimplified: Bool
        public var toTraditional: Bool
        /// 重新分段的单段软上限（UTF-16 字符数），超过后按句末标点切分。
        public var reSegmentMaxLength: Int
        /// 替换净化规则（已按书籍过滤与否由引擎判断；空数组表示不净化）。
        public var replaceRules: [ReplaceRule]
        /// 书名/作者：用于规则的 `scope` / `excludeScope` 匹配。
        public var bookName: String
        public var bookAuthor: String

        public init(
            reSegment: Bool = false,
            removeDuplicateTitle: Bool = true,
            toSimplified: Bool = false,
            toTraditional: Bool = false,
            reSegmentMaxLength: Int = 240,
            replaceRules: [ReplaceRule] = [],
            bookName: String = "",
            bookAuthor: String = ""
        ) {
            self.reSegment = reSegment
            self.removeDuplicateTitle = removeDuplicateTitle
            self.toSimplified = toSimplified
            self.toTraditional = toTraditional
            self.reSegmentMaxLength = reSegmentMaxLength
            self.replaceRules = replaceRules
            self.bookName = bookName
            self.bookAuthor = bookAuthor
        }
    }

    /// 本次净化中替换规则的执行摘要（供阅读器/替换预览展示与超时自动禁用）。
    public struct ReplaceSummary: Sendable, Hashable {
        public var titleRuleIDs: [Int64]
        public var contentRuleIDs: [Int64]
        public var titleMatches: [Int64: Int]
        public var contentMatches: [Int64: Int]
        public var timedOutRuleIDs: [Int64]

        public init(
            titleRuleIDs: [Int64] = [],
            contentRuleIDs: [Int64] = [],
            titleMatches: [Int64: Int] = [:],
            contentMatches: [Int64: Int] = [:],
            timedOutRuleIDs: [Int64] = []
        ) {
            self.titleRuleIDs = titleRuleIDs
            self.contentRuleIDs = contentRuleIDs
            self.titleMatches = titleMatches
            self.contentMatches = contentMatches
            self.timedOutRuleIDs = timedOutRuleIDs
        }

        public var isEmpty: Bool {
            titleRuleIDs.isEmpty && contentRuleIDs.isEmpty && timedOutRuleIDs.isEmpty
        }
    }

    public struct ProcessResult: Sendable {
        public var content: ProcessedContent
        public var replace: ReplaceSummary

        public init(content: ProcessedContent, replace: ReplaceSummary = ReplaceSummary()) {
            self.content = content
            self.replace = replace
        }
    }

    private static let imageMarkerPrefix = "\u{FFF9}WBIMG|"
    private static let imageMarkerSuffix = "\u{FFFA}"

    // MARK: - Entry

    /// 处理章节内容（仅返回正文结果，兼容既有调用）。
    public static func process(html content: String, title: String, options: Options = Options()) -> ProcessedContent {
        processDetailed(html: content, title: title, options: options).content
    }

    /// 处理章节内容并返回替换净化摘要（哪些规则命中、哪些超时）。
    /// 顺序对齐 Android `ContentProcessor`：解析段落 → 去重复标题 → 重新分段 → 简繁转换 → 替换净化（超时跳过并上报）→ 重加标题。
    public static func processDetailed(html content: String, title: String, options: Options = Options()) -> ProcessResult {
        let split = ChapterTitleParser.split(title)
        var paragraphs = extractParagraphs(from: content)

        if options.removeDuplicateTitle {
            paragraphs = removeDuplicateTitle(paragraphs, title: title, titleName: split?.name)
        }
        if options.reSegment {
            paragraphs = reSegment(paragraphs, maxLength: max(60, options.reSegmentMaxLength))
        }
        if options.toSimplified || options.toTraditional {
            let transform = StringTransform(options.toSimplified ? "Traditional-Simplified" : "Simplified-Traditional")
            paragraphs = paragraphs.map { paragraph in
                guard paragraph.isText, let converted = paragraph.text.applyingTransform(transform, reverse: false) else {
                    return paragraph
                }
                var copy = paragraph
                copy.text = converted
                return copy
            }
        }

        var summary = ReplaceSummary()
        var displayTitle = title
        if !options.replaceRules.isEmpty {
            let rules = ReplaceRuleEngine.ordered(options.replaceRules)
            let titleOutcome = ReplaceRuleEngine.apply(
                rules: rules, target: .title,
                bookName: options.bookName, bookAuthor: options.bookAuthor, to: displayTitle
            )
            displayTitle = titleOutcome.text
            summary.titleRuleIDs = titleOutcome.appliedRuleIDs
            summary.titleMatches = titleOutcome.matches
            summary.timedOutRuleIDs = titleOutcome.timedOutRuleIDs

            var contentMatches: [Int64: Int] = [:]
            for index in paragraphs.indices where paragraphs[index].isText {
                let outcome = ReplaceRuleEngine.apply(
                    rules: rules, target: .content,
                    bookName: options.bookName, bookAuthor: options.bookAuthor, to: paragraphs[index].text
                )
                paragraphs[index].text = outcome.text
                for (ruleID, count) in outcome.matches {
                    contentMatches[ruleID, default: 0] += count
                }
                for ruleID in outcome.timedOutRuleIDs where !summary.timedOutRuleIDs.contains(ruleID) {
                    summary.timedOutRuleIDs.append(ruleID)
                }
            }
            summary.contentMatches = contentMatches
            summary.contentRuleIDs = rules.filter { contentMatches[$0.id] != nil }.map(\.id)
        }

        let displaySplit = displayTitle == title ? split : ChapterTitleParser.split(displayTitle)

        // 组装 plainText 与 UTF-16 偏移（图片段不占字符）。
        var plainText = ""
        var placed: [ContentParagraph] = []
        placed.reserveCapacity(paragraphs.count)
        for var paragraph in paragraphs {
            if paragraph.isText {
                if !plainText.isEmpty { plainText += "\n" }
                paragraph.utf16Offset = plainText.utf16.count
                plainText += paragraph.text
                placed.append(paragraph)
            } else {
                paragraph.utf16Offset = plainText.utf16.count
                placed.append(paragraph)
            }
        }

        let processed = ProcessedContent(
            title: displayTitle,
            titlePrefix: displaySplit?.prefix,
            titleName: displaySplit?.name,
            paragraphs: placed,
            plainText: plainText,
            titleLength: displayTitle.utf16.count
        )
        return ProcessResult(content: processed, replace: summary)
    }


    // MARK: - HTML → paragraphs

    /// 把 HTML/纯文本拆成段落（文本段或图片段），过滤空白段。
    public static func extractParagraphs(from content: String) -> [ContentParagraph] {
        var text = content
        // 去掉 script / style / 注释，避免脚本内容混入正文。
        text = replacing(text, pattern: "(?is)<script[^>]*>.*?</script>", with: "")
        text = replacing(text, pattern: "(?is)<style[^>]*>.*?</style>", with: "")
        text = replacing(text, pattern: "(?s)<!--.*?-->", with: "")
        // 图片标签 → 独占一行的占位标记。
        text = replacingImages(in: text)
        // 块级标签边界换成换行。
        text = replacing(text, pattern: "(?i)<br\\s*/?>", with: "\n")
        text = replacing(text, pattern: "(?i)</?(p|div|li|ul|ol|tr|table|section|article|blockquote|h[1-6])(\\s[^>]*)?>", with: "\n")
        // 其余标签直接移除。
        text = replacing(text, pattern: "(?s)<[^>]+>", with: "")
        // 实体还原。
        text = decodeHTMLEntities(text)

        var paragraphs: [ContentParagraph] = []
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\u{2028}" || $0 == "\u{2029}" }) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{000B}\u{000C}\u{00A0}\u{3000}\u{2002}\u{2003}\u{2007}\u{200B}\u{FEFF}"))
            guard !line.isEmpty else { continue }
            if let image = parseImageMarker(String(line)) {
                paragraphs.append(image)
                continue
            }
            paragraphs.append(ContentParagraph(kind: .text, text: String(line)))
        }
        return paragraphs
    }

    // MARK: - Duplicate title

    static func removeDuplicateTitle(_ paragraphs: [ContentParagraph], title: String, titleName: String?) -> [ContentParagraph] {
        let candidates = [title, titleName].compactMap { $0 }.map(normalizeForCompare).filter { !$0.isEmpty }
        guard !candidates.isEmpty else { return paragraphs }
        var result = paragraphs
        var removed = 0
        while removed < 3, let first = result.first, first.isText {
            let normalized = normalizeForCompare(first.text)
            if candidates.contains(normalized) {
                result.removeFirst()
                removed += 1
            } else {
                break
            }
        }
        return result
    }

    /// 归一化：去全部空白/常用标点/括号，用于标题比对。
    static func normalizeForCompare(_ text: String) -> String {
        let drop = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "　\u{00A0}，。、；：！？!?,.;:·—…“”‘’\"'《》<>【】[]（）()《》「」『』"))
        return String(text.unicodeScalars.filter { !drop.contains($0) })
    }

    // MARK: - Re-segment

    static func reSegment(_ paragraphs: [ContentParagraph], maxLength: Int) -> [ContentParagraph] {
        var result: [ContentParagraph] = []
        result.reserveCapacity(paragraphs.count)
        let terminators: Set<Character> = ["。", "！", "？", "…", "；", "!", "?", ".", ";", "”", "’", "」", "』"]
        for paragraph in paragraphs {
            guard paragraph.isText, paragraph.text.count > maxLength else {
                result.append(paragraph)
                continue
            }
            var current = ""
            var pieces: [String] = []
            for character in paragraph.text {
                current.append(character)
                if terminators.contains(character), current.count >= maxLength {
                    // 吞掉紧随的闭引号/省略号，避免切在标点中间。
                    pieces.append(current)
                    current = ""
                } else if current.count >= maxLength + 80, character == " " {
                    pieces.append(current)
                    current = ""
                }
            }
            if !current.isEmpty { pieces.append(current) }
            if pieces.count <= 1, let single = pieces.first, single.count > maxLength {
                // 没有任何句末标点：按软上限硬切。
                var start = single.startIndex
                while start < single.endIndex {
                    let end = single.index(start, offsetBy: maxLength, limitedBy: single.endIndex) ?? single.endIndex
                    pieces.append(String(single[start..<end]))
                    start = end
                }
            }
            for piece in pieces {
                let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                result.append(ContentParagraph(kind: .text, text: trimmed))
            }
        }
        return result
    }

    // MARK: - Helpers

    private static func replacing(_ text: String, pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }

    private static func replacingImages(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<img\\b[^>]*>") else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var output = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let tag = ns.substring(with: match.range)
            let src = attributeValue(in: tag, name: "src") ?? ""
            let alt = attributeValue(in: tag, name: "alt") ?? ""
            output += "\n\(imageMarkerPrefix)\(src)|\(alt)\(imageMarkerSuffix)\n"
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            output += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return output
    }

    private static func attributeValue(in tag: String, name: String) -> String? {
        let pattern = "(?i)\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: tag, options: [], range: NSRange(location: 0, length: (tag as NSString).length)) else {
            return nil
        }
        let ns = tag as NSString
        for index in 2...4 where match.range(at: index).location != NSNotFound {
            let value = ns.substring(with: match.range(at: index)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return decodeHTMLEntities(value) }
        }
        return nil
    }

    private static func parseImageMarker(_ line: String) -> ContentParagraph? {
        guard line.hasPrefix(imageMarkerPrefix), line.hasSuffix(imageMarkerSuffix) else { return nil }
        let inner = String(line.dropFirst(imageMarkerPrefix.count).dropLast(imageMarkerSuffix.count))
        let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let src = parts.first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !src.isEmpty else { return nil }
        let alt = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return ContentParagraph(kind: .image(src: src, alt: alt.isEmpty ? nil : alt), text: "")
    }

    /// 还原常见 HTML 实体（命名 + 十进制 + 十六进制）。
    static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named: [String: String] = [
            "&nbsp;": "\u{00A0}", "&ensp;": "\u{2002}", "&emsp;": "\u{2003}", "&thinsp;": "\u{2009}",
            "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&#39;": "'",
            "&ldquo;": "“", "&rdquo;": "”", "&lsquo;": "‘", "&rsquo;": "’",
            "&hellip;": "…", "&mdash;": "—", "&ndash;": "–", "&middot;": "·", "&times;": "×",
            "&copy;": "©", "&reg;": "®", "&trade;": "™", "&yen;": "¥", "&laquo;": "«", "&raquo;": "»"
        ]
        var output = text
        for (entity, replacement) in named {
            output = output.replacingOccurrences(of: entity, with: replacement)
        }
        guard let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9A-Fa-f]{1,6});") else { return output }
        let ns = output as NSString
        let matches = regex.matches(in: output, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return output }
        var result = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let hexFlag = ns.substring(with: match.range(at: 1))
            let digits = ns.substring(with: match.range(at: 2))
            let value = UInt32(digits, radix: hexFlag.isEmpty ? 10 : 16) ?? 0xFFFD
            if let scalar = UnicodeScalar(value), !(0xD800...0xDFFF).contains(value) {
                result += String(Character(scalar))
            } else {
                result += ns.substring(with: match.range)
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return result
    }
}
