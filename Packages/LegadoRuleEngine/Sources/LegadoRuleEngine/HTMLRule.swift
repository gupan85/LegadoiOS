import Foundation
import SwiftSoup
import Fuzi

enum HTMLRuleError: Error, LocalizedError {
    case invalidXPath(String)
    var errorDescription: String? {
        switch self { case .invalidXPath(let r): "XPath 解析失败：\(r)" }
    }
}

/// JSoup/CSS 规则解析：支持 `tag.li.0@tag.a@href`、`class.foo@text`、`id.list@html`、`children.0@text` 等 Legado 常用写法。
/// 语义对齐 Android `AnalyzeByJSoup`：
/// - `@` 分隔各段，除最后一段外都是选择器；最后一段固定是访问器（text/ownText/textNodes/html/all 或属性名）。
/// - 没有 `@` 时整条规则就是访问器（如 `text`、`href`）。
/// - 列表规则（`elements`）里每个 `@` 段都是选择器；`&&` 并集、`||` 取首个非空、`%%` 按下标交叉。
enum JSoupAnalyzer {
    private static let accessors: Set<String> = ["text", "textNodes", "ownText", "html", "all", "outerHtml"]

    static func parse(_ html: String, baseUrl: String? = nil) -> Document {
        (try? SwiftSoup.parse(html, baseUrl ?? "")) ?? Document("")
    }

    /// XPath 命中的节点转成 SwiftSoup Element，供后续 `text`/`href`/`@` 规则复用。
    static func element(fromXML xml: String, baseUrl: String? = nil) -> Element? {
        guard let doc = try? SwiftSoup.parseBodyFragment(xml, baseUrl ?? "") else { return nil }
        return doc.body()?.children().first()
    }

