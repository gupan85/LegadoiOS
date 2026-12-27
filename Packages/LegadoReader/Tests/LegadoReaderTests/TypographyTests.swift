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

    private func plan(_ config: ReadConfig) -> ReaderLayoutPlan {
        ReaderLayoutPlan.resolve(config: config, pageSize: CGSize(width: 320, height: 600), insets: .zero)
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

    @Test("排版键：标点挤压与段首悬挂开关进入 layoutKey")
    func typographyModesAffectLayoutKey() {
        let basePlan = plan(config())
        let allPlan = plan(config(punctuation: "all"))
        let adjacentPlan = plan(config(punctuation: "adjacent"))
        let lineEndPlan = plan(config(punctuation: "lineEnd"))
        let hangPlan = plan(config(hanging: true))
        #expect(basePlan.layoutKey != allPlan.layoutKey)
        #expect(allPlan.layoutKey != adjacentPlan.layoutKey)
        #expect(adjacentPlan.layoutKey != lineEndPlan.layoutKey)
        #expect(basePlan.layoutKey != hangPlan.layoutKey)
        #expect(hangPlan.style.hangingPunctuation)
        #expect(!basePlan.style.hangingPunctuation)
    }

    @Test("段首标点悬挂规则：仅指定开引号触发；右向文本不悬挂")
    func hangingPunctuationRule() {
        #expect(HangingPunctuationRule.shouldHang(text: "“你好”"))
        #expect(HangingPunctuationRule.shouldHang(text: "「你好」"))
        #expect(!HangingPunctuationRule.shouldHang(text: "你好"))
        #expect(!HangingPunctuationRule.shouldHang(text: "“שלום”"))
        #expect(HangingPunctuationRule.isRightToLeft("שלום"))
        #expect(!HangingPunctuationRule.isRightToLeft("“你好”"))
    }
}
