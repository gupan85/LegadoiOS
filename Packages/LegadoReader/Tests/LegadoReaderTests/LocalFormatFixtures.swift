import Foundation
import Compression

/// 测试夹具：在测试进程内生成最小合法 PDF / MOBI / UMD 样本（不联网、不依赖外部资源）。

// MARK: - PDF

/// 最小 PDF 生成器：多页文本（Helvetica ASCII）+ 多级书签大纲（支持 UTF-16BE 中文标题）+ Info 元数据。
enum TestPdfFixture {
    struct Outline: Sendable {
        var title: String
        var page: Int
        var children: [Outline]

        init(_ title: String, page: Int, children: [Outline] = []) {
            self.title = title
            self.page = page
            self.children = children
        }
    }

    static func make(
        pages: [String],
        outlines: [Outline] = [],
        infoTitle: String? = nil,
        author: String? = nil
    ) -> Data {
        var nextId = 1
        let catalogId = nextId; nextId += 1
        let pagesId = nextId; nextId += 1
        let outlinesRootId: Int? = outlines.isEmpty ? nil : nextId
        if outlinesRootId != nil { nextId += 1 }

        final class Node {
            let spec: Outline
            let id: Int
            let parentId: Int
            var children: [Node]
            var next: Int?
            var prev: Int?
            init(spec: Outline, id: Int, parentId: Int, children: [Node]) {
                self.spec = spec; self.id = id; self.parentId = parentId; self.children = children
            }
        }
        func allocate(_ specs: [Outline], parentId: Int) -> [Node] {
            var result: [Node] = []
            for spec in specs {
                let id = nextId; nextId += 1
                let node = Node(spec: spec, id: id, parentId: parentId, children: [])
                node.children = allocate(spec.children, parentId: id)
                result.append(node)
            }
            for (index, node) in result.enumerated() {
                node.next = index + 1 < result.count ? result[index + 1].id : nil
                node.prev = index > 0 ? result[index - 1].id : nil
            }
            return result
        }
        let topNodes: [Node] = outlinesRootId.map { allocate(outlines, parentId: $0) } ?? []

        var pageIds: [Int] = []
        var contentIds: [Int] = []
        for _ in pages {
            pageIds.append(nextId); nextId += 1
            contentIds.append(nextId); nextId += 1
        }
        let fontId = nextId; nextId += 1
        let infoId: Int? = (infoTitle != nil || author != nil) ? nextId : nil
        if infoId != nil { nextId += 1 }
        let maxId = nextId - 1

        func pdfString(_ text: String) -> String {
            let isASCII = text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x7F }
            if isASCII {
                var escaped = ""
                for ch in text {
                    if ch == "(" || ch == ")" || ch == "\\" { escaped.append("\\") }
                    escaped.append(ch)
                }
                return "(\(escaped))"
            }
            var hex = "FEFF"
            for unit in text.utf16 {
                hex += String(format: "%04X", unit)
            }
            return "<\(hex)>"
        }

        var bodies: [(Int, String)] = []

        func descendants(_ nodes: [Node]) -> Int {
            nodes.reduce(0) { $0 + 1 + descendants($1.children) }
        }
        func emitNodes(_ nodes: [Node]) {
            for node in nodes {
                let pageIndex = min(max(0, node.spec.page), max(0, pages.count - 1))
                var parts = ["/Title \(pdfString(node.spec.title))", "/Parent \(node.parentId) 0 R"]
                if !pageIds.isEmpty {
                    parts.append("/Dest [\(pageIds[pageIndex]) 0 R /Fit]")
                }
                if let next = node.next { parts.append("/Next \(next) 0 R") }
                if let prev = node.prev { parts.append("/Prev \(prev) 0 R") }
                if let first = node.children.first, let last = node.children.last {
                    parts.append("/First \(first.id) 0 R")
                    parts.append("/Last \(last.id) 0 R")
                    parts.append("/Count \(descendants(node.children))")
                }
                bodies.append((node.id, "<< " + parts.joined(separator: " ") + " >>"))
                emitNodes(node.children)
            }
        }
        emitNodes(topNodes)

        var catalog = "<< /Type /Catalog /Pages \(pagesId) 0 R"
        if let outlinesRootId, let first = topNodes.first, let last = topNodes.last {
            catalog += " /Outlines \(outlinesRootId) 0 R /PageMode /UseOutlines"
            bodies.append((outlinesRootId, "<< /Type /Outlines /First \(first.id) 0 R /Last \(last.id) 0 R /Count \(descendants(topNodes)) >>"))
        }
        catalog += " >>"
        bodies.append((catalogId, catalog))
        bodies.append((pagesId, "<< /Type /Pages /Kids [\(pageIds.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(pages.count) >>"))

