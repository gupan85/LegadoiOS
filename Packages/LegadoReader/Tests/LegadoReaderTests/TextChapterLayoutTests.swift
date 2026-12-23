import Testing
import Foundation
import CoreGraphics
import CoreText
@testable import LegadoReader
import LegadoCore

@Suite("CoreText 分页排版内核")
struct TextChapterLayoutTests {
    // MARK: - Helpers

    static func plan(
        config: ReadConfig = ReadConfig(),
        size: CGSize = CGSize(width: 393, height: 852),
        insets: ReaderInsets = ReaderInsets(top: 59, bottom: 34),
        doublePage: Bool = false,
        scheme: ReaderColorScheme = .light
    ) -> ReaderLayoutPlan {
        ReaderLayoutPlan.resolve(config: config, pageSize: size, insets: insets, doublePage: doublePage, scheme: scheme)
    }

    static func sampleParagraphs(count: Int) -> [String] {
        let pool = [
            "山风掠过青石阶，少年背着旧剑走下山门，衣角被晨露打湿，远处传来钟声。",
            "他记得师父说过的话：江湖不是打打杀杀，而是人情世故，是每一次选择之后的承担。",
            "雨落在屋檐上，滴答声连成一片，像有人在檐下轻轻翻动发黄的书页，一夜未停。",
            "客栈里灯火昏黄，说书人拍下醒木，众人屏息，等那一段尘封已久的往事缓缓展开。",
            "长街尽头，一袭白衣立在风里，她没有回头，只把手中的纸伞递给了身后的少年。"
        ]
        return (0..<count).map { index in
            let head = "第\(index + 1)段。"
            let body = pool[index % pool.count]
            let repeatCount = 1 + (index % 3)
            return head + String(repeating: body, count: repeatCount)
        }
    }

    static func processed(title: String = "第一章 初入江湖", paragraphs: [String]) -> ProcessedContent {
        ContentProcessor.process(html: paragraphs.joined(separator: "\n"), title: title)
    }

