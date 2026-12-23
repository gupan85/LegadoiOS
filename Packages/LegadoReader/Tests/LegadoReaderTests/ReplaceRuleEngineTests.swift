import Testing
import Foundation
import LegadoCore
@testable import LegadoReader

@Suite("替换净化引擎")
struct ReplaceRuleEngineTests {
    private func rule(
        id: Int64,
        pattern: String,
        replacement: String = "",
        isRegex: Bool = true,
        scope: String? = nil,
        scopeTitle: Bool = true,
        scopeContent: Bool = true,
        excludeScope: String? = nil,
        isEnabled: Bool = true,
        timeout: Int64 = 2000,
        order: Int = 0
    ) -> ReplaceRule {
        ReplaceRule(
            id: id, name: "规则\(id)", pattern: pattern, replacement: replacement,
            isRegex: isRegex, scope: scope, scopeTitle: scopeTitle,
            scopeContent: scopeContent, excludeScope: excludeScope, isEnabled: isEnabled,
            timeoutMillisecond: timeout, order: order
        )
    }

    @Test("字面量全量替换与正则反向引用")
    func literalAndRegex() {
        let rules = [
            rule(id: 1, pattern: "广告", replacement: "", isRegex: false, order: 1),
            rule(id: 2, pattern: "(第)(\\d+)章", replacement: "$1$2章（改）", isRegex: true, order: 2),
        ]
        let outcome = ReplaceRuleEngine.apply(
            rules: rules, target: .content, bookName: "测试书", bookAuthor: "作者",
            to: "广告第12章 广告正文"
        )
        #expect(outcome.text == "第12章（改） 正文")
        #expect(outcome.appliedRuleIDs == [1, 2])
        #expect(outcome.matches[1] == 2)
        #expect(outcome.matches[2] == 1)
        #expect(outcome.timedOutRuleIDs.isEmpty)
    }

    @Test("按 order 与 id 顺序依次执行")
    func executionOrder() {
        let rules = [
            rule(id: 5, pattern: "B", replacement: "C", isRegex: false, order: 2),
            rule(id: 2, pattern: "A", replacement: "B", isRegex: false, order: 1),
            rule(id: 3, pattern: "C", replacement: "D", isRegex: false, order: 2),
        ]
        let outcome = ReplaceRuleEngine.apply(
            rules: rules, target: .content, bookName: "书", bookAuthor: "人", to: "A"
        )
        #expect(outcome.text == "C")
        #expect(outcome.appliedRuleIDs == [2, 5])
    }

    @Test("作用域包含与排除")
    func scopeInclusionExclusion() {
        let include = rule(id: 1, pattern: "x", replacement: "y", isRegex: false, scope: "唐朝那些事")
        let excluded = rule(id: 2, pattern: "x", replacement: "z", isRegex: false, scope: "唐朝那些事", excludeScope: "作者甲")
        let noScope = rule(id: 3, pattern: "q", replacement: "Q", isRegex: false)
        let hit = ReplaceRuleEngine.apply(
            rules: [include, excluded, noScope], target: .content,
            bookName: "唐朝那些事", bookAuthor: "作者甲", to: "x q"
        )
        #expect(hit.text == "y Q")
        #expect(hit.appliedRuleIDs == [1, 3])
        let excludedHit = ReplaceRuleEngine.apply(
            rules: [excluded], target: .content,
            bookName: "唐朝那些事", bookAuthor: "作者甲", to: "x"
        )
        #expect(excludedHit.text == "x")
        #expect(excludedHit.appliedRuleIDs.isEmpty)
        let authorScope = ReplaceRuleEngine.apply(
            rules: [rule(id: 4, pattern: "x", replacement: "w", isRegex: false, scope: "作者乙")],
            target: .content, bookName: "别的书", bookAuthor: "作者乙", to: "x"
        )
        #expect(authorScope.text == "w")
    }

    @Test("标题与正文作用域分别控制")
    func titleAndContentScopes() {
        let titleOnly = rule(id: 1, pattern: "标题", replacement: "书名", isRegex: false, scopeTitle: true, scopeContent: false)
        let contentOnly = rule(id: 2, pattern: "标题", replacement: "正文", isRegex: false, scopeTitle: false, scopeContent: true)
        let titleOutcome = ReplaceRuleEngine.apply(
            rules: [titleOnly, contentOnly], target: .title, bookName: "书", bookAuthor: "人", to: "标题"
        )
        #expect(titleOutcome.text == "书名")
        #expect(titleOutcome.appliedRuleIDs == [1])
        let contentOutcome = ReplaceRuleEngine.apply(
            rules: [titleOnly, contentOnly], target: .content, bookName: "书", bookAuthor: "人", to: "标题"
        )
        #expect(contentOutcome.text == "正文")
        #expect(contentOutcome.appliedRuleIDs == [2])
    }

    @Test("未启用、空 pattern、非法正则跳过，字面量不误当正则")
    func skipsInactiveAndInvalid() {
        let rules = [
            rule(id: 1, pattern: "正常", replacement: "×", isRegex: false, isEnabled: false),
            rule(id: 2, pattern: "", replacement: "×", isRegex: true),
            rule(id: 3, pattern: "([", replacement: "×", isRegex: true),
            rule(id: 4, pattern: "a.b", replacement: "×", isRegex: false),
        ]
        let outcome = ReplaceRuleEngine.apply(
            rules: rules, target: .content, bookName: "书", bookAuthor: "人", to: "正常 axb a.b"
        )
        #expect(outcome.text == "正常 axb ×")
        #expect(outcome.appliedRuleIDs == [4])
    }