        for (index, text) in pages.enumerated() {
            bodies.append((pageIds[index], "<< /Type /Page /Parent \(pagesId) 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 \(fontId) 0 R >> >> /Contents \(contentIds[index]) 0 R >>"))
            let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)")
            let stream = "BT /F1 18 Tf 72 760 Td (\(escaped)) Tj ET\n"
            let streamBytes = [UInt8](stream.utf8)
            bodies.append((contentIds[index], "<< /Length \(streamBytes.count) >>\nstream\n\(stream)endstream"))
        }
        bodies.append((fontId, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"))
        if let infoId {
            var parts: [String] = []
            if let infoTitle { parts.append("/Title \(pdfString(infoTitle))") }
            if let author { parts.append("/Author \(pdfString(author))") }
            bodies.append((infoId, "<< " + parts.joined(separator: " ") + " >>"))
        }
        bodies.sort { $0.0 < $1.0 }

        var out = Data("%PDF-1.4\n".utf8)
        out.append(contentsOf: [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        var offsets = [Int](repeating: 0, count: maxId + 1)
        for (id, body) in bodies {
            offsets[id] = out.count
            out.append(Data("\(id) 0 obj\n\(body)\nendobj\n".utf8))
        }
        let xrefOffset = out.count
        var xref = "xref\n0 \(maxId + 1)\n0000000000 65535 f \n"
        for id in 1...maxId {
            xref += String(format: "%010d 00000 n \n", offsets[id])
        }
        xref += "trailer\n<< /Size \(maxId + 1) /Root \(catalogId) 0 R"
        if let infoId { xref += " /Info \(infoId) 0 R" }
        xref += " >>\nstartxref\n\(xrefOffset)\n%%EOF\n"
        out.append(Data(xref.utf8))
        return out
    }
}

// MARK: - UMD

/// 最小 UMD 生成器：对齐 umdlib 的 `UmdHeader`/`UmdChapters`/`UmdCover` 写出布局与 UmdReader 读取契约：
/// 标题段（0x84，附加校验号与段校验号相同）→ 章节标题；正文段（0x84，附加校验号不同）→ zlib 压缩的 UTF-16LE 正文。
enum TestUmdFixture {
    static func make(
        title: String = "测试UMD",
        author: String = "UMD作者",
        chapters: [(title: String, text: String)],
        cover: Data? = nil
    ) -> Data {
        var out: [UInt8] = []
        func u16(_ v: UInt16) { out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: UInt32) {
            out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8((v >> 16) & 0xFF)); out.append(UInt8((v >> 24) & 0xFF))
        }
        func utf16le(_ s: String) -> [UInt8] {
            var bytes: [UInt8] = []
            for unit in s.utf16 {
                bytes.append(UInt8(unit & 0xFF)); bytes.append(UInt8((unit >> 8) & 0xFF))
            }
            return bytes
        }
        /// 文本段：`#` + type(2) + flag + len(含 5 字节头) + payload。
        func textSection(_ type: UInt16, _ text: String) {
            let payload = utf16le(text)
            out.append(0x23); u16(type); out.append(0x00); out.append(UInt8(payload.count + 5))
            out.append(contentsOf: payload)
        }

        // 文件头
        out.append(contentsOf: [0x89, 0x9B, 0x9A, 0xDE])
        out.append(0x23); u16(1); out.append(0x00); out.append(0x08)
        out.append(contentsOf: [0x01, 0x00, 0x00])
        textSection(2, title)
        textSection(3, author)

        // 正文字节（UTF-16LE 拼接）与章节偏移
        var contentBytes: [UInt8] = []
        var offsets: [Int] = []
        for chapter in chapters {
            offsets.append(contentBytes.count)
            contentBytes.append(contentsOf: utf16le(chapter.text))
        }
        // 0x0b 正文总长度
        out.append(0x23); u16(0x0b); out.append(0x00); out.append(0x09)
        u32(UInt32(contentBytes.count))
        // 0x83 章节偏移
        let check: [UInt8] = [0x11, 0x22, 0x33, 0x44]
        out.append(0x23); u16(0x83); out.append(0x00); out.append(0x09)
        out.append(contentsOf: check)
        out.append(0x24); out.append(contentsOf: check)
        u32(UInt32(offsets.count * 4 + 9))
        for offset in offsets { u32(UInt32(offset)) }
        // 0x84 章节标题（附加校验号与段校验号一致）
        let titlesCheck: [UInt8] = [0x55, 0x66, 0x77, 0x88]
        var titlePayload: [UInt8] = []
        for chapter in chapters {
            let bytes = utf16le(chapter.title)
            titlePayload.append(UInt8(bytes.count))
            titlePayload.append(contentsOf: bytes)
        }
        out.append(0x23); u16(0x84); out.append(0x00); out.append(0x09)
        out.append(contentsOf: titlesCheck)
        out.append(0x24); out.append(contentsOf: titlesCheck)
        u32(UInt32(titlePayload.count + 9))
        out.append(contentsOf: titlePayload)
        // 0x84 正文块（附加校验号与段校验号不同）
        let contentCheck: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD]
        let sectionCheck: [UInt8] = [0x01, 0x02, 0x03, 0x04]
        if !contentBytes.isEmpty {
            let chunkSize = 32768
            var cursor = 0
            out.append(0x23); u16(0x84); out.append(0x00); out.append(0x09)
            out.append(contentsOf: sectionCheck)
            var chunkCount = 0
            while cursor < contentBytes.count {
                let end = min(cursor + chunkSize, contentBytes.count)
                let compressed = zlibDeflate(Array(contentBytes[cursor..<end]))
                out.append(0x24); out.append(contentsOf: contentCheck)
                u32(UInt32(compressed.count + 9))
                out.append(contentsOf: compressed)
                cursor = end
                chunkCount += 1
            }
            // 结束块 0x81
            out.append(0x23); u16(0x81); out.append(0x00); out.append(0x09)
            out.append(contentsOf: [0, 0, 0, 0])
            out.append(0x24); out.append(contentsOf: [0, 0, 0, 0])
            u32(UInt32(chunkCount * 4 + 9))
            for _ in 0..<chunkCount { out.append(contentsOf: contentCheck) }
        }
        // 封面 0x82
        if let cover, !cover.isEmpty {
            out.append(0x23); u16(0x82); out.append(0x00); out.append(0x0A)
            out.append(0x01)
            out.append(contentsOf: check)
            out.append(0x24); out.append(contentsOf: check)
            u32(UInt32(cover.count + 9))
            out.append(contentsOf: [UInt8](cover))
        }
        // 结束 0x0C
        out.append(0x23); u16(0x0C); out.append(0x00); out.append(0x09)
        u32(UInt32(out.count + 4))
        return Data(out)
    }

    /// 标准 zlib 流（RFC 1950）：2 字节头 `78 9C` + raw deflate（Compression 框架输出）+ Adler-32 校验。
    static func zlibDeflate(_ bytes: [UInt8]) -> [UInt8] {
        let capacity = max(64, bytes.count + bytes.count / 2 + 128)
        var output = [UInt8](repeating: 0, count: capacity)
        let written = bytes.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                compression_encode_buffer(dst.baseAddress!, capacity, src.baseAddress!, bytes.count, nil, COMPRESSION_ZLIB)
            }
        }
        let deflated = written > 0 ? Array(output.prefix(written)) : bytes
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        let adler = (b << 16) | a
        return [0x78, 0x9C] + deflated + [UInt8((adler >> 24) & 0xFF), UInt8((adler >> 16) & 0xFF), UInt8((adler >> 8) & 0xFF), UInt8(adler & 0xFF)]
    }
}

