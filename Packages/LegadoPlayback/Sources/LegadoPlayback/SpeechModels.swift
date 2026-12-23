import Foundation
import LegadoCore

// MARK: - 段落与章节（朗读队列的输入）

/// 朗读队列的段落输入：由章节排版前的 `ProcessedContent.paragraphs` 映射而来。
/// `chapterPosition` 为段落正文在章节 `plainText` 中的 UTF-16 起始偏移（标题段通常为 0）。
public struct SpeechParagraph: Sendable, Hashable, Identifiable {
    public var id: String
    public var text: String
    public var chapterPosition: Int
    public var isTitle: Bool
    public var isImage: Bool

    public init(
        id: String,
        text: String,
        chapterPosition: Int = 0,
        isTitle: Bool = false,
        isImage: Bool = false
    ) {
        self.id = id
        self.text = text
        self.chapterPosition = chapterPosition
        self.isTitle = isTitle
        self.isImage = isImage
    }
}

/// 朗读队列中的一段可朗读文本（段落超过引擎输入上限时按句切分为多个 item，共享同一 `itemID`）。
public struct SpeechItem: Sendable, Hashable {
    /// 所属显示段落 id（同一段落的所有分片相同）。
    public var itemID: String
    public var text: String
    /// 在所属段落文本中的 UTF-16 起始偏移。
    public var textStart: Int
    /// 所属段落在章节 `plainText` 中的 UTF-16 起始偏移。
    public var chapterPosition: Int
    public var isTitle: Bool

    public init(itemID: String, text: String, textStart: Int, chapterPosition: Int, isTitle: Bool = false) {
        self.itemID = itemID
        self.text = text
        self.textStart = textStart
        self.chapterPosition = chapterPosition
        self.isTitle = isTitle
    }

    /// 本分片在章节 `plainText` 中的 UTF-16 起始偏移。
    public var canonicalPosition: Int { chapterPosition + textStart }
    /// 本分片文本的 UTF-16 长度。
    public var utf16Length: Int { text.utf16.count }
}

/// 一章可朗读内容：章节号、标题与段落列表（标题段由调用方决定是否加入 `paragraphs`）。
public struct SpeechChapter: Sendable, Hashable {
    public var chapterIndex: Int
    public var title: String
    public var paragraphs: [SpeechParagraph]

    public init(chapterIndex: Int, title: String, paragraphs: [SpeechParagraph]) {
        self.chapterIndex = chapterIndex
        self.title = title
        self.paragraphs = paragraphs
    }
}

/// 当前正在朗读的片段（驱动阅读页高亮与跟随定位）。
public struct ReadAloudHighlight: Sendable, Equatable {
    public var chapterIndex: Int
    /// 章节 `plainText` 内 UTF-16 起始偏移（标题段为 0）。
    public var position: Int
    /// 片段 UTF-16 长度。
    public var length: Int
    /// 当前朗读句（用于面板展示）。
    public var text: String
    /// 所属显示段落 id。
    public var itemID: String
    public var isTitle: Bool

    public init(chapterIndex: Int, position: Int, length: Int, text: String, itemID: String, isTitle: Bool = false) {
        self.chapterIndex = chapterIndex
        self.position = position
        self.length = length
        self.text = text
        self.itemID = itemID
        self.isTitle = isTitle
    }

    public var endPosition: Int { position + max(0, length) }
}

// MARK: - 朗读引擎选择

/// 朗读引擎选择：系统 TTS 或某个 HTTP TTS 规则。
public enum ReadAloudEngineSelection: Sendable, Equatable, Hashable {
    case system
    case http(HttpTTS)

    public var engineID: Int64? {
        if case .http(let engine) = self { return engine.id }
        return nil
    }

    public var displayName: String {
        switch self {
        case .system: return "系统朗读"
        case .http(let engine): return engine.name.isEmpty ? "HTTP 朗读" : engine.name
        }
    }
}
