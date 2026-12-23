import Foundation
import LegadoCore

/// 自动高亮规则引擎（对齐 Android `HighlightRuleMatcher` / `HighlightMatcher`）：
/// - 仅启用、`pattern` 非空且作用域匹配当前书籍的规则参与；
/// - 规则按 `order` 升序、同序按 `id` 升序执行，支持字面量与正则（含超时看门狗）；
/// - `applyToTitle` / `applyToBody` 分别作用于标题与正文，输出章节内 UTF-16 区间；
/// - `runs(inLineLength:...)` 将区间裁剪到排版行并按重叠顺序合并样式，供渲染层绘制。
public enum HighlightRuleEngine {
    public static let defaultTimeoutMilliseconds: Int64 = 3000
    public static let maxMatches = 10_000

    /// 章节内的高亮区间（UTF-16 半开区间）。
    public struct Range: Sendable, Hashable {
        public var start: Int
        public var end: Int
        public var style: HighlightStyle
        public var applyToTitle: Bool
        public var applyToBody: Bool

        public init(start: Int, end: Int, style: HighlightStyle, applyToTitle: Bool = false, applyToBody: Bool = true) {
            self.start = start
            self.end = end
            self.style = style
            self.applyToTitle = applyToTitle
            self.applyToBody = applyToBody
        }
    }

    public struct RuleMatch: Sendable, Hashable {
        public var start: Int
        public var end: Int
        public var ruleID: Int64
        public var style: HighlightStyle
        public var applyToTitle: Bool
        public var applyToBody: Bool

        public init(start: Int, end: Int, ruleID: Int64, style: HighlightStyle, applyToTitle: Bool, applyToBody: Bool) {
            self.start = start
            self.end = end
            self.ruleID = ruleID
            self.style = style
            self.applyToTitle = applyToTitle
            self.applyToBody = applyToBody
        }
    }

    public struct ChapterResult: Sendable, Hashable {
        /// 相对标题文本（`ProcessedContent.title`）的 UTF-16 区间。
        public var titleMatches: [RuleMatch]
        /// 相对正文纯文本（`ProcessedContent.plainText`）的 UTF-16 区间。
        public var bodyMatches: [RuleMatch]
        /// 超时的规则 id（调用方自动禁用并持久化）。
        public var timedOutRuleIDs: [Int64]

        public init(titleMatches: [RuleMatch] = [], bodyMatches: [RuleMatch] = [], timedOutRuleIDs: [Int64] = []) {
            self.titleMatches = titleMatches
            self.bodyMatches = bodyMatches
            self.timedOutRuleIDs = timedOutRuleIDs
        }

        public var matchCount: Int { titleMatches.count + bodyMatches.count }
    }

    // MARK: - Rule ordering / scope

    public static func ordered(_ rules: [HighlightRule]) -> [HighlightRule] {
        rules.sorted { lhs, rhs in
            if lhs.order != rhs.order { return lhs.order < rhs.order }
            return lhs.id < rhs.id
        }
    }

    /// 规则是否适用于本书：启用、pattern 非空、至少作用一个范围，且 scope 为空或包含书名/作者。
    public static func isApplicable(_ rule: HighlightRule, bookName: String, bookAuthor: String) -> Bool {
        guard rule.isEnabled, !rule.pattern.isEmpty, rule.applyToTitle || rule.applyToBody else { return false }
        let scope = (rule.scope ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !scope.isEmpty else { return true }
        let nameHit = !bookName.isEmpty && scope.contains(bookName)
        let authorHit = !bookAuthor.isEmpty && scope.contains(bookAuthor)
        return nameHit || authorHit
    }

    public static func validationError(pattern: String, isRegex: Bool) -> String? {
        if pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "匹配内容不能为空"
        }
        if isRegex {
            do {
                _ = try NSRegularExpression(pattern: pattern)
            } catch {
                return "正则表达式语法错误"
            }
        }
        return nil
    }

    // MARK: - Matching

