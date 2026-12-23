import Foundation

/// MOBI / AZW3 解析器（移植 `lib/mobi` + `MobiFile.kt`）：输出章节、多级目录、HTML 正文、内嵌图片与封面。
/// 同时实现 `LocalBookParsing` 协议（持有可关闭的来源句柄）。
public final class MobiBookParser: LocalBookParsing {
    public static let kind = "mobi"
    public static let fileExtensions = ["mobi", "azw3", "azw", "prc"]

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
        return try Self.parse(data: data, fileName: source.fileName, maxResourceBytes: options.maxResourceBytes)
    }

    public func close() {
        guard !closed else { return }
        closed = true
        source.close()
    }

    deinit {
        close()
    }

    /// 解析 MOBI/AZW3 数据为统一结果。
    public static func parse(data: Data, fileName: String = "", maxResourceBytes: Int = 12 * 1024 * 1024) throws -> ParsedBook {
        guard !data.isEmpty else { throw LocalBookParseError.emptyFile }
        let pdb = try MobiPDB(data: data)
        let record0 = pdb.recordData(0)
        guard !record0.isEmpty else { throw LocalBookParseError.corrupt("MOBI 头部记录为空") }
        var headers = try MobiHeaderParser.parseRecord0(record0)
        if headers.palmdoc.encryption != 0 {
            throw LocalBookParseError.unsupported("MOBI/AZW3 已加密（DRM），暂不支持")
        }
        let resourceStart = headers.mobi.resourceStart
        var boundaryOffset = 0
        var isKF8 = headers.mobi.version >= 8

        if !isKF8, let boundary = headers.exth.int("boundary"), boundary != -1 {
            if boundary >= 0, boundary < pdb.recordCount {
                let boundaryRecord = pdb.recordData(boundary)
                if let parsed = try? MobiHeaderParser.parseRecord0(boundaryRecord), parsed.kf8 != nil {
                    headers = parsed
                    boundaryOffset = boundary
                    isKF8 = true
                }
            }
        }

        let book: MobiBook
        if isKF8, headers.kf8 != nil {
            book = try KF8Book(pdb: pdb, headers: headers, boundaryOffset: boundaryOffset, resourceStart: resourceStart)
        } else {
            book = try KF6Book(pdb: pdb, headers: headers, boundaryOffset: boundaryOffset, resourceStart: resourceStart)
        }
        return try convert(book: book, fileName: fileName, maxResourceBytes: maxResourceBytes)
    }

    // MARK: - Convert to ParsedBook

    private struct RawChapter {
        var title: String
        var href: String
        var isVolume: Bool
        var skipped: Bool = false
        var content: String = ""
        var nextHref: String?
    }

    private static func convert(book: MobiBook, fileName: String, maxResourceBytes: Int) throws -> ParsedBook {
        var resources: [String: Data] = [:]
        var flat: [RawChapter] = []
        var toc: [ParsedTOCNode] = []

        let isKF8 = book is KF8Book
        let kf6 = book as? KF6Book
        let kf8 = book as? KF8Book

        // 卷首：有目录且首段不在目录中时补一个前置章节（对齐 MobiFile.getChapterListKF6/KF8）。
        if !book.toc.isEmpty, kf6 != nil || kf8 != nil {
            let firstSectionHref: String?
            let firstSectionText: String
            if let kf6 {
                firstSectionHref = kf6.sections.first?.href
                firstSectionText = kf6.sections.first.map { kf6.sectionText($0) } ?? ""
            } else if let kf8 {
                firstSectionHref = kf8.sections.first(where: { !$0.href.isEmpty })?.href
                firstSectionText = kf8.sections.first(where: { !$0.href.isEmpty }).map { kf8.sectionText($0) } ?? ""
            } else {
                firstSectionHref = nil
                firstSectionText = ""
            }
            if let href = firstSectionHref, !book.sectionIdMap[0, default: []].contains(href) {
                let title = extractTitleTag(firstSectionText) ?? "卷首"
                flat.append(RawChapter(title: title, href: href, isVolume: false))
            }
        }

        // 目录 DFS：父节点（卷）先入列，再递归子节点，保证章节顺序与目录一致。
        func appendTOC(_ items: [MobiTOC]) -> [ParsedTOCNode] {
            var nodes: [ParsedTOCNode] = []
            for item in items {
                if let last = flat.indices.last, flat[last].isVolume, flat[last].href == item.href {
                    flat[last].skipped = true
                }
                let chapter = RawChapter(title: item.label.isEmpty ? "未命名章节" : item.label, href: item.href, isVolume: !item.subitems.isEmpty)
                let myIndex = flat.count
                flat.append(chapter)
                let children = appendTOC(item.subitems)
                nodes.append(ParsedTOCNode(title: chapter.title, chapterIndex: myIndex, children: children))
            }
            return nodes
        }
        toc = appendTOC(book.toc)

        // 填充 nextHref 与正文
        for i in flat.indices {
            flat[i].nextHref = i + 1 < flat.count ? flat[i + 1].href : nil
        }

        if flat.isEmpty {
            // 无可用目录：按 section 回退为顺序章节（标题取 <title>/首个标题标签，否则「第 N 节」）
            if let kf6 {
                for (index, section) in kf6.sections.enumerated() {
                    let title = sectionTitle(from: kf6.sectionText(section)) ?? (index == 0 ? "卷首" : "第 \(index + 1) 节")
                    flat.append(RawChapter(title: title, href: section.href, isVolume: false))
                }
            } else if let kf8 {
                for (index, section) in kf8.sections.enumerated() where !section.href.isEmpty {
                    let title = sectionTitle(from: kf8.sectionText(section)) ?? (index == 0 ? "卷首" : "第 \(index + 1) 节")
                    flat.append(RawChapter(title: title, href: section.href, isVolume: false))
                }
            }
            for i in flat.indices {
                flat[i].nextHref = i + 1 < flat.count ? flat[i + 1].href : nil
            }
        }

        for i in flat.indices {
            if flat[i].isVolume && flat[i].skipped {
                flat[i].content = ""
                continue
            }
            var html = ""
            if let kf6, let section = kf6.section(forHref: flat[i].href) {
                html = kf6.sectionText(section)
                var current = section
                var guardCount = 0
                while let nextIndex = current.nextIndex, guardCount < 10_000 {
                    guardCount += 1
                    current = kf6.sections[nextIndex]
                    if let nextHref = flat[i].nextHref, current.href == nextHref { break }
                    if kf6.sectionIdMap[current.index] != nil { break }
                    html += kf6.sectionText(current)
                }
            } else if let kf8, let section = kf8.section(forHref: flat[i].href) {
                html = kf8.textByHref(href: flat[i].href, nextHref: flat[i].nextHref)
                let nextPos = flat[i].nextHref.flatMap { KF8Book.parsePosURI($0) }
                var current = section
                var guardCount = 0
                while guardCount < 10_000 {
                    guardCount += 1
                    if let nextPos, current.frags.contains(where: { $0.index == nextPos.fid }) { break }
                    guard let nextIndex = current.nextIndex else { break }
                    current = kf8.sections[nextIndex]
                    if !current.linear { continue }
                    if let nextHref = flat[i].nextHref, current.href == nextHref { break }
                    if kf8.sectionIdMap[current.index] != nil { break }
                    html += kf8.sectionText(current)
                }
            }
            flat[i].content = sanitizeHTML(html, book: book, isKF8: isKF8, resources: &resources, maxResourceBytes: maxResourceBytes)
        }

        // 过滤空章节（保留有内容的章节；若全部为空则报错）
        var chapters: [ParsedChapter] = []
        var indexMap: [Int: Int] = [:]
        for (oldIndex, item) in flat.enumerated() {
            let cleaned = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty || item.isVolume else { continue }
            indexMap[oldIndex] = chapters.count
            chapters.append(ParsedChapter(title: item.title, content: cleaned, isHTML: true))
        }
        guard !chapters.isEmpty else {
            throw LocalBookParseError.noContent("MOBI/AZW3 没有可读章节")
        }

        func remap(_ nodes: [ParsedTOCNode]) -> [ParsedTOCNode] {
            nodes.compactMap { node in
                let mapped = node.chapterIndex.flatMap { indexMap[$0] }
                let children = remap(node.children)
                if mapped == nil && children.isEmpty { return nil }
                return ParsedTOCNode(title: node.title, chapterIndex: mapped, children: children)
            }
        }
        var finalTOC = remap(toc)
        if finalTOC.isEmpty {
            finalTOC = chapters.enumerated().map { index, chapter in
                ParsedTOCNode(title: chapter.title, chapterIndex: index)
            }
        }

        let metadata = book.metadata
        let fallbackTitle = (fileName as NSString).deletingPathExtension
        let metaTitle = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = metaTitle.isEmpty ? (fallbackTitle.isEmpty ? "未命名书籍" : fallbackTitle) : metaTitle
        let coverData: Data? = book.getCover().flatMap { $0.count <= maxResourceBytes ? Data($0) : nil }
        let kind = isKF8 ? "azw3" : "mobi"
        return ParsedBook(
            title: title,
            author: metadata.authors.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            chapters: chapters,
            coverData: coverData,
            resources: resources,
            kind: kind,
            toc: finalTOC
        )
    }

    // MARK: - HTML sanitize / resources

    private static func sectionTitle(from html: String) -> String? {
        if let title = extractTitleTag(html), !title.isEmpty { return title }
        return EpubBookParser.extractHeadingTitle(from: html)
    }

    private static func extractTitleTag(_ html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<title[^>]*>(.*?)</title>") else { return nil }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        let raw = ns.substring(with: match.range(at: 1))
        let decoded = ContentProcessor.decodeHTMLEntities(raw)
        let text = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func stripElement(_ html: String, tag: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<\(tag)\\b[^>]*>.*?</\(tag)\\s*>") else { return html }
        let ns = html as NSString
        return regex.stringByReplacingMatches(in: html, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    private static func sanitizeHTML(_ raw: String, book: MobiBook, isKF8: Bool, resources: inout [String: Data], maxResourceBytes: Int) -> String {
        var html = raw
        html = stripElement(html, tag: "title")
        html = stripElement(html, tag: "style")
        html = stripElement(html, tag: "script")
        html = html.replacingOccurrences(of: "(?i)<\\s*(?:mbp:)?pagebreak[^>]*>", with: "", options: .regularExpression)
        html = html.replacingOccurrences(of: "(?is)<\\?xml[^>]*>", with: "", options: .regularExpression)
        html = html.replacingOccurrences(of: "(?is)<!DOCTYPE[^>]*>", with: "", options: .regularExpression)
        if let body = EpubBookParser.capture(html, pattern: "(?is)<body\\b[^>]*>(.*)</body>") {
            html = body
        }

        // 改写图片：KF6 recindex / KF8 kindle:embed → epub-resource://mobi/img-…
        guard let tagRegex = try? NSRegularExpression(pattern: "(?is)<img\\b[^>]*>"),
              let srcRegex = try? NSRegularExpression(pattern: "(?is)\\bsrc\\s*=\\s*([\"'])(.*?)\\1"),
              let recRegex = try? NSRegularExpression(pattern: "(?is)\\brecindex\\s*=\\s*[\"']?(\\d+)") else {
            return html
        }
        let ns = html as NSString
        let matches = tagRegex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }
        var output = html
        for match in matches.reversed() {
            let tag = ns.substring(with: match.range)
            let tagNS = tag as NSString
            var resourceIndex: Int?
            var resourceID: Int?
            if isKF8 {
                if let srcMatch = srcRegex.firstMatch(in: tag, options: [], range: NSRange(location: 0, length: tagNS.length)) {
                    let src = tagNS.substring(with: srcMatch.range(at: 2))
                    if let parsed = KF8Book.parseResourceURI(src), parsed.type != "flow" {
                        resourceID = parsed.id
                        resourceIndex = parsed.id - 1
                    }
                }
            } else if let recMatch = recRegex.firstMatch(in: tag, options: [], range: NSRange(location: 0, length: tagNS.length)) {
                if let n = Int(tagNS.substring(with: recMatch.range(at: 1))) {
                    resourceID = n
                    resourceIndex = n - 1
                }
            }
            guard let resourceIndex, let resourceID, resourceIndex >= 0 else { continue }
            let data = book.getResource(resourceIndex)
            guard !data.isEmpty, data.count <= maxResourceBytes else { continue }
            let ext = imageExtension(data)
            let path = String(format: "mobi/img-%04d.%@", resourceID, ext)
            resources[path] = Data(data)
            let newSrc = "src=\"epub-resource://\(path)\""
            let replacement: String
            if let srcMatch = srcRegex.firstMatch(in: tag, options: [], range: NSRange(location: 0, length: tagNS.length)) {
                replacement = tagNS.replacingCharacters(in: srcMatch.range, with: newSrc)
            } else {
                replacement = tagNS.replacingCharacters(in: NSRange(location: 4, length: 0), with: " " + newSrc)
            }
            if let fullRange = Range(match.range, in: output) {
                output.replaceSubrange(fullRange, with: replacement)
            }
        }
        return output
    }

    static func imageExtension(_ bytes: [UInt8]) -> String {
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return "jpg" }
        if bytes.count >= 4, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 { return "png" }
        if bytes.count >= 4, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 { return "gif" }
        if bytes.count >= 2, bytes[0] == 0x42, bytes[1] == 0x4D { return "bmp" }
        if bytes.count >= 12, bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 { return "webp" }
        return "jpg"
    }
}