    @Test("正则超时：放弃本次替换并上报规则 id，其余规则继续")
    func regexTimeout() {
        let slow = rule(id: 7, pattern: "(a+)+$", replacement: "!", isRegex: true, timeout: 10, order: 1)
        let fast = rule(id: 8, pattern: "b", replacement: "B", isRegex: false, order: 2)
        let text = String(repeating: "a", count: 26) + "!b"
        let outcome = ReplaceRuleEngine.apply(
            rules: [slow, fast], target: .content, bookName: "书", bookAuthor: "人", to: text
        )
        #expect(outcome.timedOutRuleIDs == [7])
        #expect(outcome.appliedRuleIDs == [8])
        #expect(outcome.text.hasSuffix("B"))
        #expect(outcome.text.contains("a!"))
    }

    @Test("规则校验")
    func validation() {
        #expect(ReplaceRuleEngine.validationError(pattern: "  ", isRegex: true) != nil)
        #expect(ReplaceRuleEngine.validationError(pattern: "([", isRegex: true) != nil)
        #expect(ReplaceRuleEngine.validationError(pattern: "([", isRegex: false) == nil)
        #expect(ReplaceRuleEngine.validationError(pattern: "广告", isRegex: true) == nil)
    }
}

@Suite("ContentProcessor 替换净化管线")
struct ContentProcessorReplaceTests {
    @Test("正文与标题分别净化，摘要记录命中次数")
    func pipelineApply() {
        let html = """
        <p>第一章 初入江湖</p>
        <p>欢迎访问广告站点，本书最新章节请到广告站点阅读。</p>
        <p>　　广告山风掠过，少年背剑下山。</p>
        """
        let rules = [
            ReplaceRule(id: 1, name: "去广告", pattern: "广告站点", replacement: "", isRegex: false,
                        scopeTitle: false, scopeContent: true, order: 1),
            ReplaceRule(id: 2, name: "标题净化", pattern: "初入江湖", replacement: "初入江湖（修订）", isRegex: false,
                        scopeTitle: true, scopeContent: false, order: 2),
            ReplaceRule(id: 3, name: "已停用", pattern: "山风", replacement: "×", isRegex: false,
                        isEnabled: false, order: 3),
        ]
        let options = ContentProcessor.Options(replaceRules: rules, bookName: "测试书", bookAuthor: "作者")
        let result = ContentProcessor.processDetailed(html: html, title: "第一章 初入江湖", options: options)
        let processed = result.content
        #expect(processed.title == "第一章 初入江湖（修订）")
        #expect(processed.paragraphs[0].text == "欢迎访问，本书最新章节请到阅读。")
        #expect(processed.paragraphs[1].text == "广告山风掠过，少年背剑下山。")
        #expect(!processed.plainText.contains("广告站点"))
        #expect(result.replace.contentRuleIDs == [1])
        #expect(result.replace.titleRuleIDs == [2])
        #expect(result.replace.contentMatches[1] == 2)
        #expect(result.replace.titleMatches[2] == 1)
        #expect(result.replace.timedOutRuleIDs.isEmpty)
    }

    @Test("作用域不匹配不净化；空规则结果与旧流程一致")
    func scopeAndEmpty() {
        let html = "<p>欢迎访问广告站点。</p>"
        let rules = [
            ReplaceRule(id: 9, pattern: "广告站点", replacement: "", isRegex: false, scope: "某本书", order: 1)
        ]
        let other = ContentProcessor.processDetailed(
            html: html, title: "第1章",
            options: ContentProcessor.Options(replaceRules: rules, bookName: "另一本书", bookAuthor: "作者")
        )
        #expect(other.content.plainText == "欢迎访问广告站点。")
        #expect(other.replace.contentRuleIDs.isEmpty)
        let baseline = ContentProcessor.process(html: html, title: "第1章")
        let withEmpty = ContentProcessor.processDetailed(
            html: html, title: "第1章",
            options: ContentProcessor.Options(replaceRules: [], bookName: "书", bookAuthor: "作者")
        )
        #expect(withEmpty.content == baseline)
        #expect(withEmpty.replace.isEmpty)
    }

    @Test("图片段不参与替换且保持原样")
    func imageParagraphsUntouched() {
        let html = """
        <p>前文广告</p>
        <img src="https://example.com/a.jpg" alt="插图">
        <p>后文广告</p>
        """
        let rules = [
            ReplaceRule(id: 1, pattern: "广告", replacement: "图", isRegex: false, scopeTitle: false, scopeContent: true)
        ]
        let result = ContentProcessor.processDetailed(
            html: html, title: "第1章",
            options: ContentProcessor.Options(replaceRules: rules, bookName: "书", bookAuthor: "人")
        )
        #expect(result.content.paragraphs.count == 3)
        #expect(result.content.paragraphs[0].text == "前文图")
        #expect(result.content.paragraphs[1].kind == .image(src: "https://example.com/a.jpg", alt: "插图"))
        #expect(result.content.paragraphs[2].text == "后文图")
        #expect(result.replace.contentMatches[1] == 2)
    }
}
