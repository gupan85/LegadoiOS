import Testing
import Foundation
@testable import LegadoReader
import LegadoCore

@Suite("本地格式解析：PDF / MOBI / UMD / EPUB 多级目录", .serialized)
struct LocalFormatParserTests {

    // MARK: - PDF

    private func makePdf() -> Data {
        TestPdfFixture.make(
            pages: [
                "Chapter One: Morning Mist on the Stone Road",
                "Chapter One: The Long Road South",
                "Interlude: Rain at the Ferry",
                "Chapter Two: Lanterns in the Old Street",
                "Chapter Two: The Return"
            ],
            outlines: [
                .init("Part I: Departure", page: 0, children: [
                    .init("第一章 山雨", page: 0),
                    .init("第二章 夜行", page: 1)
                ]),
                .init("Part II: Return", page: 3, children: [
                    .init("第三章 长街", page: 3),
                    .init("第四章 归舟", page: 4)
                ])
            ],
            infoTitle: "Fixture PDF Title",
            author: "Fixture Author"
        )
    }

    @Test("PDF：页数、元数据、每页正文、嵌套大纲页码映射与封面缩略图")
    func pdfParse() throws {
        let book = try LocalBookParserRegistry.parse(data: makePdf(), fileName: "sample.pdf")
        #expect(book.kind == "pdf")
        #expect(book.pdfPageCount == 5)
        #expect(book.chapters.count == 5)
        #expect(book.title == "Fixture PDF Title")
        #expect(book.author == "Fixture Author")
        #expect(book.chapters[0].content.contains("Morning Mist"))
        #expect(book.chapters[2].content.contains("Rain at the Ferry"))
        #expect(book.chapters[4].content.contains("The Return"))
        #expect(book.chapters.allSatisfy { !$0.isHTML })

        // 嵌套大纲：两卷，每卷两章；页码（0-based）正确映射
        #expect(book.toc.count == 2)
        let part1 = book.toc[0]
        #expect(part1.title == "Part I: Departure")
        #expect(part1.pageIndex == 0)
        #expect(part1.chapterIndex == 0)
        #expect(part1.children.map(\.title) == ["第一章 山雨", "第二章 夜行"])
        #expect(part1.children.map(\.pageIndex) == [0, 1])
        let part2 = book.toc[1]
        #expect(part2.children.map(\.title) == ["第三章 长街", "第四章 归舟"])
        #expect(part2.children.map(\.pageIndex) == [3, 4])
        #expect(book.toc.reduce(0) { $0 + $1.count } == 6)

        // 展平：深度 0/1 与顺序
        let flat = book.toc.flatMap { $0.flattened() }
        #expect(flat.count == 6)
        #expect(flat.map(\.depth) == [0, 1, 1, 0, 1, 1])
        #expect(flat[1].node.title == "第一章 山雨")

        // 章节标题：有书签的页用书签标题，其余回退为「第 N 页」
        #expect(book.chapters[0].title == "第一章 山雨")
        #expect(book.chapters[1].title == "第二章 夜行")
        #expect(book.chapters[2].title == "第 3 页")
        #expect(book.chapters[3].title == "第三章 长街")

        // 首页缩略图（JPEG 魔数）
        let cover = try #require(book.coverData)
        #expect(cover.count > 100)
        #expect(Array(cover.prefix(3)) == [0xFF, 0xD8, 0xFF])
    }

    @Test("PDF：无大纲时按页生成扁平目录；无元数据时标题回退为文件名")
    func pdfWithoutOutline() throws {
        let data = TestPdfFixture.make(pages: ["Alpha page", "Beta page", "Gamma page"])
        let book = try LocalBookParserRegistry.parse(data: data, fileName: "行走的PDF.pdf")
        #expect(book.title == "行走的PDF")
        #expect(book.chapters.count == 3)
        #expect(book.toc.count == 3)
        #expect(book.toc.map(\.chapterIndex) == [0, 1, 2])
        #expect(book.toc.map(\.pageIndex) == [0, 1, 2])
        #expect(book.toc.map(\.title) == ["第 1 页", "第 2 页", "第 3 页"])
    }

    @Test("PDF：损坏数据抛出 corrupt；PdfPagePosition 进度/缩放映射与夹取")
    func pdfCorruptAndPosition() throws {
        #expect {
            try LocalBookParserRegistry.parse(data: Data("%PDF-1.4\nnot really a pdf".utf8), fileName: "bad.pdf")
        } throws: { error in
            guard case LocalBookParseError.corrupt = error else { return false }
            return true
        }

