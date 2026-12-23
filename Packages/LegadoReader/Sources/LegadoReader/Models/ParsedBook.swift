import Foundation

/// 本地导入解析结果（TXT / EPUB / PDF / MOBI / AZW3 / UMD）。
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

/// 多级目录节点：卷/章层级（EPUB nav/NCX、MOBI NCX、PDF 大纲）。
public struct ParsedTOCNode: Sendable, Hashable, Codable {
    public var title: String
    /// 对应 `ParsedBook.chapters` 下标；纯卷/分组节点为 nil。
    public var chapterIndex: Int?
    /// PDF 大纲对应的页下标（从 0 开始）；非 PDF 为 nil。
    public var pageIndex: Int?
    public var children: [ParsedTOCNode]

    public init(title: String, chapterIndex: Int? = nil, pageIndex: Int? = nil, children: [ParsedTOCNode] = []) {
        self.title = title
        self.chapterIndex = chapterIndex
        self.pageIndex = pageIndex
        self.children = children
    }

    /// 宽容解码：`children` 缺失视为空数组（兼容旧版 toc 侧车/外部 JSON）。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        chapterIndex = try container.decodeIfPresent(Int.self, forKey: .chapterIndex)
        pageIndex = try container.decodeIfPresent(Int.self, forKey: .pageIndex)
        children = try container.decodeIfPresent([ParsedTOCNode].self, forKey: .children) ?? []
    }

    /// 先序遍历展平为 (节点, 深度)。
    public func flattened(depth: Int = 0) -> [(node: ParsedTOCNode, depth: Int)] {
        var result: [(node: ParsedTOCNode, depth: Int)] = [(self, depth)]
        for child in children {
            result.append(contentsOf: child.flattened(depth: depth + 1))
        }
        return result
    }

    /// 节点总数（含所有层级）。
    public var count: Int {
        1 + children.reduce(0) { $0 + $1.count }
    }
}

/// PDF 阅读位置：页码 + 缩放比例（1.0 = 适应页面）。与书架进度字段映射：
/// `durChapterIndex = pageIndex`，`durChapterPos = Int(zoom * 100)`。
public struct PdfPagePosition: Sendable, Hashable, Codable {
    public static let minZoom: Double = 0.5
    public static let maxZoom: Double = 4.0
    public static let defaultZoom: Double = 1.0

    public var pageIndex: Int
    /// 相对「适应页面」的缩放倍率。
    public var zoom: Double

    public init(pageIndex: Int = 0, zoom: Double = PdfPagePosition.defaultZoom) {
        self.pageIndex = max(0, pageIndex)
        self.zoom = Self.clampZoom(zoom)
    }

    /// 从书架进度恢复（旧数据 chapterPos 为 0 时按 1.0 处理）。
    public init(bookChapterIndex: Int, chapterPos: Int) {
        self.init(pageIndex: bookChapterIndex, zoom: chapterPos > 0 ? Double(chapterPos) / 100.0 : 1.0)
    }

    /// 写入书架进度 `durChapterPos` 的整数形式（百分比，1–400）。
    public var storedChapterPos: Int {
        Int((Self.clampZoom(zoom) * 100).rounded())
    }

    public static func clampZoom(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return defaultZoom }
        return min(maxZoom, max(minZoom, value))
    }

    public func clamped(pageCount: Int) -> PdfPagePosition {
        let count = max(1, pageCount)
        return PdfPagePosition(pageIndex: min(max(0, pageIndex), count - 1), zoom: zoom)
    }

    public func zoomed(by factor: Double) -> PdfPagePosition {
        PdfPagePosition(pageIndex: pageIndex, zoom: zoom * factor)
    }

    public func withZoom(_ newZoom: Double) -> PdfPagePosition {
        PdfPagePosition(pageIndex: pageIndex, zoom: newZoom)
    }

    public func withPage(_ newPage: Int) -> PdfPagePosition {
        PdfPagePosition(pageIndex: newPage, zoom: zoom)
    }
}

public struct ParsedBook: Sendable {
    public var title: String
    public var author: String
    public var chapters: [ParsedChapter]
    /// 封面图数据（EPUB 封面 / PDF 首页缩略图 / MOBI 封面，可选）。
    public var coverData: Data?
    /// 资源（图片等）：键为归一化后的包内路径，值为原始数据。
    public var resources: [String: Data]
    /// "txt" / "epub" / "pdf" / "mobi" / "azw3" / "umd"
    public var kind: String
    /// 多级目录（卷/章层级）；为空时 UI 回退到扁平章节列表。
    public var toc: [ParsedTOCNode]
    /// PDF 页数（仅 PDF）。
    public var pdfPageCount: Int?

    public init(
        title: String,
        author: String = "",
        chapters: [ParsedChapter],
        coverData: Data? = nil,
        resources: [String: Data] = [:],
        kind: String,
        toc: [ParsedTOCNode] = [],
        pdfPageCount: Int? = nil
    ) {
        self.title = title
        self.author = author
        self.chapters = chapters
        self.coverData = coverData
        self.resources = resources
        self.kind = kind
        self.toc = toc
        self.pdfPageCount = pdfPageCount
    }
}

public enum LocalBookParseError: Error, LocalizedError, Sendable {
    case emptyFile
    case invalidArchive(String)
    case missingEntry(String)
    case unsupported(String)
    case corrupt(String)
    case noContent(String)
    case closed

    public var errorDescription: String? {
        switch self {
        case .emptyFile: "文件为空"
        case .invalidArchive(let detail): "压缩包无效：\(detail)"
        case .missingEntry(let path): "缺少条目：\(path)"
        case .unsupported(let detail): "暂不支持：\(detail)"
        case .corrupt(let detail): "文件已损坏：\(detail)"
        case .noContent(let detail): "没有可读内容：\(detail)"
        case .closed: "解析器已关闭，请重新打开文件"
        }
    }
}
