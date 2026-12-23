import Foundation
import LegadoCore

/// 替换净化引擎：对齐 Android `ReplaceRule` 的适用性规则与执行顺序。
/// - 仅启用、非空 `pattern` 的规则参与；按 `order` 升序、同序按 `id` 升序依次执行。
/// - `scopeTitle` / `scopeContent` 分别决定规则是否作用于标题 / 正文。
/// - `scope` 非空时，书名或作者需包含其中的文本（对齐 Android `scope LIKE '%'||name||'%'`）；
///   `excludeScope` 命中书名或作者时排除该规则。
/// - 字面量规则做全量字符串替换；正则规则支持 `$1` 反向引用，带超时看门狗，超时放弃本次替换并上报规则 id。
public enum ReplaceRuleEngine {
    public enum Target: Sendable, Hashable {
        case title
        case content
    }

    public struct TextOutcome: Sendable, Hashable {
        /// 替换后的文本（未命中时与输入相同）。
        public var text: String
        /// 规则 id → 替换次数（仅统计实际改变了文本的规则）。
        public var matches: [Int64: Int]
        /// 实际生效的规则 id（按执行顺序）。
        public var appliedRuleIDs: [Int64]
        /// 本次执行超时的规则 id（调用方应自动禁用并持久化）。
        public var timedOutRuleIDs: [Int64]

        public init(
            text: String,
            matches: [Int64: Int] = [:],
            appliedRuleIDs: [Int64] = [],
            timedOutRuleIDs: [Int64] = []
        ) {
            self.text = text
            self.matches = matches
            self.appliedRuleIDs = appliedRuleIDs
            self.timedOutRuleIDs = timedOutRuleIDs
        }
    }

    public static let defaultTimeoutMilliseconds = 3000

    /// 规则是否适用于该书籍与目标（标题/正文）。
    public static func isApplicable(
        _ rule: ReplaceRule, target: Target, bookName: String, bookAuthor: String
    ) -> Bool {
        guard rule.isEnabled, !rule.pattern.isEmpty else { return false }
        switch target {
        case .title:
            guard rule.scopeTitle else { return false }
        case .content:
            guard rule.scopeContent else { return false }
        }
        let scope = (rule.scope ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !scope.isEmpty {
            let nameHit = !bookName.isEmpty && scope.contains(bookName)
            let authorHit = !bookAuthor.isEmpty && scope.contains(bookAuthor)
            guard nameHit || authorHit else { return false }
        }
        let exclude = (rule.excludeScope ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !exclude.isEmpty {
            let nameHit = !bookName.isEmpty && exclude.contains(bookName)
            let authorHit = !bookAuthor.isEmpty && exclude.contains(bookAuthor)
            if nameHit || authorHit { return false }
        }
        return true
    }

    /// 规则排序：`order` 升序，相同则 `id` 升序。
    public static func ordered(_ rules: [ReplaceRule]) -> [ReplaceRule] {
        rules.sorted { lhs, rhs in
            if lhs.order != rhs.order { return lhs.order < rhs.order }
            return lhs.id < rhs.id
        }
    }

    /// 对一段文本依次应用全部适用规则。
    public static func apply(
        rules: [ReplaceRule],
        target: Target,
        bookName: String,
        bookAuthor: String,
        to text: String
    ) -> TextOutcome {
        var current = text
        var matches: [Int64: Int] = [:]
        var applied: [Int64] = []
        var timedOut: [Int64] = []

        for rule in ordered(rules) where isApplicable(rule, target: target, bookName: bookName, bookAuthor: bookAuthor) {
            if rule.isRegex {
                guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { continue }
                let timeout = rule.timeoutMillisecond > 0
                    ? Int(min(rule.timeoutMillisecond, Int64(Int.max)))
                    : defaultTimeoutMilliseconds
                let outcome = regexReplace(current, regex: regex, replacement: rule.replacement, timeoutMs: timeout)
                if outcome.timedOut {
                    if !timedOut.contains(rule.id) { timedOut.append(rule.id) }
                    continue
                }
                guard outcome.count > 0, outcome.text != current else { continue }
                current = outcome.text
                matches[rule.id, default: 0] += outcome.count
                if !applied.contains(rule.id) { applied.append(rule.id) }
            } else {
                let pieces = current.components(separatedBy: rule.pattern)
                let count = pieces.count - 1
                guard count > 0 else { continue }
                let replaced = pieces.joined(separator: rule.replacement)
                guard replaced != current else { continue }
                current = replaced
                matches[rule.id, default: 0] += count
                if !applied.contains(rule.id) { applied.append(rule.id) }
            }
        }
        return TextOutcome(text: current, matches: matches, appliedRuleIDs: applied, timedOutRuleIDs: timedOut)
    }

    /// 校验规则匹配内容；返回错误文案，`nil` 表示可用。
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

    // MARK: - Regex with watchdog

    private final class RegexBox: @unchecked Sendable {
        var output: (text: String, count: Int)?
    }

    /// 在后台队列执行正则匹配与替换；超过 `timeoutMs` 则放弃本次结果并标记超时。
    static func regexReplace(
        _ text: String, regex: NSRegularExpression, replacement: String, timeoutMs: Int
    ) -> (text: String, count: Int, timedOut: Bool) {
        let nsLength = (text as NSString).length
        let range = NSRange(location: 0, length: nsLength)
        let box = RegexBox()
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let count = regex.numberOfMatches(in: text, options: [], range: range)
            if count > 0 {
                let output = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
                box.output = (output, count)
            }
            semaphore.signal()
        }
        if timeoutMs > 0, semaphore.wait(timeout: .now() + .milliseconds(timeoutMs)) == .timedOut {
            return (text, 0, true)
        }
        if timeoutMs <= 0 {
            semaphore.wait()
        }
        let output = box.output ?? (text, 0)
        return (output.text, output.count, false)
    }
}
