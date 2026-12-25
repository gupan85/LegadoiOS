import Foundation

/// 句子/长段切分（对齐 Android `speechChunkEnd` 与 `ParagraphSpeechQueue`）。
public enum SpeechChunk {
    /// 系统 TTS 单次输入上限（对齐 Android `TextToSpeech.getMaxSpeechInputLength()` 的实用值）。
    public static let defaultMaxInputLength = 4000

    /// 句子边界字符：中文/英文句末标点、分号与空格（对齐 Android `speechChunkEnd`）。
    private static let boundaryChars: Set<UInt16> = [
        0x3002, // 。
        0xFF01, // ！
        0xFF1F, // ？
        0x002E, // .
        0x0021, // !
        0x003F, // ?
        0xFF1B, // ；
        0x003B, // ;
        0x0020  // 空格
    ]

    /// 队列分片不可朗读正则（对齐 Android `ParagraphSpeechQueue.silentChunk`，不含符号，避免误删 emoji）。
    private static let silentRegex = try! NSRegularExpression(
        pattern: "^(\\s|\\p{C}|\\p{P}|\\p{Z})+$"
    )

    /// 整段不可朗读正则（对齐 Android `AppPattern.notReadAloudRegex`，含符号）。
    private static let notReadAloudRegex = try! NSRegularExpression(
        pattern: "^(\\s|\\p{C}|\\p{P}|\\p{Z}|\\p{S})+$"
    )

    /// 计算从 `start` 开始、不超过 `limit` 个 UTF-16 单元的切分终点。
    /// - 不超过总长度且剩余长度 ≤ limit：返回总长度。
    /// - 优先在 `[start, end-1]` 内寻找最后一个句子边界字符，返回其后一位。
    /// - 否则若切在代理对中间则回退一位；`limit` < 1 时返回 `start`。
    public static func end(in text: String, start: Int, limit: Int) -> Int {
        let ns = text as NSString
        let total = ns.length
        guard start >= 0, start < total, limit > 0 else { return min(max(0, start), total) }
        var end = min(total, start + limit)
        if end >= total { return total }
        var index = end - 1
        while index >= start {
            if boundaryChars.contains(ns.character(at: index)) {
                return index + 1
            }
            index -= 1
        }
        // 避免把代理对切成两半
        if end - start > 1 {
            let last = ns.character(at: end - 1)
            let next = ns.character(at: end)
            if (0xD800...0xDBFF).contains(last), (0xDC00...0xDFFF).contains(next) {
                end -= 1
            }
        }
        return end
    }

    /// 判断分片是否只含空白/标点/控制/分隔字符（队列 `silentChunk` 语义，emoji 等符号不算静音）。
    public static func isSilent(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        return silentRegex.firstMatch(in: text, range: full) != nil
    }

    /// 判断整段是否不可朗读（对齐 Android `AppPattern.notReadAloudRegex`，额外包含符号）。
    public static func isNotReadAloud(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        return notReadAloudRegex.firstMatch(in: text, range: full) != nil
    }

    /// 不可朗读的整段文本替换为空串（对齐 Android `text.replace(notReadAloudRegex, "")`）：
    /// 正则锚定整串，只有当整段都由空白/标点/符号组成时才为空，普通文本保持不变。
    public static func stripNonSpeech(_ text: String) -> String {
        isNotReadAloud(text) ? "" : text
    }
}

/// 段落朗读队列（对齐 Android `ParagraphSpeechQueue`）。
public enum ParagraphSpeechQueue {
    /// 预取下章音频时默认最多覆盖的可读显示段落数。
    public static let nextChapterPrefetchItemLimit = 10

    /// 把段落列表切成可朗读队列：
    /// - 图片段、空白段、纯标点/符号段被跳过。
    /// - 超长段按 `SpeechChunk.end` 切分并共享同一 `itemID`，`textStart` 记录段内偏移。
    /// - 切分后的不可朗读分片不进入队列，但保留原始偏移。
    public static func build(items: [SpeechParagraph], maxInputLength: Int) -> [SpeechItem] {
        precondition(maxInputLength >= 2, "maxInputLength 必须 >= 2")
        var queue: [SpeechItem] = []
        for item in items {
            guard !item.isImage else { continue }
            let ns = item.text as NSString
            let total = ns.length
            guard total > 0, !SpeechChunk.isNotReadAloud(item.text) else { continue }
            var start = 0
            while start < total {
                let end = SpeechChunk.end(in: item.text, start: start, limit: maxInputLength)
                guard end > start else { break }
                let chunk = ns.substring(with: NSRange(location: start, length: end - start))
                if !SpeechChunk.isSilent(chunk) {
                    queue.append(SpeechItem(
                        itemID: item.id, text: chunk, textStart: start,
                        chapterPosition: item.chapterPosition, isTitle: item.isTitle
                    ))
                }
                start = end
            }
        }
        return queue
    }