        // 初始与默认值
        let start = PdfPagePosition()
        #expect(start.pageIndex == 0)
        #expect(start.zoom == 1.0)
        #expect(start.storedChapterPos == 100)

        // 从书架进度恢复：durChapterIndex = 页码，durChapterPos = 缩放百分比
        let restored = PdfPagePosition(bookChapterIndex: 3, chapterPos: 175)
        #expect(restored.pageIndex == 3)
        #expect(restored.zoom == 1.75)
        #expect(restored.storedChapterPos == 175)
        // 旧数据 chapterPos = 0 视为 1.0
        #expect(PdfPagePosition(bookChapterIndex: 2, chapterPos: 0).zoom == 1.0)

        // 缩放夹取 0.5...4.0
        #expect(PdfPagePosition.clampZoom(0.1) == 0.5)
        #expect(PdfPagePosition.clampZoom(9) == 4.0)
        #expect(PdfPagePosition.clampZoom(.nan) == 1.0)
        #expect(PdfPagePosition.clampZoom(.infinity) == 1.0)
        #expect(start.zoomed(by: 2).zoom == 2.0)
        #expect(start.zoomed(by: 0.1).zoom == 0.5)
        #expect(start.withZoom(3).withPage(7).pageIndex == 7)
        #expect(start.withZoom(3).withPage(7).zoom == 3.0)
        #expect(start.withZoom(30).storedChapterPos == 400)

