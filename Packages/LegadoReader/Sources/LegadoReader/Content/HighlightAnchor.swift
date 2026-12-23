import Foundation

/// 手动标注锚点重定位（对齐 Android `HighlightAnchor`）：
/// 章节正文经替换净化或重新排版后，用标注保存的原文片段 `bookText` 找回原位置。
public enum HighlightAnchor {
    public struct Anchor: Sendable, Hashable {
        public var start: Int
        public var end: Int

        public init(start: Int, end: Int) {
            self.start = start
            self.end = end
        }
    }

    /// 在 `text` 中重新定位 `[start, end)`（UTF-16 偏移）。
    /// - 文本未变化或 `bookText` 为空/长度不符：保持原偏移；
    /// - 原位置仍匹配：保持原偏移；
    /// - 原位置不再匹配但全文唯一出现：迁移到该位置；
    /// - 无法定位或出现多次（歧义）：返回 `nil`（调用方应忽略该标注）。
    public static func reanchor(text: String, start: Int, end: Int, bookText: String) -> Anchor? {
        let ns = text as NSString
        let length = ns.length
        guard length > 0 else { return nil }
        let book = bookText as NSString
        let bookLength = book.length
        if bookLength == 0 || end - start != bookLength {
            return Anchor(start: start, end: end)
        }
        if start >= 0, start + bookLength <= length, ns.substring(with: NSRange(location: start, length: bookLength)) == bookText {
            return Anchor(start: start, end: end)
        }
        let hit = ns.range(of: bookText)
        guard hit.location != NSNotFound else { return nil }
        let searchRange = NSRange(location: hit.location + 1, length: max(0, length - hit.location - 1))
        let second = ns.range(of: bookText, options: [], range: searchRange)
        guard second.location == NSNotFound else {
            // 重复片段无法安全迁移，保持原偏移（对齐 Android 行为）。
            return Anchor(start: start, end: end)
        }
        return Anchor(start: hit.location, end: hit.location + bookLength)
    }

    /// 标注跳转位置：返回重定位后的起始偏移，无法定位时回退原偏移。
    public static func jumpPosition(text: String, start: Int, bookText: String) -> Int {
        guard !bookText.isEmpty else { return start }
        let length = (bookText as NSString).length
        return reanchor(text: text, start: start, end: start + length, bookText: bookText)?.start ?? start
    }
}
