import Foundation
import Compression

/// 本地格式样书生成器（仅在 UI 自动化测试/单元测试中使用，不随包发布任何书籍内容）：
/// 在内存中合成最小合法的 PDF / EPUB（多级目录）/ MOBI（PalmDOC）/ UMD 样本。
enum LocalBookFixtures {
    struct Sample {
        let fileName: String
        let data: Data
    }

    /// PDF 样书：5 页 + 2 卷 4 章嵌套大纲（带中文书签）+ 首页封面缩略图。
    static func pdfSample() -> Data {
        FixturePDF.make(
            pages: [
                "Chapter One: Fog Harbor at Dawn",
                "Chapter One: The Old Lighthouse",
                "Interlude: Storm Warning",
                "Chapter Two: Tempest on the Sea",
                "Chapter Two: Harbor Lights"
            ],
            outlines: [
                .init("第一部分 启航", page: 0, children: [
                    .init("第一章 雾港", page: 0),
                    .init("第二章 灯塔", page: 1)
                ]),
                .init("第二部分 归航", page: 3, children: [
                    .init("第三章 风暴", page: 3),
                    .init("第四章 港湾", page: 4)
                ])
            ],
            infoTitle: "灯塔与海",
            author: "样书作者"
        )
    }

    /// EPUB 样书：4 章 + 多级 nav（两卷 + 一个顶层章节）。
    static func epubSample() -> Data {
        FixtureEPUB.makeMultiLevel()
    }

    /// MOBI 样书：3 章（`<mbp:pagebreak>` 分节）+ PalmDOC 压缩 + 封面/内嵌图片资源。
    static func mobiSample() -> Data {
        FixtureMOBI.make(
            title: "雾中山城",
            author: "样书作者",
            sections: [
                "<html><head><title>第一章 山雨</title></head><body><h1>第一章 山雨</h1><p>清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声。</p><img recindex=\"1\" /></body></html>",
                "<html><head><title>第二章 夜行</title></head><body><h1>第二章 夜行</h1><p>夜雨敲打着窗棂，桌上的油灯忽明忽暗，少年翻开了那本旧书。</p></body></html>",
                "<html><head><title>第三章 归途</title></head><body><h1>第三章 归途</h1><p>多年以后，他终于踏上了归途，长街灯火依旧。</p></body></html>"
            ],
            cover: FixtureImages.coverPNG,
            bodyImage: FixtureImages.bodyImagePNG
        )
    }

    /// UMD 样书：3 章中文正文（zlib 压缩的 UTF-16LE）+ 封面。
    static func umdSample() -> Data {
        FixtureUMD.make(
            title: "山海旧事",
            author: "样书作者",
            chapters: [
                (title: "第一章 山雨", text: "清晨的薄雾还没有散去，青石长街上已有了脚步声。\u{2029}少年背起行囊，走出山村。"),
                (title: "第二章 夜行", text: "夜雨敲打着窗棂，桌上的油灯忽明忽暗。"),
                (title: "第三章 归途", text: "多年以后，他终于踏上了归途，长街灯火依旧。")
            ],
            cover: FixtureImages.coverPNG
        )
    }

    static func allSamples() -> [Sample] {
        [
            Sample(fileName: "灯塔与海.pdf", data: pdfSample()),
            Sample(fileName: "多级目录样书.epub", data: epubSample()),
            Sample(fileName: "雾中山城.mobi", data: mobiSample()),
            Sample(fileName: "山海旧事.umd", data: umdSample())
        ]
    }
}

