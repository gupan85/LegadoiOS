import Foundation
import Compression

/// 测试用 ZIP 构造器（支持 stored 与 raw deflate），仅用于生成夹具。
enum TestZipWriter {
    struct Item {
        var name: String
        var data: Data
        var compress: Bool
        init(_ name: String, _ data: Data, compress: Bool = false) {
            self.name = name
            self.data = data
            self.compress = compress
        }
        init(_ name: String, _ text: String, compress: Bool = false) {
            self.init(name, Data(text.utf8), compress: compress)
        }
    }

    static func make(_ items: [Item]) -> Data {
        var output: [UInt8] = []
        var central: [UInt8] = []
        for item in items {
            let nameBytes = [UInt8](item.name.utf8)
            var method: UInt16 = 0
            var payload = [UInt8](item.data)
            if item.compress, !payload.isEmpty, let deflated = deflate(payload) {
                method = 8
                payload = deflated
            }
            let crc = crc32([UInt8](item.data))
            let localOffset = output.count
            // Local file header
            appendU32(&output, 0x04034b50)
            appendU16(&output, 20)
            appendU16(&output, 0x0800)
            appendU16(&output, method)
            appendU16(&output, 0)
            appendU16(&output, 0)
            appendU32(&output, crc)
            appendU32(&output, UInt32(payload.count))
            appendU32(&output, UInt32(item.data.count))
            appendU16(&output, UInt16(nameBytes.count))
            appendU16(&output, 0)
            output.append(contentsOf: nameBytes)
            output.append(contentsOf: payload)

            // Central directory header
            appendU32(&central, 0x02014b50)
            appendU16(&central, 20)
            appendU16(&central, 20)
            appendU16(&central, 0x0800)
            appendU16(&central, method)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, crc)
            appendU32(&central, UInt32(payload.count))
            appendU32(&central, UInt32(item.data.count))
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

    private static func deflate(_ input: [UInt8]) -> [UInt8]? {
        let capacity = input.count + 64
        var output = [UInt8](repeating: 0, count: capacity)
        let written = input.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                compression_encode_buffer(dst.baseAddress!, capacity, src.baseAddress!, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return Array(output.prefix(written))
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

/// 生成最小可用 EPUB 夹具。
enum TestEpubBuilder {
    static func make(
        title: String = "测试之书",
        author: String = "作者甲",
        useNCX: Bool = false,
        compress: Bool = false,
        extraItems: [TestZipWriter.Item] = []
    ) -> Data {
        let container = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        let navItem = useNCX ? "" : "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>"
        let ncxItem = useNCX ? "<item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>" : ""
        let spine = useNCX
            ? "<spine toc=\"ncx\"><itemref idref=\"c1\"/><itemref idref=\"c2\"/></spine>"
            : "<spine><itemref idref=\"c1\"/><itemref idref=\"c2\"/></spine>"
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>\(title)</dc:title>
            <dc:creator>\(author)</dc:creator>
          </metadata>
          <manifest>
            \(navItem)
            \(ncxItem)
            <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
            <item id="cover" href="Images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>
            <item id="pic" href="Images/pic.png" media-type="image/png"/>
          </manifest>
          \(spine)
        </package>
        """
        let nav = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body><nav epub:type="toc"><ol>
          <li><a href="c1.xhtml">第一章 启程</a></li>
          <li><a href="c2.xhtml">第二章 归途</a></li>
        </ol></nav></body></html>
        """
        let ncx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="p1"><navLabel><text>第一章 启程</text></navLabel><content src="c1.xhtml"/></navPoint>
            <navPoint id="p2"><navLabel><text>第二章 归途</text></navLabel><content src="c2.xhtml"/></navPoint>
          </navMap>
        </ncx>
        """
        let c1 = """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>chapter1</title><style>p{color:red}</style></head>
        <body><h1>第一章 启程</h1>
        <p>少年背起行囊，走出山村。</p>
        <p>山道两旁的野花刚刚开放。</p>
        <img src="Images/pic.png" alt="山道"/>
        <p>他回头望了一眼，继续向前。</p>
        </body></html>
        """
        let c2 = """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>chapter2</title></head>
        <body><h1>第二章 归途</h1>
        <p>多年以后，他终于踏上了归途。</p>
        </body></html>
        """
        var items: [TestZipWriter.Item] = [
            .init("mimetype", "application/epub+zip"),
            .init("META-INF/container.xml", container, compress: compress),
            .init("OEBPS/content.opf", opf, compress: compress),
            .init("OEBPS/c1.xhtml", c1, compress: compress),
            .init("OEBPS/c2.xhtml", c2, compress: compress),
            .init("OEBPS/Images/cover.jpg", Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]), compress: compress),
            .init("OEBPS/Images/pic.png", Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), compress: compress)
        ]
        if useNCX {
            items.append(.init("OEBPS/toc.ncx", ncx, compress: compress))
        } else {
            items.append(.init("OEBPS/nav.xhtml", nav, compress: compress))
        }
        items.append(contentsOf: extraItems)
        return TestZipWriter.make(items)
    }
}
