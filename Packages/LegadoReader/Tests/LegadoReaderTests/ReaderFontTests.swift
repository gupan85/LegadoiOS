import Testing
import Foundation
import CoreGraphics
import CoreText
@testable import LegadoReader
import LegadoCore

@Suite("字体目录与按需激活")
struct ReaderFontTests {
    // MARK: - Catalog

    @Test("字体目录：苹方/宋体/楷体/圆体与 PostScript 名")
    func catalogChoices() {
        let choices = ReaderFontCatalog.choices
        #expect(choices.map(\.key) == ["pingfang", "songti", "kaiti", "yuanti"])
        #expect(choices.map(\.displayName) == ["苹方", "宋体", "楷体", "圆体"])
        #expect(choices.map(\.isBuiltIn) == [true, false, false, false])
        #expect(ReaderFontCatalog.pingfang.postScriptName == "")
        #expect(ReaderFontCatalog.songti.postScriptName == "STSongti-SC-Regular")
        #expect(ReaderFontCatalog.kaiti.postScriptName == "STKaitiSC-Regular")
        #expect(ReaderFontCatalog.yuanti.postScriptName == "STYuanti-SC-Regular")

        // 空串（系统默认）与未知名称都回落到苹方
        #expect(ReaderFontCatalog.choice(for: "").key == "pingfang")
        #expect(ReaderFontCatalog.choice(for: "STSongti-SC-Regular").key == "songti")
        #expect(ReaderFontCatalog.choice(for: "NoSuchFont").key == "pingfang")
        #expect(ReaderFontCatalog.isKnown(""))
        #expect(ReaderFontCatalog.isKnown("STKaitiSC-Regular"))
        #expect(!ReaderFontCatalog.isKnown("NoSuchFont"))
        #expect(ReaderFontCatalog.probeKey(for: "") == "pingfang")
        #expect(ReaderFontCatalog.probeKey(for: "STYuanti-SC-Regular") == "yuanti")
        #expect(ReaderFontCatalog.probeKey(for: "NoSuchFont") == "custom")
    }

    @Test("加粗字重映射：各字体常规/加粗 PostScript 名")
    func boldMapping() {
        #expect(ReaderFontCatalog.postScriptName(for: "", bold: false) == "PingFangSC-Regular")
        #expect(ReaderFontCatalog.postScriptName(for: "", bold: true) == "PingFangSC-Semibold")
        #expect(ReaderFontCatalog.postScriptName(for: "STSongti-SC-Regular", bold: false) == "STSongti-SC-Regular")
        #expect(ReaderFontCatalog.postScriptName(for: "STSongti-SC-Regular", bold: true) == "STSongti-SC-Bold")
        #expect(ReaderFontCatalog.postScriptName(for: "STKaitiSC-Regular", bold: true) == "STKaitiSC-Bold")
        #expect(ReaderFontCatalog.postScriptName(for: "STYuanti-SC-Regular", bold: true) == "STYuanti-SC-Bold")
        #expect(ReaderFontCatalog.postScriptName(for: "NoSuchFont", bold: false) == nil)
        #expect(ReaderFontCatalog.isFontActive(""))
    }

    // MARK: - Factory fallback

    private func psName(_ font: CTFont) -> String {
        CTFontCopyPostScriptName(font) as String
    }

    @Test("缺失/未知字体回退系统字体，不落到 Helvetica")
    func unknownFontFallsBack() {
        let fallbackRegular = ReaderFontFactory.font(name: "", size: 20, bold: false)
        let fallbackBold = ReaderFontFactory.font(name: "", size: 20, bold: true)
        let unknownRegular = ReaderFontFactory.font(name: "UnavailableFont-ForTest", size: 20, bold: false)
        let unknownBold = ReaderFontFactory.font(name: "UnavailableFont-ForTest", size: 20, bold: true)

        #expect(psName(unknownRegular) == psName(fallbackRegular))
        #expect(psName(unknownBold) == psName(fallbackBold))
        #expect(psName(unknownRegular) != "Helvetica")
        #expect(psName(unknownRegular) != "UnavailableFont-ForTest")
        #expect(psName(unknownBold) != "Helvetica")
    }