    /// 预取构建：只完整包含前 `itemLimit` 个可读显示段落（长段的全部切分都保留），忽略后续段落。
    public static func buildPrefetch(
        items: [SpeechParagraph],
        maxInputLength: Int,
        itemLimit: Int = nextChapterPrefetchItemLimit
    ) -> [SpeechItem] {
        precondition(maxInputLength >= 2, "maxInputLength 必须 >= 2")
        precondition(itemLimit >= 0, "itemLimit 必须 >= 0")
        guard itemLimit > 0 else { return [] }
        var queue: [SpeechItem] = []
        var readableItemCount = 0
        for item in items {
            let chunks = build(items: [item], maxInputLength: maxInputLength)
            guard !chunks.isEmpty else { continue }
            queue.append(contentsOf: chunks)
            readableItemCount += 1
            if readableItemCount >= itemLimit { break }
        }
        return queue
    }

    /// 页首定位用前缀裁剪：把 `item` 的起点推进到 `chapterOffset`（章节正文 UTF-16 偏移），
    /// 并跳过随后的空白与标点（如跨页句末残留的 `。”`），只切掉头部，保留尾部边界与 `itemID`。
    /// - 当 `chapterOffset <= item.canonicalPosition` 时不裁剪原样返回。
    /// - 若跳过空白/标点后已到达 item 末尾（或剩余全是不可读字符），返回 nil，由调用方顺延到下一条 item。
    public static func slicingStart(_ item: SpeechItem, atChapterOffset chapterOffset: Int) -> SpeechItem? {
        let delta = max(0, chapterOffset - item.canonicalPosition)
        let ns = item.text as NSString
        guard delta < ns.length else { return nil }

        let skipSet = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
        var pos = delta
        while pos < ns.length {
            let unit = ns.character(at: pos)
            guard let scalar = Unicode.Scalar(UInt32(unit)), skipSet.contains(scalar) else { break }
            pos += 1
        }
        guard pos < ns.length else { return nil }
        // 避免落在代理对（emoji 等）中间：回退到高代理起点
        if pos > 0 {
            let cur = ns.character(at: pos)
            let prev = ns.character(at: pos - 1)
            if (0xDC00...0xDFFF).contains(cur), (0xD800...0xDBFF).contains(prev) {
                pos -= 1
            }
        }

        let sub = ns.substring(from: pos)
        guard !sub.isEmpty, !SpeechChunk.isSilent(sub) else { return nil }
        return SpeechItem(
            itemID: item.itemID, text: sub,
            textStart: item.textStart + pos,
            chapterPosition: item.chapterPosition, isTitle: item.isTitle
        )
    }

    /// 上一段/下一段的起始队列索引（跳过同段落的其余分片）：
    /// 找不到相邻段落时返回 nil。
    public static func adjacentItemStart(items: [SpeechItem], currentIndex: Int, next: Bool) -> Int? {
        guard items.indices.contains(currentIndex) else { return nil }
        let currentID = items[currentIndex].itemID
        let targetIndex: Int?
        if next {
            targetIndex = ((currentIndex + 1)..<items.count).first { items[$0].itemID != currentID }
        } else {
            targetIndex = stride(from: currentIndex - 1, through: 0, by: -1).first { items[$0].itemID != currentID }
        }
        guard let targetIndex else { return nil }
        let adjacentID = items[targetIndex].itemID
        return items.firstIndex { $0.itemID == adjacentID }
    }
}

/// 相邻章节音频预取的一次性状态机（对齐 Android `ParagraphPrefetchState`）。
public struct ParagraphPrefetchState<Key: Hashable & Sendable>: Sendable {
    private var target: Key?
    private var attempted = false
    private var loading = false

    public init() {}

    /// 指定当前目标；目标变化时重置尝试/加载状态。
    public mutating func arm(_ key: Key) {
        guard target != key else { return }
        target = key
        attempted = false
        loading = false
    }

    /// 占用一次尝试机会（每个目标只允许一次）。
    public mutating func claimAttempt(_ key: Key) -> Bool {
        guard target == key, !attempted else { return false }
        attempted = true
        return true
    }

    /// 占用一次加载（必须未尝试且未在加载中）。
    public mutating func claimLoad(_ key: Key) -> Bool {
        guard target == key, !attempted, !loading else { return false }
        loading = true
        return true
    }

    public func isPending(_ key: Key) -> Bool {
        target == key && !attempted
    }

    public mutating func clear() {
        target = nil
        attempted = false
        loading = false
    }
}