    static func stripNewlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: "")
    }

    // MARK: - Invariants

    @Test("基础分页不变量：正文无丢失、缩进/行宽/页高/页码映射")
    func basicInvariants() {
        let config = ReadConfig()
        let plan = Self.plan(config: config)
        let content = Self.processed(paragraphs: Self.sampleParagraphs(count: 30))
        let pages = TextChapterLayout(plan: plan).paginate(processed: content, chapterIndex: 3)

        #expect(pages.count > 2)
        #expect(pages.map(\.index) == Array(0..<pages.count))
        #expect(pages.last?.isChapterEnd == true)
        #expect(pages.dropLast().allSatisfy { !$0.isChapterEnd })
        #expect(pages.allSatisfy { $0.chapterIndex == 3 })
        #expect(pages.allSatisfy { $0.title == "第一章 初入江湖" })
        #expect(pages.allSatisfy { !$0.lines.isEmpty })

        // 正文无丢失（拼接所有正文行 == plainText 去掉换行）
        let laidOut = pages.flatMap { $0.lines.filter { !$0.isTitle && !$0.isImage }.map(\.text) }
        #expect(Self.stripNewlines(laidOut.joined()) == Self.stripNewlines(content.plainText))

        let geometry = plan.geometry
        let style = plan.style
        let bodyHeight = (CTFontGetAscent(Self.bodyFont(style)) + CTFontGetDescent(Self.bodyFont(style)) + CTFontGetLeading(Self.bodyFont(style))) * style.lineSpacingFactor

        var expectedFirstLineParagraphs: Set<Int> = []
        for page in pages {
            // 页高约束与行高（仅正文行；标题行字号不同）
            for line in page.lines {
                if !line.isTitle && !line.isImage {
                    #expect(abs((line.lineBottom - line.lineTop) - bodyHeight) < 0.001)
                }
                #expect(line.lineTop >= -0.01)
            }
            #expect((page.lines.last?.lineBottom ?? 0) <= geometry.contentHeight + 0.5)
            // 正文行
            for line in page.lines where !line.isTitle && !line.isImage {
                #expect(line.lineWidth <= line.indentWidth + 0.5)
                #expect(line.startX == 0 || line.startX == style.indentWidth)
                if line.startX > 0 {
                    #expect(line.indentSize == style.indentCharCount)
                    expectedFirstLineParagraphs.insert(line.paragraphNum)
                } else {
                    #expect(line.indentSize == 0)
                }
            }
            // 行在页内递增
            let tops = page.lines.map(\.lineTop)
            #expect(tops == tops.sorted())
        }
        // 每个非空段落都应有首行缩进
        let nonEmptyParagraphs = Set(content.paragraphs.filter(\.isText).enumerated().map { $0.offset + 1 })
        #expect(expectedFirstLineParagraphs == nonEmptyParagraphs)

        // 偏移映射：每个段落首行所在页
        let layout = TextChapterLayout(plan: plan)
        for (index, paragraph) in content.paragraphs.enumerated() where paragraph.isText {
            let expectedPage = pages.first { page in
                page.lines.contains { $0.paragraphNum == index + 1 && $0.isLeftLine }
            }?.index
            #expect(expectedPage != nil)
            #expect(layout.pageIndex(forChapterPosition: paragraph.utf16Offset, in: pages) == expectedPage)
        }
        // 超出范围 → 末页；0 → 首页
        #expect(layout.pageIndex(forChapterPosition: 0, in: pages) == 0)
        #expect(layout.pageIndex(forChapterPosition: content.plainText.utf16.count + 999, in: pages) == pages.count - 1)
    }

    @Test("标题模式：左/中/右/隐藏与章节号拆分")
    func titleModes() {
        let paragraphs = Self.sampleParagraphs(count: 3)
        let content = Self.processed(paragraphs: paragraphs)

        // 居左 + 拆分
        var left = ReadConfig()
        left.titleMode = 0
        left.splitChapterTitle = true
        left.titleTopSpacing = 10
        left.titleBottomSpacing = 8
        let leftPages = TextChapterLayout(plan: Self.plan(config: left)).paginate(processed: content, chapterIndex: 0)
        let leftTitles = leftPages[0].lines.filter(\.isTitle)
        #expect(leftTitles.map(\.text) == ["第一章", "初入江湖"])
        #expect(leftTitles.allSatisfy { $0.startX == 0 })
        #expect(leftTitles[0].lineTop == 10)
        #expect(leftTitles[0].lineBottom <= leftTitles[1].lineTop + 0.001)
        let firstBody = leftPages[0].lines.first { !$0.isTitle }!
        #expect(firstBody.lineTop >= leftTitles[1].lineBottom + 8 - 0.001)
        // 拆分后章节号字号小于标题名
        #expect(leftTitles[0].lineBottom - leftTitles[0].lineTop <= leftTitles[1].lineBottom - leftTitles[1].lineTop)

        // 居中
        var center = ReadConfig()
        center.titleMode = 1
        let centerTitles = TextChapterLayout(plan: Self.plan(config: center)).paginate(processed: content, chapterIndex: 0)[0].lines.filter(\.isTitle)
        #expect(centerTitles.count == 1)
        #expect(centerTitles[0].text == "第一章 初入江湖")
        #expect(abs(centerTitles[0].startX - (Self.plan(config: center).geometry.columnWidth - centerTitles[0].lineWidth) / 2) < 0.01)
        #expect(centerTitles[0].startX > 0)

        // 居右
        var right = ReadConfig()
        right.titleMode = 3
        let rightTitles = TextChapterLayout(plan: Self.plan(config: right)).paginate(processed: content, chapterIndex: 0)[0].lines.filter(\.isTitle)
        #expect(abs(rightTitles[0].startX - (Self.plan(config: right).geometry.columnWidth - rightTitles[0].lineWidth)) < 0.01)

        // 隐藏
        var hidden = ReadConfig()
        hidden.titleMode = 2
        let hiddenPages = TextChapterLayout(plan: Self.plan(config: hidden)).paginate(processed: content, chapterIndex: 0)
        #expect(hiddenPages.flatMap(\.lines).filter(\.isTitle).isEmpty)
        #expect(hiddenPages[0].lines.first?.isTitle == false)
    }

    @Test("底部对齐：最后一页剩余高度按行均分")
    func bottomJustify() {
        let paragraphs = ["短章只有两段，每段都只有一行文字，用来验证底部对齐的行为。", "第二段也只有一行字。"]
        let content = Self.processed(paragraphs: paragraphs)

        var on = ReadConfig()
        on.textBottomJustify = true
        let onPlan = Self.plan(config: on)
        let onPages = TextChapterLayout(plan: onPlan).paginate(processed: content, chapterIndex: 0)
        let onLast = onPages.last!
        #expect(onLast.lines.count >= 2)
        #expect(abs((onLast.lines.last?.lineBottom ?? 0) - onPlan.geometry.contentHeight) < 0.5)

        var off = ReadConfig()
        off.textBottomJustify = false
        let offPlan = Self.plan(config: off)
        let offPages = TextChapterLayout(plan: offPlan).paginate(processed: content, chapterIndex: 0)
        #expect((offPages.last?.lines.last?.lineBottom ?? 0) < offPlan.geometry.contentHeight - 20)
    }

    @Test("字号/行距/段距影响分页结果")
    func styleAffectsPagination() {
        let content = Self.processed(paragraphs: Self.sampleParagraphs(count: 30))
        func pageCount(_ config: ReadConfig) -> Int {
            TextChapterLayout(plan: Self.plan(config: config)).paginate(processed: content, chapterIndex: 0).count
        }
        var small = ReadConfig(); small.textSize = 16
        let normal = ReadConfig()
        var large = ReadConfig(); large.textSize = 28
        #expect(pageCount(small) < pageCount(normal))
        #expect(pageCount(normal) < pageCount(large))

        var dense = ReadConfig(); dense.lineSpacingExtra = 0
        var loose = ReadConfig(); loose.lineSpacingExtra = 30
        #expect(pageCount(dense) < pageCount(normal))
        #expect(pageCount(normal) < pageCount(loose))

        var tight = ReadConfig(); tight.paragraphSpacing = 0
        var spaced = ReadConfig(); spaced.paragraphSpacing = 10
        #expect(pageCount(tight) < pageCount(spaced))
    }

    @Test("双页模式：列宽减半、页数增加、中缝与列坐标")
    func doublePage() {
        let content = Self.processed(paragraphs: Self.sampleParagraphs(count: 16))
        let singlePlan = Self.plan(doublePage: false)
        let doublePlan = Self.plan(doublePage: true)
        #expect(doublePlan.geometry.columnWidth < singlePlan.geometry.columnWidth)
        #expect(abs(doublePlan.geometry.columnWidth * 2 + doublePlan.geometry.gutter - doublePlan.geometry.totalContentWidth) < 0.01)
        let rect0 = doublePlan.geometry.contentRect(column: 0)
        let rect1 = doublePlan.geometry.contentRect(column: 1)
        #expect(abs(rect1.minX - (rect0.maxX + doublePlan.geometry.gutter)) < 0.01)
        let single = TextChapterLayout(plan: singlePlan).paginate(processed: content, chapterIndex: 0)
        let double = TextChapterLayout(plan: doublePlan).paginate(processed: content, chapterIndex: 0)
        #expect(double.count > single.count)
        #expect(double.allSatisfy { $0.doublePage })
    }

    @Test("图片段：独占图片列、不占正文字符、后续正文偏移正确")
    func imageParagraph() {
        let html = """
        <p>第一段文字，在图片之前。</p>
        <img src="epub-resource://OEBPS/Images/a.jpg" alt="插图">
        <p>第二段文字，在图片之后。</p>
        """
        let content = ContentProcessor.process(html: html, title: "第一章 图文")
        let plan = Self.plan()
        let pages = TextChapterLayout(plan: plan).paginate(processed: content, chapterIndex: 0)
        let imageLines = pages.flatMap(\.lines).filter(\.isImage)
        #expect(imageLines.count == 1)
        let imageLine = imageLines[0]
        guard case .image(let column) = imageLine.columns.first else {
            Issue.record("图片行缺少 ImageColumn")
            return
        }
        #expect(column.src == "epub-resource://OEBPS/Images/a.jpg")
        #expect(column.width == plan.geometry.columnWidth)
        #expect(column.height > 40)
        #expect(imageLine.paragraphNum == 2)
        #expect(imageLine.chapterPosition == content.paragraphs[0].text.utf16.count)
        #expect(!pages.map(\.text).joined().contains("epub-resource"))

        let lastTextParagraph = content.paragraphs[2]
        let lastLines = pages.flatMap(\.lines).filter { $0.paragraphNum == 3 }
        #expect(!lastLines.isEmpty)
        #expect(lastLines.first?.chapterPosition == lastTextParagraph.utf16Offset)
        // 图片 + 文字混排：正文文本与 plainText 一致
        let text = pages.flatMap(\.lines).filter { !$0.isTitle && !$0.isImage }.map(\.text).joined()
        #expect(Self.stripNewlines(text) == Self.stripNewlines(content.plainText))
    }

    @Test("流式分页与同步分页结果一致")
    func streamMatchesSync() async {
        let plan = Self.plan()
        let content = Self.processed(paragraphs: Self.sampleParagraphs(count: 12))
        let layout = TextChapterLayout(plan: plan)
        let sync = layout.paginate(processed: content, chapterIndex: 1)
        var streamed: [TextPage] = []
        for await page in layout.paginateStream(processed: content, chapterIndex: 1) {
            streamed.append(page)
        }
        #expect(streamed == sync)
        #expect(streamed.count == sync.count)
    }

    @Test("配色：亮/暗/墨水屏与缓存键")
    func paletteAndKeys() {
        var config = ReadConfig()
        config.bgStr = "#FFF5F0E6"
        config.textColor = "#FF222222"
        config.bgStrNight = "#FF101010"
        config.textColorNight = "#FFCCCCCC"
        config.bgStrEInk = "#FFFFFFFF"
        config.textColorEInk = "#FF000000"
        config.textSize = 20

        let light = ReaderLayoutPlan.resolve(config: config, pageSize: CGSize(width: 393, height: 852), scheme: .light)
        #expect(light.palette.background.r > 0.9)
        #expect(light.palette.text.r < 0.2)
        #expect(!light.palette.isDark)

        let dark = ReaderLayoutPlan.resolve(config: config, pageSize: CGSize(width: 393, height: 852), scheme: .dark)
        #expect(dark.palette.background.r < 0.1)
        #expect(dark.palette.text.r > 0.7)
        #expect(dark.palette.isDark)

        let eink = ReaderLayoutPlan.resolve(config: config, pageSize: CGSize(width: 393, height: 852), scheme: .eink)
        #expect(eink.palette.text.r == 0)
        #expect(eink.palette.isEInk)

        // 布局键相同、渲染键随配色变化
        let lightAgain = ReaderLayoutPlan.resolve(config: config, pageSize: CGSize(width: 393, height: 852), scheme: .light)
        #expect(light.layoutKey == lightAgain.layoutKey)
        #expect(light.layoutKey == dark.layoutKey)
        #expect(light.renderKey != dark.renderKey)

        var bigger = config; bigger.textSize = 22
        let big = ReaderLayoutPlan.resolve(config: bigger, pageSize: CGSize(width: 393, height: 852), scheme: .light)
        #expect(big.layoutKey != light.layoutKey)

        // RGB 解析
        #expect(ReaderRGBA.parse("#abc")?.r == ReaderRGBA.parse("#aabbcc")?.r)
        #expect(ReaderRGBA.parse("#80FF0000")?.a ?? 0 > 0.49)
        #expect(ReaderRGBA.parse("#80FF0000")?.a ?? 1 < 0.51)
        #expect(ReaderRGBA.parse("not-a-color") == nil)
    }

    @Test("5000 字章节分页耗时（调试构建阈值宽松）")
    func performanceSanity() {
        let body = String(repeating: "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏，", count: 210)
        #expect(body.utf16.count >= 5000)
        let content = ContentProcessor.process(html: body, title: "第一章 千字文")
        let layout = TextChapterLayout(plan: Self.plan())
        let clock = ContinuousClock()
        var pages: [TextPage] = []
        let elapsed = clock.measure {
            pages = layout.paginate(processed: content, chapterIndex: 0)
        }
        #expect(pages.count > 3)
        #expect(elapsed < .milliseconds(800), "5000 字章节分页耗时 \(elapsed)")
    }

    @Test("golden：固定配置的页数与首行分布快照")
    func goldenSnapshots() {
        let content = Self.processed(title: "第一章 初入江湖", paragraphs: Self.sampleParagraphs(count: 30))
        let defaultPages = TextChapterLayout(plan: Self.plan()).paginate(processed: content, chapterIndex: 0)
        let snapshot = defaultPages.map { page in
            let title = page.lines.filter(\.isTitle).count
            let body = page.lines.filter { !$0.isTitle }.count
            return "\(title)T\(body)B"
        }.joined(separator: ",")
        #expect(defaultPages.count == 7)
        #expect(snapshot == "1T22B,0T23B,0T23B,0T23B,0T23B,0T24B,0T15B")

        var custom = ReadConfig()
        custom.textSize = 24
        custom.lineSpacingExtra = 16
        custom.paragraphSpacing = 4
        custom.titleMode = 1
        custom.splitChapterTitle = true
        let customPages = TextChapterLayout(plan: Self.plan(config: custom)).paginate(processed: content, chapterIndex: 0)
        let customSnapshot = customPages.map { page in
            let title = page.lines.filter(\.isTitle).count
            let body = page.lines.filter { !$0.isTitle }.count
            return "\(title)T\(body)B"
        }.joined(separator: ",")
        #expect(customPages.count == 14)
        #expect(customSnapshot == "2T12B,0T14B,0T14B,0T15B,0T14B,0T14B,0T14B,0T14B,0T14B,0T14B,0T14B,0T14B,0T14B,0T3B")
    }

    private static func bodyFont(_ style: ReaderTextStyle) -> CTFont {
        ReaderFontFactory.font(name: style.textFont, size: style.textSize, bold: style.textBold != 0)
    }
}

