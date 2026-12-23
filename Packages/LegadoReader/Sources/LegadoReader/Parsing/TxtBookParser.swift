import Foundation
import CoreFoundation
import LegadoCore

/// 文本编码识别：BOM → UTF-8 → GB18030 → UTF-16 → 有损 UTF-8。
public enum TextEncodingDetector {
    public struct Result: Sendable {
        public var text: String
        public var encodingName: String
    }

    public static func decode(_ data: Data) -> Result {
        if data.isEmpty { return Result(text: "", encodingName: "UTF-8") }
        let bytes = [UInt8](data.prefix(4))
        // BOM
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            if let text = String(data: data.dropFirst(3), encoding: .utf8) {
                return Result(text: text, encodingName: "UTF-8")
            }
        }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            if let text = String(data: data, encoding: .utf16LittleEndian) {
                return Result(text: text, encodingName: "UTF-16LE")
            }
        }
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            if let text = String(data: data, encoding: .utf16BigEndian) {
                return Result(text: text, encodingName: "UTF-16BE")
            }
        }
        if let text = String(data: data, encoding: .utf8) {
            return Result(text: text, encodingName: "UTF-8")
        }
        if let gb = String(data: data, encoding: gb18030) {
            return Result(text: gb, encodingName: "GB18030")
        }
        if let text = String(data: data, encoding: .utf16LittleEndian) {
            return Result(text: text, encodingName: "UTF-16LE")
        }
        if let text = String(data: data, encoding: .utf16BigEndian) {
            return Result(text: text, encodingName: "UTF-16BE")
        }
        return Result(text: String(decoding: data, as: UTF8.self), encodingName: "UTF-8(lossy)")
    }

    static var gb18030: String.Encoding {
        let cf = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String.Encoding(rawValue: cf)
    }
}

/// TXT 小说解析：编码识别、作者提取、按目录规则（`TxtTocRule`）或默认规则分章。
/// 同时实现 `LocalBookParsing` 协议（持有可关闭的来源句柄）。
public final class TxtBookParser: LocalBookParsing {
    public static let kind = "txt"
    public static let fileExtensions = ["txt", "text"]

    private let source: LocalBookSource
    private let parseOptions: LocalBookParseOptions
    private var closed = false

    public var isClosed: Bool { closed }

    public required init(source: LocalBookSource, options: LocalBookParseOptions = LocalBookParseOptions()) throws {
        self.source = source
        self.parseOptions = options
    }

    public func parse() throws -> ParsedBook {
        guard !closed, !source.isClosed else { throw LocalBookParseError.closed }
        let data = try source.readAll()
        let rules = parseOptions.txtRules
        let options = Options(fallbackChunkLength: parseOptions.fallbackChunkLength)
        return try Self.parse(data: data, fileName: source.fileName, rules: rules, options: options)
    }

    public func close() {
        guard !closed else { return }
        closed = true
        source.close()
    }

    deinit {
        close()
    }

    public struct Options: Sendable {
        /// 无目录规则命中时的章节切分长度（按行边界，UTF-16 字符数）。
        public var fallbackChunkLength: Int
        public init(fallbackChunkLength: Int = 4000) {
            self.fallbackChunkLength = fallbackChunkLength
        }
    }

    private static let defaultRulePatterns: [String] = [
        "^[ \\u3000\\t]{0,4}(?:第\\s{0,4}[0-9零〇一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+\\s{0,4}[章节回卷节集部篇]|序章|楔子|尾声|后记|番外)[^\\n]{0,30}$",
        "^[ \\u3000\\t]{0,4}Chapter\\s+\\d+[^\\n]{0,40}$",
        "^[ \\u3000\\t]{0,4}CHAPTER\\s+[0-9IVXLC]+[^\\n]{0,40}$"
    ]

