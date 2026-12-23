import Testing
import Foundation
@testable import LegadoReader
import LegadoCore

@Suite("自动高亮规则与样式")
struct HighlightRuleEngineTests {

    private func rule(
        id: Int64, name: String = "", pattern: String, isRegex: Bool = false,
        scope: String? = nil, enabled: Bool = true,
        style: HighlightStyle = HighlightStyle(fill: 0x80FFF176),
        order: Int = 0, timeout: Int64 = 3000,
        title: Bool = false, body: Bool = true
    ) -> HighlightRule {
        HighlightRule(
            id: id, name: name, pattern: pattern, isRegex: isRegex, scope: scope,
            isEnabled: enabled, style: style.jsonString(), order: order,
            timeoutMillisecond: timeout, applyToTitle: title, applyToBody: body
        )
    }

    @Test("字面量与正则分别作用于正文和标题，按排序执行")
    func literalAndRegexMatches() {
        let fill = HighlightStyle(fill: 0x80FFF176)
        let underline = HighlightStyle(underline: .init(color: 0xFFD32F2F))
        let rules = [
            rule(id: 1, pattern: "薄雾", style: fill, order: 2, body: true),
            rule(id: 2, pattern: "清晨的薄雾", isRegex: true, style: fill, order: 1, body: true),
            rule(id: 3, pattern: "山雨", style: underline, order: 3, title: true, body: false)
        ]
        let result = HighlightRuleEngine.match(
            title: "第一章 山雨欲来",
            body: "清晨的薄雾还没有散去，薄雾很轻。",
            rules: rules, bookName: "测试样书", bookAuthor: "测试作者"
        )
        #expect(result.timedOutRuleIDs.isEmpty)
        #expect(result.titleMatches.map { [$0.start, $0.end] } == [[4, 6]])
        // 规则 2（order 1）匹配 [0,5)；规则 1（order 2）匹配 [3,5) 与 [11,13)
        #expect(result.bodyMatches.map { [$0.start, $0.end] } == [[0, 5], [3, 5], [11, 13]])
        #expect(result.bodyMatches.first?.ruleID == 2)
        #expect(result.bodyMatches.last?.ruleID == 1)
    }

    @Test("作用域、禁用、空 pattern、标题/正文开关决定规则是否生效")
    func applicability() {
        let rules = [
            rule(id: 1, pattern: "薄雾", scope: "测试样书", order: 1),
            rule(id: 2, pattern: "清晨", scope: "别的书|测试作者", order: 2),
            rule(id: 3, pattern: "散去", scope: "别的书", order: 3),
            rule(id: 4, pattern: "长街", enabled: false, order: 4),
            rule(id: 5, pattern: "", order: 5),
            rule(id: 6, pattern: "货郎", order: 6, title: false, body: false)
        ]
        let result = HighlightRuleEngine.match(
            title: "第一章 山雨欲来", body: "清晨的薄雾还没有散去，长街上货郎叫卖。",
            rules: rules, bookName: "测试样书", bookAuthor: "测试作者"
        )
        #expect(result.bodyMatches.map { $0.ruleID } == [1, 2])
        #expect(HighlightRuleEngine.isApplicable(rules[2], bookName: "测试样书", bookAuthor: "测试作者") == false)
    }

    @Test("非法正则跳过，正则超时上报且不影响其他规则")
    func invalidAndTimedOutRegex() {
        let fill = HighlightStyle(fill: 0x804FC3F7)
        let rules = [
            rule(id: 10, pattern: "([a-z", isRegex: true, order: 0),
            rule(id: 11, pattern: "(a+)+$", isRegex: true, style: fill, order: 1, timeout: 10),
            rule(id: 12, pattern: "薄雾", style: fill, order: 2)
        ]
        let body = String(repeating: "a", count: 26) + "!" + "清晨的薄雾"
        let started = Date()
        let result = HighlightRuleEngine.match(
            title: "第一章", body: body, rules: rules, bookName: "测试样书", bookAuthor: "测试作者"
        )
        #expect(Date().timeIntervalSince(started) < 2.0)
        #expect(result.timedOutRuleIDs == [11])
        #expect(result.bodyMatches.count == 1)
        #expect(result.bodyMatches.first?.ruleID == 12)
        #expect(result.bodyMatches.first?.start == body.utf16.count - 2)
    }

    @Test("行内片段裁剪与重叠样式合并（后者覆盖非零属性）")
    func lineRuns() {
        let yellow = HighlightStyle(fill: 0x80FFF176, fillShape: "rounded")
        let redUnderline = HighlightStyle(underline: .init(color: 0xFFD32F2F))
        let redFill = HighlightStyle(fill: 0xFFE53935)
        let ranges = [
            HighlightRuleEngine.Range(start: 0, end: 4, style: yellow, applyToTitle: false, applyToBody: true),
            HighlightRuleEngine.Range(start: 2, end: 6, style: redUnderline, applyToTitle: false, applyToBody: true),
            HighlightRuleEngine.Range(start: 4, end: 6, style: redFill, applyToTitle: false, applyToBody: true)
        ]
        let runs = HighlightRuleEngine.runs(inLineLength: 10, baseOffset: 0, ranges: ranges, isTitle: false)
        #expect(runs.map { [$0.start, $0.end] } == [[0, 2], [2, 4], [4, 6]])
        #expect(runs[0].style == yellow)
        #expect(runs[1].style.fill == yellow.fill)
        #expect(runs[1].style.underline == redUnderline.underline)
        #expect(runs[2].style.fill == redFill.fill)
        #expect(runs[2].style.underline == redUnderline.underline)

        // 行偏移裁剪：baseOffset=3 时只保留 [3,6) 并转为行内偏移
        let clipped = HighlightRuleEngine.runs(inLineLength: 5, baseOffset: 3, ranges: [ranges[0]], isTitle: false)
        #expect(clipped.map { [$0.start, $0.end] } == [[0, 1]])

        // 标题范围不作用于正文行，正文范围不作用于标题行
        let titleOnly = HighlightRuleEngine.Range(start: 0, end: 2, style: yellow, applyToTitle: true, applyToBody: false)
        #expect(HighlightRuleEngine.runs(inLineLength: 5, baseOffset: 0, ranges: [titleOnly], isTitle: false).isEmpty)
        #expect(HighlightRuleEngine.runs(inLineLength: 5, baseOffset: 0, ranges: [titleOnly], isTitle: true).count == 1)
    }