@Suite("分页缓存")
struct PaginationCacheTests {
    static func page(_ index: Int) -> TextPage {
        TextPage(index: index, text: "page \(index)", title: "t", chapterIndex: 0, lines: [], isChapterEnd: false)
    }

    @Test("LRU：命中提升、超容量淘汰最旧")
    func lruEviction() async {
        let cache = PaginationCache(capacity: 2)
        await cache.store([TextPage(index: 0)], for: "a")
        await cache.store([TextPage(index: 1)], for: "b")
        let hitA = await cache.pages(for: "a")?.first?.index
        #expect(hitA == 0)
        await cache.store([TextPage(index: 2)], for: "c")
        let evictedB = await cache.pages(for: "b")
        let keptA = await cache.pages(for: "a")
        let keptC = await cache.pages(for: "c")
        let count = await cache.count
        #expect(evictedB == nil)
        #expect(keptA != nil)
        #expect(keptC != nil)
        #expect(count == 2)
        let hits = await cache.hits
        let misses = await cache.misses
        #expect(hits == 3)
        #expect(misses == 1)
        await cache.removeAll()
        let emptyCount = await cache.count
        #expect(emptyCount == 0)
    }

    @Test("章节缓存键随内容/排版参数变化")
    func keys() {
        let contentA = ContentProcessor.process(html: "第一段。\n第二段。", title: "第一章 测试")
        let processedB = ContentProcessor.process(html: "第一段。\n第二段变了。", title: "第一章 测试")
        let fpA = ReaderPaginationKey.contentFingerprint(contentA)
        let fpB = ReaderPaginationKey.contentFingerprint(processedB)
        #expect(fpA != fpB)
        let keyA = ReaderPaginationKey.chapter(bookUrl: "book://1", chapterIndex: 0, contentFingerprint: fpA, layoutKey: "L1")
        let keyA2 = ReaderPaginationKey.chapter(bookUrl: "book://1", chapterIndex: 0, contentFingerprint: fpA, layoutKey: "L1")
        let keyB = ReaderPaginationKey.chapter(bookUrl: "book://1", chapterIndex: 0, contentFingerprint: fpA, layoutKey: "L2")
        #expect(keyA == keyA2)
        #expect(keyA != keyB)
    }
}
