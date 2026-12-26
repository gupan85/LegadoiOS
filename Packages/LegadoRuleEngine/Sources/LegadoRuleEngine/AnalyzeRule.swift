import Foundation
import SwiftSoup
import LegadoCore

/// 规则求值器：对齐 Android `AnalyzeRule` 的链式语义（选择器 → JS → @get/{{}} → ## 净化）。
/// 非 Sendable 的 SwiftSoup 对象只在当前调用栈使用；实例以 @unchecked Sendable 标记，调用方负责串行使用。
public final class AnalyzeRule: @unchecked Sendable {
    public var source: BookSource?
    public var book: Book?
    public var chapter: BookChapter?
    public var baseUrl: String?
    public var content: Any?
    public var jsRuntime: JSRuntime?
    /// 按需解析 JS 运行时：只有真正执行 JS 规则时才创建/复用，声明式书源不常驻 JSContext。
    private let jsRuntimeProvider: (@Sendable () -> JSRuntime)?
    public var variables: JSVariableStore
    public var localBindings: [String: String] = [:]
    public var nextChapterUrl: String?
    public var page: Int?
    public var webJsExecutor: (@Sendable (String, String) -> String)?
    public var fromBookInfo: Bool = false
    /// RSS 订阅源上下文（Phase 7）：`@js:` / `{{}}` 中可通过 `source` 访问订阅源字段与登录信息。
    public var rssSource: RssSource?
    /// 当前 RSS 文章上下文：JS 中以 `rssArticle` 访问标题/链接/时间等字段。
    public var rssArticle: RssArticle?

    public init(
        source: BookSource? = nil,
        book: Book? = nil,
        chapter: BookChapter? = nil,
        baseUrl: String? = nil,
        jsRuntime: JSRuntime? = nil,
        variables: JSVariableStore = JSVariableStore(),
        rssSource: RssSource? = nil,
        jsRuntimeProvider: (@Sendable () -> JSRuntime)? = nil
    ) {
        self.source = source
        self.book = book
        self.chapter = chapter
        self.baseUrl = baseUrl
        self.jsRuntime = jsRuntime
        self.variables = variables
        self.rssSource = rssSource
        self.jsRuntimeProvider = jsRuntimeProvider
    }

    @discardableResult
    public func setContent(_ content: Any?, baseUrl: String? = nil) -> AnalyzeRule {
        self.content = content
        if let baseUrl { self.baseUrl = baseUrl }
        return self
    }

    @discardableResult
    public func setLocal(_ key: String, _ value: String) -> AnalyzeRule {
        localBindings[key] = value
        return self
    }

    public func put(_ key: String, _ value: String) {
        variables.put(key, value)
    }

    public func get(_ key: String) -> String {
        if let v = localBindings[key] { return v }
        if key == "bookName" { return book?.name ?? "" }
        if key == "title" { return chapter?.title ?? "" }
        return variables.get(key)
    }

    // MARK: - Public string APIs

