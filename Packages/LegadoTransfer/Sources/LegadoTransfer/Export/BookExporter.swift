import Foundation
import LegadoCore
import LegadoNetwork

/// 书籍导出器：TXT（可选编码/标题/分卷/JS 文件名/净化）与 EPUB 3（mimetype + container + OPF + nav + NCX + XHTML + 图片）。
public struct BookExporter: Sendable {
    public typealias ContentProvider = @Sendable (BookChapter) async throws -> ExportChapter

    public init() {}

    /// 并发拉取章节正文并生成导出文件。单章失败记录到 `failures` 并继续其余章节。
    public func export(
        book: Book,
        chapters: [BookChapter],
        options: ExportOptions,
        content: @escaping ContentProvider,
        progress: (@Sendable (ExportProgress) -> Void)? = nil
    ) async -> ExportResult {
        let targets = chapters.filter { $0.index >= 0 }.sorted { $0.index < $1.index }
        let total = targets.count
        var state = ExportProgress(total: total, phase: "拉取章节")
        progress?(state)
        guard total > 0 else {
            var done = state
            done.phase = "完成"
            done.finished = true
            progress?(done)
            return ExportResult(bookName: book.name, format: options.format, files: [], totalChapters: 0, exportedChapters: 0, failures: [], totalBytes: 0)
        }

        struct Outcome: Sendable {
            var chapter: BookChapter
            var exported: ExportChapter?
            var error: String?
        }
        let sanitize = options.sanitize
        let maxWorkers = max(1, min(options.maxWorkers, total))
        var collected: [Int: ExportChapter] = [:]
        var failures: [ExportFailure] = []

        await withTaskGroup(of: Outcome.self) { group in
            var next = 0
            var inFlight = 0
            func addNext() {
                guard next < targets.count else { return }
                let chapter = targets[next]
                next += 1
                inFlight += 1
                group.addTask {
                    do {
                        var item = try await content(chapter)
                        if item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            item.title = chapter.title
                        }
                        if sanitize {
                            item.title = item.title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
                            item.content = ExportContentSanitizer.sanitize(item.content)
                        }
                        return Outcome(chapter: chapter, exported: item, error: nil)
                    } catch {
                        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        return Outcome(chapter: chapter, exported: nil, error: message)
                    }
                }
            }
            while inFlight < maxWorkers { addNext() }
            while let outcome = await group.next() {
                inFlight -= 1
                if let exported = outcome.exported {
                    collected[outcome.chapter.index] = exported
                } else {
                    failures.append(ExportFailure(
                        chapterIndex: outcome.chapter.index, title: outcome.chapter.title,
                        message: outcome.error ?? "未知错误"
                    ))
                }
                state.completed += 1
                state.currentTitle = outcome.chapter.title
                progress?(state)
                addNext()
            }
        }

        let ordered = collected.values.sorted { $0.index < $1.index }
        failures.sort { $0.chapterIndex < $1.chapterIndex }
        state.phase = "生成文件"
        progress?(state)

