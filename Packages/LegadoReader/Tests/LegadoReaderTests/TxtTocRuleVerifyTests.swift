import Foundation
import Testing
@testable import LegadoReader
import LegadoCore

@Suite("TXT 目录规则：示例匹配、样本文本分章验证与导入生效")
struct TxtTocRuleVerifyTests {

    private let sample = """
    书名：样书
    作者：某人

    第一章 初见
    她推开门，看见院子里的老槐树又抽了新芽。
    风吹过屋檐，铃铛轻响。

    第二章 再会
    他笑了笑，把手中的信递了过去。

    第三章 离别
    雨下了一整夜，站台上的灯一直亮着。
    """

    @Test("单条规则示例匹配：命中/未命中、非法正则与空规则")
    func ruleMatchesLine() {
        let rule = TxtTocRule(id: 1, name: "中文章节", rule: "^[　\\s]*第[一二三四五六七八九十]+章\\s+.*$", example: "第一章 初见")
        #expect(TxtBookParser.ruleMatchesLine(rule, line: "第一章 初见"))
        #expect(TxtBookParser.ruleMatchesLine(rule, line: "　第十二章 归来"))
        #expect(!TxtBookParser.ruleMatchesLine(rule, line: "她推开门，看见院子里的老槐树又抽了新芽。"))
        #expect(TxtBookParser.validateRulePattern(rule.rule) == nil)

        #expect(TxtBookParser.validateRulePattern("^第[章") != nil)
        let bad = TxtTocRule(id: 2, name: "坏正则", rule: "^第[章")
        #expect(!TxtBookParser.ruleMatchesLine(bad, line: "第一章 初见"))

        let empty = TxtTocRule(id: 3, name: "空规则", rule: "   ")
        #expect(!TxtBookParser.ruleMatchesLine(empty, line: "第一章 初见"))
        #expect(TxtBookParser.validateRulePattern("   ") != nil)

        // 未锚定结尾但未到行尾的规则不算命中；匹配到距行尾 1 字符内则算命中
        let loose = TxtTocRule(id: 4, name: "无结尾锚", rule: "^第[一二三]章")
        #expect(!TxtBookParser.ruleMatchesLine(loose, line: "第二章 再会"))
        let nearTail = TxtTocRule(id: 40, name: "近行尾", rule: "^第[一二三]章.{2}")
        #expect(TxtBookParser.ruleMatchesLine(nearTail, line: "第二章 再会"))
        let exact = TxtTocRule(id: 41, name: "整行", rule: "^第三章$")
        #expect(TxtBookParser.ruleMatchesLine(exact, line: "第三章"))
        // 只匹配行中部的规则不算命中标题
        let middle = TxtTocRule(id: 5, name: "仅中部", rule: "[一二三]章")
        #expect(!TxtBookParser.ruleMatchesLine(middle, line: "这一章我们讲的是离别"))
    }

    @Test("样本文本分章验证：匹配标题行、章节数与各章长度")
    func previewChapters() {
        let custom = TxtTocRule(id: 10, name: "自定义", rule: "^第[一二三四五六七八九十]+章\\s+.*$", enable: true, serialNumber: 0)
        let headings = TxtBookParser.matchedHeadingLines(in: sample, rules: [custom])
        #expect(headings == ["第一章 初见", "第二章 再会", "第三章 离别"])

        let preview = TxtBookParser.previewChapters(text: sample, rules: [custom])
        #expect(preview.map(\.title) == ["第一章 初见", "第二章 再会", "第三章 离别"])
        #expect(preview.allSatisfy { $0.length > 0 })
        #expect(preview[0].length > preview[1].length, "第一章正文更长")
        #expect(preview[2].length > 0)

        // 未启用规则不参与匹配（同无规则时的兜底行为）
        let starText = "★ 序幕\n这是开场。\n★ 终幕\n这是结尾。"
        let starRule = TxtTocRule(id: 11, name: "星标标题", rule: "^★.*$", enable: true, serialNumber: 0)
        #expect(TxtBookParser.matchedHeadingLines(in: starText, rules: [starRule]) == ["★ 序幕", "★ 终幕"])
        let enabledPreview = TxtBookParser.previewChapters(text: starText, rules: [starRule])
        #expect(enabledPreview.map(\.title) == ["★ 序幕", "★ 终幕"])

        var disabled = starRule
        disabled.enable = false
        #expect(TxtBookParser.matchedHeadingLines(in: starText, rules: [disabled]).isEmpty)
        let fallback = TxtBookParser.previewChapters(text: starText, rules: [disabled], fallbackChunkLength: 4000)
        #expect(fallback.count == 1)
        #expect(fallback[0].title == "正文")

        // 多条规则按 serialNumber 合并，空规则跳过
        let extra = TxtTocRule(id: 12, name: "空", rule: "   ", enable: true, serialNumber: 1)
        #expect(TxtBookParser.matchedHeadingLines(in: sample, rules: [custom, extra]).count == 3)
    }

    @Test("TXT 解析按传入规则分章；无匹配时按长度兜底")
    func parseWithCustomRules() throws {
        let text = "序一 起风\n风起了。\n序二 落雨\n雨落了。\n序三 天晴\n天晴了。"
        let rule = TxtTocRule(id: 20, name: "序章", rule: "^序[一二三]\\s+.*$", enable: true, serialNumber: 0)
        let parsed = try TxtBookParser.parse(data: Data(text.utf8), fileName: "样书.txt", rules: [rule])
        #expect(parsed.chapters.map(\.title) == ["序一 起风", "序二 落雨", "序三 天晴"])
        #expect(parsed.chapters[0].content.contains("风起了"))
        #expect(parsed.chapters[1].content.contains("雨落了"))
        #expect(parsed.chapters.allSatisfy { !$0.isHTML })

        // 规则不命中时按 fallbackChunkLength 切块（parse 将上限下限钳制为 500，这里直接验证分章函数）
        let fallback = TxtBookParser.splitChapters(text: text, rules: [], fallbackChunkLength: 12)
        #expect(fallback.count > 1)
        #expect(fallback.allSatisfy { $0.title.hasPrefix("第") })
        let parsedFallback = try TxtBookParser.parse(data: Data(text.utf8), fileName: "样书.txt", rules: [])
        #expect(parsedFallback.chapters.count == 1)
        #expect(parsedFallback.chapters.first?.title == "正文")
    }
}