    public func getString(_ rule: String?, content: Any? = nil, isUrl: Bool = false, unescape: Bool = true) -> String {
        guard let rule, !rule.isEmpty else { return "" }
        let result = evaluatePipeline(rule, initialContent: content ?? self.content, preserveListForJS: false)
        var text: String
        if isUrl {
            // 对齐 Android getString0：URL 规则只取第一个结果，避免多元素用 \n 拼接成非法 URL
            if let list = result as? [String] {
                text = list.first ?? ""
            } else if let list = result as? [Any] {
                text = list.first.map { Self.stringify($0) } ?? ""
            } else {
                text = Self.stringify(result)
            }
        } else {
            text = Self.stringify(result)
        }
        if unescape, text.contains("&") {
            text = Self.unescapeHTML(text)
        }
        if isUrl {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return baseUrl ?? "" }
            return AnalyzeUrl.resolve(trimmed, baseUrl: baseUrl)
        }
        return text
    }

    public func getStringList(_ rule: String?, content: Any? = nil, isUrl: Bool = false) -> [String]? {
        guard let rule, !rule.isEmpty else { return nil }
        let result = evaluatePipeline(rule, initialContent: content ?? self.content, preserveListForJS: true)
        var list: [String]
        if let arr = result as? [String] {
            list = arr
        } else if let arr = result as? [Any] {
            list = arr.map { Self.stringify($0) }
        } else if let s = result as? String {
            list = s.components(separatedBy: "\n")
        } else if result == nil {
            return nil
        } else {
            list = [Self.stringify(result)]
        }
        list = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if isUrl {
            var urls: [String] = []
            for item in list where !item.isEmpty {
                let abs = AnalyzeUrl.resolve(item, baseUrl: baseUrl)
                if !abs.isEmpty && !urls.contains(abs) { urls.append(abs) }
            }
            return urls
        }
        return list
    }

    /// 列表规则取元素：HTML 规则返回 `Element`，JSON 规则返回字典/数组元素，正则规则返回分组数组（与 Android `getElements` 一致）。
    public func getRuleElements(_ rule: String?, content: Any? = nil) -> [Any] {
        guard let rule, !rule.isEmpty else { return [] }
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let source = content ?? self.content
        // 正则列表：`:` 前缀 allInOne（如 `:正文卷[\s\S]*?/dl&&href="([^"]+)">([^<]+)`）
        if trimmed.hasPrefix(":") {
            let text = htmlString(from: source) ?? Self.stringify(source)
            let regs = JSoupAnalyzer.splitTopLevel(String(trimmed.dropFirst()), separators: ["&&"])
            return regexGetElements(text, regs: regs)
        }
        // XPath 列表：`//a`、`@XPath:...`
        if lower.hasPrefix("@xpath:") || trimmed.hasPrefix("/") {
            let path = lower.hasPrefix("@xpath:") ? String(trimmed.dropFirst(7)) : trimmed
            let html = htmlString(from: source) ?? Self.stringify(source)
            for alt in JSoupAnalyzer.splitTopLevel(path, separators: ["||"]) {
                let elements = XPathAnalyzer.soupElements(alt, html: html, baseUrl: baseUrl)
                if !elements.isEmpty { return elements }
            }
            return []
        }
        let isJSONRule = lower.hasPrefix("$") || lower.hasPrefix("@json:")
        if isJSONRule || isJSONContent(source) {
            if let json = Self.jsonObject(from: source) {
                let path = lower.hasPrefix("@json:") ? String(trimmed.dropFirst(6)) : trimmed
                for alt in JSoupAnalyzer.splitTopLevel(path, separators: ["||"]) {
                    let values = JSONPath.evaluate(alt, on: json)
                    var items: [Any] = []
                    for value in values {
                        if let arr = value as? [Any] { items.append(contentsOf: arr) } else { items.append(value) }
                    }
                    if !items.isEmpty { return items }
                }
            }
            return []
        }
        return getElements(rule, content: content)
    }

    static func jsonObject(from value: Any?) -> Any? {
        if let dict = value as? [String: Any] { return dict }
        if let arr = value as? [Any], !(arr is [String]) { return arr }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = trimmed.first, first == "{" || first == "[" else { return nil }
            guard let data = trimmed.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        }
        return nil
    }

    /// 取单个元素/对象（对齐 Android `getElement`）：用于详情页 `init` 规则等。
    public func getElement(_ rule: String?, content: Any? = nil) -> Any? {
        guard let rule, !rule.isEmpty else { return nil }
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let source = content ?? self.content
        if lower.contains("@js:") || lower.contains("<js>") {
            return evaluatePipeline(trimmed, initialContent: source, preserveListForJS: false)
        }
        return getRuleElements(rule, content: content).first
    }

    public func getElements(_ rule: String?, content: Any? = nil) -> [Element] {
        guard let rule, !rule.isEmpty else { return [] }
        var r = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.lowercased().hasPrefix("@css:") { r = String(r.dropFirst(5)) }
        else if r.hasPrefix("@@") { r = String(r.dropFirst(2)) }
        if r.lowercased().hasPrefix("@xpath:") || r.hasPrefix("/") || r.lowercased().hasPrefix("@json:") || r.hasPrefix("$.") || r.hasPrefix("$[") {
            return []
        }
        let root = htmlRoot(from: content ?? self.content)
        guard let root else { return [] }
        return JSoupAnalyzer.elements(r, root: root)
    }

    // MARK: - Pipeline

    private enum Segment {
        case rule(String)
        case js(String)
        case webJs(String)
    }

    private func evaluatePipeline(_ rule: String, initialContent: Any?, preserveListForJS: Bool) -> Any? {
        let segments = splitSegments(rule)
        var current: Any? = initialContent
        for segment in segments {
            switch segment {
            case .rule(let text):
                current = evaluateRuleText(text, content: current)
            case .js(let code):
                // 与 Android 对齐：getString 路径进入 JS 前把列表合并成字符串；getStringList 保留列表
                var input = current
                if let list = current as? [String] {
                    if preserveListForJS {
                        input = list.count == 1 ? list[0] : list
                    } else {
                        input = list.joined(separator: "\n")
                    }
                } else if let list = current as? [Any] {
                    if preserveListForJS {
                        input = list.count == 1 ? Self.stringify(list[0]) : list.map { Self.stringify($0) }
                    } else {
                        input = list.map { Self.stringify($0) }.joined(separator: "\n")
                    }
                }
                current = evalJS(code, result: input)
            case .webJs(let code):
                if let executor = webJsExecutor {
                    let src = current as? String ?? Self.stringify(current)
                    current = executor(code, src)
                } else {
                    current = nil
                }
            }
            if current == nil { return nil }
        }
        return current
    }

    private func splitSegments(_ rule: String) -> [Segment] {
        var segments: [Segment] = []
        var remaining = rule
        let jsRegex = try? NSRegularExpression(pattern: "<js>([\\s\\S]*?)</js>|@js:([\\s\\S]*)", options: [.caseInsensitive])
        let webRegex = try? NSRegularExpression(pattern: "@webjs:([\\s\\S]{5,})", options: [.caseInsensitive])
        while !remaining.isEmpty {
            let ns = remaining as NSString
            let jsMatch = jsRegex?.firstMatch(in: remaining, range: NSRange(location: 0, length: ns.length))
            let webMatch = webRegex?.firstMatch(in: remaining, range: NSRange(location: 0, length: ns.length))
            let next: (NSTextCheckingResult, Bool)?
            switch (jsMatch, webMatch) {
            case let (j?, w?): next = j.range.location <= w.range.location ? (j, true) : (w, false)
            case let (j?, nil): next = (j, true)
            case let (nil, w?): next = (w, false)
            default: next = nil
            }
            guard let (match, isJS) = next else {
                let tail = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty { segments.append(.rule(tail)) }
                break
            }
            if match.range.location > 0 {
                let before = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
                if !before.isEmpty { segments.append(.rule(before)) }
            }
            if isJS {
                let code = match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound
                    ? ns.substring(with: match.range(at: 1))
                    : (match.numberOfRanges > 2 && match.range(at: 2).location != NSNotFound ? ns.substring(with: match.range(at: 2)) : "")
                // 对齐 Android SourceRule.splitRegex：JS 段末尾的 `##regex##replacement` 是结果替换而非 JS 代码
                if let hashRange = code.range(of: "##") {
                    let jsCode = String(code[..<hashRange.lowerBound])
                    let replacePart = String(code[hashRange.lowerBound...])
                    segments.append(.js(jsCode))
                    segments.append(.rule(replacePart))
                } else {
                    segments.append(.js(code))
                }
            } else {
                let code = match.numberOfRanges > 1 ? ns.substring(with: match.range(at: 1)) : ""
                segments.append(.webJs(code))
            }
            remaining = ns.substring(from: match.range.location + match.range.length)
        }
        return segments
    }

    private func evaluateRuleText(_ raw: String, content: Any?) -> Any? {
        var rule = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty else { return content }

        // 1. @put:{...}
        rule = extractPutRules(from: rule, content: content)

        // 2. @get / {{ }} 插值
        var hadInterpolation = false
        var interpolated = ""
        let pattern = "@get:\\{[^}]+?\\}|\\{\\{[\\s\\S]*?\\}\\}"
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let ns = rule as NSString
            let matches = regex.matches(in: rule, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                hadInterpolation = true
                interpolated = ""
                var last = rule.startIndex
                for match in matches {
                    guard let range = Range(match.range, in: rule) else { continue }
                    interpolated += rule[last..<range.lowerBound]
                    let token = String(rule[range])
                    if token.lowercased().hasPrefix("@get:") {
                        interpolated += get(String(token.dropFirst(6).dropLast()))
                    } else {
                        interpolated += evaluateTemplateExpression(String(token.dropFirst(2).dropLast(2)), result: content)
                    }
                    last = range.upperBound
                }
                interpolated += rule[last...]
                rule = interpolated
            }
        }

        // 3. 拆分 ##regex##replacement##
        let pieces = rule.components(separatedBy: "##")
        let selector = pieces[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let replaceRegex = pieces.count > 1 ? pieces[1] : ""
        let replacement = pieces.count > 2 ? pieces[2] : ""
        let replaceFirst = pieces.count > 3

        // 纯正则净化规则（选择器为空）：对内容做替换；插值后的 regex 同样走这里
        if selector.isEmpty {
            if !replaceRegex.isEmpty {
                return applyRegex(Self.stringify(content), regex: replaceRegex, replacement: replacement, firstOnly: replaceFirst)
            }
            return hadInterpolation ? rule : content
        }
        // 含 {{ }} / @get 插值的规则：插值后的 selector 直接作为结果（对齐 Android Mode.Regex 的 else -> rule）
        if hadInterpolation {
            return applyRegex(selector, regex: replaceRegex, replacement: replacement, firstOnly: replaceFirst)
        }

        // 3.5 正则分组引用 `$1`/`$2`：内容为正则匹配分组数组时直接替换
        if let groups = content as? [String], selector.range(of: "\\$\\d{1,2}", options: .regularExpression) != nil {
            let filled = Self.substituteGroups(selector, groups: groups)
            return applyRegex(filled, regex: replaceRegex, replacement: replacement, firstOnly: replaceFirst)
        }

        // 3.6 `:` 前缀 allInOne 正则规则（getString 取首个匹配的完整结果）
        if selector.hasPrefix(":") {
            let text = htmlString(from: content) ?? Self.stringify(content)
            let regs = JSoupAnalyzer.splitTopLevel(String(selector.dropFirst()), separators: ["&&"])
            if let groups = regexGetElement(text, regs: regs), let first = groups.first {
                return applyRegex(first, regex: replaceRegex, replacement: replacement, firstOnly: replaceFirst)
            }
            return ""
        }

        // 3.7 JSON 规则中的 `{$.field}` 内嵌插值（如 `https://.../{$.bookId}/{$.chapterId}.html`）
        if isJSONContent(content), selector.contains("{$.") {
            let filled = interpolateJSONRule(selector, content: content)
            return applyRegex(filled, regex: replaceRegex, replacement: replacement, firstOnly: replaceFirst)
        }

        // 4. 选择器求值：显式前缀优先，其次按内容类型分派（与 Android 的 Mode 推断一致）
        let result: Any?
        let prefix = selector.lowercased()
        if prefix.hasPrefix("@json:") || selector.hasPrefix("$") {
            result = evalJSON(selector, content: content)
        } else if prefix.hasPrefix("@xpath:") || selector.hasPrefix("/") {
            result = evalXPath(selector, content: content)
        } else if isJSONContent(content) {
            result = evalJSON(selector, content: content)
        } else {
            result = evalCSS(selector, content: content)
        }
        if let str = result as? String {
            return applyRegex(str, regex: replaceRegex, replacement: replacement, firstOnly: replaceFirst)
        }
        if let list = result as? [String], !replaceRegex.isEmpty {
            return list.map { applyRegex($0, regex: replaceRegex, replacement: replacement, firstOnly: replaceFirst) }
        }
        return result
    }

    /// 把规则里的 `$1`/`$2` 替换为正则分组结果；越界时保留原字面量（与 Android `makeUpRule` 一致）。
    static func substituteGroups(_ rule: String, groups: [String]) -> String {
        guard let re = try? NSRegularExpression(pattern: "\\$\\d{1,2}") else { return rule }
        let ns = rule as NSString
        var out = ""
        var last = 0
        for match in re.matches(in: rule, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let token = ns.substring(with: match.range)
            if let index = Int(token.dropFirst()), index < groups.count {
                out += groups[index]
            } else {
                out += token
            }
            last = match.range.location + match.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// 替换 JSON 规则中所有 `{$.path}` 形式的内嵌字段（平衡花括号，避免字段值里的 `}` 截断）。
    private func interpolateJSONRule(_ rule: String, content: Any?) -> String {
        let chars = Array(rule)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "{", i + 2 < chars.count, chars[i + 1] == "$", chars[i + 2] == "." {
                var depth = 0
                var j = i
                var quote: Character?
                while j < chars.count {
                    let ch = chars[j]
                    if let q = quote {
                        if ch == q { quote = nil }
                    } else if ch == "'" || ch == "\"" {
                        quote = ch
                    } else if ch == "{" {
                        depth += 1
                    } else if ch == "}" {
                        depth -= 1
                        if depth == 0 { break }
                    }
                    j += 1
                }
                if j < chars.count, depth == 0 {
                    let inner = String(chars[(i + 1)..<j])
                    out += getString(inner, content: content)
                    i = j + 1
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    // MARK: - Regex analyzers (AnalyzeByRegex)

    private func regexGetElements(_ input: String, regs: [String]) -> [[String]] {
        guard !regs.isEmpty else { return [] }
        return regexGetElements(input, regs: regs, index: 0)
    }

    private func regexGetElements(_ res: String, regs: [String], index: Int) -> [[String]] {
        guard index < regs.count, let re = try? NSRegularExpression(pattern: regs[index]) else { return [] }
        let ns = res as NSString
        let matches = re.matches(in: res, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [] }
        if index + 1 == regs.count {
            return matches.map { match in
                (0...re.numberOfCaptureGroups).map { group in
                    let range = match.range(at: group)
                    return range.location == NSNotFound ? "" : ns.substring(with: range)
                }
            }
        }
        let joined = matches.map { ns.substring(with: $0.range) }.joined()
        return regexGetElements(joined, regs: regs, index: index + 1)
    }

    private func regexGetElement(_ res: String, regs: [String]) -> [String]? {
        guard !regs.isEmpty else { return nil }
        return regexGetElement(res, regs: regs, index: 0)
    }

    private func regexGetElement(_ res: String, regs: [String], index: Int) -> [String]? {
        guard index < regs.count, let re = try? NSRegularExpression(pattern: regs[index]) else { return nil }
        let ns = res as NSString
        guard let first = re.firstMatch(in: res, range: NSRange(location: 0, length: ns.length)) else { return nil }
        if index + 1 == regs.count {
            return (0...re.numberOfCaptureGroups).map { group in
                let range = first.range(at: group)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
        }
        let joined = re.matches(in: res, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }.joined()
        return regexGetElement(joined, regs: regs, index: index + 1)
    }

    private func extractPutRules(from rule: String, content: Any?) -> String {
        guard let regex = try? NSRegularExpression(pattern: "@put:(\\{[^}]+?\\})", options: [.caseInsensitive]) else { return rule }
        var result = rule
        let ns = rule as NSString
        for match in regex.matches(in: rule, range: NSRange(location: 0, length: ns.length)).reversed() {
            let jsonText = ns.substring(with: match.range(at: 1))
            for (key, valueRule) in Self.parsePutJSON(jsonText) {
                let value = getString(valueRule, content: content ?? self.content)
                put(key, value)
            }
            if let range = Range(match.range, in: result) { result.removeSubrange(range) }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parsePutJSON(_ text: String) -> [(String, String)] {
        // 规范 JSON
        if let data = text.data(using: .utf8), let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return dict.map { ($0.key, JSONPath.stringValue($0.value)) }
        }
        // 非规范：{key:"rule", key2:'rule'}（键可不带引号）
        var out: [(String, String)] = []
        let inner = text.trimmingCharacters(in: CharacterSet(charactersIn: "{} "))
        let regex = try? NSRegularExpression(pattern: "\\s*([\"']?)([\\w\\-]+)\\1\\s*:\\s*(\"((?:[^\"\\\\]|\\\\.)*)\"|'((?:[^'\\\\]|\\\\.)*)')")
        let ns = inner as NSString
        if let matches = regex?.matches(in: inner, range: NSRange(location: 0, length: ns.length)) {
            for m in matches {
                let key = ns.substring(with: m.range(at: 2))
                let valueRange = m.range(at: 4).location != NSNotFound ? m.range(at: 4) : m.range(at: 5)
                let value = ns.substring(with: valueRange).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\'", with: "'")
                out.append((key, value))
            }
        }
        return out
    }

    private func evaluateTemplateExpression(_ expr: String, result: Any?) -> String {
        let trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@") || trimmed.hasPrefix("$.") || trimmed.hasPrefix("$[") || trimmed.hasPrefix("//") || trimmed.hasPrefix("@@") {
            return getString(trimmed, content: result ?? content)
        }
        if let value = evalJS(trimmed, result: result), !(value is NSNull) {
            return Self.stringify(value)
        }
        return get(trimmed)
    }

    // MARK: - Selectors

    private func isJSONContent(_ content: Any?) -> Bool {
        if content is [String: Any] { return true }
        if let arr = content as? [Any], !(arr is [String]) { return true }
        if let text = content as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) ||
                (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
                return true
            }
        }
        return false
    }

    private func htmlRoot(from content: Any?) -> Element? {
        if let doc = content as? Document { return doc }
        if let el = content as? Element { return el }
        if let html = content as? String {
            return JSoupAnalyzer.parse(html, baseUrl: baseUrl)
        }
        return nil
    }

    private func evalCSS(_ rule: String, content: Any?) -> Any? {
        guard let root = htmlRoot(from: content) else { return nil }
        var r = rule
        if r.lowercased().hasPrefix("@css:") { r = String(r.dropFirst(5)) }
        else if r.hasPrefix("@@") { r = String(r.dropFirst(2)) }
        return JSoupAnalyzer.stringList(r, root: root)
    }

    private func evalXPath(_ rule: String, content: Any?) -> Any? {
        guard let html = htmlString(from: content) else { return nil }
        var r = rule
        if r.lowercased().hasPrefix("@xpath:") { r = String(r.dropFirst(7)) }
        let alternatives = JSoupAnalyzer.splitTopLevel(r, separators: ["||"])
        for alt in alternatives {
            let andParts = JSoupAnalyzer.splitTopLevel(alt, separators: ["&&"])
            var collected: [String] = []
            for part in andParts {
                collected.append(contentsOf: XPathAnalyzer.stringList(part, html: html, baseUrl: baseUrl))
            }
            if !collected.isEmpty { return collected }
        }
        return []
    }

    private func evalJSON(_ rule: String, content: Any?) -> Any? {
        var json: Any?
        if let dict = content as? [String: Any] { json = dict }
        else if let arr = content as? [Any] { json = arr }
        else if let html = content as? String, let data = html.data(using: .utf8) {
            json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        }
        guard let json else { return nil }
        var path = rule
        if path.lowercased().hasPrefix("@json:") { path = String(path.dropFirst(6)) }
        let alternatives = JSoupAnalyzer.splitTopLevel(path, separators: ["||"])
        for alt in alternatives {
            let andParts = JSoupAnalyzer.splitTopLevel(alt, separators: ["&&"])
            var collected: [String] = []
            for part in andParts {
                let values = JSONPath.evaluate(part, on: json)
                collected.append(contentsOf: values.map { Self.stringify($0) }.filter { !$0.isEmpty })
            }
            if !collected.isEmpty { return collected }
        }
        return []
    }

    private func htmlString(from content: Any?) -> String? {
        if let s = content as? String { return s }
        if let doc = content as? Document { return try? doc.outerHtml() }
        if let el = content as? Element { return try? el.outerHtml() }
        return nil
    }

    // MARK: - JS

    public func evalJS(_ script: String, result: Any? = nil) -> Any? {
        guard let runtime = resolveRuntime() else { return nil }
        var bindings: [String: Any] = [:]
        bindings["java"] = NSNull() // 已由 prelude 提供，占位避免未定义
        bindings["result"] = result ?? NSNull()
        bindings["src"] = content ?? NSNull()
        bindings["baseUrl"] = baseUrl ?? ""
        bindings["nextChapterUrl"] = nextChapterUrl ?? ""
        bindings["fromBookInfo"] = fromBookInfo
        if let source { bindings["source"] = Self.sourceDictionary(source) }
        if let rssSource { bindings["source"] = Self.rssSourceDictionary(rssSource) }
        if let rssArticle { bindings["rssArticle"] = Self.rssArticleDictionary(rssArticle) }
        if let book { bindings["book"] = Self.bookDictionary(book) }
        if let chapter {
            bindings["chapter"] = Self.chapterDictionary(chapter)
            bindings["title"] = chapter.title
            bindings["index"] = chapter.index
            bindings["gInt"] = 0
        }
        if let page { bindings["page"] = page }
        for (k, v) in localBindings { bindings[k] = v }
        // java 不能覆盖 prelude 的全局对象
        bindings.removeValue(forKey: "java")
        return runtime.evaluateSync(script, bindings: bindings)
    }

    private func resolveRuntime() -> JSRuntime? {
        if let jsRuntime { return jsRuntime }
        guard let runtime = jsRuntimeProvider?() else { return nil }
        jsRuntime = runtime
        return runtime
    }

    static func sourceDictionary(_ s: BookSource) -> [String: Any] {
        var d: [String: Any] = [
            "bookSourceUrl": s.bookSourceUrl,
            "bookSourceName": s.bookSourceName,
            "bookSourceGroup": s.bookSourceGroup ?? "",
            "bookSourceType": s.bookSourceType.rawValue,
            "bookSourceComment": s.bookSourceComment ?? "",
            "enabled": s.enabled,
            "enabledExplore": s.enabledExplore,
            "header": s.header ?? "",
            "loginUrl": s.loginUrl ?? "",
            "jsLib": s.jsLib ?? "",
            "variableComment": s.variableComment ?? ""
        ]
        d["bookSourceName"] = s.bookSourceName
        return d
    }

    /// RSS 订阅源对 JS 暴露的字段（同时兼容书源字段名，便于 `source.getLoginInfo()` 等包装函数复用）。
    public static func rssSourceDictionary(_ s: RssSource) -> [String: Any] {
        [
            "sourceUrl": s.sourceUrl, "sourceName": s.sourceName, "sourceGroup": s.sourceGroup ?? "",
            "sourceIcon": s.sourceIcon ?? "", "sourceComment": s.sourceComment ?? "", "enabled": s.enabled,
            "header": s.header ?? "", "loginUrl": s.loginUrl ?? "", "jsLib": s.jsLib ?? "",
            "variableComment": s.variableComment ?? "", "type": s.type, "singleUrl": s.singleUrl,
            "sortUrl": s.sortUrl ?? "", "enableJs": s.enableJs, "loadWithBaseUrl": s.loadWithBaseUrl,
            // 兼容书源键名（`__wrapSource` 的 getKey/getVariable/getLoginInfo/getLoginHeader 依赖 bookSourceUrl）
            "bookSourceUrl": s.sourceUrl, "bookSourceName": s.sourceName,
            "bookSourceGroup": s.sourceGroup ?? "", "bookSourceComment": s.sourceComment ?? ""
        ]
    }

    static func rssArticleDictionary(_ a: RssArticle) -> [String: Any] {
        [
            "origin": a.origin, "sort": a.sort, "title": a.title, "order": a.order, "link": a.link,
            "pubDate": a.pubDate ?? "", "description": a.description ?? "", "content": a.content ?? "",
            "image": a.image ?? "", "group": a.group, "read": a.read, "variable": a.variable ?? "",
            "type": a.type, "durPos": a.durPos
        ]
    }

    static func bookDictionary(_ b: Book) -> [String: Any] {
        [
            "name": b.name, "author": b.author, "bookUrl": b.bookUrl, "origin": b.origin,
            "originName": b.originName, "kind": b.kind ?? "", "intro": b.intro ?? "",
            "coverUrl": b.coverUrl ?? "", "tocUrl": b.tocUrl, "variable": b.variable ?? "",
            "durChapterIndex": b.durChapterIndex, "durChapterPos": b.durChapterPos
        ]
    }

    static func chapterDictionary(_ c: BookChapter) -> [String: Any] {
        ["title": c.title, "url": c.url, "index": c.index, "bookUrl": c.bookUrl, "baseUrl": c.baseUrl ?? ""]
    }

    // MARK: - Helpers

    static func stringify(_ value: Any?) -> String {
        guard let value else { return "" }
        switch value {
        case let s as String: return s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            if n.doubleValue == n.doubleValue.rounded() && abs(n.doubleValue) < 1e15 { return String(format: "%.0f", n.doubleValue) }
            return n.stringValue
        case let d as Double:
            if d == d.rounded() && abs(d) < 1e15 { return String(format: "%.0f", d) }
            return String(d)
        case let arr as [Any]:
            return arr.map { stringify($0) }.joined(separator: "\n")
        case let dict as [String: Any]:
            return JSONPath.stringValue(dict)
        default:
            return "\(value)"
        }
    }

    static func unescapeHTML(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: "&nbsp;", with: " ")
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        s = s.replacingOccurrences(of: "&lt;", with: "<")
        s = s.replacingOccurrences(of: "&gt;", with: ">")
        s = s.replacingOccurrences(of: "&quot;", with: "\"")
        s = s.replacingOccurrences(of: "&#39;", with: "'")
        s = s.replacingOccurrences(of: "&apos;", with: "'")
        // 数字实体
        if let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            let ns = s as NSString
            var output = ""
            var last = 0
            for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                output += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let hex = ns.substring(with: m.range(at: 1)) == "x"
                let num = ns.substring(with: m.range(at: 2))
                if let code = UInt32(num, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                    output.append(Character(scalar))
                }
                last = m.range.location + m.range.length
            }
            output += ns.substring(from: last)
            s = output
        }
        return s
    }

    private func applyRegex(_ input: String, regex: String, replacement: String, firstOnly: Bool) -> String {
        guard !regex.isEmpty else { return input }
        guard let re = try? NSRegularExpression(pattern: regex) else { return input }
        let ns = input as NSString
        if firstOnly {
            guard let match = re.firstMatch(in: input, range: NSRange(location: 0, length: ns.length)) else { return "" }
            let matched = ns.substring(with: match.range)
            let mns = matched as NSString
            if let m = re.firstMatch(in: matched, range: NSRange(location: 0, length: mns.length)) {
                return re.replacementString(for: m, in: matched, offset: 0, template: replacement)
            }
            return matched
        }
        return re.stringByReplacingMatches(in: input, range: NSRange(location: 0, length: ns.length), withTemplate: replacement)
    }
}