    static func stringList(_ rule: String, root: Element) -> [String] {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [root.data().trimmingCharacters(in: .whitespacesAndNewlines)] }
        let alternatives = splitTopLevel(trimmed, separators: ["||"])
        for alt in alternatives {
            let result = evaluateGroup(alt, root: root)
            if !result.isEmpty { return result }
        }
        return []
    }

    /// 处理一组不含 `||` 的规则：`&&` 并集，`%%` 按下标交叉。
    private static func evaluateGroup(_ group: String, root: Element) -> [String] {
        if hasTopLevel(group, separator: "%%") {
            let parts = splitTopLevel(group, separators: ["%%"])
            let lists = parts.map { part -> [String] in
                splitTopLevel(part, separators: ["&&"]).flatMap { evaluateSingle($0, root: root) }
            }
            guard let first = lists.first else { return [] }
            var out: [String] = []
            for index in first.indices {
                for list in lists where index < list.count {
                    out.append(list[index])
                }
            }
            return out
        }
        let andParts = splitTopLevel(group, separators: ["&&"])
        var collected: [String] = []
        for part in andParts {
            collected.append(contentsOf: evaluateSingle(part, root: root))
        }
        return collected
    }

    static func elements(_ rule: String, root: Element) -> [Element] {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [root] }
        let alternatives = splitTopLevel(trimmed, separators: ["||"])
        var result: [Element] = []
        for alt in alternatives {
            let andParts = splitTopLevel(alt, separators: ["&&"])
            var groupResult: [Element] = []
            for part in andParts {
                // 列表规则中每个 @ 段都是选择器，不存在“最后一个访问器”的语义
                let chain = splitAtSign(part)
                var current: [Element] = [root]
                for segment in chain {
                    current = current.flatMap { selectChain(segment, root: $0) }
                    if current.isEmpty { break }
                }
                groupResult.append(contentsOf: current)
            }
            if !groupResult.isEmpty {
                result.append(contentsOf: groupResult)
                if alternatives.count > 1 { return result }
            }
        }
        return result
    }

    /// 解析 `@` 链：`class.foo.0@tag.a@href` -> selectors [class.foo.0, tag.a], accessor href。
    /// 无 `@` 时（如 `text`、`href`）整条规则作为访问器作用在根元素上。
    private static func evaluateSingle(_ raw: String, root: Element) -> [String] {
        let rule = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if rule.isEmpty { return [] }
        let parts = splitAtSign(rule)
        if parts.isEmpty { return [] }
        let accessor: String
        let selectors: [String]
        if parts.count == 1 {
            let single = parts[0]
            if isAccessorLike(single) {
                accessor = single
                selectors = []
            } else {
                // 无 @ 的 CSS 选择器（如 `#list > .item h3`）：默认取文本
                accessor = "text"
                selectors = [single]
            }
        } else {
            accessor = parts[parts.count - 1]
            selectors = Array(parts.dropLast())
        }
        var elements: [Element] = [root]
        for part in selectors {
            var next: [Element] = []
            for el in elements { next.append(contentsOf: selectChain(part, root: el)) }
            elements = next
            if elements.isEmpty { return [] }
        }
        return extract(elements, accessor: accessor)
    }

    private static func extract(_ elements: [Element], accessor: String) -> [String] {
        switch accessor {
        case "text":
            return elements.compactMap { try? $0.text() }.filter { !$0.isEmpty }
        case "ownText":
            return elements.map { $0.ownText() }.filter { !$0.isEmpty }
        case "textNodes":
            return elements.compactMap { element in
                let texts = element.textNodes().map { $0.text().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                return texts.isEmpty ? nil : texts.joined(separator: "\n")
            }
        case "html":
            let html = elements.map { element -> String in
                guard let copy = element.copy() as? Element else { return (try? element.outerHtml()) ?? "" }
                _ = try? copy.select("script").remove()
                _ = try? copy.select("style").remove()
                return (try? copy.outerHtml()) ?? ""
            }.joined()
            return html.isEmpty ? [] : [html]
        case "all", "outerHtml":
            let html = elements.map { (try? $0.outerHtml()) ?? "" }.joined()
            return html.isEmpty ? [] : [html]
        default:
            var out: [String] = []
            for element in elements {
                let value = (try? element.attr(accessor)) ?? ""
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                if out.contains(value) { continue }
                out.append(value)
            }
            return out
        }
    }

    private static func isAccessorLike(_ s: String) -> Bool {
        if accessors.contains(s) { return true }
        guard let first = s.first, first.isLetter || first == "_" else { return false }
        return s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ":" }
    }

    private static func splitAtSign(_ rule: String) -> [String] {
        // 仅当 @ 不在引号/方括号内时切分
        var parts: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        for ch in rule {
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
                continue
            }
            if ch == "'" || ch == "\"" { quote = ch; current.append(ch); continue }
            if ch == "[" || ch == "(" { depth += 1; current.append(ch); continue }
            if ch == "]" || ch == ")" { depth -= 1; current.append(ch); continue }
            if ch == "@" && depth == 0 {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else { current.append(ch) }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { parts.append(tail) }
        return parts.filter { !$0.isEmpty }
    }

    /// 解析单段选择器（如 `class.foo.0`、`tag.li.-1`、`children`、`.css`、`li > a`、`tag.tr!0`、`dd!0:1:2`、`li[1:-1]`、`a[1,3]`）。
    static func selectChain(_ raw: String, root: Element) -> [Element] {
        let rule = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty else { return [] }
        let parsed = parseIndexSpec(rule)
        let base = parsed.base
        guard !base.isEmpty else { return [] }
        var result: [Element]
        if base == "children" {
            result = root.children().array()
        } else if base.hasPrefix("class.") {
            let name = String(base.dropFirst(6))
            result = ((try? root.getElementsByClass(name))?.array()) ?? []
        } else if base.hasPrefix("tag.") {
            let name = String(base.dropFirst(4))
            result = ((try? root.getElementsByTag(name))?.array()) ?? []
        } else if base.hasPrefix("id.") {
            let name = String(base.dropFirst(3))
            result = ((try? root.select("#\(name)"))?.array()) ?? []
        } else if base.hasPrefix("text.") {
            let name = String(base.dropFirst(5))
            result = ((try? root.getElementsContainingOwnText(name))?.array()) ?? []
        } else if base.hasPrefix(".") || base.hasPrefix("#") || base.contains(">") || base.contains(" ") || base.contains("[") || base == "*" {
            result = ((try? root.select(base))?.array()) ?? []
        } else {
            // 裸标签名（如 `a`、`li`）或复杂 CSS 伪类（如 `span:eq(1)`）
            result = ((try? root.select(base))?.array()) ?? []
        }
        guard !result.isEmpty else { return [] }
        guard let spec = parsed.spec else { return result }
        let len = result.count
        var selected: [Int] = []
        for token in spec.tokens {
            switch token {
            case .single(let rawIndex):
                let real = rawIndex < 0 ? len + rawIndex : rawIndex
                if real >= 0 && real < len && !selected.contains(real) { selected.append(real) }
            case .range(let rawStart, let rawEnd, let rawStep):
                var start = rawStart ?? 0
                if start < 0 { start += len }
                var end = rawEnd ?? (len - 1)
                if end < 0 { end += len }
                if (start < 0 && end < 0) || (start >= len && end >= len) { continue }
                start = max(0, min(len - 1, start))
                end = max(0, min(len - 1, end))
                if start == end {
                    if !selected.contains(start) { selected.append(start) }
                    continue
                }
                let step: Int
                if rawStep > 0 { step = rawStep }
                else if -rawStep < len { step = rawStep + len }
                else { step = 1 }
                if step > 0 {
                    var i = start
                    while i <= end { if !selected.contains(i) { selected.append(i) }; i += step }
                } else if step < 0 {
                    var i = start
                    while i >= end { if !selected.contains(i) { selected.append(i) }; i += step }
                }
            }
        }
        if spec.negate {
            let excluded = Set(selected)
            selected = (0..<len).filter { !excluded.contains($0) }
        }
        return selected.map { result[$0] }
    }

    private struct IndexSpec {
        var base: String
        var negate: Bool
        var tokens: [IndexToken]
    }

    private enum IndexToken {
        case single(Int)
        case range(Int?, Int?, Int)
    }

    /// 解析尾部索引语法；无索引时 `spec` 为 nil。
    /// - 方括号：`[1]`、`[-1]`、`[1,3]`、`[1:-1]`、`[0:10:2]`、`[!0,2]`（`!` 开头表示排除）
    /// - 旧写法：`.0`、`.-1`、`.0:2`、`!0`、`!0:1:2`（`!` 排除）
    private static func parseIndexSpec(_ raw: String) -> (base: String, spec: IndexSpec?) {
        let chars = Array(raw)
        if chars.last == "]", let open = raw.lastIndex(of: "[") {
            let inside = String(raw[raw.index(after: open)..<raw.index(before: raw.endIndex)])
            let trimmed = inside.trimmingCharacters(in: .whitespaces)
            let numericPattern = "^!?(?:-?\\d*(?::-?\\d*(?::-?\\d+)?)?)(?:\\s*,\\s*!?-?\\d*(?::-?\\d*(?::-?\\d+)?)?)*$"
            if trimmed.range(of: numericPattern, options: .regularExpression) != nil, trimmed.contains(where: { $0.isNumber }) {
                let negate = trimmed.hasPrefix("!")
                let body = negate ? String(trimmed.dropFirst()) : trimmed
                var tokens: [IndexToken] = []
                for tokenRaw in body.split(separator: ",") {
                    let token = tokenRaw.trimmingCharacters(in: .whitespaces)
                    if token.contains(":") {
                        let parts = token.split(separator: ":", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
                        let start = parts.count > 0 ? Int(parts[0]) : nil
                        let end = parts.count > 1 ? Int(parts[1]) : nil
                        let step = parts.count > 2 ? (Int(parts[2]) ?? 1) : 1
                        tokens.append(.range(start, end, step))
                    } else if let n = Int(token) {
                        tokens.append(.single(n))
                    }
                }
                let base = String(raw[..<open]).trimmingCharacters(in: .whitespaces)
                return (base, IndexSpec(base: base, negate: negate, tokens: tokens))
            }
        }
        if let regex = try? NSRegularExpression(pattern: "^(.*?)([.!])(-?\\d+(?::-?\\d+)*)$") {
            let ns = raw as NSString
            if let match = regex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) {
                let base = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                let sep = ns.substring(with: match.range(at: 2))
                let list = ns.substring(with: match.range(at: 3))
                if !base.isEmpty {
                    let numbers = list.split(separator: ":").compactMap { Int($0) }
                    let tokens = numbers.map { IndexToken.single($0) }
                    return (base, IndexSpec(base: base, negate: sep == "!", tokens: tokens))
                }
            }
        }
        return (raw, nil)
    }

    private static func hasTopLevel(_ s: String, separator: String) -> Bool {
        splitTopLevel(s, separators: [separator]).count > 1
    }

    static func splitTopLevel(_ s: String, separators: [String]) -> [String] {
        var result: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
                i += 1
                continue
            }
            if ch == "'" || ch == "\"" { quote = ch; current.append(ch); i += 1; continue }
            if ch == "[" || ch == "(" { depth += 1; current.append(ch); i += 1; continue }
            if ch == "]" || ch == ")" { depth -= 1; current.append(ch); i += 1; continue }
            if depth == 0, let sep = separators.first(where: { sep in
                let sepChars = Array(sep)
                return i + sepChars.count <= chars.count && Array(chars[i..<(i + sepChars.count)]) == sepChars
            }) {
                result.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
                i += sep.count
                continue
            }
            current.append(ch)
            i += 1
        }
        result.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        return result.filter { !$0.isEmpty }
    }
}

