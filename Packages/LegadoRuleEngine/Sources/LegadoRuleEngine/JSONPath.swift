import Foundation

/// Legado 常用的 JSONPath 子集：`$.a.b`、`$..a`、`[*]`、`[n]`、`[-n]`、`[a,b]`、`[start:end]`、`['key']`、`[?(@.k == 'v')]`。
/// 目标不是完整 RFC 9535，而是覆盖书源规则里实际出现的写法。
public enum JSONPath {
    public static func evaluate(_ rawPath: String, on json: Any) -> [Any] {
        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty { return [json] }
        if path.hasPrefix("$") { path.removeFirst() }
        else if path.hasPrefix("@") { path.removeFirst() }
        // 兼容 `@Json:` 已被剥离，剩下 `data.list` 这类写法
        if path.hasPrefix(".") { /* keep */ } else if !path.hasPrefix("[") {
            path = "." + path
        }
        var current: [Any] = [json]
        var index = path.startIndex
        while index < path.endIndex {
            let ch = path[index]
            if ch == "." {
                if path.index(after: index) < path.endIndex, path[path.index(after: index)] == "." {
                    // recursive descent
                    index = path.index(index, offsetBy: 2)
                    let key = readIdentifier(path, &index)
                    if key == "*" {
                        current = current.flatMap { allValues(in: $0) }
                    } else if key.isEmpty {
                        current = current.flatMap { allValues(in: $0) }
                    } else {
                        current = current.flatMap { recursiveValues(forKey: key, in: $0) }
                    }
                } else {
                    index = path.index(after: index)
                    let key = readIdentifier(path, &index)
                    if key == "*" {
                        current = current.flatMap { collectionValues($0) }
                    } else if !key.isEmpty {
                        current = current.compactMap { dict in (dict as? [String: Any])?[key] }
                    }
                }
            } else if ch == "[" {
                guard let close = findClosingBracket(path, from: index) else { break }
                let content = String(path[path.index(after: index)..<close]).trimmingCharacters(in: .whitespaces)
                current = applyBracket(content, to: current)
                index = path.index(after: close)
            } else {
                // 裸 key
                let key = readIdentifier(path, &index)
                if !key.isEmpty { current = current.compactMap { ($0 as? [String: Any])?[key] } }
                else { index = path.index(after: index) }
            }
        }
        return current
    }