    @Test("样式 JSON 解析宽容、预设与合并、ARGB 转换")
    func styleCodableAndPresets() throws {
        let decoded = HighlightStyle.decode("{\"fill\":2164192118,\"fillShape\":\"rounded\",\"bold\":true,\"underline\":{\"kind\":\"DASHED\",\"color\":-2945821,\"width\":2,\"distance\":3}}")
        let style = try #require(decoded)
        #expect(style.fill != 0)
        #expect(style.fillShape == "rounded")
        #expect(style.bold)
        #expect(style.underline?.kind == .dashed)
        #expect(style.underline?.width == 2)

        let json = style.jsonString()
        #expect(HighlightStyle.decode(json) == style)
        #expect(HighlightStyle.decode("not-json") == nil)
        #expect(HighlightStyle.decode("") == nil)
        #expect(HighlightStyle(fill: 0, textColor: 0).isEmpty)

        let merged = HighlightStyle.merge(HighlightStyle(fill: 0x80FFF176), HighlightStyle(underline: .init(color: 0xFFD32F2F)))
        #expect(merged.fill == 0x80FFF176)
        #expect(merged.underline?.color == 0xFFD32F2F)

        let rgba = HighlightStyle.rgba(from: 0x80FFF176)
        #expect(abs(Double(rgba.a) - 0x80 / 255.0) < 0.001)
        #expect(abs(Double(rgba.r) - 1.0) < 0.001)
        #expect(HighlightStyle.defaultManual.fillRGBA != nil)
        #expect(HighlightStyle.rulePresets.count == 10)
    }

    @Test("标注锚点重定位与跳转位置")
    func anchorReanchor() {
        let text = "清晨的薄雾还没有散去，薄雾很轻。"
        // 原位置仍匹配 → 不变
        let same = HighlightAnchor.reanchor(text: text, start: 0, end: 5, bookText: "清晨的薄雾")
        #expect(same == HighlightAnchor.Anchor(start: 0, end: 5))

        // 文本前插入内容 → 唯一出现时迁移
        let shiftedText = "题记：清晨的薄雾还没有散去，薄雾很轻。"
        let moved = HighlightAnchor.reanchor(text: shiftedText, start: 0, end: 5, bookText: "清晨的薄雾")
        #expect(moved == HighlightAnchor.Anchor(start: 3, end: 8))

        // 片段重复出现（原位置不再匹配）→ 歧义保持原偏移
        let ambiguous = HighlightAnchor.reanchor(text: "薄雾很轻。清晨的薄雾", start: 0, end: 2, bookText: "薄雾")
        #expect(ambiguous == HighlightAnchor.Anchor(start: 0, end: 2))

        // 片段完全消失 → nil
        #expect(HighlightAnchor.reanchor(text: "完全不同", start: 0, end: 5, bookText: "清晨的薄雾") == nil)
        // bookText 长度与区间不符或为空 → 保持原样
        #expect(HighlightAnchor.reanchor(text: "abc", start: 1, end: 2, bookText: "") == HighlightAnchor.Anchor(start: 1, end: 2))
        #expect(HighlightAnchor.reanchor(text: "abc", start: 1, end: 2, bookText: "abc") == HighlightAnchor.Anchor(start: 1, end: 2))
        // 空文本 → nil
        #expect(HighlightAnchor.reanchor(text: "", start: 0, end: 2, bookText: "薄雾") == nil)

        #expect(HighlightAnchor.jumpPosition(text: shiftedText, start: 0, bookText: "清晨的薄雾") == 3)
        #expect(HighlightAnchor.jumpPosition(text: "完全不同", start: 7, bookText: "清晨的薄雾") == 7)
    }

    @Test("叠加数据签名随规则/标注变化")
    func overlaySignature() {
        let result = HighlightRuleEngine.ChapterResult(
            titleMatches: [
                .init(start: 0, end: 2, ruleID: 1, style: HighlightStyle(fill: 1), applyToTitle: true, applyToBody: false)
            ],
            bodyMatches: [
                .init(start: 3, end: 5, ruleID: 2, style: HighlightStyle(fill: 2), applyToTitle: false, applyToBody: true)
            ]
        )
        let base = HighlightOverlay(result: result)
        let withManual = HighlightOverlay(
            result: result,
            manual: [HighlightRuleEngine.Range(start: 0, end: 1, style: HighlightStyle.defaultManual)]
        )
        #expect(base.titleRanges.count == 1)
        #expect(base.bodyRanges.count == 1)
        #expect(base.renderSignature != withManual.renderSignature)
        #expect(HighlightOverlay.empty.isEmpty)
        #expect(base.renderSignature.contains("T["))
    }
}
