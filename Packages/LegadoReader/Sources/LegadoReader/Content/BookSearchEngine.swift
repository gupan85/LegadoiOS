import Foundation

/// 书内搜索的范围（对齐 Android `ContentSearchScope`）。
public enum BookSearchScope: String, Sendable, Codable, CaseIterable {
    /// 全书
    case all
    /// 从当前阅读位置向后
    case down
    /// 从当前阅读位置向前（结果倒序）
    case up
}

/// 书内搜索的当前位置锚点（章节 + 正文字符偏移）。
public struct BookSearchAnchor: Sendable, Hashable {
    public var chapterIndex: Int
    /// 章节正文的 UTF-16 偏移。
    public var position: Int

    public init(chapterIndex: Int, position: Int) {
        self.chapterIndex = chapterIndex
        self.position = max(0, position)
    }
}

/// 书内搜索选项。
public struct BookSearchOptions: Sendable, Hashable {
    public var isRegex: Bool
    public var scope: BookSearchScope
    public var anchor: BookSearchAnchor?

    public init(isRegex: Bool = false, scope: BookSearchScope = .all, anchor: BookSearchAnchor? = nil) {
        self.isRegex = isRegex
        self.scope = scope
        self.anchor = anchor
    }
}

/// 单条书内搜索命中：章节 + UTF-16 位置 + 上下文片段。
public struct BookSearchMatch: Sendable, Hashable, Identifiable {
    public var chapterIndex: Int
    public var chapterTitle: String
    /// 匹配起始位置（章节正文 `plainText` 的 UTF-16 偏移）。
    public var position: Int
    /// 匹配长度（UTF-16，正则/字面量均为实际命中长度）。
    public var length: Int
    /// 命中关键词（正则模式下为实际匹配文本）。
    public var matchedText: String
    /// 关键词周边文字（前后各 ±`context` 个 UTF-16 单位，落在组合字符边界）。
    public var snippet: String
    /// 命中在 `snippet` 中的 UTF-16 起始偏移。
    public var snippetMatchOffset: Int
    /// 命中在 `snippet` 中的 UTF-16 长度。
    public var snippetMatchLength: Int
    /// 本次搜索使用的关键词（正则模式下为正则模式串）。
    public var query: String
    public var isRegex: Bool

    public var id: String { "\(chapterIndex)|\(position)|\(length)" }

    public init(
        chapterIndex: Int,
        chapterTitle: String,
        position: Int,
        length: Int,
        matchedText: String,
        snippet: String,
        snippetMatchOffset: Int,
        snippetMatchLength: Int,
        query: String,
        isRegex: Bool
    ) {
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.position = position
        self.length = length
        self.matchedText = matchedText
        self.snippet = snippet
        self.snippetMatchOffset = snippetMatchOffset
        self.snippetMatchLength = snippetMatchLength
        self.query = query
        self.isRegex = isRegex
    }
}

/// 书内搜索内核：字面量/正则匹配、上下文片段、范围过滤与校验（对齐 Android `findContentMatches` / `getResultAndQueryIndex`）。
///
/// 所有偏移均为 UTF-16 半开区间 `[position, position + length)`，与 `NSString` / CoreText 排版坐标一致。
public enum BookSearchEngine {
    /// 片段左右各保留的上下文 UTF-16 单位数（对齐 Android `length = 20`）。
    public static let snippetContext = 20
    /// 单章最多返回的匹配数，避免异常正则污染内存。
    public static let maxMatchesPerChapter = 10_000

