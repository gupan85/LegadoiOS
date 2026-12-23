import Foundation

/// 本地导入解析结果（TXT / EPUB）。
public struct ParsedChapter: Sendable, Hashable {
    /// 章节标题。
    public var title: String
    /// 章节正文：`html == true` 时为 XHTML 片段，否则为纯文本。
    public var content: String
    public var isHTML: Bool

    public init(title: String, content: String, isHTML: Bool = false) {
        self.title = title
        self.content = content
        self.isHTML = isHTML
    }
}

public struct ParsedBook: Sendable {
    public var title: String
    public var author: String
    public var chapters: [ParsedChapter]
    /// 封面图数据（EPUB 封面，可选）。
    public var coverData: Data?
    /// 资源（图片等）：键为归一化后的包内路径，值为原始数据。
    public var resources: [String: Data]
    /// "txt" / "epub"
    public var kind: String

    public init(
        title: String,
        author: String = "",
        chapters: [ParsedChapter],
        coverData: Data? = nil,
        resources: [String: Data] = [:],
        kind: String
    ) {
        self.title = title
        self.author = author
        self.chapters = chapters
        self.coverData = coverData
        self.resources = resources
        self.kind = kind
    }
}

public enum LocalBookParseError: Error, LocalizedError, Sendable {
    case emptyFile
    case invalidArchive(String)
    case missingEntry(String)
    case unsupported(String)
    case corrupt(String)
    case noContent(String)

    public var errorDescription: String? {
        switch self {
        case .emptyFile: "文件为空"
        case .invalidArchive(let detail): "压缩包无效：\(detail)"
        case .missingEntry(let path): "缺少条目：\(path)"
        case .unsupported(let detail): "暂不支持：\(detail)"
        case .corrupt(let detail): "文件已损坏：\(detail)"
        case .noContent(let detail): "没有可读内容：\(detail)"
        }
    }
}