        let baseName = ExportFileName.render(template: options.fileNameTemplate, name: book.name, author: book.author)
        let volumes = Self.splitVolumes(ordered, options: options)
        var files: [ExportedFile] = []
        for (index, volume) in volumes.enumerated() {
            let suffix = volumes.count > 1 ? "-\(index + 1)" : ""
            let fileName = "\(baseName)\(suffix).\(options.format.fileExtension)"
            let data: Data
            switch options.format {
            case .txt:
                let text = Self.renderTXT(chapters: volume, options: options)
                data = options.encoding.encode(text)
            case .epub:
                data = Self.renderEPUB(book: book, chapters: volume, options: options, volumeIndex: index, volumeCount: volumes.count)
            }
            files.append(ExportedFile(name: fileName, data: data, chapterIndices: volume.map(\.index)))
        }
        var done = state
        done.phase = "完成"
        done.finished = true
        progress?(done)
        return ExportResult(
            bookName: book.name, format: options.format, files: files, totalChapters: total,
            exportedChapters: ordered.count, failures: failures,
            totalBytes: files.reduce(0) { $0 + $1.data.count }
        )
    }

    // MARK: - Volumes

    static func splitVolumes(_ chapters: [ExportChapter], options: ExportOptions) -> [[ExportChapter]] {
        guard !chapters.isEmpty else { return [] }
        if options.chaptersPerVolume > 0 {
            var volumes: [[ExportChapter]] = []
            var current: [ExportChapter] = []
            for chapter in chapters {
                current.append(chapter)
                if current.count >= options.chaptersPerVolume {
                    volumes.append(current)
                    current = []
                }
            }
            if !current.isEmpty { volumes.append(current) }
            return volumes
        }
        if options.splitVolumeBytes > 0 {
            var volumes: [[ExportChapter]] = []
            var current: [ExportChapter] = []
            var bytes: Int64 = 0
            for chapter in chapters {
                let estimate = Int64(chapter.title.utf8.count + chapter.content.utf8.count + 16)
                if !current.isEmpty, bytes + estimate > options.splitVolumeBytes {
                    volumes.append(current)
                    current = []
                    bytes = 0
                }
                current.append(chapter)
                bytes += estimate
            }
            if !current.isEmpty { volumes.append(current) }
            return volumes
        }
        return [chapters]
    }

    // MARK: - TXT

    static func renderTXT(chapters: [ExportChapter], options: ExportOptions) -> String {
        var blocks: [String] = []
        for chapter in chapters {
            var block = ""
            if options.includeChapterTitle {
                block += chapter.title + "\n\n"
            }
            block += chapter.content
            blocks.append(block)
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    // MARK: - EPUB

    static func xmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func safeImageName(_ raw: String, chapterIndex: Int, position: Int) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>| \t\n\r").union(.controlCharacters)
        var cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
        if cleaned.isEmpty { cleaned = "image\(position + 1).jpg" }
        return "c\(chapterIndex)_\(position + 1)_\(cleaned)"
    }

    static func renderEPUB(book: Book, chapters: [ExportChapter], options: ExportOptions, volumeIndex: Int, volumeCount: Int) -> Data {
        let bookTitle = volumeCount > 1 ? "\(book.name)（第 \(volumeIndex + 1) 卷）" : book.name
        let identifier = "urn:uuid:\(UUID().uuidString.lowercased())"
        var items: [TransferZip.Item] = []
        // mimetype 必须是首个条目且不压缩（stored）
        items.append(.init(path: "mimetype", data: Data("application/epub+zip".utf8)))
        items.append(.init(path: "META-INF/container.xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """.utf8)))

        var manifestItems: [String] = []
        var spineItems: [String] = []
        var navItems: [String] = []
        var ncxPoints: [String] = []
        var imageItems: [(id: String, href: String, data: Data, mediaType: String)] = []
        var imageCounter = 0

        for (position, chapter) in chapters.enumerated() {
            let fileStem = String(format: "chapter_%04d", position + 1)
            let id = "ch\(String(format: "%04d", position + 1))"
            let href = "text/\(fileStem).xhtml"
            var bodyParts: [String] = []
            if options.includeChapterTitle {
                bodyParts.append("<h2>\(xmlEscape(chapter.title))</h2>")
            }
            for line in chapter.content.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                bodyParts.append("<p>\(xmlEscape(trimmed))</p>")
            }
            if options.includeImages {
                for (imageIndex, image) in chapter.images.enumerated() {
                    let name = safeImageName(image.name, chapterIndex: chapter.index, position: imageIndex)
                    let imageHref = "images/\(name)"
                    imageCounter += 1
                    let imageId = "img\(String(format: "%04d", imageCounter))"
                    imageItems.append((imageId, imageHref, image.data, image.mimeType))
                    manifestItems.append("<item id=\"\(imageId)\" href=\"\(imageHref)\" media-type=\"\(xmlEscape(image.mimeType))\"/>")
                    bodyParts.append("<p><img src=\"../\(imageHref)\" alt=\"\"/></p>")
                }
            }
            let xhtml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN" lang="zh-CN">
            <head>
              <meta charset="utf-8"/>
              <title>\(xmlEscape(chapter.title))</title>
              <link rel="stylesheet" type="text/css" href="../style.css"/>
            </head>
            <body>
            \(bodyParts.joined(separator: "\n"))
            </body>
            </html>
            """
            items.append(.init(path: "OEBPS/\(href)", data: Data(xhtml.utf8)))
            manifestItems.append("<item id=\"\(id)\" href=\"\(href)\" media-type=\"application/xhtml+xml\"/>")
            spineItems.append("<itemref idref=\"\(id)\"/>")
            navItems.append("<li><a href=\"\(href)\">\(xmlEscape(chapter.title))</a></li>")
            ncxPoints.append("""
                <navPoint id="np\(position + 1)" playOrder="\(position + 1)">
                  <navLabel><text>\(xmlEscape(chapter.title))</text></navLabel>
                  <content src="\(href)"/>
                </navPoint>
            """)
        }

        let style = """
        body { font-family: serif; line-height: 1.6; margin: 1em; }
        h2 { text-align: center; margin: 1.2em 0; }
        p { text-indent: 2em; margin: 0.4em 0; }
        """
        items.append(.init(path: "OEBPS/style.css", data: Data(style.utf8)))

        let navXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" lang="zh-CN">
        <head><meta charset="utf-8"/><title>目录</title></head>
        <body>
          <nav epub:type="toc" id="toc">
            <h1>目录</h1>
            <ol>
        \(navItems.joined(separator: "\n"))
            </ol>
          </nav>
        </body>
        </html>
        """
        items.append(.init(path: "OEBPS/nav.xhtml", data: Data(navXHTML.utf8)))

        let ncx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <head>
            <meta name="dtb:uid" content="\(identifier)"/>
            <meta name="dtb:depth" content="1"/>
            <meta name="dtb:totalPageCount" content="0"/>
            <meta name="dtb:maxPageNumber" content="0"/>
          </head>
          <docTitle><text>\(xmlEscape(bookTitle))</text></docTitle>
          <navMap>
        \(ncxPoints.joined(separator: "\n"))
          </navMap>
        </ncx>
        """
        items.append(.init(path: "OEBPS/toc.ncx", data: Data(ncx.utf8)))

        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="zh-CN">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="bookid">\(identifier)</dc:identifier>
            <dc:title>\(xmlEscape(bookTitle))</dc:title>
            <dc:creator>\(xmlEscape(book.author))</dc:creator>
            <dc:language>zh-CN</dc:language>
            <meta property="dcterms:modified">\(Self.epubTimestamp())</meta>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="style" href="style.css" media-type="text/css"/>
        \(manifestItems.joined(separator: "\n"))
          </manifest>
          <spine toc="ncx">
        \(spineItems.joined(separator: "\n"))
          </spine>
        </package>
        """
        items.append(.init(path: "OEBPS/content.opf", data: Data(opf.utf8)))
        for image in imageItems {
            items.append(.init(path: "OEBPS/\(image.href)", data: image.data))
        }
        return (try? TransferZip.write(items)) ?? Data()
    }

    private static func epubTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter.string(from: Date())
    }
}
