import Testing
import Foundation
import UIKit
@testable import LegadoiOS
import LegadoCore
import LegadoReader

@MainActor
struct ReaderTextKitEngineTests {
    private func makePlan(doublePage: Bool = false) -> ReaderLayoutPlan {
        ReaderLayoutPlan.resolve(
            config: ReadConfig(),
            pageSize: CGSize(width: 393, height: 852),
            insets: ReaderInsets(top: 59, bottom: 34),
            doublePage: doublePage,
            scheme: .light
        )
    }

    private func makeProcessed(paragraphCount: Int, title: String = "第一章 山雨欲来") -> ProcessedContent {
        let body = (1...paragraphCount).map { idx in
            "<p>第\(idx)段。" + String(repeating: "山雨欲来风满楼，黑云压城城欲摧。甲光向日金鳞开，角声满天秋色里。", count: 3) + "</p>"
        }.joined()
        let result = ContentProcessor.processDetailed(
            html: "<h1>\(title)</h1>\(body)",
            title: title,
            options: ContentProcessor.Options(reSegment: false, removeDuplicateTitle: false, replaceRules: [], bookName: "测试书", bookAuthor: "作者")
        )
        return result.content
    }

    @Test("TextKit 统一排版：长章节分页连续且行盒不越界")
    func paginatesLongParagraphs() throws {
        let plan = makePlan()
        let processed = makeProcessed(paragraphCount: 30)
        let doc = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 0, plan: plan, images: [:])
        #expect(doc.pages.count > 1, "长章节应分成多页，实际 \(doc.pages.count)")
        #expect(doc.titleHeight > 0)
        let contentHeight = plan.geometry.contentHeight
        let firstPage = try #require(doc.pages.first)
        #expect(firstPage.titleAttributed != nil)
        #expect(firstPage.textPage.lines.contains { $0.isTitle })
        var lastChapterPos = -1
        for page in doc.pages {
            let bodyLines = page.textPage.lines.filter { !$0.isTitle }
            #expect(!bodyLines.isEmpty)
            for line in bodyLines {
                #expect(line.lineTop >= -0.5)
                #expect(line.lineBottom <= contentHeight + 1.0, "行越界：\(line.lineBottom) > \(contentHeight)")
                #expect(line.lineBottom > line.lineTop)
                #expect(line.chapterPosition >= lastChapterPos)
                lastChapterPos = max(lastChapterPos, line.chapterPosition)
            }
            #expect(page.displayAttributed.length >= page.visibleLength)
            #expect(page.visibleLength > 0, "visibleLength 应大于 0")
            #expect(page.displayAttributed.length > 0)
            #expect(page.textPage.chapterIndex == 0)
        }
        #expect(doc.pages.last?.textPage.isChapterEnd == true)
    }

    @Test("TextKit 统一排版：短章节单页且包含标题与正文")
    func singlePageChapter() throws {
        let plan = makePlan()
        let processed = makeProcessed(paragraphCount: 1)
        let doc = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 3, plan: plan, images: [:])
        #expect(doc.pages.count == 1)
        let page = try #require(doc.pages.first)
        #expect(page.titleAttributed != nil)
        let body = page.textPage.lines.filter { !$0.isTitle }
        #expect(!body.isEmpty)
        #expect(body.first?.chapterPosition == processed.paragraphs.first?.utf16Offset)
        #expect(page.textPage.isChapterEnd)
        #expect(page.textPage.lines.contains { $0.isTitle })
    }

    @Test("TextKit 选区映射：页面字符偏移可还原到章节正文区间")
    func pageOffsetsMapToChapter() throws {
        let plan = makePlan()
        let processed = makeProcessed(paragraphCount: 30)
        let doc = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 0, plan: plan, images: [:])
        var lastChapterPos = -1
        var totalMapped = 0
        for page in doc.pages {
            var offsets: [Int?] = []
            for i in 0..<min(page.visibleLength, page.displayAttributed.length) {
                let attrIndex = page.bodyStart + i
                if let seg = doc.mapping.segment(containing: attrIndex), let start = seg.chapterStart {
                    offsets.append(start + (attrIndex - seg.attrRange.location))
                } else {
                    offsets.append(nil)
                }
            }
            let mapped = offsets.compactMap { $0 }
            #expect(!mapped.isEmpty)
            #expect(mapped == mapped.sorted(), "页内章节偏移应单调递增")
            #expect(mapped.allSatisfy { $0 >= 0 && $0 < processed.bodyTextLength })
            if let last = mapped.last {
                #expect(last >= lastChapterPos)
                lastChapterPos = last
            }
            totalMapped += mapped.count
            // 用映射区间从 plainText 取出的第一个字符应与显示文本一致
            if let firstOffset = mapped.first, let firstLocal = offsets.firstIndex(where: { $0 != nil }) {
                let displayChar = (page.displayAttributed.string as NSString).substring(with: NSRange(location: firstLocal, length: 1))
                let chapterChar = (processed.plainText as NSString).substring(with: NSRange(location: firstOffset, length: 1))
                #expect(displayChar == chapterChar)
            }
        }
        #expect(totalMapped > processed.bodyTextLength / 2)
    }

    @Test("TextKit 双页模式：列宽减半、分页增加且不越界")
    func doublePagePagination() throws {
        let processed = makeProcessed(paragraphCount: 30)
        let single = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 0, plan: makePlan(), images: [:])
        let double = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 0, plan: makePlan(doublePage: true), images: [:])
        #expect(double.pages.count >= single.pages.count)
        let contentHeight = makePlan(doublePage: true).geometry.contentHeight
        for page in double.pages {
            for line in page.textPage.lines where !line.isTitle {
                #expect(line.lineBottom <= contentHeight + 1.0)
            }
        }
    }

    @Test("TextKit 字体回退：未激活/未知字体与默认苹方分页一致")
    func unavailableFontMatchesDefault() {
        func paginate(_ textFont: String) -> [TextPage] {
            var config = ReadConfig()
            config.textFont = textFont
            let plan = ReaderLayoutPlan.resolve(
                config: config, pageSize: CGSize(width: 393, height: 852),
                insets: ReaderInsets(top: 59, bottom: 34), scheme: .light
            )
            return ReaderTextKitContentBuilder.build(
                processed: makeProcessed(paragraphCount: 30), chapterIndex: 0, plan: plan, images: [:]
            ).pages.map(\.textPage)
        }
        let base = paginate("")
        let unknown = paginate("UnavailableFont-ForTest")
        #expect(base.count > 2)
        #expect(unknown.count == base.count)
        #expect(unknown.map { $0.lines.count } == base.map { $0.lines.count })
        for choice in ReaderFontCatalog.choices where !choice.isBuiltIn && !ReaderFontCatalog.isFontActive(choice.postScriptName) {
            #expect(paginate(choice.postScriptName).count == base.count)
        }
    }

    @Test("TextKit 排版键：textFont 进入 layoutKey/renderKey")
    func fontParticipatesInCacheKey() {
        var songtiConfig = ReadConfig()
        songtiConfig.textFont = "STSongti-SC-Regular"
        let defaultPlan = ReaderLayoutPlan.resolve(
            config: ReadConfig(), pageSize: CGSize(width: 393, height: 852),
            insets: ReaderInsets(top: 59, bottom: 34), scheme: .light
        )
        let songtiPlan = ReaderLayoutPlan.resolve(
            config: songtiConfig, pageSize: CGSize(width: 393, height: 852),
            insets: ReaderInsets(top: 59, bottom: 34), scheme: .light
        )
        #expect(defaultPlan.layoutKey != songtiPlan.layoutKey)
        #expect(defaultPlan.renderKey != songtiPlan.renderKey)
    }

    @Test("TextKit 段首标点悬挂：开引号首行左移进入悬挂区，普通段落不悬挂")
    func hangingPunctuationPagination() throws {
        func processed(_ text: String) -> ProcessedContent {
            ContentProcessor.process(html: "<p>\(text)</p>", title: "标题")
        }
        func plan(hanging: Bool) -> ReaderLayoutPlan {
            ReaderLayoutPlan.resolve(
                config: ReadConfig(hangingPunctuation: hanging),
                pageSize: CGSize(width: 393, height: 852),
                insets: ReaderInsets(top: 59, bottom: 34), scheme: .light
            )
        }
        let hangPlan = plan(hanging: true)
        let plainPlan = plan(hanging: false)
        let quoteContent = processed("“清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声。”他说。")

        let plainFirst = try #require(ReaderTextKitContentBuilder.build(
            processed: quoteContent, chapterIndex: 0, plan: plainPlan, images: [:]
        ).pages.first?.textPage.lines.first(where: { !$0.isTitle && !$0.isImage }))
        let hangFirst = try #require(ReaderTextKitContentBuilder.build(
            processed: quoteContent, chapterIndex: 0, plan: hangPlan, images: [:]
        ).pages.first?.textPage.lines.first(where: { !$0.isTitle && !$0.isImage }))
        let indent = hangPlan.style.indentWidth
        #expect(indent > 0)
        #expect(hangFirst.startX < plainFirst.startX)
        #expect(hangFirst.startX >= 0)
        #expect(hangFirst.text.hasPrefix("“"))

        let normalFirst = try #require(ReaderTextKitContentBuilder.build(
            processed: processed("清晨的薄雾还没有散去。"), chapterIndex: 0, plan: hangPlan, images: [:]
        ).pages.first?.textPage.lines.first(where: { !$0.isTitle && !$0.isImage }))
        #expect(normalFirst.startX == plainFirst.startX)
    }
}
