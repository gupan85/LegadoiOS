import Testing
import Foundation
@testable import LegadoReader
import LegadoCore

@Suite("ZIP 读取器")
struct ZipArchiveTests {
    @Test("stored 与 deflate 条目均可读取")
    func readStoredAndDeflated() throws {
        let text = String(repeating: "这是一段会被压缩的中文文本。", count: 60)
        let binary = Data((0..<256).map { UInt8($0) })
        let zip = TestZipWriter.make([
            .init("dir/stored.txt", "hello stored"),
            .init("dir/deflated.txt", text, compress: true),
            .init("dir/binary.bin", binary, compress: true)
        ])
        let archive = try ZipArchive(data: zip)
        #expect(archive.paths.contains("dir/stored.txt"))
        let stored = try archive.string(for: "dir/stored.txt")
        let deflated = try archive.string(for: "dir/deflated.txt")
        #expect(stored == "hello stored")
        #expect(deflated == text)
        let bin = try archive.data(for: "dir/binary.bin")
        #expect(bin == binary)
        #expect(throws: (any Error).self) { try archive.data(for: "missing.txt") }
    }

    @Test("非法数据抛出 invalidArchive")
    func invalidData() {
        #expect(throws: (any Error).self) { try ZipArchive(data: Data("not a zip".utf8)) }
        #expect(throws: (any Error).self) { try ZipArchive(data: Data()) }
    }
}

@Suite("TXT 解析")
struct TxtBookParserTests {
    private var sampleText: String {
        """
        书名：剑来江湖
        作者：烽火
        简介：少年下山。

        第一章 初入江湖
        山风掠过石阶，少年背着旧剑走下山门。
        他回头看了一眼，山门在雾里渐渐远了。

        第二章 下山
        长街尽头，白衣人撑着伞等他。
        两人并肩走进雨里。

        番外 后日谈
        很多年后，江湖上仍有他们的传说。
        """
    }

    @Test("UTF-8：书名/作者/章节标题与正文切分")
    func utf8Chapters() throws {
        let book = try TxtBookParser.parse(data: Data(sampleText.utf8), fileName: "剑来江湖.txt")
        #expect(book.title == "剑来江湖")
        #expect(book.author == "烽火")
        #expect(book.kind == "txt")
        #expect(book.chapters.map(\.title) == ["第一章 初入江湖", "第二章 下山", "番外 后日谈"])
        #expect(book.chapters[0].content.contains("山风掠过石阶"))
        #expect(!book.chapters[0].content.contains("第一章 初入江湖"))
        #expect(!book.chapters[0].content.contains("第二章"))
        #expect(book.chapters[1].content == "长街尽头，白衣人撑着伞等他。\n两人并肩走进雨里。")
        #expect(book.chapters[2].content == "很多年后，江湖上仍有他们的传说。")
        #expect(book.chapters.allSatisfy { !$0.isHTML })
    }

    @Test("GB18030 编码识别")
    func gb18030() throws {
        let data = try #require(sampleText.data(using: TextEncodingDetector.gb18030))
        let book = try TxtBookParser.parse(data: data, fileName: "gbk小说.txt")
        #expect(book.title == "剑来江湖")
        #expect(book.author == "烽火")
        #expect(book.chapters.count == 3)
        #expect(book.chapters[0].content.contains("山风掠过石阶"))
    }

