import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// EPUB 解析：container.xml → OPF（metadata / manifest / spine）→ 章节 XHTML + 目录标题 + 封面 + 图片资源。
/// 不支持加密 EPUB（META-INF/encryption.xml）与 ZIP64。
public enum EpubBookParser {
    public static func parse(data: Data) throws -> ParsedBook {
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

        // 目录标题映射：优先 EPUB3 nav，其次 NCX。
        var tocTitles: [String: String] = [:]
        if let navItem = opf.manifest.first(where: { $0.properties.split(separator: " ").contains("nav") }) {
            let navPath = resolvePath(navItem.href, relativeTo: normalizedOPF)
            if let navText = try? archive.string(for: navPath) {
                tocTitles.merge(parseNav(navText, navPath: navPath)) { a, _ in a }
            }
        }
        if tocTitles.isEmpty {
            let ncxItem = opf.manifest.first(where: { $0.id == opf.tocId })
                ?? opf.manifest.first(where: { $0.mediaType.contains("dtbncx") })
            if let ncxItem, let ncxPath = resolvePath(ncxItem.href, relativeTo: normalizedOPF) as String?,
               let ncxText = try? archive.string(for: ncxPath) {
                tocTitles.merge(parseNCX(ncxText, ncxPath: ncxPath)) { a, _ in a }
            }
        }

        // 图片资源
        var resources: [String: Data] = [:]
        for item in opf.manifest where item.mediaType.lowercased().hasPrefix("image/") {
            let path = resolvePath(item.href, relativeTo: normalizedOPF)
            if let data = try? archive.data(for: path) {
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
            chapters.append(ParsedChapter(title: title, content: rewritten, isHTML: true))
        }
        guard !chapters.isEmpty else { throw LocalBookParseError.noContent("EPUB 没有可读章节") }

        let title = opf.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedBook(
            title: title.isEmpty ? "未命名书籍" : title,
            author: opf.creators.joined(separator: " / "),
            chapters: chapters,
            coverData: coverData,
            resources: resources.filter { $0.value.count < 12 * 1024 * 1024 },
            kind: "epub"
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

    // MARK: - TOC

    static func parseNav(_ html: String, navPath: String) -> [String: String] {
        var map: [String: String] = [:]
        guard let regex = try? NSRegularExpression(pattern: "(?is)<a\\b[^>]*?href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>") else { return map }
        let ns = html as NSString
        for match in regex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length)) {
            let href = ns.substring(with: match.range(at: 1))
            let label = cleanInlineText(ns.substring(with: match.range(at: 2)))
            guard !label.isEmpty else { continue }
            let path = resolvePath(href, relativeTo: navPath)
            if map[path] == nil { map[path] = label }
        }
        return map
    }

    static func parseNCX(_ xml: String, ncxPath: String) -> [String: String] {
        var map: [String: String] = [:]
        guard let regex = try? NSRegularExpression(pattern: "(?is)<navPoint\\b[^>]*>(.*?)</navPoint>") else { return map }
        let ns = xml as NSString
        for match in regex.matches(in: xml, options: [], range: NSRange(location: 0, length: ns.length)) {
            let block = ns.substring(with: match.range(at: 1))
            guard let label = capture(block, pattern: "(?is)<text[^>]*>(.*?)</text>").map(cleanInlineText),
                  let src = capture(block, pattern: "(?is)<content[^>]*?src\\s*=\\s*[\"']([^\"']+)[\"']") else { continue }
            guard !label.isEmpty else { continue }
            let path = resolvePath(src, relativeTo: ncxPath)
            if map[path] == nil { map[path] = label }
        }
        return map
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
