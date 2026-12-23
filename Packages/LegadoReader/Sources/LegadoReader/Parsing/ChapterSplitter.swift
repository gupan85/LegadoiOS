import Foundation

/// 超长章节拆分：把超过阈值（UTF-16 长度）的纯文本章节按换行/段落边界拆成多个子章节，
/// 子标题追加「（1/3）」。HTML 章节（EPUB）保持原样，避免破坏标记。
public enum ChapterSplitter {
    /// 默认单章上限（UTF-16 单位，约 2 万字符）。
    public static let defaultMaxLength = 20_000

    public static func splitOversized(
        _ chapters: [ParsedChapter],
        maxLength: Int = defaultMaxLength
    ) -> [ParsedChapter] {
        let limit = max(500, maxLength)
        var result: [ParsedChapter] = []
        result.reserveCapacity(chapters.count)
        for chapter in chapters {
            guard !chapter.isHTML else {
                result.append(chapter)
                continue
            }
            let pieces = splitText(chapter.content, limit: limit)
            guard pieces.count > 1 else {
                result.append(chapter)
                continue
            }
            for (index, piece) in pieces.enumerated() {
                result.append(ParsedChapter(
                    title: "\(chapter.title)（\(index + 1)/\(pieces.count)）",
                    content: piece,
                    isHTML: false
                ))
            }
        }
        return result
    }

    /// 把纯文本按行边界累积到不超过 `limit`；单行本身超长时按组合字符/UTF-16 安全硬切。
    static func splitText(_ text: String, limit: Int) -> [String] {
        let ns = text as NSString
        let total = ns.length
        guard total > limit else { return [text] }
        var pieces: [String] = []
        var start = 0
        while start < total {
            let remaining = total - start
            if remaining <= limit {
                let tail = ns.substring(with: NSRange(location: start, length: remaining))
                if !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { pieces.append(tail) }
                break
            }
            var end = start + limit
            // 优先回退到行边界（切在换行之后，保持段落完整）
            let newlineRange = ns.rangeOfCharacter(from: CharacterSet.newlines, options: .backwards, range: NSRange(location: start, length: limit))
            if newlineRange.location != NSNotFound, newlineRange.location > start + limit / 4 {
                end = newlineRange.location + newlineRange.length
            } else {
                // 单行过长：回退到组合字符边界，避免劈开代理对/组合序列
                while end > start + 1 {
                    let boundary = ns.rangeOfComposedCharacterSequence(at: end - 1)
                    if boundary.location + boundary.length <= end { break }
                    end -= 1
                }
                if end <= start { end = min(total, start + limit) }
            }
            let piece = ns.substring(with: NSRange(location: start, length: end - start))
            if !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { pieces.append(piece) }
            start = end
        }
        return pieces.isEmpty ? [text] : pieces
    }
}