// MARK: - MOBI

/// 最小 MOBI（KF6 / PalmDOC）生成器：PalmDB 头 + 记录 0（PalmDOC + MOBI 头 + EXTH + 书名）+ 文本记录 + 资源记录。
/// 无 NCX 索引（indx = -1），章节由 `<mbp:pagebreak>` 切分；正文记录可用 compression=1（未压缩）或 2（PalmDOC 字面量转义）。
enum TestMobiFixture {
    static func make(
        title: String = "测试MOBI",
        author: String = "MOBI作者",
        sections: [String],
        compression: Int = 2,
        cover: Data? = nil,
        bodyImage: Data? = nil,
        recordSize: Int = 4096
    ) -> Data {
        let fullText = sections.joined(separator: "<mbp:pagebreak/>")
        let textBytes = [UInt8](fullText.utf8)
        var records: [[UInt8]] = []
        var textCursor = 0
        while textCursor < textBytes.count {
            let end = min(textCursor + recordSize, textBytes.count)
            let chunk = Array(textBytes[textCursor..<end])
            records.append(compression == 2 ? palmDocLiteralEncode(chunk) : chunk)
            textCursor = end
        }
        if records.isEmpty { records = [[]] }
        let numTextRecords = records.count
        let resourceStart = 1 + numTextRecords

        // 资源记录：bodyImage（recindex 1 → resource 0）在前，封面在后。
        var resources: [[UInt8]] = []
        var coverOffset = -1
        if let bodyImage, !bodyImage.isEmpty {
            resources.append([UInt8](bodyImage))
        }
        if let cover, !cover.isEmpty {
            coverOffset = resources.count
            resources.append([UInt8](cover))
        }

        // EXTH
        func exthEntry(_ type: UInt32, _ payload: [UInt8]) -> [UInt8] {
            var bytes: [UInt8] = []
            func u32(_ v: UInt32) {
                bytes.append(UInt8((v >> 24) & 0xFF)); bytes.append(UInt8((v >> 16) & 0xFF))
                bytes.append(UInt8((v >> 8) & 0xFF)); bytes.append(UInt8(v & 0xFF))
            }
            u32(type); u32(UInt32(payload.count + 8))
            bytes.append(contentsOf: payload)
            return bytes
        }
        func be32(_ v: Int) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        var exthEntries: [[UInt8]] = [
            exthEntry(100, Array(author.utf8)),
            exthEntry(503, Array(title.utf8))
        ]
        if coverOffset >= 0 {
            exthEntries.append(exthEntry(201, be32(coverOffset)))
        }
        var exth: [UInt8] = Array("EXTH".utf8)
        let exthBodyLength = exthEntries.reduce(0) { $0 + $1.count }
        exth.append(contentsOf: be32(12 + exthBodyLength))
        exth.append(contentsOf: be32(exthEntries.count))
        for entry in exthEntries { exth.append(contentsOf: entry) }

        // MOBI 头（长度 264；尾随标志/INDX 位于 240/244）
        let mobiLength = 264
        let mobiStart = 16
        var record0 = [UInt8](repeating: 0, count: mobiStart + mobiLength)
        func put16(_ offset: Int, _ value: Int) {
            record0[offset] = UInt8((value >> 8) & 0xFF); record0[offset + 1] = UInt8(value & 0xFF)
        }
        func put32(_ offset: Int, _ value: Int) {
            record0[offset] = UInt8((value >> 24) & 0xFF); record0[offset + 1] = UInt8((value >> 16) & 0xFF)
            record0[offset + 2] = UInt8((value >> 8) & 0xFF); record0[offset + 3] = UInt8(value & 0xFF)
        }
        // PalmDOC header
        put16(0, compression)
        put32(4, textBytes.count)
        put16(8, numTextRecords)
        put16(10, recordSize)
        put16(12, 0)
        // MOBI header
        record0.replaceSubrange(mobiStart..<(mobiStart + 4), with: Array("MOBI".utf8))
        put32(20, mobiLength)
        put32(24, 2)        // book
        put32(28, 65001)    // UTF-8
        put32(32, 123456)
        put32(36, 6)        // KF6
        let titleOffset = mobiStart + mobiLength + exth.count
        put32(84, titleOffset)
        put32(88, title.utf8.count)
        record0[94] = 0     // locale region
        record0[95] = 9     // locale language en
        put32(108, resourceStart)
        put32(112, 0)
        put32(116, 0)
        put32(128, 0x40)    // EXTH exists
        put32(240, 0)       // trailing flags
        put32(244, -1)      // no INDX
        record0.append(contentsOf: exth)
        record0.append(contentsOf: Array(title.utf8))

        records.insert(record0, at: 0)
        records.append(contentsOf: resources)

        // PalmDB 头
        var out: [UInt8] = [UInt8](repeating: 0, count: 78)
        let nameBytes = Array(title.utf8.prefix(31))
        out.replaceSubrange(0..<nameBytes.count, with: nameBytes)
        out.replaceSubrange(60..<64, with: Array("BOOK".utf8))
        out.replaceSubrange(64..<68, with: Array("MOBI".utf8))
        out[76] = UInt8((records.count >> 8) & 0xFF)
        out[77] = UInt8(records.count & 0xFF)
        // 记录表（8 字节/项：偏移 + 属性/ID）
        let tableSize = records.count * 8
        var offset = 78 + tableSize + 2 // +2 空记录间隙（与真实文件一致的常见值）
        var table: [UInt8] = []
        for (index, record) in records.enumerated() {
            table.append(contentsOf: be32(offset))
            table.append(contentsOf: index == 0 ? [0, 0, 0, 0] : [0, 0, 0, UInt8(index & 0xFF)])
            offset += record.count
        }
        out.append(contentsOf: table)
        out.append(contentsOf: [0, 0])
        for record in records { out.append(contentsOf: record) }
        return Data(out)
    }

