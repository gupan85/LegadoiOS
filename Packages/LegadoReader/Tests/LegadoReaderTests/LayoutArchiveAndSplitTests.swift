import Testing
import Foundation
@testable import LegadoReader
import LegadoCore

@Suite("排版包导入导出")
struct LayoutArchiveTests {

    @Test("排版包 zip 往返：模板/排版/交互字段与清单")
    func roundTrip() throws {
        var config = ReadConfig()
        config.name = "测试排版"
        config.textSize = 23
        config.textFont = "STSongti-SC-Regular"
        config.punctuationCompress = "adjacentLineEnd"
        config.hangingPunctuation = true
        config.tipHeaderLeftTemplate = "{书名} · {章节序号}"
        config.paddingTopBottomLinked = false
        config.autoPageInterval = 5
        config.volumeKeyPage = true
        config.disableTapTurn = true
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let data = try LayoutArchive.archive(config: config, date: date)

        let zip = try ZipArchive(data: data)
        #expect(zip.paths.contains(LayoutArchive.manifestPath))
        #expect(zip.paths.contains(LayoutArchive.configPath))
        let manifest = try #require(try LayoutArchive.manifest(in: data))
        #expect(manifest.format == LayoutArchive.formatName)
        #expect(manifest.version == LayoutArchive.formatVersion)
        #expect(manifest.configName == "测试排版")
        #expect(manifest.createdAt == 1_790_000_000_000)
        #expect(try LayoutArchive.parse(data) == config)
    }

    @Test("导入错误：非 zip / 缺配置 / 版本或格式不支持 / 清单损坏 / 无清单 deflate")
    func invalidAndBareArchives() throws {
        #expect(throws: LayoutArchiveError.self) { _ = try LayoutArchive.parse(Data("not a zip".utf8)) }
        let encoder = JSONEncoder()
        let configData = try encoder.encode(ReadConfig())

        let missing = TestZipWriter.make([
            .init("manifest.json", try encoder.encode(LayoutArchive.Manifest(configName: "缺配置")))
        ])
        #expect(throws: LayoutArchiveError.missingConfig) { _ = try LayoutArchive.parse(missing) }

        let badVersion = TestZipWriter.make([
            .init("manifest.json", try encoder.encode(LayoutArchive.Manifest(version: 99))),
            .init("readconfig.json", configData)
        ])
        #expect(throws: LayoutArchiveError.unsupportedVersion(99)) { _ = try LayoutArchive.parse(badVersion) }

        let badFormat = TestZipWriter.make([
            .init("manifest.json", try encoder.encode(LayoutArchive.Manifest(format: "other"))),
            .init("readconfig.json", configData)
        ])
        #expect(throws: LayoutArchiveError.unsupportedFormat("other")) { _ = try LayoutArchive.parse(badFormat) }

        let corrupt = TestZipWriter.make([
            .init("manifest.json", "{not json"),
            .init("readconfig.json", configData)
        ])
        #expect(throws: LayoutArchiveError.self) { _ = try LayoutArchive.parse(corrupt) }

        let badConfig = TestZipWriter.make([
            .init("readconfig.json", "{not json")
        ])
        #expect(throws: LayoutArchiveError.self) { _ = try LayoutArchive.parse(badConfig) }

        // 无 manifest 但含 readconfig（deflate 压缩条目）也可导入
        let bare = TestZipWriter.make([.init("readconfig.json", configData, compress: true)])
        #expect(try LayoutArchive.parse(bare) == ReadConfig())
        #expect(try LayoutArchive.manifest(in: bare) == nil)
    }
}

@Suite("超长章节拆分")
struct ChapterSplitterTests {

    @Test("超长纯文本按行边界拆分并编号")
    func splitsOversizedPlainText() {
        let line = "清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声。\n"
        let content = String(repeating: line, count: 800)
        let chapter = ParsedChapter(title: "第一章 很长", content: content)
        let short = ParsedChapter(title: "第二章 很短", content: "短内容。")
        let result = ChapterSplitter.splitOversized([chapter, short], maxLength: 5000)
        #expect(result.count >= 3)
        #expect(result.last?.title == "第二章 很短")
        let parts = result.filter { $0.title.hasPrefix("第一章 很长（") }
        #expect(parts.count == result.count - 1)
        #expect(parts.first?.title.hasSuffix("（1/\(parts.count)）") == true)
        #expect(parts.last?.title.hasSuffix("（\(parts.count)/\(parts.count)）") == true)
        #expect(parts.allSatisfy { ($0.content as NSString).length <= 5000 })
        #expect(parts.map(\.content).joined() == content)
    }

    @Test("单行超长硬切、HTML 与短章节不变")
    func hardSplitAndUnchanged() {
        let long = String(repeating: "薄雾", count: 3000)
        let result = ChapterSplitter.splitOversized([ParsedChapter(title: "长行", content: long)], maxLength: 1000)
        #expect(result.count == 6)
        #expect(result.map(\.content).joined() == long)
        #expect(result.allSatisfy { ($0.content as NSString).length <= 1000 })

        let html = ParsedChapter(title: "HTML", content: String(repeating: "<p>长</p>", count: 500), isHTML: true)
        let short = ParsedChapter(title: "短", content: "短文本")
        #expect(ChapterSplitter.splitOversized([html, short], maxLength: 500) == [html, short])
    }

    @Test("EMOJI 代理对不被硬切劈开")
    func surrogateBoundary() {
        let text = String(repeating: "😀", count: 600)
        let result = ChapterSplitter.splitOversized([ParsedChapter(title: "表情", content: text)], maxLength: 501)
        #expect(result.count >= 2)
        #expect(result.map(\.content).joined() == text)
        for item in result {
            let ns = item.content as NSString
            var index = 0
            while index < ns.length {
                let code = ns.character(at: index)
                if code >= 0xD800 && code <= 0xDBFF {
                    #expect(index + 1 < ns.length)
                    let low = index + 1 < ns.length ? ns.character(at: index + 1) : 0
                    #expect(low >= 0xDC00 && low <= 0xDFFF)
                    index += 2
                } else {
                    index += 1
                }
            }
        }
    }
}