    /// 对章节标题与正文分别执行全部适用规则。
    public static func match(
        title: String, body: String, rules: [HighlightRule], bookName: String, bookAuthor: String
    ) -> ChapterResult {
        var titleMatches: [RuleMatch] = []
        var bodyMatches: [RuleMatch] = []
        var timedOut: [Int64] = []
        var remaining = maxMatches

        for rule in ordered(rules) where isApplicable(rule, bookName: bookName, bookAuthor: bookAuthor) {
            guard remaining > 0 else { break }
            let style = HighlightStyle.decode(rule.style) ?? HighlightStyle()
            let outcome = matchRule(rule, title: title, body: body, style: style, budget: remaining)
            if outcome.timedOut {
                if !timedOut.contains(rule.id) { timedOut.append(rule.id) }
                continue
            }
            titleMatches.append(contentsOf: outcome.title)
            bodyMatches.append(contentsOf: outcome.body)
            remaining -= outcome.title.count + outcome.body.count
        }
        return ChapterResult(titleMatches: titleMatches, bodyMatches: bodyMatches, timedOutRuleIDs: timedOut)
    }

    private struct RuleOutcome: Sendable {
        var title: [RuleMatch]
        var body: [RuleMatch]
        var timedOut: Bool

        init(title: [RuleMatch] = [], body: [RuleMatch] = [], timedOut: Bool = false) {
            self.title = title
            self.body = body
            self.timedOut = timedOut
        }
    }

    private final class OutcomeBox: @unchecked Sendable {
        var outcome: RuleOutcome?
    }

    private static func matchRule(
        _ rule: HighlightRule, title: String, body: String, style: HighlightStyle, budget: Int
    ) -> RuleOutcome {
        if !rule.isRegex {
            var outcome = RuleOutcome()
            if rule.applyToTitle {
                outcome.title = literalMatches(in: title, pattern: rule.pattern, rule: rule, style: style, budget: budget)
            }
            if rule.applyToBody {
                let left = max(0, budget - outcome.title.count)
                outcome.body = literalMatches(in: body, pattern: rule.pattern, rule: rule, style: style, budget: left)
            }
            return outcome
        }
        guard let regex = try? NSRegularExpression(pattern: rule.pattern) else {
            // 非法正则直接跳过（Android 行为一致）。
            return RuleOutcome()
        }
        let timeout = rule.timeoutMillisecond > 0
            ? Int(min(rule.timeoutMillisecond, Int64(Int.max)))
            : Int(defaultTimeoutMilliseconds)
        let box = OutcomeBox()
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            var outcome = RuleOutcome()
            if rule.applyToTitle {
                outcome.title = regexMatches(in: title, regex: regex, rule: rule, style: style, budget: budget)
            }
            if rule.applyToBody {
                let left = max(0, budget - outcome.title.count)
                outcome.body = regexMatches(in: body, regex: regex, rule: rule, style: style, budget: left)
            }
            box.outcome = outcome
            semaphore.signal()
        }
        if timeout > 0, semaphore.wait(timeout: .now() + .milliseconds(timeout)) == .timedOut {
            return RuleOutcome(timedOut: true)
        }
        if timeout <= 0 {
            semaphore.wait()
        }
        return box.outcome ?? RuleOutcome()
    }

    private static func literalMatches(
        in text: String, pattern: String, rule: HighlightRule, style: HighlightStyle, budget: Int
    ) -> [RuleMatch] {
        let patternLength = (pattern as NSString).length
        let textLength = (text as NSString).length
        guard patternLength > 0, textLength >= patternLength, budget > 0 else { return [] }
        let ns = text as NSString
        let patternNS = pattern as NSString
        var matches: [RuleMatch] = []
        var location = 0
        while location + patternLength <= textLength, matches.count < budget {
            let search = NSRange(location: location, length: textLength - location)
            let hit = ns.range(of: pattern, options: [.literal], range: search)
            guard hit.location != NSNotFound, hit.length > 0 else { break }
            let nsRange = hit
            if ns.substring(with: nsRange) == patternNS as String {
                matches.append(RuleMatch(
                    start: nsRange.location, end: nsRange.location + nsRange.length,
                    ruleID: rule.id, style: style,
                    applyToTitle: rule.applyToTitle, applyToBody: rule.applyToBody
                ))
            }
            location = nsRange.location + max(1, nsRange.length)
        }
        return matches
    }

    private static func regexMatches(
        in text: String, regex: NSRegularExpression, rule: HighlightRule, style: HighlightStyle, budget: Int
    ) -> [RuleMatch] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard full.length > 0, budget > 0 else { return [] }
        var matches: [RuleMatch] = []
        regex.enumerateMatches(in: text, options: [], range: full) { result, _, stop in
            guard let result else { return }
            let range = result.range
            guard range.location != NSNotFound, range.length > 0 else { return }
            if matches.count >= budget {
                stop.pointee = true
                return
            }
            matches.append(RuleMatch(
                start: range.location, end: range.location + range.length,
                ruleID: rule.id, style: style,
                applyToTitle: rule.applyToTitle, applyToBody: rule.applyToBody
            ))
        }
        return matches
    }

    // MARK: - Line runs

    /// 行内高亮片段（UTF-16，相对所在行文本）。
    public struct HighlightRun: Sendable, Hashable {
        public var start: Int
        public var end: Int
        public var style: HighlightStyle

        public init(start: Int, end: Int, style: HighlightStyle) {
            self.start = start
            self.end = end
            self.style = style
        }
    }

    /// 将章节区间裁剪到一行并计算样式片段：重叠区间按数组顺序合并（后者覆盖前者非零字段）。
    /// - Parameters:
    ///   - lineLength: 行文本 UTF-16 长度。
    ///   - baseOffset: 行首在所属文本（标题或正文）中的 UTF-16 偏移。
    ///   - ranges: 生效区间（已含目标限制）。
    ///   - isTitle: 是否为标题行（据区间 `applyToTitle/applyToBody` 过滤）。
    public static func runs(
        inLineLength lineLength: Int, baseOffset: Int, ranges: [Range], isTitle: Bool
    ) -> [HighlightRun] {
        guard lineLength > 0, baseOffset >= 0, !ranges.isEmpty else { return [] }
        let lineStart = baseOffset
        let lineEnd = baseOffset + lineLength
        struct Piece {
            var start: Int
            var end: Int
            var order: Int
            var style: HighlightStyle
        }
        var pieces: [Piece] = []
        for (order, range) in ranges.enumerated() {
            guard range.end > range.start else { continue }
            if isTitle {
                guard range.applyToTitle else { continue }
            } else {
                guard range.applyToBody else { continue }
            }
            let start = max(range.start, lineStart)
            let end = min(range.end, lineEnd)
            guard end > start else { continue }
            pieces.append(Piece(
                start: start - lineStart, end: end - lineStart, order: order, style: range.style
            ))
        }
        guard !pieces.isEmpty else { return [] }
        let points = Set(pieces.flatMap { [$0.start, $0.end] }).sorted()
        var runs: [HighlightRun] = []
        for (low, high) in zip(points, points.dropFirst()) where high > low {
            var merged: HighlightStyle?
            for piece in pieces where piece.start < high && piece.end > low {
                merged = HighlightStyle.merge(merged, piece.style)
            }
            guard let style = merged, !style.isEmpty else { continue }
            if var last = runs.last, last.end == low, last.style == style {
                last.end = high
                runs[runs.count - 1] = last
            } else {
                runs.append(HighlightRun(start: low, end: high, style: style))
            }
        }
        return runs
    }
}

