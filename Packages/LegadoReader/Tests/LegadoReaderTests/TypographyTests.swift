import Testing
import Foundation
import CoreGraphics
import CoreText
@testable import LegadoReader
import LegadoCore

@Suite("中文排版：标点挤压与段首悬挂")
struct TypographyTests {

    private func config(punctuation: String = "none", hanging: Bool = false) -> ReadConfig {
        ReadConfig(punctuationCompress: punctuation, hangingPunctuation: hanging)
    }

    private func processed(_ paragraphs: [String]) -> ProcessedContent {
        ContentProcessor.process(html: paragraphs.joined(separator: "\n"), title: "第一章 标题")
    }

    private func plan(_ config: ReadConfig) -> ReaderLayoutPlan {
        ReaderLayoutPlan.resolve(config: config, pageSize: CGSize(width: 320, height: 600), insets: .zero)
    }

    private static func compact(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace })
    }

    @Test("标点分类、相邻挤压规则、裁剪方向与可裁宽度")
    func compressRuleTable() {
        typealias Rule = PunctuationCompressRule
        #expect(Rule.charClass("“") == Rule.classOpen)
        #expect(Rule.charClass("（") == Rule.classOpen)
        #expect(Rule.charClass("。") == Rule.classClose)
        #expect(Rule.charClass("”") == Rule.classClose)
        #expect(Rule.charClass("的") == Rule.classNone)
        #expect(Rule.indexOfCluster("。。") == -1)

        // 后置接前置：两个都挤压
        #expect(Rule.compressAdjacent(charClass: Rule.classClose, prevClass: Rule.classNone, nextClass: Rule.classOpen))
        #expect(Rule.compressAdjacent(charClass: Rule.classOpen, prevClass: Rule.classClose, nextClass: Rule.classNone))
        // 后置接非标点：不压；同类相接只压前一个
        #expect(!Rule.compressAdjacent(charClass: Rule.classClose, prevClass: Rule.classOpen, nextClass: Rule.classNone))
        #expect(Rule.compressAdjacent(charClass: Rule.classOpen, prevClass: Rule.classNone, nextClass: Rule.classOpen))
        #expect(!Rule.compressAdjacent(charClass: Rule.classOpen, prevClass: Rule.classOpen, nextClass: Rule.classNone))
        #expect(!Rule.compressAdjacent(charClass: Rule.classNone, prevClass: Rule.classClose, nextClass: Rule.classOpen))

        // 裁剪方向：空白明显多的一侧优先，相当时两侧均分
        #expect(Rule.trimSide(leftSpace: 2, rightSpace: 10) == Rule.trimRight)
        #expect(Rule.trimSide(leftSpace: 10, rightSpace: 2) == Rule.trimLeft)
        #expect(Rule.trimSide(leftSpace: 5, rightSpace: 5) == Rule.trimBoth)

        // 可裁宽度：压到半角且不超过空白；已半角/过窄不压
        #expect(Rule.trimWidth(width: 20, em: 20, leftSpace: 2, rightSpace: 14) == 10)
        #expect(Rule.trimWidth(width: 20, em: 20, leftSpace: 0, rightSpace: 1) == 1)
        #expect(Rule.trimWidth(width: 8, em: 20, leftSpace: 0, rightSpace: 4) == 0)
        #expect(Rule.drawOffset(side: Rule.trimLeft, trim: 4) == -4)
        #expect(Rule.drawOffset(side: Rule.trimBoth, trim: 4) == -2)
        #expect(Rule.drawOffset(side: Rule.trimRight, trim: 4) == 0)

        // 模式键解析
        #expect(PunctuationCompressMode(key: "lineEnd") == .lineEnd)
        #expect(PunctuationCompressMode(key: "adjacentLineEnd") == .adjacentLineEnd)
        #expect(PunctuationCompressMode(key: "all") == .all)
        #expect(PunctuationCompressMode(key: nil) == .none)
        #expect(PunctuationCompressMode(key: "unknown") == .none)
        #expect(PunctuationCompressMode.all.compressAll)
        #expect(!PunctuationCompressMode.all.compressAdjacent)
        #expect(PunctuationCompressMode.adjacentLineEnd.compressAdjacent && PunctuationCompressMode.adjacentLineEnd.compressLineEnd)
    }

    @Test("按字体测量标点空白并生成字距调整")
    func compressorAdjustments() {
        // 苹方全角括号/句读为全宽字形，开引号在苹方中本身为半宽，不参与挤压
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 20, nil)
        let compressor = PunctuationCompressor(font: font)
        #expect(compressor.trim(for: "。").trim > 0.5)
        #expect(compressor.trim(for: "：").trim > 0.5)
        #expect(compressor.trim(for: "（").trim > 0.5)
        #expect(compressor.trim(for: "“").trim == 0)
        #expect(compressor.trim(for: "的").trim == 0)

        let text = "（他说：“你好。”）"
        let plain = compressor.paragraphAdjustment(text: "清晨的薄雾还没有散去", mode: .adjacent)
        #expect(plain.kerns.isEmpty && plain.compressed.isEmpty)

        // 相邻挤压：：接“ 压 ：（3），。接” 压 。（7）；半宽引号/首尾括号不压
        let adjacent = compressor.paragraphAdjustment(text: text, mode: .adjacent)
        #expect(adjacent.compressed == [3, 7])
        #expect(adjacent.kerns.count == 2)
        #expect(adjacent.kerns.values.allSatisfy { $0 < 0 })
        #expect((adjacent.kerns[3] ?? 0) < -5)

        // 全部标点挤压：全宽标点都压；段首 （ 裁左无前字时作用于自身，） 裁右作用于自身
        let all = compressor.paragraphAdjustment(text: text, mode: .all)
        #expect(all.compressed == [0, 3, 7, 9])
        #expect(all.kerns[0] ?? 0 < 0 && all.kerns[9] ?? 0 < 0)
        #expect(all.kerns.values.reduce(0, +) < adjacent.kerns.values.reduce(0, +))
        #expect(compressor.paragraphAdjustment(text: text, mode: .none).kerns.isEmpty)

        // 行尾挤压：仅行尾后置标点、未在段落级压过时生效
        let lineEnd = compressor.lineEndKern(lineText: "他说：", paragraphStartOffset: 0, alreadyCompressed: [], mode: .lineEnd)
        #expect(lineEnd.trim > 0.5)
        #expect(lineEnd.kerns.values.allSatisfy { $0 < 0 })
        let blocked = compressor.lineEndKern(lineText: "你好。", paragraphStartOffset: 0, alreadyCompressed: [2], mode: .lineEnd)
        #expect(blocked.trim == 0 && blocked.kerns.isEmpty)
        #expect(compressor.lineEndKern(lineText: "你好", paragraphStartOffset: 0, alreadyCompressed: [], mode: .lineEnd).trim == 0)
        #expect(compressor.lineEndKern(lineText: "你好。", paragraphStartOffset: 0, alreadyCompressed: [], mode: .none).trim == 0)
    }

    @Test("断行器：挤压模式写入行字距、行数不增、文本无丢失，布局键变化")
    func compressedLineBreaking() throws {
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 20, nil)
        let compressor = PunctuationCompressor(font: font)
        let paragraph = String(repeating: "（他说：“你好，世界。”）然后走了。", count: 10)
        let width: CGFloat = 240

        func lines(_ mode: PunctuationCompressMode) -> [LineDraft] {
            ReaderLineBreaker.breakLines(
                text: paragraph, font: font, kern: 0,
                firstWidth: width, nextWidth: width, paragraphOffset: 0,
                punctuation: mode.enabled ? compressor : nil, punctuationMode: mode
            )
        }
        func compact(_ drafts: [LineDraft]) -> String {
            String(drafts.map(\.text).joined().filter { !$0.isWhitespace })
        }

        let base = lines(.none)
        let adjacent = lines(.adjacent)
        let all = lines(.all)
        let lineEnd = lines(.lineEnd)
        #expect(!base.isEmpty)
        #expect(base.allSatisfy { $0.kerns.isEmpty })
        #expect(all.contains { !$0.kerns.isEmpty })
        #expect(lineEnd.contains { !$0.kerns.isEmpty })
        #expect(all.allSatisfy { line in line.kerns.allSatisfy { $0.kern < 0 && $0.location >= 0 && $0.location < line.length } })
        // 挤压让出空间：总行数不增、行宽累计减少
        #expect(all.count <= base.count)
        let baseWidth = base.reduce(0) { $0 + $1.width }
        let allWidth = all.reduce(0) { $0 + $1.width }
        #expect(allWidth < baseWidth)
        #expect(compact(base) == paragraph)
        #expect(compact(adjacent) == paragraph)
        #expect(compact(all) == paragraph)
        #expect(compact(lineEnd) == paragraph)
        // 行尾挤压只作用于非末行
        let lastLine = try #require(lineEnd.last)
        #expect(lastLine.kerns.isEmpty)
        #expect(lineEnd.dropLast().contains { !$0.kerns.isEmpty })

        // 布局键随模式/悬挂开关变化
        let basePlan = plan(config())
        let allPlan = plan(config(punctuation: "all"))
        let adjacentPlan = plan(config(punctuation: "adjacent"))
        let lineEndPlan = plan(config(punctuation: "lineEnd"))
        #expect(basePlan.layoutKey != allPlan.layoutKey)
        #expect(allPlan.layoutKey != adjacentPlan.layoutKey)
        #expect(adjacentPlan.layoutKey != lineEndPlan.layoutKey)
    }

    @Test("段首标点悬挂：开引号进入缩进区，普通段落不悬挂")
    func hangingPunctuationLayout() throws {
        let content = processed(["“清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声。”他说。"])
        let plainPlan = plan(config(hanging: false))
        let hangPlan = plan(config(hanging: true))
        #expect(plainPlan.layoutKey != hangPlan.layoutKey)
        #expect(hangPlan.style.hangingPunctuation)
        #expect(!plainPlan.style.hangingPunctuation)

        let plainPages = TextChapterLayout(plan: plainPlan).paginate(processed: content, chapterIndex: 0)
        let hangPages = TextChapterLayout(plan: hangPlan).paginate(processed: content, chapterIndex: 0)
        let plainFirst = try #require(plainPages.first?.lines.first(where: { !$0.isTitle && $0.isLeftLine && !$0.isImage }))
        let hangFirst = try #require(hangPages.first?.lines.first(where: { !$0.isTitle && $0.isLeftLine && !$0.isImage }))
        let indent = hangPlan.style.indentWidth
        #expect(indent > 0)
        #expect(plainFirst.startX == indent)
        #expect(hangFirst.startX > 0 && hangFirst.startX < indent)
        #expect(hangFirst.indentWidth > plainFirst.indentWidth)
        #expect(hangFirst.text.hasPrefix("“"))
        // 悬挂不改变分页文本
        #expect(Self.compact(hangPages.flatMap(\.lines).filter { !$0.isTitle }.map(\.text).joined())
            == Self.compact(plainPages.flatMap(\.lines).filter { !$0.isTitle }.map(\.text).joined()))

        // 非标点开头的段落即使开启悬挂也从缩进起排
        let normalContent = processed(["清晨的薄雾还没有散去。"])
        let normalPages = TextChapterLayout(plan: hangPlan).paginate(processed: normalContent, chapterIndex: 0)
        let normalFirst = try #require(normalPages.first?.lines.first(where: { !$0.isTitle && !$0.isImage }))
        #expect(normalFirst.startX == indent)

        // 规则函数：仅指定开引号触发；右向文本不悬挂
        #expect(HangingPunctuationRule.shouldHang(text: "“你好”"))
        #expect(HangingPunctuationRule.shouldHang(text: "「你好」"))
        #expect(!HangingPunctuationRule.shouldHang(text: "你好"))
        #expect(!HangingPunctuationRule.shouldHang(text: "“שלום”"))
        #expect(HangingPunctuationRule.isRightToLeft("שלום"))
        #expect(!HangingPunctuationRule.isRightToLeft("“你好”"))
    }
}