    @Test("UTF-16LE BOM 与 UTF-8 BOM")
    func boms() throws {
        var utf16 = Data([0xFF, 0xFE])
        utf16.append(try #require(sampleText.data(using: .utf16LittleEndian)))
        let book16 = try TxtBookParser.parse(data: utf16, fileName: "bom16.txt")
        #expect(book16.chapters.count == 3)

        var utf8 = Data([0xEF, 0xBB, 0xBF])
        utf8.append(Data(sampleText.utf8))
        let book8 = try TxtBookParser.parse(data: utf8, fileName: "bom8.txt")
        #expect(book8.chapters.count == 3)
    }

    @Test("无标题长文本：按长度切块并编号")
    func noHeadingsChunked() throws {
        let line = String(repeating: "这是一段没有任何章节标题的连续正文内容。", count: 6)
        let text = Array(repeating: line, count: 30).joined(separator: "\n")
        let book = try TxtBookParser.parse(data: Data(text.utf8), fileName: "无题.txt", options: .init(fallbackChunkLength: 800))
        #expect(book.title == "无题")
        #expect(book.chapters.count > 2)
        #expect(book.chapters[0].title == "第1章")
        #expect(book.chapters[1].title == "第2章")
        #expect(book.chapters.allSatisfy { $0.content.count <= 900 })
        #expect(book.chapters.map(\.content).joined().replacingOccurrences(of: "\n", with: "") == text.replacingOccurrences(of: "\n", with: ""))
    }

    @Test("短文本无标题：单章「正文」")
    func shortText() throws {
        let book = try TxtBookParser.parse(data: Data("只有一小段正文，没有章节标题。".utf8), fileName: "短文.txt")
        #expect(book.chapters.count == 1)
        #expect(book.chapters[0].title == "正文")
        #expect(book.title == "短文")
    }

    @Test("自定义 TxtTocRule：启用/排序/禁用")
    func customRules() throws {
        let text = """
        【第一卷】
        开篇内容一。
        【第二卷】
        开篇内容二。
        """
        let rules = [
            TxtTocRule(id: 2, name: "禁用", rule: "^【.*】$", enable: false, serialNumber: 1),
            TxtTocRule(id: 1, name: "卷标题", rule: "^【[^】]+】$", enable: true, serialNumber: 1)
        ]
        let book = try TxtBookParser.parse(data: Data(text.utf8), fileName: "规则.txt", rules: rules)
        #expect(book.chapters.map(\.title) == ["【第一卷】", "【第二卷】"])
        #expect(book.chapters[0].content == "开篇内容一。")
    }

    @Test("空文件与空内容报错")
    func emptyFile() {
        #expect(throws: (any Error).self) { try TxtBookParser.parse(data: Data(), fileName: "a.txt") }
        #expect(throws: (any Error).self) { try TxtBookParser.parse(data: Data("   \n  ".utf8), fileName: "a.txt") }
    }
}

@Suite("EPUB 解析")
struct EpubBookParserTests {
    @Test("EPUB3（nav 目录）：元数据、spine 顺序、章节标题、图片改写与资源/封面")
    func epub3Nav() throws {
        let data = TestEpubBuilder.make()
        let book = try EpubBookParser.parse(data: data)
        #expect(book.title == "测试之书")
        #expect(book.author == "作者甲")
        #expect(book.kind == "epub")
        #expect(book.chapters.count == 2)
        #expect(book.chapters.map(\.title) == ["第一章 启程", "第二章 归途"])
        #expect(book.chapters.allSatisfy { $0.isHTML })
        #expect(book.chapters[0].content.contains("epub-resource://OEBPS/Images/pic.png"))
        #expect(book.chapters[0].content.contains("少年背起行囊"))
        #expect(book.chapters[1].content.contains("多年以后"))
        // 资源与封面
        #expect(book.resources["OEBPS/Images/pic.png"]?.count == 8)
        #expect(book.resources["OEBPS/Images/cover.jpg"] != nil)
        #expect(book.coverData == Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]))
        // 解析后的正文可直接交给 ContentProcessor（图片段 src 保持 epub-resource 协议）
        let processed = ContentProcessor.process(html: book.chapters[0].content, title: book.chapters[0].title)
        #expect(processed.titlePrefix == "第一章")
        #expect(processed.titleName == "启程")
        #expect(processed.paragraphs.contains { $0.kind == .image(src: "epub-resource://OEBPS/Images/pic.png", alt: "山道") })
        #expect(processed.paragraphs.first?.text == "少年背起行囊，走出山村。")
    }

    @Test("deflate 压缩的 EPUB 同样可解析")
    func compressedArchive() throws {
        let data = TestEpubBuilder.make(compress: true)
        let book = try EpubBookParser.parse(data: data)
        #expect(book.chapters.count == 2)
        #expect(book.title == "测试之书")
    }

    @Test("EPUB2（NCX 目录）回退解析")
    func ncxFallback() throws {
        let data = TestEpubBuilder.make(useNCX: true)
        let book = try EpubBookParser.parse(data: data)
        #expect(book.chapters.map(\.title) == ["第一章 启程", "第二章 归途"])
    }

    @Test("加密 EPUB 与非法数据报错")
    func errors() {
        let encrypted = TestEpubBuilder.make(extraItems: [.init("META-INF/encryption.xml", "<encryption/>")])
        do {
            _ = try EpubBookParser.parse(data: encrypted)
            Issue.record("加密 EPUB 应抛出 unsupported")
        } catch let error as LocalBookParseError {
            guard case .unsupported = error else {
                Issue.record("错误类型不符：\(error)")
                return
            }
        } catch {
            Issue.record("错误类型不符：\(error)")
        }
        #expect(throws: (any Error).self) { try EpubBookParser.parse(data: Data("not an epub".utf8)) }
    }
}