    public static func parse(data: Data, fileName: String, rules: [TxtTocRule] = [], options: Options = Options()) throws -> ParsedBook {
        guard !data.isEmpty else { throw LocalBookParseError.emptyFile }
        let decoded = TextEncodingDetector.decode(data)
        let text = normalizeNewlines(decoded.text)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocalBookParseError.noContent("TXT 内容为空")
        }
        let defaultTitle = stripExtension(fileName)
        let author = extractAuthor(from: text)
        let title = extractInlineTitle(from: text) ?? defaultTitle
        let chapters = splitChapters(text: text, rules: rules, fallbackChunkLength: max(500, options.fallbackChunkLength))
        guard !chapters.isEmpty else { throw LocalBookParseError.noContent("TXT 未解析出章节") }
        let parsedChapters = chapters.map { ParsedChapter(title: $0.title, content: $0.content, isHTML: false) }
        return ParsedBook(
            title: title,
            author: author,
            chapters: parsedChapters,
            coverData: nil,
            resources: [:],
            kind: "txt",
            toc: parsedChapters.enumerated().map { ParsedTOCNode(title: $1.title, chapterIndex: $0) }
        )
    }

    // MARK: - Chapter splitting

    public static func splitChapters(text: String, rules: [TxtTocRule], fallbackChunkLength: Int) -> [(title: String, content: String)] {
        let lines = text.components(separatedBy: "\n")
        let compiled = compileRules(rules)

        var headingIndices: [Int] = []
        var headingTitles: [Int: String] = [:]
        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{3000}\u{00A0}\u{FEFF}"))
            guard trimmed.count >= 2, trimmed.count <= 50 else { continue }
            if matchesAnyRule(trimmed, rules: compiled) {
                headingIndices.append(index)
                headingTitles[index] = trimmed
            }
        }

        var chapters: [(title: String, content: String)] = []
        if !headingIndices.isEmpty {
            // 第一个标题前的正文（剔除书名/作者/简介等元信息行，避免误当「前言」）
            let preface = filterMetadataLines(Array(lines[0..<headingIndices[0]]))
            if preface.count >= 20 {
                chapters.append(("前言", preface))
            }
            for (position, lineIndex) in headingIndices.enumerated() {
                let end = position + 1 < headingIndices.count ? headingIndices[position + 1] : lines.count
                let body = lines[(lineIndex + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty else { continue }
                let title = headingTitles[lineIndex] ?? "第 \(chapters.count + 1) 章"
                chapters.append((title, body))
            }
        }
        if chapters.isEmpty {
            // 无标题命中：按长度切块
            let chunked = chunkText(lines: lines, maxLength: fallbackChunkLength)
            let shouldNumber = chunked.count > 1
            for (index, chunk) in chunked.enumerated() {
                let title = shouldNumber ? "第\(index + 1)章" : "正文"
                chapters.append((title, chunk))
            }
        }
        return chapters
    }


    /// 去掉开头的书名/作者/简介等元信息行。
    static func filterMetadataLines(_ lines: [String]) -> String {
        let pattern = "^\\s*(?:书名|作者|作\\s*者|简介|内容简介|作品简介|文案|分类|类别|标签|状态|字数|更新|来源|版权|声明|目录)\\s*[：:]"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let kept = lines.filter { line in
            let range = NSRange(location: 0, length: (line as NSString).length)
            return regex.firstMatch(in: line, options: [], range: range) == nil
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func chunkText(lines: [String], maxLength: Int) -> [String] {
        var chunks: [String] = []
        var current = ""
        for line in lines {
            let candidateLength = current.isEmpty ? line.utf16.count : current.utf16.count + 1 + line.utf16.count
            if !current.isEmpty, candidateLength > maxLength {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { chunks.append(trimmed) }
                current = line
            } else {
                current = current.isEmpty ? line : current + "\n" + line
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { chunks.append(tail) }
        return chunks
    }

    // MARK: - Rules

    /// 规则管理页「示例测试」：判断单条规则是否命中给定样例行（忽略规则启用状态；与分章判定同一逻辑）。
    public static func ruleMatchesLine(_ rule: TxtTocRule, line: String) -> Bool {
        let pattern = rule.rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty, let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return headingMatch(line: line, regex: regex)
    }

    /// 校验规则正则是否合法。
    public static func validateRulePattern(_ pattern: String) -> String? {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "规则内容不能为空" }
        do {
            _ = try NSRegularExpression(pattern: trimmed)
            return nil
        } catch {
            return "正则表达式非法：\(error.localizedDescription)"
        }
    }

    /// 对样本文本执行分章（与导入 TXT 相同的标题判定逻辑），返回章节标题与各章字符数，供规则验证页展示。
    public static func previewChapters(text: String, rules: [TxtTocRule], fallbackChunkLength: Int = 4000) -> [(title: String, length: Int)] {
        let normalized = normalizeNewlines(text)
        return splitChapters(text: normalized, rules: rules, fallbackChunkLength: max(500, fallbackChunkLength))
            .map { (title: $0.title, length: $0.content.utf16.count) }
    }

    /// 样本文本中被启用规则识别为标题的行（去首尾空白后，保持出现顺序）。
    public static func matchedHeadingLines(in text: String, rules: [TxtTocRule]) -> [String] {
        let compiled = compileRules(rules)
        var result: [String] = []
        for rawLine in normalizeNewlines(text).components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{3000}\u{00A0}\u{FEFF}"))
            guard trimmed.count >= 2, trimmed.count <= 50 else { continue }
            if matchesAnyRegex(trimmed, rules: compiled) { result.append(trimmed) }
        }
        return result
    }

    private static func compileRules(_ rules: [TxtTocRule]) -> [NSRegularExpression] {
        var patterns: [String] = []
        let enabled = rules.filter(\.enable).sorted { $0.serialNumber < $1.serialNumber }
        for rule in enabled {
            let trimmed = rule.rule.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { patterns.append(trimmed) }
        }
        // 规则表为空时退回内置默认规则
        if patterns.isEmpty { patterns = defaultRulePatterns }
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }

    private static func matchesAnyRule(_ line: String, rules: [NSRegularExpression]) -> Bool {
        matchesAnyRegex(line, rules: rules)
    }

    /// 标题行命中判定：整行匹配，或从行首命中且结束位置在行尾 1 字符内（未锚定 `$` 的规则也生效）。
    static func headingMatch(line: String, regex: NSRegularExpression) -> Bool {
        let range = NSRange(location: 0, length: (line as NSString).length)
        guard let match = regex.firstMatch(in: line, options: [], range: range) else { return false }
        if match.range == range { return true }
        return match.range.location == 0 && match.range.location + match.range.length >= range.length - 1
    }

    static func matchesAnyRegex(_ line: String, rules: [NSRegularExpression]) -> Bool {
        for regex in rules where headingMatch(line: line, regex: regex) { return true }
        return false
    }

    // MARK: - Metadata

    static func normalizeNewlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{000C}", with: "\n")
    }

    static func extractAuthor(from text: String) -> String {
        let head = String(text.prefix(3000))
        let patterns = ["作者[：:]\\s*([^\\n\\r]{1,30})", "作\\s+者[：:]\\s*([^\\n\\r]{1,30})"]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: head, options: [], range: NSRange(location: 0, length: (head as NSString).length)),
                  match.numberOfRanges > 1 else { continue }
            let value = (head as NSString).substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let cleaned = value.trimmingCharacters(in: CharacterSet(charactersIn: "　 \t《》[]【】"))
            if !cleaned.isEmpty, cleaned.count <= 20, !cleaned.contains("：") {
                return cleaned
            }
        }
        return ""
    }

    /// 书名标记 `书名：xxx` / `《xxx》`（常见于 TXT 开头），否则 nil。
    static func extractInlineTitle(from text: String) -> String? {
        let head = String(text.prefix(1500))
        if let range = head.range(of: "书名[：:]\\s*([^\\n\\r]{1,40})", options: .regularExpression) {
            let line = String(head[range])
            let value = line.replacingOccurrences(of: "书名[：:]\\s*", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        if let regex = try? NSRegularExpression(pattern: "《([^》\\n]{1,40})》"),
           let match = regex.firstMatch(in: head, options: [], range: NSRange(location: 0, length: (head as NSString).length)),
           match.numberOfRanges > 1 {
            let value = (head as NSString).substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return nil
    }

    static func stripExtension(_ fileName: String) -> String {
        let name = (fileName as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        if ext.isEmpty { return name.isEmpty ? "未命名书籍" : name }
        return (name as NSString).deletingPathExtension
    }
}