    /// PalmDOC LZ77 字面量转义编码：每 8 字节加 `0x08` 前缀（1...8 为字面量拷贝命令），可被解压器无损还原。
    static func palmDocLiteralEncode(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var i = 0
        while i < bytes.count {
            let count = min(8, bytes.count - i)
            out.append(UInt8(count))
            out.append(contentsOf: bytes[i..<(i + count)])
            i += count
        }
        return out
    }
}

// MARK: - EPUB（多级目录）

/// 多级目录 EPUB：
/// - nav（EPUB3）：`第一卷 风起`（span 容器）→ 第一章/第二章；`第三章 长街` 为顶层链接；`第二卷 潮生` → 第四章。
/// - NCX（EPUB2）：同样的 2 层嵌套 navPoint。
enum TestEpubMultiLevelBuilder {
    static func make(useNCX: Bool = false, compress: Bool = false) -> Data {
        let container = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let navItem = useNCX ? "" : "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>"
        let ncxItem = useNCX ? "<item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>" : ""
        let spine = (1...4).map { "<itemref idref=\"c\($0)\"/>" }.joined()
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>多级目录样书</dc:title><dc:creator>样书作者</dc:creator>
          </metadata>
          <manifest>
            \(navItem)\(ncxItem)
            <item id="c1" href="text/c1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="text/c2.xhtml" media-type="application/xhtml+xml"/>
            <item id="c3" href="text/c3.xhtml" media-type="application/xhtml+xml"/>
            <item id="c4" href="text/c4.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          \(useNCX ? "<spine toc=\"ncx\">\(spine)</spine>" : "<spine>\(spine)</spine>")
        </package>
        """
        let nav = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body><nav epub:type="toc"><ol>
          <li><span>第一卷 风起</span><ol>
            <li><a href="text/c1.xhtml">第一章 山雨</a></li>
            <li><a href="text/c2.xhtml">第二章 夜行</a></li>
          </ol></li>
          <li><a href="text/c3.xhtml">第三章 长街</a></li>
          <li><span>第二卷 潮生</span><ol>
            <li><a href="text/c4.xhtml">第四章 归舟</a></li>
          </ol></li>
        </ol></nav></body></html>
        """
        let ncx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="v1" playOrder="1"><navLabel><text>第一卷 风起</text></navLabel><content src="text/c1.xhtml"/>
              <navPoint id="p1" playOrder="2"><navLabel><text>第一章 山雨</text></navLabel><content src="text/c1.xhtml"/></navPoint>
              <navPoint id="p2" playOrder="3"><navLabel><text>第二章 夜行</text></navLabel><content src="text/c2.xhtml"/></navPoint>
            </navPoint>
            <navPoint id="p3" playOrder="4"><navLabel><text>第三章 长街</text></navLabel><content src="text/c3.xhtml"/></navPoint>
            <navPoint id="v2" playOrder="5"><navLabel><text>第二卷 潮生</text></navLabel><content src="text/c4.xhtml"/>
              <navPoint id="p4" playOrder="6"><navLabel><text>第四章 归舟</text></navLabel><content src="text/c4.xhtml"/></navPoint>
            </navPoint>
          </navMap>
        </ncx>
        """
        let bodies = [
            "第一章 山雨", "第二章 夜行", "第三章 长街", "第四章 归舟"
        ]
        var items: [TestZipWriter.Item] = [
            .init("mimetype", "application/epub+zip"),
            .init("META-INF/container.xml", container, compress: compress),
            .init("OEBPS/content.opf", opf, compress: compress),
            .init("OEBPS/nav.xhtml", nav, compress: compress),
            .init("OEBPS/toc.ncx", ncx, compress: compress)
        ]
        for (index, title) in bodies.enumerated() {
            let html = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>c\(index + 1)</title></head>
            <body><h1>\(title)</h1><p>\(title)的正文内容，用于验证多级目录跳转后的章节正文。</p></body></html>
            """
            items.append(.init("OEBPS/text/c\(index + 1).xhtml", html, compress: compress))
        }
        return TestZipWriter.make(items)
    }
}
