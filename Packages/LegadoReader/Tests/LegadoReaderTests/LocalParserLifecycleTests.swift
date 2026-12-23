import Testing
import Foundation
@testable import LegadoReader
import LegadoCore

@Suite("本地格式生命周期：句柄关闭、重复打开无泄漏与 CloseableParserCache", .serialized)
struct LocalParserLifecycleTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-local-fixtures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fixtures() -> [(name: String, data: Data)] {
        let txt = "书名：样书\n作者：作者\n\n第一章 开始\n这是一段正文。\n\n第二章 继续\n这是另一段正文。\n"
        let pdf = TestPdfFixture.make(
            pages: ["Page one text", "Page two text", "Page three text"],
            outlines: [.init("第一章 开篇", page: 0, children: [.init("第一节", page: 1)])]
        )
        let mobi = TestMobiFixture.make(
            title: "样书MOBI", author: "作者",
            sections: ["<html><body><h1>第一章</h1><p>正文一。</p></body></html>", "<html><body><h1>第二章</h1><p>正文二。</p></body></html>"]
        )
        let umd = TestUmdFixture.make(title: "样书UMD", author: "作者", chapters: [(title: "第一章", text: "正文一。"), (title: "第二章", text: "正文二。")])
        let epub = TestEpubMultiLevelBuilder.make()
        return [
            ("样书.txt", Data(txt.utf8)),
            ("样书.epub", epub),
            ("样书.pdf", pdf),
            ("样书.mobi", mobi),
            ("样书.umd", umd)
        ]
    }

    @Test("各格式：解析后句柄回落；显式 close 幂等；关闭后再次解析抛 closed；循环重开不泄漏")
    func handleLifecycleForAllFormats() throws {
        let base = LocalBookSource.openHandleCount
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for fixture in fixtures() {
            let url = dir.appendingPathComponent(fixture.name)
            try fixture.data.write(to: url)

            // 1) 通过注册表按文件解析：内部打开句柄并在返回前关闭
            for _ in 0..<3 {
                let parsed = try LocalBookParserRegistry.parse(fileURL: url)
                #expect(!parsed.chapters.isEmpty, "\(fixture.name) 应解析出章节")
                #expect(LocalBookSource.openHandleCount == base, "\(fixture.name) 解析后句柄应全部释放")
            }

            // 2) 显式持有解析器：打开时计数 +1，关闭后回落，重复关闭安全
            let format = try #require(LocalBookFormat.detect(fileName: fixture.name, data: fixture.data))
            let source = try LocalBookSource(fileURL: url)
            #expect(LocalBookSource.openHandleCount == base + 1)
            let parser = try LocalBookParserRegistry.makeParser(format: format, source: source)
            let book = try parser.parse()
            #expect(!book.chapters.isEmpty)
            #expect(!parser.isClosed)
            #expect(LocalBookSource.openHandleCount == base + 1)
            parser.close()
            #expect(parser.isClosed)
            #expect(LocalBookSource.openHandleCount == base)
            parser.close()
            #expect(LocalBookSource.openHandleCount == base)

            // 关闭后（来源已释放）再次解析：必须抛 closed 而不是野指针/崩溃
            #expect {
                _ = try parser.parse()
            } throws: { error in
                guard case LocalBookParseError.closed = error else { return false }
                return true
            }

            // 3) 同一文件重复“打开 → 解析 → 关闭”30 次，计数始终回落
            for _ in 0..<30 {
                let src = try LocalBookSource(fileURL: url)
                let p = try LocalBookParserRegistry.makeParser(format: format, source: src)
                _ = try p.parse()
                #expect(LocalBookSource.openHandleCount == base + 1)
                p.close()
                #expect(LocalBookSource.openHandleCount == base)
            }
        }
        #expect(LocalBookSource.openHandleCount == base)
    }

    @Test("解析器释放（deinit）自动关闭来源；未解析直接关闭也释放；内存来源计数一致")
    func automaticCloseOnDeinit() throws {
        let base = LocalBookSource.openHandleCount
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("auto.txt")
        try Data("第一章 开始\n正文内容。\n".utf8).write(to: url)

        func openParseAndDrop(_ url: URL) throws {
            let source = try LocalBookSource(fileURL: url)
            let parser = try TxtBookParser(source: source)
            _ = try parser.parse()
            #expect(LocalBookSource.openHandleCount == base + 1)
            // 离开作用域：parser 与 source 释放 → deinit 关闭
        }
        for _ in 0..<10 {
            try openParseAndDrop(url)
            #expect(LocalBookSource.openHandleCount == base)
        }

        // 打开后未解析直接关闭（模拟初始化失败/取消）
        let source = try LocalBookSource(fileURL: url)
        let parser = try EpubBookParser(source: source)
        parser.close()
        #expect(LocalBookSource.openHandleCount == base)

        // 内存来源同样计数并可关闭
        let memory = LocalBookSource(data: Data("abc".utf8), fileName: "mem.txt")
        #expect(LocalBookSource.openHandleCount == base + 1)
        #expect(try memory.readAll() == Data("abc".utf8))
        memory.close()
        #expect(LocalBookSource.openHandleCount == base)
        #expect(throws: LocalBookParseError.self) { _ = try memory.readAll() }

        // 已关闭后再次解析：数据来源也抛 closed
        let memSource = LocalBookSource(data: TestUmdFixture.make(chapters: [(title: "章", text: "正文")]), fileName: "mem.umd")
        let umd = try UmdBookParser(source: memSource)
        memSource.close()
        #expect {
            _ = try umd.parse()
        } throws: { error in
            guard case LocalBookParseError.closed = error else { return false }
            return true
        }
    }

    @Test("CloseableParserCache：同 key 复用、换 key 关闭旧实例、clear/clearIf、外部关闭后重建、创建失败清理")
    func closeableCacheLifecycle() throws {
        let base = LocalBookSource.openHandleCount
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let urlA = dir.appendingPathComponent("a.txt")
        let urlB = dir.appendingPathComponent("b.txt")
        try Data("第一章 甲\n内容甲。\n".utf8).write(to: urlA)
        try Data("第一章 乙\n内容乙。\n".utf8).write(to: urlB)

        let cache = CloseableParserCache<TxtBookParser>()
        #expect(!cache.hasOpenParser)
        #expect(cache.currentKey == nil)
        #expect(LocalBookSource.openHandleCount == base)

        func create(_ url: URL) throws -> TxtBookParser {
            try TxtBookParser(source: LocalBookSource(fileURL: url))
        }

        // 首次创建：打开一个来源
        let first = try cache.getOrCreate(key: "A") { try create(urlA) }
        #expect(cache.currentKey == "A")
        #expect(cache.hasOpenParser)
        #expect(LocalBookSource.openHandleCount == base + 1)
        #expect(try first.parse().chapters.count == 1)

        // 同 key 复用：不新建、不重复打开句柄
        let again = try cache.getOrCreate(key: "A") { try create(urlA) }
        #expect(first === again)
        #expect(LocalBookSource.openHandleCount == base + 1)

        // 换 key：关闭旧实例后再创建，句柄数不增长（不泄漏）
        let second = try cache.getOrCreate(key: "B") { try create(urlB) }
        #expect(first.isClosed)
        #expect(!second.isClosed)
        #expect(cache.currentKey == "B")
        #expect(LocalBookSource.openHandleCount == base + 1)
        #expect(try second.parse().title != "" )

        // matches 复用：匹配则复用，不匹配则换新
        let matched = try cache.getOrCreate(matches: { !$0.isClosed }) { try create(urlA) }
        #expect(matched === second)
        let replaced = try cache.getOrCreate(matches: { _ in false }) { try create(urlA) }
        #expect(second.isClosed)
        #expect(replaced !== second)
        #expect(LocalBookSource.openHandleCount == base + 1)

        // clearIf 不匹配时保持；匹配时关闭
        cache.clearIf { _ in false }
        #expect(!replaced.isClosed)
        cache.clearIf { _ in true }
        #expect(replaced.isClosed)
        #expect(!cache.hasOpenParser)
        #expect(LocalBookSource.openHandleCount == base)
        cache.clear() // 空缓存清理安全

        // 外部关闭后同 key 重建（不返回已关闭实例）
        let third = try cache.getOrCreate(key: "A") { try create(urlA) }
        #expect(!third.isClosed)
        third.close()
        #expect(cache.currentKey == "A") // 缓存仍持有引用但已关闭
        let fourth = try cache.getOrCreate(key: "A") { try create(urlA) }
        #expect(!fourth.isClosed)
        #expect(fourth !== third)
        #expect(LocalBookSource.openHandleCount == base + 1)

        // 创建抛错：先关闭旧实例、清空缓存，不遗留半开句柄
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            _ = try cache.getOrCreate(key: "C") { () throws -> TxtBookParser in throw Boom() }
        }
        #expect(fourth.isClosed)
        #expect(!cache.hasOpenParser)
        #expect(LocalBookSource.openHandleCount == base)

        // 缓存释放：当前打开实例随之关闭（deinit → parser.close → source.close）
        func useScopedCache() throws {
            let scoped = CloseableParserCache<TxtBookParser>()
            _ = try scoped.getOrCreate(key: "S") { try create(urlA) }
            #expect(LocalBookSource.openHandleCount == base + 1)
        }
        try useScopedCache()
        #expect(LocalBookSource.openHandleCount == base)
    }

    @Test("格式检测：扩展名优先、魔数嗅探、未知二进制与错误输入")
    func formatDetection() throws {
        #expect(LocalBookFormat.fromExtension("EPUB") == .epub)
        #expect(LocalBookFormat.fromExtension("txt") == .txt)
        #expect(LocalBookFormat.fromExtension("text") == .txt)
        #expect(LocalBookFormat.fromExtension("prc") == .mobi)
        #expect(LocalBookFormat.fromExtension("azw") == .azw3)
        #expect(LocalBookFormat.fromExtension("azw3") == .azw3)
        #expect(LocalBookFormat.fromExtension("umd") == .umd)
        #expect(LocalBookFormat.fromExtension("pdf") == .pdf)
        #expect(LocalBookFormat.fromExtension("docx") == nil)
        #expect(LocalBookFormat.fromExtension("") == nil)

        // 扩展名优先
        #expect(LocalBookFormat.detect(fileName: "a.txt", data: Data("%PDF-1.4".utf8)) == .txt)
        // 无扩展名/未知扩展名：按魔数嗅探
        #expect(LocalBookFormat.detect(fileName: "noext", data: TestPdfFixture.make(pages: ["x"])) == .pdf)
        #expect(LocalBookFormat.detect(fileName: "noext", data: TestUmdFixture.make(chapters: [(title: "章", text: "正文")])) == .umd)
        #expect(LocalBookFormat.detect(fileName: "noext", data: TestMobiFixture.make(sections: ["<p>x</p>"])) == .mobi)
        #expect(LocalBookFormat.detect(fileName: "noext", data: TestEpubMultiLevelBuilder.make()) == .epub)
        #expect(LocalBookFormat.detect(fileName: "noext", data: Data("纯文本内容".utf8)) == .txt)
        #expect(LocalBookFormat.detect(fileName: "noext", data: Data([0xFF, 0xFE, 0x41, 0x00])) == .txt) // UTF-16 BOM 视为文本
        #expect(LocalBookFormat.detect(fileName: "noext", data: Data([0x00, 0x01, 0x02, 0x03, 0x00, 0x55])) == nil)
        #expect(LocalBookFormat.detect(fileName: "noext", data: Data()) == nil)

        // 空文件与无法识别的二进制
        #expect {
            try LocalBookParserRegistry.parse(data: Data(), fileName: "empty.txt")
        } throws: { error in
            guard case LocalBookParseError.emptyFile = error else { return false }
            return true
        }
        #expect {
            try LocalBookParserRegistry.parse(data: Data([0x00, 0x01, 0x02, 0x03, 0x00, 0x55]), fileName: "mystery.bin")
        } throws: { error in
            guard case LocalBookParseError.unsupported = error else { return false }
            return true
        }
        #expect(LocalBookFormat.supportedExtensionsDescription.contains("MOBI"))
        #expect(LocalBookFormat.allCases.map(\.displayName) == ["TXT", "EPUB", "PDF", "MOBI", "AZW3", "UMD"])
    }

    @Test("ParsedTOCNode：展平/计数与 JSON 往返（持久化 toc 侧车）")
    func tocNodeCodable() throws {
        let toc = [
            ParsedTOCNode(title: "第一卷 风起", chapterIndex: nil, children: [
                ParsedTOCNode(title: "第一章 山雨", chapterIndex: 0),
                ParsedTOCNode(title: "第二章 夜行", chapterIndex: 1, children: [
                    ParsedTOCNode(title: "第二节 雨停", chapterIndex: 2)
                ])
            ]),
            ParsedTOCNode(title: "第三章 长街", chapterIndex: 3)
        ]
        #expect(toc.reduce(0) { $0 + $1.count } == 5)
        let flat = toc.flatMap { $0.flattened() }
        #expect(flat.map(\.depth) == [0, 1, 1, 2, 0])
        #expect(flat.map(\.node.title) == ["第一卷 风起", "第一章 山雨", "第二章 夜行", "第二节 雨停", "第三章 长街"])

        let encoded = try JSONEncoder().encode(toc)
        let decoded = try JSONDecoder().decode([ParsedTOCNode].self, from: encoded)
        #expect(decoded == toc)
        // 旧数据缺字段宽容解码
        let legacy = try JSONDecoder().decode(ParsedTOCNode.self, from: Data("{\"title\":\"章节\"}".utf8))
        #expect(legacy.title == "章节")
        #expect(legacy.chapterIndex == nil)
        #expect(legacy.pageIndex == nil)
        #expect(legacy.children.isEmpty)
    }
}