/// XPath 解析（Fuzi / libxml2）。规则里的 `//div[@class="x"]/text()`、`//a/@href` 等均可处理。
enum XPathAnalyzer {
    static func stringList(_ rule: String, html: String, baseUrl: String? = nil) -> [String] {
        guard let doc = try? HTMLDocument(string: html, encoding: .utf8) else { return [] }
        let nodes = doc.xpath(rule)
        var out: [String] = []
        for node in nodes {
            let value: String
            if rule.hasSuffix("/@") || rule.contains("/@") {
                value = node.stringValue
            } else {
                value = node.stringValue
            }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { out.append(trimmed) }
        }
        return out
    }

    static func elements(_ rule: String, html: String) -> [Fuzi.XMLElement] {
        guard let doc = try? HTMLDocument(string: html, encoding: .utf8) else { return [] }
        return Array(doc.xpath(rule))
    }

    /// XPath 节点直接转成 SwiftSoup Element；必须在 Fuzi 文档存活期间完成（XMLElement.document 是 unowned）。
    static func soupElements(_ rule: String, html: String, baseUrl: String? = nil) -> [Element] {
        guard let doc = try? HTMLDocument(string: html, encoding: .utf8) else { return [] }
        var out: [Element] = []
        for node in doc.xpath(rule) {
            let xml = node.rawXML
            if let element = JSoupAnalyzer.element(fromXML: xml, baseUrl: baseUrl) {
                out.append(element)
            }
        }
        return out
    }
}