    public static func stringValue(_ value: Any?) -> String {
        guard let value else { return "" }
        switch value {
        case let s as String: return s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            if n.doubleValue == n.doubleValue.rounded() && abs(n.doubleValue) < 1e15 { return String(n.int64Value) }
            return n.stringValue
        case let d as [String: Any]:
            if JSONSerialization.isValidJSONObject(d), let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]),
               let s = String(data: data, encoding: .utf8) { return s }
            return "\(d)"
        case let a as [Any]:
            if JSONSerialization.isValidJSONObject(a), let data = try? JSONSerialization.data(withJSONObject: a),
               let s = String(data: data, encoding: .utf8) { return s }
            return "\(a)"
        default: return "\(value)"
        }
    }

    private static func readIdentifier(_ s: String, _ index: inout String.Index) -> String {
        var out = ""
        while index < s.endIndex {
            let ch = s[index]
            if ch == "." || ch == "[" { break }
            out.append(ch)
            index = s.index(after: index)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func findClosingBracket(_ s: String, from open: String.Index) -> String.Index? {
        var depth = 0
        var quote: Character?
        var i = open
        while i < s.endIndex {
            let ch = s[i]
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "'" || ch == "\"" {
                quote = ch
            } else if ch == "[" {
                depth += 1
            } else if ch == "]" {
                depth -= 1
                if depth == 0 { return i }
            }
            i = s.index(after: i)
        }
        return nil
    }

    private static func collectionValues(_ value: Any) -> [Any] {
        if let arr = value as? [Any] { return arr }
        if let dict = value as? [String: Any] { return Array(dict.values) }
        return []
    }

    private static func allValues(in value: Any) -> [Any] {
        var out: [Any] = [value]
        if let dict = value as? [String: Any] {
            for v in dict.values { out.append(contentsOf: allValues(in: v)) }
        } else if let arr = value as? [Any] {
            for v in arr { out.append(contentsOf: allValues(in: v)) }
        }
        return out
    }

    private static func recursiveValues(forKey key: String, in value: Any) -> [Any] {
        var out: [Any] = []
        if let dict = value as? [String: Any] {
            if let v = dict[key] { out.append(v) }
            for v in dict.values { out.append(contentsOf: recursiveValues(forKey: key, in: v)) }
        } else if let arr = value as? [Any] {
            for v in arr { out.append(contentsOf: recursiveValues(forKey: key, in: v)) }
        }
        return out
    }

    private static func applyBracket(_ content: String, to current: [Any]) -> [Any] {
        if content == "*" { return current.flatMap { collectionValues($0) } }
        if content.hasPrefix("?") { return current.flatMap { filter($0, expression: content) } }
        if content.hasPrefix("'") || content.hasPrefix("\"") {
            let key = content.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            return current.compactMap { ($0 as? [String: Any])?[key] }
        }
        if content.contains(":") {
            let parts = content.split(separator: ":", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
            return current.flatMap { value -> [Any] in
                guard let arr = value as? [Any] else { return [] }
                let count = arr.count
                var start = parts.first.flatMap { Int($0) } ?? 0
                var end = parts.count > 1 ? (Int(parts[1]) ?? count) : count
                let step = parts.count > 2 ? (Int(parts[2]) ?? 1) : 1
                if start < 0 { start += count }
                if end < 0 { end += count }
                start = max(0, min(count, start)); end = max(0, min(count, end))
                guard step != 0 else { return [] }
                var out: [Any] = []
                var i = start
                if step > 0 { while i < end { out.append(arr[i]); i += step } }
                else { while i > end { out.append(arr[i]); i += step } }
                return out
            }
        }
        if content.contains(",") {
            let indices = content.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return current.flatMap { value -> [Any] in
                guard let arr = value as? [Any] else { return [] }
                return indices.compactMap { idx in
                    let real = idx < 0 ? idx + arr.count : idx
                    return real >= 0 && real < arr.count ? arr[real] : nil
                }
            }
        }
        if let idx = Int(content) {
            return current.compactMap { value -> Any? in
                guard let arr = value as? [Any] else { return nil }
                let real = idx < 0 ? idx + arr.count : idx
                return real >= 0 && real < arr.count ? arr[real] : nil
            }
        }
        return []
    }

    /// 支持 `[?(@.key == 'value')]`、`!=`、`> < >= <=` 与 truthy 判断。
    private static func filter(_ value: Any, expression: String) -> [Any] {
        guard let arr = value as? [Any] else { return [] }
        var expr = expression
        if expr.hasPrefix("?(") && expr.hasSuffix(")") { expr = String(expr.dropFirst(2).dropLast()) }
        else if expr.hasPrefix("?") { expr = String(expr.dropFirst()) }
        expr = expr.trimmingCharacters(in: .whitespaces)
        if expr.hasPrefix("@") { expr.removeFirst() }
        if expr.hasPrefix(".") { expr.removeFirst() }

        let operators = ["==", "!=", ">=", "<=", ">", "<"]
        var op: String?
        var lhs = expr
        var rhs = ""
        for candidate in operators {
            if let range = expr.range(of: " && ") ?? expr.range(of: " || ") {
                // 暂不支持组合条件，取第一段
                _ = range
            }
            if let range = expr.range(of: candidate) {
                op = candidate
                lhs = String(expr[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                rhs = String(expr[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        rhs = rhs.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        return arr.filter { item in
            let value = JSONPath.evaluate("$." + lhs, on: item).first
            guard let op else {
                if let b = value as? Bool { return b }
                return value != nil && !(value is NSNull)
            }
            let lhsString = JSONPath.stringValue(value)
            switch op {
            case "==": return lhsString == rhs
            case "!=": return lhsString != rhs
            case ">", ">=", "<", "<=":
                guard let l = Double(lhsString), let r = Double(rhs) else { return false }
                switch op {
                case ">": return l > r
                case ">=": return l >= r
                case "<": return l < r
                default: return l <= r
                }
            default: return false
        }
    }
}
}