// MARK: - Overlay

/// 一页渲染所需的高亮叠加数据（自动规则匹配 + 本书手动标注），与排版/配色无关，可后台传递。
public struct HighlightOverlay: Sendable, Hashable {
    public var titleRanges: [HighlightRuleEngine.Range]
    public var bodyRanges: [HighlightRuleEngine.Range]

    public init(
        titleRanges: [HighlightRuleEngine.Range] = [],
        bodyRanges: [HighlightRuleEngine.Range] = []
    ) {
        self.titleRanges = titleRanges
        self.bodyRanges = bodyRanges
    }

    public init(
        result: HighlightRuleEngine.ChapterResult,
        manual: [HighlightRuleEngine.Range] = []
    ) {
        self.titleRanges = result.titleMatches.map {
            HighlightRuleEngine.Range(
                start: $0.start, end: $0.end, style: $0.style, applyToTitle: true, applyToBody: false
            )
        }
        self.bodyRanges = result.bodyMatches.map {
            HighlightRuleEngine.Range(
                start: $0.start, end: $0.end, style: $0.style, applyToTitle: false, applyToBody: true
            )
        } + manual
    }

    public static let empty = HighlightOverlay()

    public var isEmpty: Bool { titleRanges.isEmpty && bodyRanges.isEmpty }

    /// 渲染缓存键的一部分：同一章数据变化（增删标注/规则变化）后位图缓存需失效。
    public var renderSignature: String {
        func signature(_ ranges: [HighlightRuleEngine.Range]) -> String {
            ranges.map { "\($0.start)-\($0.end)-\($0.style.jsonString())-\($0.applyToTitle ? 1 : 0)\($0.applyToBody ? 1 : 0)" }
                .joined(separator: ",")
        }
        return "T[\(signature(titleRanges))]B[\(signature(bodyRanges))]"
    }
}
