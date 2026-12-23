import Foundation

/// 对齐 Android `HtmlFormatter` / `BookHelp` / `StringUtils` 的文本净化与格式化工具。
public enum HtmlFormatter {
    private static let wrapHtmlRegex = "</?(?:div|p|br|hr|h\\d|article|dd|dl)[^>]*>"
    private static let commentRegex = "<!--[^>]*-->"
    private static let otherHtmlRegex = "</?[a-zA-Z]+(?=[ >])[^<>]*>"
    private static let notImgHtmlRegex = "</?(?!img)[a-zA-Z]+(?=[ >])[^<>]*>"
    // 注意：ICU 的 \\s 包含全角空格 U+3000，这里显式使用 ASCII 空白集合以对齐 Java 行为
    private static let indent1Regex = "[ \\t\\r\\n\\f]*\\n+[ \\t\\r\\n\\f]*"
    private static let indent2Regex = "^[\\n \\t\\r\\f]+"
    private static let lastRegex = "[\\n \\t\\r\\f]+$"
    private static let scriptStyleRegex = "(?is)<script[\\s\\S]*?</script>|<style[\\s\\S]*?</style>"

    public static func format(_ html: String?) -> String {
        formatText(html, otherRegex: otherHtmlRegex, paragraphIndent: "　　")
    }

    public static func formatIntro(_ html: String?) -> String {
        formatText(html, otherRegex: otherHtmlRegex, paragraphIndent: "")
    }

    private static func formatText(_ html: String?, otherRegex: String, paragraphIndent: String) -> String {
        guard var text = html else { return "" }
        text = text.replacingOccurrences(of: "\\r\\n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "\n")
        text = replace(text, scriptStyleRegex, "")
        text = replace(text, "(&nbsp;)+", " ")
        text = replace(text, "(&ensp;|&emsp;)", " ")
        text = replace(text, "(&thinsp;|&zwnj;|&zwj;|\u{2009}|\u{200C}|\u{200D})", "")
        text = replace(text, wrapHtmlRegex, "\n")
        text = replace(text, commentRegex, "")
        text = replace(text, otherRegex, "")
        text = replace(text, indent2Regex, "")
        text = replace(text, indent1Regex, "\n\(paragraphIndent)")
        if !paragraphIndent.isEmpty, !text.isEmpty {
            text = paragraphIndent + text
        }
        text = replace(text, lastRegex, "")
        return text
    }

    /// 保留 `<img>` 的净化格式化：正文规则用（对应 Android `formatKeepImg`）。
    public static func formatKeepImg(_ html: String?, baseUrl: String? = nil) -> String {
        guard let html else { return "" }
        var text = formatText(html, otherRegex: notImgHtmlRegex, paragraphIndent: "　　")
        // 处理 src / data-src / data-original 等懒加载属性，并把相对地址绝对化
        let pattern = "<img[^>]*?\\s(?:data-src|data-original|data-lazy-src|src)\\s*=\\s*['\"]([^'\">]+)['\"][^>]*>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let full = ns.substring(with: match.range)
            let src = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let absolute = baseUrl.map { AnalyzeUrl.resolve(src, baseUrl: $0) } ?? src
            let replacement = "<img src=\"\(absolute)\">"
            if let range = Range(match.range, in: text) {
                text.replaceSubrange(range, with: replacement)
            }
            _ = full
        }
        return text
    }

    /// 正文文本净化：去标签、保留 `<img>`，转成纯文本 + 图片占位标签。
    public static func formatContent(_ html: String?, baseUrl: String? = nil) -> String {
        guard let html else { return "" }
        let kept = formatKeepImg(html, baseUrl: baseUrl)
        return kept.replacingOccurrences(of: "\r\n", with: "\n")
    }

    public static func wordCountFormat(_ text: String?) -> String {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return "" }
        if let words = Int(raw), words > 0 {
            if words > 10000 {
                let value = Double(words) / 10000.0
                let formatted = String(format: "%.1f", value)
                return (formatted.hasSuffix(".0") ? String(formatted.dropLast(2)) : formatted) + "万字"
            }
            return "\(words)字"
        }
        return raw
    }

    public static func formatBookName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return replace(trimmed, "\\s+作\\s*者.*|\\s+\\S+\\s+著", "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func formatBookAuthor(_ author: String) -> String {
        let trimmed = author.trimmingCharacters(in: .whitespacesAndNewlines)
        return replace(trimmed, "^\\s*作\\s*者[:：\\s]+|\\s+著", "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replace(_ text: String, _ pattern: String, _ replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let ns = text as NSString
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: replacement)
    }
}