private enum FixtureImages {
    /// 生成可被 UIImage 解码的渐变封面 PNG（纯 Swift 合成 PNG：签名 + IHDR + IDAT + IEND）。
    static func gradientPNG(width: Int = 120, height: Int = 168, top: (UInt8, UInt8, UInt8), bottom: (UInt8, UInt8, UInt8)) -> Data {
        var raw: [UInt8] = []
        raw.reserveCapacity((width * 3 + 1) * height)
        for y in 0..<height {
            raw.append(0) // filter: none
            let t = Double(y) / Double(max(1, height - 1))
            let r = UInt8(Double(top.0) * (1 - t) + Double(bottom.0) * t)
            let g = UInt8(Double(top.1) * (1 - t) + Double(bottom.1) * t)
            let b = UInt8(Double(top.2) * (1 - t) + Double(bottom.2) * t)
            for _ in 0..<width {
                raw.append(r); raw.append(g); raw.append(b)
            }
        }
        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        func chunk(_ type: String, _ payload: [UInt8]) {
            let typeBytes = Array(type.utf8)
            png.append(contentsOf: [UInt8((payload.count >> 24) & 0xFF), UInt8((payload.count >> 16) & 0xFF), UInt8((payload.count >> 8) & 0xFF), UInt8(payload.count & 0xFF)])
            png.append(contentsOf: typeBytes)
            png.append(contentsOf: payload)
            let crc = crc32(typeBytes + payload)
            png.append(contentsOf: [UInt8((crc >> 24) & 0xFF), UInt8((crc >> 16) & 0xFF), UInt8((crc >> 8) & 0xFF), UInt8(crc & 0xFF)])
        }
        var ihdr: [UInt8] = []
        func be32(_ v: Int, _ out: inout [UInt8]) {
            out.append(UInt8((v >> 24) & 0xFF)); out.append(UInt8((v >> 16) & 0xFF)); out.append(UInt8((v >> 8) & 0xFF)); out.append(UInt8(v & 0xFF))
        }
        be32(width, &ihdr); be32(height, &ihdr)
        ihdr.append(contentsOf: [8, 2, 0, 0, 0]) // 8-bit RGB
        chunk("IHDR", ihdr)
        chunk("IDAT", FixtureUMD.zlibDeflate(raw))
        chunk("IEND", [])
        return Data(png)
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1
            }
        }
        return ~crc
    }

    static let coverPNG = gradientPNG(top: (52, 73, 94), bottom: (22, 160, 133))
    static let bodyImagePNG = gradientPNG(width: 64, height: 48, top: (241, 196, 15), bottom: (230, 126, 34))
}

// MARK: - PDF

private enum FixturePDF {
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

    static func make(pages: [String], outlines: [Outline] = [], infoTitle: String? = nil, author: String? = nil) -> Data {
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
            for unit in text.utf16 { hex += String(format: "%04X", unit) }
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
                if !pageIds.isEmpty { parts.append("/Dest [\(pageIds[pageIndex]) 0 R /Fit]") }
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
        for id in 1...maxId { xref += String(format: "%010d 00000 n \n", offsets[id]) }
        xref += "trailer\n<< /Size \(maxId + 1) /Root \(catalogId) 0 R"
        if let infoId { xref += " /Info \(infoId) 0 R" }
        xref += " >>\nstartxref\n\(xrefOffset)\n%%EOF\n"
        out.append(Data(xref.utf8))
        return out
    }
}

// MARK: - UMD

private enum FixtureUMD {
    static func make(title: String, author: String, chapters: [(title: String, text: String)], cover: Data? = nil) -> Data {
        var out: [UInt8] = []
        func u16(_ v: UInt16) { out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: UInt32) {
            out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8((v >> 16) & 0xFF)); out.append(UInt8((v >> 24) & 0xFF))
        }
        func utf16le(_ s: String) -> [UInt8] {
            var bytes: [UInt8] = []
            for unit in s.utf16 { bytes.append(UInt8(unit & 0xFF)); bytes.append(UInt8((unit >> 8) & 0xFF)) }
            return bytes
        }
        func textSection(_ type: UInt16, _ text: String) {
            let payload = utf16le(text)
            out.append(0x23); u16(type); out.append(0x00); out.append(UInt8(payload.count + 5))
            out.append(contentsOf: payload)
        }

        out.append(contentsOf: [0x89, 0x9B, 0x9A, 0xDE])
        out.append(0x23); u16(1); out.append(0x00); out.append(0x08)
        out.append(contentsOf: [0x01, 0x00, 0x00])
        textSection(2, title)
        textSection(3, author)

        var contentBytes: [UInt8] = []
        var offsets: [Int] = []
        for chapter in chapters {
            offsets.append(contentBytes.count)
            contentBytes.append(contentsOf: utf16le(chapter.text))
        }
        out.append(0x23); u16(0x0b); out.append(0x00); out.append(0x09)
        u32(UInt32(contentBytes.count))

        let check: [UInt8] = [0x11, 0x22, 0x33, 0x44]
        out.append(0x23); u16(0x83); out.append(0x00); out.append(0x09)
        out.append(contentsOf: check)
        out.append(0x24); out.append(contentsOf: check)
        u32(UInt32(offsets.count * 4 + 9))
        for offset in offsets { u32(UInt32(offset)) }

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