        // 页码夹取
        #expect(restored.clamped(pageCount: 5).pageIndex == 3)
        #expect(restored.withPage(99).clamped(pageCount: 5).pageIndex == 4)
        #expect(restored.withPage(-3).clamped(pageCount: 5).pageIndex == 0)
        #expect(restored.clamped(pageCount: 0).pageIndex == 0)
        // 往返恢复一致
        let roundTrip = PdfPagePosition(bookChapterIndex: 4, chapterPos: PdfPagePosition(pageIndex: 4, zoom: 2.25).storedChapterPos)
        #expect(roundTrip.pageIndex == 4)
        #expect(roundTrip.zoom == 2.25)
    }

    // MARK: - UMD

    private func makeUmd(cover: Bool = true) -> Data {
        TestUmdFixture.make(
            title: "山海旧事",
            author: "无名氏",
            chapters: [
                (title: "第一章 山雨", text: "清晨的薄雾还没有散去，青石长街上已有了脚步声。\u{2029}少年背起行囊，走出山村。"),
                (title: "第二章 夜行", text: "夜雨敲打着窗棂，桌上的油灯忽明忽暗。"),
                (title: "第三章 归途", text: "多年以后，他终于踏上了归途。")
            ],
            cover: cover ? Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46]) : nil
        )
    }

    @Test("UMD：书名/作者/章节标题/UTF-16LE 正文与 zlib 解压（含 U+2029 分段换行）、封面")
    func umdParse() throws {
        let book = try LocalBookParserRegistry.parse(data: makeUmd(), fileName: "山海旧事.umd")
        #expect(book.kind == "umd")
        #expect(book.title == "山海旧事")
        #expect(book.author == "无名氏")
        #expect(book.chapters.count == 3)
        #expect(book.chapters.map(\.title) == ["第一章 山雨", "第二章 夜行", "第三章 归途"])
        #expect(book.chapters[0].content.hasPrefix("清晨的薄雾还没有散去"))
        #expect(book.chapters[0].content.contains("\n少年背起行囊，走出山村。"))
        #expect(!book.chapters[0].content.contains("\u{2029}"))
        #expect(book.chapters[1].content == "夜雨敲打着窗棂，桌上的油灯忽明忽暗。")
        #expect(book.chapters[2].content == "多年以后，他终于踏上了归途。")
        #expect(book.chapters.allSatisfy { !$0.isHTML })
        #expect(book.toc.map(\.title) == book.chapters.map(\.title))
        #expect(book.toc.map(\.chapterIndex) == [0, 1, 2])
        #expect(book.coverData == Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46]))
        // 大章节（跨多个 32KB 内容块）也能完整解压
        let longText = String(repeating: "这是一段用于验证多块 zlib 正文拼接的长文本。", count: 1200)
        let multi = TestUmdFixture.make(title: "长文", chapters: [(title: "长章", text: longText)])
        let parsedLong = try LocalBookParserRegistry.parse(data: multi, fileName: "长文.umd")
        #expect(parsedLong.chapters.count == 1)
        #expect(parsedLong.chapters[0].content == longText)
    }

    @Test("UMD：无封面/坏魔数/截断数据")
    func umdErrors() throws {
        let noCover = try LocalBookParserRegistry.parse(data: makeUmd(cover: false), fileName: "无封面.umd")
        #expect(noCover.coverData == nil)
        #expect(noCover.chapters.count == 3)

        #expect {
            try LocalBookParserRegistry.parse(data: Data("not umd data".utf8), fileName: "bad.umd")
        } throws: { error in
            guard case LocalBookParseError.corrupt = error else { return false }
            return true
        }

        // 截断到只有头部魔数后仍应抛错而不是崩溃
        let truncated = makeUmd().prefix(24)
        #expect(throws: (any Error).self) {
            try LocalBookParserRegistry.parse(data: Data(truncated), fileName: "trunc.umd")
        }
    }

    // MARK: - MOBI

    private func makeMobi(compression: Int = 2, withResources: Bool = true) -> Data {
        let jpegCover = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00])
        let pngImage = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        return TestMobiFixture.make(
            title: "雾中山城",
            author: "测试作者甲",
            sections: [
                "<html><head><title>第一章 山雨</title></head><body><h1>第一章 山雨</h1><p>清晨的薄雾还没有散去。</p><img recindex=\"1\" /></body></html>",
                "<html><head><title>第二章 夜行</title></head><body><h1>第二章 夜行</h1><p>夜雨敲打着窗棂，灯火忽明忽暗。</p></body></html>",
                "<html><body><h1>第三章 归途</h1><p>多年以后，他终于踏上了归途。</p></body></html>"
            ],
            compression: compression,
            cover: withResources ? jpegCover : nil,
            bodyImage: withResources ? pngImage : nil
        )
    }

    @Test("MOBI（PalmDOC 压缩）：元数据、按 pagebreak 分章、章节正文、图片资源改写与封面", arguments: [1, 2])
    func mobiParse(compression: Int) throws {
        let book = try LocalBookParserRegistry.parse(data: makeMobi(compression: compression), fileName: "雾中山城.mobi")
        #expect(book.kind == "mobi")
        #expect(book.title == "雾中山城")
        #expect(book.author == "测试作者甲")
        #expect(book.chapters.count == 3)
        #expect(book.chapters.map(\.title) == ["第一章 山雨", "第二章 夜行", "第三章 归途"])
        #expect(book.chapters.allSatisfy { $0.isHTML })
        #expect(book.chapters[0].content.contains("<h1>第一章 山雨</h1>"))
        #expect(book.chapters[0].content.contains("清晨的薄雾还没有散去。"))
        #expect(book.chapters[1].content.contains("夜雨敲打着窗棂"))
        #expect(book.chapters[2].content.contains("多年以后，他终于踏上了归途。"))
        #expect(book.chapters.allSatisfy { !$0.content.contains("pagebreak") })
        #expect(book.chapters.allSatisfy { !$0.content.lowercased().contains("<title>") })
        // 图片：<img recindex="1"> → mobi/img-0001.png 资源
        #expect(book.chapters[0].content.contains("epub-resource://mobi/img-0001.png"))
        #expect(book.resources["mobi/img-0001.png"]?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(book.chapters[1].content.contains("<img") == false)
        // 封面：EXTH coverOffset=1 → 资源第 2 项（JPEG）
        #expect(book.coverData?.prefix(3) == Data([0xFF, 0xD8, 0xFF]))
        // 扁平目录回退
        #expect(book.toc.count == 3)
        #expect(book.toc.map(\.chapterIndex) == [0, 1, 2])
        #expect(book.toc.map(\.title) == ["第一章 山雨", "第二章 夜行", "第三章 归途"])
    }

    @Test("MOBI：PalmDOC 解压器覆盖字面量拷贝、空格压缩与回溯引用；损坏/加密/类型错误")
    func mobiDecompressAndErrors() throws {
        let decompressor = PalmDocDecompressor(textRecordSize: 4096)
        // 'a' 'b' 'c' + (distance=3, length=6) 回溯引用 → abcabcabc
        let stream: [UInt8] = [0x61, 0x62, 0x63, 0x80, 27]
        #expect(try decompressor.decompress(stream) == Array("abcabcabc".utf8))
        // 0xC0 以上：空格 + (c ^ 0x80) 压缩单字节
        #expect(try decompressor.decompress([0xC1, 0xFF]) == [0x20, 0x41, 0x20, 0x7F])
        // 字面量转义：长度 2 的拷贝命令
        #expect(try decompressor.decompress([0x02, 0x00, 0x84, 0x7F]) == [0x00, 0x84, 0x7F])
        // 非法回溯距离被忽略而不崩溃
        #expect(try decompressor.decompress([0x61, 0x80, 27]) == [0x61])

        // 非 PalmDB 数据
        #expect(throws: (any Error).self) {
            try LocalBookParserRegistry.parse(data: Data(repeating: 0, count: 100), fileName: "bad.mobi")
        }
        // 截断数据
        let truncated = makeMobi().prefix(90)
        #expect(throws: (any Error).self) {
            try LocalBookParserRegistry.parse(data: Data(truncated), fileName: "trunc.mobi")
        }
    }

    // MARK: - EPUB 多级目录

    @Test("EPUB3 nav：多级目录（span 卷容器 + 嵌套 ol）映射到章节下标", arguments: [false, true])
    func epubMultiLevelNav(compress: Bool) throws {
        let data = TestEpubMultiLevelBuilder.make(useNCX: false, compress: compress)
        let book = try LocalBookParserRegistry.parse(data: data, fileName: "多级目录样书.epub")
        #expect(book.kind == "epub")
        #expect(book.title == "多级目录样书")
        #expect(book.chapters.count == 4)
        #expect(book.chapters.map(\.title) == ["第一章 山雨", "第二章 夜行", "第三章 长街", "第四章 归舟"])

        #expect(book.toc.count == 3)
        // 第一卷：纯容器（chapterIndex == nil），两个子章节
        let volume1 = book.toc[0]
        #expect(volume1.title == "第一卷 风起")
        #expect(volume1.chapterIndex == nil)
        #expect(volume1.children.map(\.title) == ["第一章 山雨", "第二章 夜行"])
        #expect(volume1.children.map(\.chapterIndex) == [0, 1])
        // 顶层链接章节
        let chapter3 = book.toc[1]
        #expect(chapter3.title == "第三章 长街")
        #expect(chapter3.chapterIndex == 2)
        #expect(chapter3.children.isEmpty)
        // 第二卷
        let volume2 = book.toc[2]
        #expect(volume2.title == "第二卷 潮生")
        #expect(volume2.chapterIndex == nil)
        #expect(volume2.children.map(\.title) == ["第四章 归舟"])
        #expect(volume2.children.map(\.chapterIndex) == [3])
        // 展平层级
        let flat = book.toc.flatMap { $0.flattened() }
        #expect(flat.map(\.depth) == [0, 1, 1, 0, 0, 1])
        #expect(book.toc.reduce(0) { $0 + $1.count } == 6)
        // 章节正文
        #expect(book.chapters[0].isHTML)
        #expect(book.chapters[0].content.contains("第一章 山雨的正文内容"))
        #expect(book.chapters[3].content.contains("第四章 归舟的正文内容"))
    }

    @Test("EPUB2 NCX：嵌套 navPoint 生成多级目录并映射章节")
    func epubMultiLevelNCX() throws {
        let data = TestEpubMultiLevelBuilder.make(useNCX: true)
        let book = try LocalBookParserRegistry.parse(data: data, fileName: "多级目录NCX.epub")
        #expect(book.chapters.count == 4)
        #expect(book.toc.count == 3)
        let volume1 = book.toc[0]
        #expect(volume1.title == "第一卷 风起")
        #expect(volume1.children.map(\.title) == ["第一章 山雨", "第二章 夜行"])
        #expect(volume1.children.map(\.chapterIndex) == [0, 1])
        #expect(book.toc[1].title == "第三章 长街")
        #expect(book.toc[1].chapterIndex == 2)
        let volume2 = book.toc[2]
        #expect(volume2.title == "第二卷 潮生")
        #expect(volume2.children.map(\.title) == ["第四章 归舟"])
        #expect(volume2.children.map(\.chapterIndex) == [3])
        // 章节标题取子条目（更深的章节标题优先于卷标题）
        #expect(book.chapters[0].title == "第一章 山雨")
    }
}
