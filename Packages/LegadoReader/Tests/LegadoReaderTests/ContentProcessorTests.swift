import Testing
import Foundation
@testable import LegadoReader

@Suite("ContentProcessor 正文预处理")
struct ContentProcessorTests {
    @Test("HTML 段落/实体/换行/图片抽取")
    func htmlExtraction() {
        let html = """
        <div id="content">
        <p>第一段&nbsp;内容&amp;实体</p>
        <p>第二段<br/>换行后</p>
        <img src="https://example.com/a.jpg" alt="插图">
        <p>&#31532;&#19977;&#27573;</p>
        <script>var a = 1;</script>
        <style>.x{color:red}</style>
        </div>
        """
        let paragraphs = ContentProcessor.extractParagraphs(from: html)
        #expect(paragraphs.count == 5)
        #expect(paragraphs[0].text == "第一段\u{00A0}内容&实体")
        #expect(paragraphs[1].kind == .text)
        #expect(paragraphs[2].text.contains("换行后"))
        #expect(paragraphs[3].kind == .image(src: "https://example.com/a.jpg", alt: "插图"))
        #expect(paragraphs[4].text == "第三段")
        #expect(!paragraphs.contains(where: { $0.text.contains("var a") || $0.text.contains("color:red") }))
    }

    @Test("去重正文开头重复标题（含章节号与空白差异）")
    func duplicateTitleRemoved() {
        let content = """
        第一章　初入江湖

        第一章 初入江湖

        　　山风掠过山脊，少年背剑下山。
        <p>真正的正文从这里开始。</p>
        """
        let processed = ContentProcessor.process(html: content, title: "第一章 初入江湖")
        #expect(processed.paragraphs.count == 2)
        #expect(processed.paragraphs[0].text == "山风掠过山脊，少年背剑下山。")
        #expect(processed.paragraphs[1].text == "真正的正文从这里开始。")
        #expect(processed.titlePrefix == "第一章")
        #expect(processed.titleName == "初入江湖")
        #expect(processed.titleLength == 8)
        #expect(processed.plainText == "山风掠过山脊，少年背剑下山。\n真正的正文从这里开始。")
        #expect(processed.paragraphs[0].utf16Offset == 0)
        #expect(processed.paragraphs[1].utf16Offset == 15)
    }

    @Test("重新分段：超长段落按句末标点拆分")
    func reSegment() {
        let sentence = "这是一句用来测试重新分段的句子，长度刚好超过限制。"
        let body = String(repeating: sentence, count: 12)
        let processed = ContentProcessor.process(html: body, title: "第1章 测试", options: .init(reSegment: true, reSegmentMaxLength: 60))
        #expect(processed.paragraphs.count > 1)
        #expect(processed.paragraphs.allSatisfy { $0.text.count <= 140 })
        #expect(processed.paragraphs.map(\.text).joined() == body)
    }

    @Test("简繁转换：繁→简 / 简→繁")
    func chineseConversion() {
        let traditional = "這是一段繁體中文，風雨中的劍客。"
        let simplified = ContentProcessor.process(html: traditional, title: "第一章 測試", options: .init(toSimplified: true))
        #expect(simplified.paragraphs.first?.text == "这是一段繁体中文，风雨中的剑客。")
        let back = ContentProcessor.process(html: "这是一段简体中文。", title: "第一章 测试", options: .init(toTraditional: true))
        #expect(back.paragraphs.first?.text == "這是一段簡體中文。")
    }

    @Test("章节标题拆分")
    func titleSplit() {
        #expect(ChapterTitleParser.split("第一章 初入江湖")?.prefix == "第一章")
        #expect(ChapterTitleParser.split("第一章 初入江湖")?.name == "初入江湖")
        #expect(ChapterTitleParser.split("番外1 后日谈")?.prefix == "番外1")
        #expect(ChapterTitleParser.split("第12章") == nil)
        #expect(ChapterTitleParser.split("序章 起点") == nil)
        #expect(ChapterTitleParser.split("第一卷 第三十章 大战")?.prefix == "第一卷 第三十章")
        #expect(ChapterTitleParser.split("第一卷 第三十章 大战")?.name == "大战")
    }

    @Test("纯文本按行成段并 trim 全角空格")
    func plainTextParagraphs() {
        let text = "　　第一段。\n\n　第二段。\n第三段。"
        let paragraphs = ContentProcessor.extractParagraphs(from: text)
        #expect(paragraphs.map(\.text) == ["第一段。", "第二段。", "第三段。"])
    }
}