        if !contentBytes.isEmpty {
            let compressed = zlibDeflate(contentBytes)
            let contentCheck: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD]
            out.append(0x23); u16(0x84); out.append(0x00); out.append(0x09)
            out.append(contentsOf: [0x01, 0x02, 0x03, 0x04])
            out.append(0x24); out.append(contentsOf: contentCheck)
            u32(UInt32(compressed.count + 9))
            out.append(contentsOf: compressed)
            out.append(0x23); u16(0x81); out.append(0x00); out.append(0x09)
            out.append(contentsOf: [0, 0, 0, 0])
            out.append(0x24); out.append(contentsOf: [0, 0, 0, 0])
            u32(13)
            out.append(contentsOf: contentCheck)
        }
        if let cover, !cover.isEmpty {
            out.append(0x23); u16(0x82); out.append(0x00); out.append(0x0A)
            out.append(0x01)
            out.append(contentsOf: check)
            out.append(0x24); out.append(contentsOf: check)
            u32(UInt32(cover.count + 9))
            out.append(contentsOf: [UInt8](cover))
        }
        out.append(0x23); u16(0x0C); out.append(0x00); out.append(0x09)
        u32(UInt32(out.count + 4))
        return Data(out)
    }

    /// 标准 zlib 流（RFC 1950）：`78 9C` + raw deflate + Adler-32。
    static func zlibDeflate(_ bytes: [UInt8]) -> [UInt8] {
        let capacity = max(64, bytes.count + bytes.count / 2 + 128)
        var output = [UInt8](repeating: 0, count: capacity)
        let written = bytes.withUnsafeBufferPointer { src -> Int in
            output.withUnsafeMutableBufferPointer { dst -> Int in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return 0 }
                return compression_encode_buffer(d, capacity, s, bytes.count, nil, COMPRESSION_ZLIB)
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

private enum FixtureMOBI {
    static func make(
        title: String,
        author: String,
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

        var resources: [[UInt8]] = []
        var coverOffset = -1
        if let bodyImage, !bodyImage.isEmpty { resources.append([UInt8](bodyImage)) }
        if let cover, !cover.isEmpty {
            coverOffset = resources.count
            resources.append([UInt8](cover))
        }

        func be32(_ v: Int) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        func exthEntry(_ type: UInt32, _ payload: [UInt8]) -> [UInt8] {
            be32(Int(type)) + be32(payload.count + 8) + payload
        }
        var exthEntries: [[UInt8]] = [
            exthEntry(100, Array(author.utf8)),
            exthEntry(503, Array(title.utf8))
        ]
        if coverOffset >= 0 { exthEntries.append(exthEntry(201, be32(coverOffset))) }
        var exth: [UInt8] = Array("EXTH".utf8)
        exth.append(contentsOf: be32(12 + exthEntries.reduce(0) { $0 + $1.count }))
        exth.append(contentsOf: be32(exthEntries.count))
        for entry in exthEntries { exth.append(contentsOf: entry) }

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
        put16(0, compression)
        put32(4, textBytes.count)
        put16(8, numTextRecords)
        put16(10, recordSize)
        put16(12, 0)
        record0.replaceSubrange(mobiStart..<(mobiStart + 4), with: Array("MOBI".utf8))
        put32(20, mobiLength)
        put32(24, 2)
        put32(28, 65001)
        put32(32, 123456)
        put32(36, 6)
        put32(84, mobiStart + mobiLength + exth.count)
        put32(88, title.utf8.count)
        record0[94] = 0
        record0[95] = 9
        put32(108, resourceStart)
        put32(112, 0)
        put32(116, 0)
        put32(128, 0x40)
        put32(240, 0)
        put32(244, -1)
        record0.append(contentsOf: exth)
        record0.append(contentsOf: Array(title.utf8))

        records.insert(record0, at: 0)
        records.append(contentsOf: resources)

        var out: [UInt8] = [UInt8](repeating: 0, count: 78)
        let nameBytes = Array(title.utf8.prefix(31))
        out.replaceSubrange(0..<nameBytes.count, with: nameBytes)
        out.replaceSubrange(60..<64, with: Array("BOOK".utf8))
        out.replaceSubrange(64..<68, with: Array("MOBI".utf8))
        out[76] = UInt8((records.count >> 8) & 0xFF)
        out[77] = UInt8(records.count & 0xFF)
        var offset = 78 + records.count * 8 + 2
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

// MARK: - EPUB

private enum FixtureEPUB {
    static func makeMultiLevel() -> Data {
        let container = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let spine = (1...4).map { "<itemref idref=\"c\($0)\"/>" }.joined()
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>多级目录样书</dc:title><dc:creator>样书作者</dc:creator>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="c1" href="text/c1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="text/c2.xhtml" media-type="application/xhtml+xml"/>
            <item id="c3" href="text/c3.xhtml" media-type="application/xhtml+xml"/>
            <item id="c4" href="text/c4.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>\(spine)</spine>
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
        let chapterTitles = ["第一章 山雨", "第二章 夜行", "第三章 长街", "第四章 归舟"]
        let chapterTexts = [
            "清晨的薄雾还没有散去，少年背起行囊，走出山村，山道两旁的野花刚刚开放。",
            "夜雨敲打着窗棂，桌上的油灯忽明忽暗，他翻开那本旧书，泛黄的纸页间夹着一片干枯的枫叶。",
            "长街灯火次第亮起，卖糖人的摊子前围满了孩童，笑语声混着炊烟，在暮色里格外温暖。",
            "多年以后，他终于踏上了归途，渡口的小船解开了缆绳，将一船旅人送往雾气弥漫的对岸。"
        ]
        var items: [FixtureZipWriter.Item] = [
            .init("mimetype", "application/epub+zip"),
            .init("META-INF/container.xml", container),
            .init("OEBPS/content.opf", opf),
            .init("OEBPS/nav.xhtml", nav)
        ]
        for index in 0..<4 {
            let html = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>c\(index + 1)</title></head>
            <body><h1>\(chapterTitles[index])</h1><p>\(chapterTexts[index])</p></body></html>
            """
            items.append(.init("OEBPS/text/c\(index + 1).xhtml", html))
        }
        return FixtureZipWriter.make(items)
    }
}

private enum FixtureZipWriter {
    struct Item {
        var name: String
        var data: Data
        init(_ name: String, _ data: Data) {
            self.name = name; self.data = data
        }
        init(_ name: String, _ text: String) {
            self.init(name, Data(text.utf8))
        }
    }

    static func make(_ items: [Item]) -> Data {
        var output: [UInt8] = []
        var central: [UInt8] = []
        for item in items {
            let nameBytes = [UInt8](item.name.utf8)
            let payload = [UInt8](item.data)
            let crc = crc32(payload)
            let localOffset = output.count
            appendU32(&output, 0x04034b50)
            appendU16(&output, 20)
            appendU16(&output, 0x0800)
            appendU16(&output, 0) // stored
            appendU16(&output, 0)
            appendU16(&output, 0)
            appendU32(&output, crc)
            appendU32(&output, UInt32(payload.count))
            appendU32(&output, UInt32(payload.count))
            appendU16(&output, UInt16(nameBytes.count))
            appendU16(&output, 0)
            output.append(contentsOf: nameBytes)
            output.append(contentsOf: payload)

            appendU32(&central, 0x02014b50)
            appendU16(&central, 20)
            appendU16(&central, 20)
            appendU16(&central, 0x0800)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, crc)
            appendU32(&central, UInt32(payload.count))
            appendU32(&central, UInt32(payload.count))
            appendU16(&central, UInt16(nameBytes.count))
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, 0)
            appendU32(&central, UInt32(localOffset))
            central.append(contentsOf: nameBytes)
        }
        let cdOffset = output.count
        output.append(contentsOf: central)
        let cdSize = central.count
        appendU32(&output, 0x06054b50)
        appendU16(&output, 0)
        appendU16(&output, 0)
        appendU16(&output, UInt16(items.count))
        appendU16(&output, UInt16(items.count))
        appendU32(&output, UInt32(cdSize))
        appendU32(&output, UInt32(cdOffset))
        appendU16(&output, 0)
        return Data(output)
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1
            }
        }
        return ~crc
    }

    private static func appendU16(_ out: inout [UInt8], _ value: UInt16) {
        out.append(UInt8(value & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendU32(_ out: inout [UInt8], _ value: UInt32) {
        out.append(UInt8(value & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
        out.append(UInt8((value >> 16) & 0xFF))
        out.append(UInt8((value >> 24) & 0xFF))
    }
}