    /// 校验搜索输入：空关键词或非法正则返回可读错误；合法返回 nil。
    public static func validationError(pattern: String, isRegex: Bool) -> String? {
        if pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "请输入搜索内容"
        }
        if isRegex {
            do {
                _ = try NSRegularExpression(pattern: pattern)
            } catch {
                return "正则表达式无效：\(error.localizedDescription)"
            }
        }
        return nil
    }

    /// 在文本中查找全部匹配范围（UTF-16）。空关键词、非法正则返回空数组；零宽正则匹配被跳过。
    public static func findMatches(
        in text: String,
        query: String,
        isRegex: Bool,
        maxMatches: Int = maxMatchesPerChapter
    ) -> [NSRange] {
        guard !query.isEmpty, !text.isEmpty, maxMatches > 0 else { return [] }
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var results: [NSRange] = []
        if isRegex {
            guard let regex = try? NSRegularExpression(pattern: query) else { return [] }
            regex.enumerateMatches(in: text, options: [], range: full) { match, _, stop in
                guard let match else { return }
                let range = match.range
                guard range.location != NSNotFound, range.length > 0 else { return }
                results.append(range)
                if results.count >= maxMatches { stop.pointee = true }
            }
        } else {
            var searchLocation = 0
            while searchLocation < ns.length {
                let searchRange = NSRange(location: searchLocation, length: ns.length - searchLocation)
                let found = ns.range(of: query, options: [.literal], range: searchRange)
                if found.location == NSNotFound { break }
                results.append(found)
                if results.count >= maxMatches { break }
                searchLocation = found.location + max(found.length, 1)
            }
        }
        return results
    }

    /// 取匹配周边上下文片段：前后各扩展 `context` 个 UTF-16 单位，起点/终点落在组合字符边界上。
    public static func snippet(
        in text: String,
        match: NSRange,
        context: Int = snippetContext
    ) -> (text: String, matchOffset: Int, matchLength: Int)? {
        let ns = text as NSString
        guard match.location != NSNotFound, match.location >= 0,
              match.length > 0, match.location + match.length <= ns.length else { return nil }
        let safeContext = max(0, context)
        let rawStart = max(0, match.location - safeContext)
        let rawEnd = min(ns.length, match.location + match.length + safeContext)
        let start = boundaryAtOrBefore(ns, rawStart)
        let end = boundaryAtOrAfter(ns, rawEnd)
        guard start <= match.location, end >= match.location + match.length, end > start else { return nil }
        return (
            text: ns.substring(with: NSRange(location: start, length: end - start)),
            matchOffset: match.location - start,
            matchLength: match.length
        )
    }

    /// 对单章正文执行搜索并生成结果条目。
    public static func search(
        text: String,
        chapterIndex: Int,
        chapterTitle: String,
        query: String,
        isRegex: Bool,
        maxMatches: Int = maxMatchesPerChapter,
        context: Int = snippetContext
    ) -> [BookSearchMatch] {
        guard !query.isEmpty else { return [] }
        let ns = text as NSString
        let ranges = findMatches(in: text, query: query, isRegex: isRegex, maxMatches: maxMatches)
        var results: [BookSearchMatch] = []
        results.reserveCapacity(ranges.count)
        for range in ranges {
            guard let piece = snippet(in: text, match: range, context: context) else { continue }
            results.append(BookSearchMatch(
                chapterIndex: chapterIndex,
                chapterTitle: chapterTitle,
                position: range.location,
                length: range.length,
                matchedText: ns.substring(with: range),
                snippet: piece.text,
                snippetMatchOffset: piece.matchOffset,
                snippetMatchLength: piece.matchLength,
                query: query,
                isRegex: isRegex
            ))
        }
        return results
    }

    /// 按范围（全书/向后/向前）过滤并排序结果；锚点缺失时按全书处理。
    public static func select(_ matches: [BookSearchMatch], options: BookSearchOptions) -> [BookSearchMatch] {
        guard options.scope != .all, let anchor = options.anchor else { return matches }
        switch options.scope {
        case .all:
            return matches
        case .down:
            return matches.filter { isAfterOrAtAnchor($0, anchor: anchor) }
        case .up:
            return matches.filter { isBeforeOrAtAnchor($0, anchor: anchor) }.reversed()
        }
    }

    private static func isAfterOrAtAnchor(_ match: BookSearchMatch, anchor: BookSearchAnchor) -> Bool {
        match.chapterIndex > anchor.chapterIndex
            || (match.chapterIndex == anchor.chapterIndex && match.position >= anchor.position)
    }

    private static func isBeforeOrAtAnchor(_ match: BookSearchMatch, anchor: BookSearchAnchor) -> Bool {
        match.chapterIndex < anchor.chapterIndex
            || (match.chapterIndex == anchor.chapterIndex && match.position <= anchor.position)
    }

    private static func boundaryAtOrBefore(_ ns: NSString, _ index: Int) -> Int {
        guard index > 0 else { return 0 }
        guard index < ns.length else { return ns.length }
        let range = ns.rangeOfComposedCharacterSequence(at: index)
        return range.location < index ? range.location : index
    }

    private static func boundaryAtOrAfter(_ ns: NSString, _ index: Int) -> Int {
        guard index > 0 else { return 0 }
        guard index < ns.length else { return ns.length }
        let range = ns.rangeOfComposedCharacterSequence(at: index - 1)
        let sequenceEnd = range.location + range.length
        return sequenceEnd > index ? sequenceEnd : index
    }
}