    @Test("目录字体：已激活用指定字面，未激活回退系统字体")
    func catalogFontUsesActiveFaceOrFallback() {
        let fallbackRegular = psName(ReaderFontFactory.font(name: "", size: 20, bold: false))
        let fallbackBold = psName(ReaderFontFactory.font(name: "", size: 20, bold: true))
        for choice in ReaderFontCatalog.choices where !choice.isBuiltIn {
            let regular = ReaderFontFactory.font(name: choice.postScriptName, size: 20, bold: false)
            if ReaderFontCatalog.isFontActive(choice.postScriptName) {
                #expect(psName(regular) == choice.postScriptName)
            } else {
                #expect(psName(regular) == fallbackRegular)
                #expect(psName(regular) != "Helvetica")
            }

            let bold = ReaderFontFactory.font(name: choice.postScriptName, size: 20, bold: true)
            if let boldPS = choice.boldPostScriptName, ReaderFontCatalog.isFontActive(boldPS) {
                #expect(psName(bold) == boldPS)
            } else {
                #expect(psName(bold) == fallbackBold)
            }
        }
    }

    // MARK: - Layout with fonts

    private func paginate(textFont: String) -> [TextPage] {
        var config = ReadConfig()
        config.textFont = textFont
        let plan = TextChapterLayoutTests.plan(config: config)
        let content = TextChapterLayoutTests.processed(
            paragraphs: TextChapterLayoutTests.sampleParagraphs(count: 30)
        )
        return TextChapterLayout(plan: plan).paginate(processed: content, chapterIndex: 0)
    }

    @Test("未激活字体与未知字体：分页结果与默认苹方一致（回退不破坏排版）")
    func unavailableFontMatchesDefault() {
        let base = paginate(textFont: "")
        let unknown = paginate(textFont: "UnavailableFont-ForTest")
        #expect(base.count > 2)
        #expect(unknown.count == base.count)
        #expect(unknown.map { $0.lines.count } == base.map { $0.lines.count })

        for choice in ReaderFontCatalog.choices where !choice.isBuiltIn {
            guard !ReaderFontCatalog.isFontActive(choice.postScriptName) else { continue }
            let pages = paginate(textFont: choice.postScriptName)
            #expect(pages.count == base.count)
        }
    }

    @Test("目录字体分词缓存键：textFont 进入 layout/renderKey")
    func fontParticipatesInCacheKey() {
        var defaultConfig = ReadConfig()
        var songtiConfig = ReadConfig()
        songtiConfig.textFont = "STSongti-SC-Regular"
        let defaultPlan = TextChapterLayoutTests.plan(config: defaultConfig)
        let songtiPlan = TextChapterLayoutTests.plan(config: songtiConfig)
        #expect(defaultPlan.layoutKey != songtiPlan.layoutKey)
        #expect(defaultPlan.renderKey != songtiPlan.renderKey)
        defaultConfig.textFont = ""
        #expect(TextChapterLayoutTests.plan(config: defaultConfig).layoutKey == defaultPlan.layoutKey)
    }

    @Test("已激活的按需字体参与排版：正文完整、分页有效")
    func activeDownloadableFontPaginates() {
        let base = paginate(textFont: "")
        for choice in ReaderFontCatalog.choices where !choice.isBuiltIn {
            guard ReaderFontCatalog.isFontActive(choice.postScriptName) else { continue }
            let pages = paginate(textFont: choice.postScriptName)
            #expect(!pages.isEmpty)
            #expect(pages.last?.isChapterEnd == true)
            let laidOut = pages.flatMap { $0.lines.filter { !$0.isTitle && !$0.isImage }.map(\.text) }
            let content = TextChapterLayoutTests.processed(
                paragraphs: TextChapterLayoutTests.sampleParagraphs(count: 30)
            )
            #expect(TextChapterLayoutTests.stripNewlines(laidOut.joined()) == TextChapterLayoutTests.stripNewlines(content.plainText))
            // 字体行高度量应大于 0；页数与苹方同量级（允许字体度量差异造成的 ±30%）
            #expect(pages.count * 10 >= base.count * 7 && pages.count * 7 <= base.count * 10)
        }
    }

    // MARK: - Loader

    @Test("空字体名视为内置：直接完成，不发起下载")
    func emptyFontNameIsImmediatelyActive() async {
        #expect(ReaderFontLoader.isActive(""))
        let ok = await ReaderFontLoader.activate(postScriptName: "", onState: { _ in })
        #expect(ok)
    }
}
