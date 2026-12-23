import Foundation
import PDFKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// PDF 解析（PDFKit）：元数据、页数、多级大纲（页码定位）、按页章节与首页封面缩略图。
/// 同时实现 `LocalBookParsing` 协议（持有可关闭的来源句柄）。
public final class PdfBookParser: LocalBookParsing {
    public static let kind = "pdf"
    public static let fileExtensions = ["pdf"]

    private let source: LocalBookSource
    private let options: LocalBookParseOptions
    private var closed = false

    public var isClosed: Bool { closed }

    public required init(source: LocalBookSource, options: LocalBookParseOptions = LocalBookParseOptions()) throws {
        self.source = source
        self.options = options
    }

    public func parse() throws -> ParsedBook {
        guard !closed, !source.isClosed else { throw LocalBookParseError.closed }
        let document: PDFDocument?
        if let url = source.fileURL {
            document = PDFDocument(url: url)
        } else {
            document = PDFDocument(data: try source.readAll())
        }
        guard let document else {
            throw LocalBookParseError.corrupt("PDF 无法解析（文件损坏或不是有效的 PDF）")
        }
        if document.isEncrypted || document.isLocked {
            throw LocalBookParseError.unsupported("PDF 已加密（DRM），暂不支持")
        }
        let pageCount = document.pageCount
        guard pageCount > 0 else {
            throw LocalBookParseError.corrupt("PDF 没有可读页面")
        }

        let attributes = document.documentAttributes ?? [:]
        let metaTitle = (attributes[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let metaAuthor = (attributes[PDFDocumentAttribute.authorAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallbackTitle = (source.fileName as NSString).deletingPathExtension
        let title = metaTitle.isEmpty ? (fallbackTitle.isEmpty ? "未命名文档" : fallbackTitle) : metaTitle

        // 大纲：保留多级结构并映射到页下标。
        let outline = Self.outlineNodes(from: document)
        var outlineTitles: [Int: String] = [:]
        func collect(_ nodes: [ParsedTOCNode]) {
            // 后序收集：同一页既有卷书签又有章节书签时，以更深的子书签标题为准
            for node in nodes {
                collect(node.children)
                if let page = node.pageIndex, page >= 0, page < pageCount, outlineTitles[page] == nil {
                    outlineTitles[page] = node.title
                }
            }
        }
        collect(outline)

        // 章节：一页一章，正文为页面文本（供搜索/摘要；渲染由 PDFView 完成）。
        var chapters: [ParsedChapter] = []
        chapters.reserveCapacity(pageCount)
        for index in 0..<pageCount {
            let text = document.page(at: index)?.string ?? ""
            let pageTitle = outlineTitles[index] ?? "第 \(index + 1) 页"
            chapters.append(ParsedChapter(title: pageTitle, content: text, isHTML: false))
        }

        var toc = outline
        if toc.isEmpty {
            toc = chapters.enumerated().map { index, chapter in
                ParsedTOCNode(title: chapter.title, chapterIndex: index, pageIndex: index)
            }
        }

        let cover = Self.coverData(from: document)

        return ParsedBook(
            title: title,
            author: metaAuthor,
            chapters: chapters,
            coverData: cover,
            resources: [:],
            kind: Self.kind,
            toc: toc,
            pdfPageCount: pageCount
        )
    }

    public func close() {
        guard !closed else { return }
        closed = true
        source.close()
    }

    deinit {
        close()
    }

    // MARK: - Outline

    /// 读取 PDF 多级大纲（深度/数量有上限，避免畸形文件导致爆栈）。
    public static func outlineNodes(from document: PDFDocument, maxNodes: Int = 10_000, maxDepth: Int = 64) -> [ParsedTOCNode] {
        guard let root = document.outlineRoot else { return [] }
        var visited = Set<ObjectIdentifier>()
        var total = 0

        func pageIndex(of outline: PDFOutline) -> Int? {
            var destination = outline.destination
            if destination == nil, let goTo = outline.action as? PDFActionGoTo {
                destination = goTo.destination
            }
            guard let page = destination?.page else { return nil }
            let index = document.index(for: page)
            return index == NSNotFound ? nil : index
        }

        func build(_ outline: PDFOutline, depth: Int) -> [ParsedTOCNode] {
            guard depth <= maxDepth, total < maxNodes else { return [] }
            var result: [ParsedTOCNode] = []
            let count = outline.numberOfChildren
            for i in 0..<count {
                guard total < maxNodes, let child = outline.child(at: i) else { break }
                let id = ObjectIdentifier(child)
                guard !visited.contains(id) else { continue }
                visited.insert(id)
                total += 1
                let label = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let children = depth < maxDepth ? build(child, depth: depth + 1) : []
                let page = pageIndex(of: child)
                if label.isEmpty && children.isEmpty { continue }
                if page == nil && children.isEmpty { continue }
                result.append(ParsedTOCNode(
                    title: label.isEmpty ? "未命名书签" : label,
                    chapterIndex: page,
                    pageIndex: page,
                    children: children
                ))
            }
            return result
        }

        return build(root, depth: 0)
    }

    /// 从已打开的 PDF 文档读取页码（供 PDF 阅读器定位大纲）。
    public static func pageIndex(of page: PDFPage, in document: PDFDocument) -> Int? {
        let index = document.index(for: page)
        return index == NSNotFound ? nil : index
    }

    // MARK: - Cover

    static func coverData(from document: PDFDocument) -> Data? {
        guard let page = document.page(at: 0) else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let targetWidth: CGFloat = 320
        let scale = targetWidth / bounds.width
        let size = CGSize(width: targetWidth, height: min(640, max(80, bounds.height * scale)))
        #if canImport(UIKit)
        let image = page.thumbnail(of: size, for: .mediaBox)
        return image.jpegData(compressionQuality: 0.82)
        #elseif canImport(AppKit)
        let image = page.thumbnail(of: size, for: .mediaBox)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
        #else
        return nil
        #endif
    }
}
