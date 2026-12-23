import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// EPUB 解析：container.xml → OPF（metadata / manifest / spine）→ 章节 XHTML + 多级目录（nav / NCX）+ 封面 + 图片资源。
/// 同时实现 `LocalBookParsing` 协议（持有可关闭的来源句柄）。
/// 不支持加密 EPUB（META-INF/encryption.xml）与 ZIP64。
public final class EpubBookParser: LocalBookParsing {
    public static let kind = "epub"
    public static let fileExtensions = ["epub"]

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
        let data = try source.readAll()
        return try Self.parse(data: data, maxResourceBytes: options.maxResourceBytes)
    }

    public func close() {
        guard !closed else { return }
        closed = true
        source.close()
    }

    deinit {
        close()
    }

    /// 兼容入口：直接解析 EPUB 数据。
    public static func parse(data: Data) throws -> ParsedBook {
        let source = LocalBookSource(data: data)
        let parser = try EpubBookParser(source: source, options: LocalBookParseOptions())
        defer { parser.close() }
        return try parser.parse()
    }

    static func parse(data: Data, maxResourceBytes: Int) throws -> ParsedBook {
        guard !data.isEmpty else { throw LocalBookParseError.emptyFile }
        let archive = try ZipArchive(data: data)
        if archive.contains("META-INF/encryption.xml") {
            throw LocalBookParseError.unsupported("EPUB 已加密（DRM），暂不支持")
        }
        guard let containerData = try? archive.data(for: "META-INF/container.xml"),
              let container = String(data: containerData, encoding: .utf8),
              let opfPath = capture(container, pattern: "<rootfile[^>]*full-path\\s*=\\s*[\"']([^\"']+)[\"']") else {
            throw LocalBookParseError.missingEntry("META-INF/container.xml（或缺少 rootfile）")
        }
        let normalizedOPF = resolvePath(opfPath, relativeTo: "")
        guard let opfText = try? archive.string(for: normalizedOPF) else {
            throw LocalBookParseError.missingEntry(normalizedOPF)
        }
        let opf = try parseOPF(opfText)

        // 多级目录：优先 EPUB3 nav，其次 NCX；保留卷/章层级。
        var tocEntries: [RawTOCEntry] = []
        if let navItem = opf.manifest.first(where: { $0.properties.split(separator: " ").contains("nav") }) {
            let navPath = resolvePath(navItem.href, relativeTo: normalizedOPF)
            if let navText = try? archive.string(for: navPath) {
                tocEntries = parseNavTree(navText, navPath: navPath)
            }
        }
        if tocEntries.isEmpty {
            let ncxItem = opf.manifest.first(where: { $0.id == opf.tocId })
                ?? opf.manifest.first(where: { $0.mediaType.contains("dtbncx") })
            if let ncxItem, let ncxPath = resolvePath(ncxItem.href, relativeTo: normalizedOPF) as String?,
               let ncxText = try? archive.string(for: ncxPath) {
                tocEntries = parseNCXTree(ncxText, ncxPath: ncxPath)
            }
        }
        // 扁平标题映射：目录路径 → 标题（用于章节标题与扁平回退）。
        var tocTitles: [String: String] = [:]
        collectTitles(entries: tocEntries, into: &tocTitles)

        // 图片资源
        var resources: [String: Data] = [:]
        for item in opf.manifest where item.mediaType.lowercased().hasPrefix("image/") {
            let path = resolvePath(item.href, relativeTo: normalizedOPF)
            if let data = try? archive.data(for: path), data.count < maxResourceBytes {
                resources[path] = data
            }
        }

        // 封面
        var coverData: Data?
        if let coverId = opf.coverId, let item = opf.manifest.first(where: { $0.id == coverId }) {
            let path = resolvePath(item.href, relativeTo: normalizedOPF)
            coverData = resources[path] ?? (try? archive.data(for: path))
        }
        if coverData == nil, let item = opf.manifest.first(where: { $0.properties.split(separator: " ").contains("cover-image") }) {
            let path = resolvePath(item.href, relativeTo: normalizedOPF)
            coverData = resources[path] ?? (try? archive.data(for: path))
        }

        // 章节（按 spine 顺序）
        var chapters: [ParsedChapter] = []
        var pathToChapter: [String: Int] = [:]
        let manifestById = Dictionary(opf.manifest.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for idref in opf.spine {
            guard let item = manifestById[idref] else { continue }
            let isHTML = item.mediaType.contains("html") || ["xhtml", "html", "htm"].contains((item.href as NSString).pathExtension.lowercased())
            guard isHTML else { continue }
            let chapterPath = resolvePath(item.href, relativeTo: normalizedOPF)
            guard let raw = try? archive.string(for: chapterPath) else { continue }
            let body = extractBody(from: raw)
            let rewritten = rewriteImageSources(in: body, chapterPath: chapterPath)
            let title = tocTitles[chapterPath] ?? extractHeadingTitle(from: body) ?? "第 \(chapters.count + 1) 章"
            let hasContent = !stripTags(body).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rewritten.contains("<img")
            guard hasContent else { continue }
            if pathToChapter[chapterPath] == nil { pathToChapter[chapterPath] = chapters.count }
            chapters.append(ParsedChapter(title: title, content: rewritten, isHTML: true))
        }
        guard !chapters.isEmpty else { throw LocalBookParseError.noContent("EPUB 没有可读章节") }

        // 构建多级目录树（节点映射到章节下标；无法映射的纯容器保留其子节点）。
        var toc = buildTOCTree(entries: tocEntries, pathToChapter: pathToChapter)
        if toc.isEmpty {
            toc = chapters.enumerated().map { index, chapter in
                ParsedTOCNode(title: chapter.title, chapterIndex: index)
            }
        }

        let title = opf.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedBook(
            title: title.isEmpty ? "未命名书籍" : title,
            author: opf.creators.joined(separator: " / "),
            chapters: chapters,
            coverData: coverData,
            resources: resources,
            kind: "epub",
            toc: toc
        )
    }

    // MARK: - OPF

    struct ManifestItem: Sendable {
        var id: String
        var href: String
        var mediaType: String
        var properties: String
    }

    struct OPF: Sendable {
        var title: String
        var creators: [String]
        var manifest: [ManifestItem]
        var spine: [String]
        var coverId: String?
        var tocId: String?
    }

    static func parseOPF(_ text: String) throws -> OPF {
        guard let data = text.data(using: .utf8) else { throw LocalBookParseError.corrupt("OPF 编码无效") }
        let collector = OPFCollector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        guard parser.parse() else {
            throw LocalBookParseError.corrupt("OPF 解析失败：\(parser.parserError?.localizedDescription ?? "未知错误")")
        }
        return OPF(
            title: collector.title,
            creators: collector.creators,
            manifest: collector.manifest,
            spine: collector.spine,
            coverId: collector.coverId,
            tocId: collector.tocId
        )
    }

    private final class OPFCollector: NSObject, XMLParserDelegate {
        var title = ""
        var creators: [String] = []
        var manifest: [ManifestItem] = []
        var spine: [String] = []
        var coverId: String?
        var tocId: String?
        private var pendingField: String?
        private var buffer = ""

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
            switch local {
            case "item":
                if let id = attributeDict["id"], let href = attributeDict["href"] {
                    manifest.append(ManifestItem(
                        id: id, href: href,
                        mediaType: attributeDict["media-type"] ?? "",
                        properties: attributeDict["properties"] ?? ""
                    ))
                }
            case "itemref":
                if let idref = attributeDict["idref"] { spine.append(idref) }
            case "meta":
                if attributeDict["name"]?.lowercased() == "cover", let content = attributeDict["content"], !content.isEmpty {
                    coverId = content
                }
            case "spine":
                if let toc = attributeDict["toc"] { tocId = toc }
            case "title":
                pendingField = "title"; buffer = ""
            case "creator":
                pendingField = "creator"; buffer = ""
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if pendingField != nil { buffer += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
            guard let field = pendingField else { return }
            if local == field {
                let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if field == "title" { if title.isEmpty { title = value } }
                if field == "creator", !value.isEmpty { creators.append(value) }
                pendingField = nil
                buffer = ""
            }
        }
    }

    // MARK: - TOC（多级）

    /// 目录原始条目（保留嵌套结构）。
    struct RawTOCEntry: Sendable, Hashable {
        var title: String
        var href: String
        var children: [RawTOCEntry]
    }

    /// 解析 EPUB3 nav：支持多层 `<ol><li><a>…</a><ol>…</ol></li></ol>`，以及用 `<span>`/纯文本作标签的卷容器（无链接节点）。
    static func parseNavTree(_ html: String, navPath: String) -> [RawTOCEntry] {
        let region = extractTocNavRegion(html)
        guard let regex = try? NSRegularExpression(
            pattern: "(?is)<ol\\b[^>]*>|</ol\\s*>|<a\\b[^>]*?href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>|<span\\b[^>]*>(.*?)</span>"
        ) else { return [] }
        let ns = region as NSString
        let root = NavListBox()
        var stack: [NavListBox] = [root]
        var olDepth = 0
        for match in regex.matches(in: region, options: [], range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range).lowercased()
            if token.hasPrefix("<ol") {
                olDepth += 1
                // 顶层 `<ol>` 直接复用 root；只有嵌套 `<ol>` 才是前一个条目的子列表
                guard olDepth > 1 else { continue }
                let box = NavListBox()
                if let owner = stack.last?.nodes.last, owner.pendingChildren == nil, owner.children.isEmpty {
                    owner.pendingChildren = box
                }
                stack.append(box)
            } else if token.hasPrefix("</ol") {
                if olDepth > 1, stack.count > 1 {
                    let box = stack.removeLast()
                    if let owner = stack.last?.nodes.last, owner.pendingChildren === box {
                        owner.children = box.nodes
                        owner.pendingChildren = nil
                    }
                }
                olDepth = max(0, olDepth - 1)
            } else if match.range(at: 1).location != NSNotFound {
                let href = ns.substring(with: match.range(at: 1))
                let label = cleanInlineText(ns.substring(with: match.range(at: 2)))
                guard !label.isEmpty, !href.isEmpty else { continue }
                let resolved = resolvePath(href, relativeTo: navPath)
                guard !resolved.isEmpty else { continue }
                stack.last?.nodes.append(NavNode(title: label, href: resolved))
            } else if match.range(at: 3).location != NSNotFound {
                // 无链接的容器标签（卷/部）：保留为分组节点，chapterIndex 为 nil
                let label = cleanInlineText(ns.substring(with: match.range(at: 3)))
                guard !label.isEmpty else { continue }
                stack.last?.nodes.append(NavNode(title: label, href: ""))
            }
        }
        return convert(root.nodes)
    }

    /// 取 `<nav epub:type="toc">` 区域；没有 toc 标记时取第一个 `<nav>`；再没有则全文。
    private static func extractTocNavRegion(_ html: String) -> String {
        let navRegex = try? NSRegularExpression(pattern: "(?is)<nav\\b([^>]*)>(.*?)</nav\\s*>")
        guard let navRegex else { return html }
        let ns = html as NSString
        let matches = navRegex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }
        var firstBody: String?
        for match in matches {
            let attrs = ns.substring(with: match.range(at: 1)).lowercased()
            let body = ns.substring(with: match.range(at: 2))
            if firstBody == nil { firstBody = body }
            if attrs.contains("toc") || attrs.contains("doc-toc") {
                return body
            }
        }
        return firstBody ?? html
    }

    /// 解析 EPUB2 NCX：XMLParser 流式构建嵌套 navPoint 树。
    static func parseNCXTree(_ xml: String, ncxPath: String) -> [RawTOCEntry] {
        guard let data = xml.data(using: .utf8) else { return [] }
        let collector = NCXCollector(ncxPath: ncxPath)
        let parser = XMLParser(data: data)
        parser.delegate = collector
        _ = parser.parse()
        return collector.result()
    }

    private final class NavNode {
        let title: String
        let href: String
        var children: [NavNode] = []
        var pendingChildren: NavListBox?
        init(title: String, href: String) {
            self.title = title
            self.href = href
        }
    }

    private final class NavListBox {
        var nodes: [NavNode] = []
    }

    private static func convert(_ nodes: [NavNode]) -> [RawTOCEntry] {
        nodes.map { RawTOCEntry(title: $0.title, href: $0.href, children: convert($0.children)) }
    }

    private final class NCXCollector: NSObject, XMLParserDelegate {
        private final class Node {
            var title = ""
            var href = ""
            var children: [Node] = []
        }
        private let ncxPath: String
        private var roots: [Node] = []
        private var stack: [Node] = []
        private var inLabel = false
        private var textBuffer = ""

        init(ncxPath: String) {
            self.ncxPath = ncxPath
        }

        func result() -> [RawTOCEntry] {
            func convert(_ node: Node) -> RawTOCEntry {
                RawTOCEntry(
                    title: node.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    href: node.href.isEmpty ? "" : EpubBookParser.resolvePath(node.href, relativeTo: ncxPath),
                    children: node.children.map(convert)
                )
            }
            return roots.map(convert).filter { !$0.title.isEmpty && !$0.href.isEmpty }
        }

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
            switch local {
            case "navpoint":
                let node = Node()
                if let parent = stack.last { parent.children.append(node) } else { roots.append(node) }
                stack.append(node)
            case "navlabel":
                inLabel = true
            case "text":
                if inLabel { textBuffer = "" }
            case "content":
                if let src = attributeDict["src"], let current = stack.last, current.href.isEmpty {
                    current.href = src
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inLabel { textBuffer += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
            switch local {
            case "text":
                if inLabel, let current = stack.last, current.title.isEmpty {
                    current.title = EpubBookParser.cleanInlineText(textBuffer)
                }
            case "navlabel":
                inLabel = false
            case "navpoint":
                if !stack.isEmpty { stack.removeLast() }
            default:
                break
            }
        }
    }

    private static func collectTitles(entries: [RawTOCEntry], into map: inout [String: String]) {
        // 子条目先写入：同一路径同时被卷标题与章节标题引用时，以更深的章节标题为准
        for entry in entries {
            collectTitles(entries: entry.children, into: &map)
            if !entry.href.isEmpty, map[entry.href] == nil {
                map[entry.href] = entry.title
            }
        }
    }

    static func buildTOCTree(entries: [RawTOCEntry], pathToChapter: [String: Int]) -> [ParsedTOCNode] {
        var result: [ParsedTOCNode] = []
        for entry in entries {
            let chapterIndex = pathToChapter[entry.href]
            let children = buildTOCTree(entries: entry.children, pathToChapter: pathToChapter)
            if chapterIndex == nil && children.isEmpty { continue }
            result.append(ParsedTOCNode(title: entry.title, chapterIndex: chapterIndex, children: children))
        }
        return result
    }

    // MARK: - Content helpers

    static func extractBody(from html: String) -> String {
        if let body = capture(html, pattern: "(?is)<body\\b[^>]*>(.*)</body>") {
            return body
        }
        return html
    }

    static func extractHeadingTitle(from html: String) -> String? {
        guard let raw = capture(html, pattern: "(?is)<h[1-3]\\b[^>]*>(.*?)</h[1-3]>") else { return nil }
        let text = cleanInlineText(raw)
        return text.isEmpty ? nil : text
    }

    static func cleanInlineText(_ html: String) -> String {
        let stripped = stripTags(html)
        let decoded = ContentProcessor.decodeHTMLEntities(stripped)
        let collapsed = decoded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripTags(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "(?s)<[^>]+>") else { return html }
        let ns = html as NSString
        return regex.stringByReplacingMatches(in: html, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    /// 把章节内 `<img src>` 改写为 `epub-resource://<包内路径>`，渲染层据此从资源目录加载。
    static func rewriteImageSources(in html: String, chapterPath: String) -> String {
        guard let tagRegex = try? NSRegularExpression(pattern: "(?is)<img\\b[^>]*>"),
              let srcRegex = try? NSRegularExpression(pattern: "(?is)\\bsrc\\s*=\\s*([\"'])(.*?)\\1") else { return html }
        let ns = html as NSString
        let matches = tagRegex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }
        var output = html
        // 从后往前替换，避免 NSRange 失效
        for match in matches.reversed() {
            let tag = ns.substring(with: match.range)
            let tagNS = tag as NSString
            guard let srcMatch = srcRegex.firstMatch(in: tag, options: [], range: NSRange(location: 0, length: tagNS.length)) else { continue }
            let src = tagNS.substring(with: srcMatch.range(at: 2))
            if src.hasPrefix("epub-resource://") || src.hasPrefix("http://") || src.hasPrefix("https://") || src.hasPrefix("data:") { continue }
            let resolved = resolvePath(src, relativeTo: chapterPath)
            guard !resolved.isEmpty else { continue }
            let replacement = tagNS.replacingCharacters(in: srcMatch.range, with: "src=\"epub-resource://\(resolved)\"")
            guard let fullRange = Range(match.range, in: output) else { continue }
            output.replaceSubrange(fullRange, with: replacement)
        }
        return output
    }

    // MARK: - Paths / regex

    /// 把 `href` 相对 `baseFile`（包内文件路径）解析为归一化路径；去掉 `#fragment`。
    static func resolvePath(_ href: String, relativeTo baseFile: String) -> String {
        let decoded = href.removingPercentEncoding ?? href
        let withoutFragment = decoded.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? decoded
        let baseDir = (baseFile as NSString).deletingLastPathComponent
        let combined: String
        if withoutFragment.hasPrefix("/") {
            combined = String(withoutFragment.dropFirst())
        } else if baseDir.isEmpty {
            combined = withoutFragment
        } else {
            combined = baseDir + "/" + withoutFragment
        }
        var parts: [String] = []
        for component in combined.replacingOccurrences(of: "\\", with: "/").split(separator: "/") {
            if component == "." { continue }
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(component))
        }
        return parts.joined(separator: "/")
    }

    static func capture(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)),
              match.numberOfRanges > 1 else { return nil }
        let range = match.range(at: 1)
        guard range.location != NSNotFound else { return nil }
        return (text as NSString).substring(with: range)
    }
}
