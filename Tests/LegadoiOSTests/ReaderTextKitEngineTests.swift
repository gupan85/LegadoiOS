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

    @Test("双击命中计算选中当前字而非后一个字，且边界与映射不越界")
    func localCharacterIndexSelectsTappedCharacter() throws {
        let chars = Array("甲乙丙丁戊己庚辛壬癸子丑寅卯辰巳午未申酉戌亥天地玄黄宇宙洪荒日月盈昃辰宿列张律吕调阳云腾致雨露结为霜")
        let text = String(chars) + "。"
        let processed = ContentProcessor.process(html: "<p>\(text)</p>", title: "标题")
        let plan = makePlan()
        let doc = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 0, plan: plan, images: [:])
        let page = try #require(doc.pages.first)
        var offsets: [Int?] = []
        for i in 0..<page.visibleLength {
            let attrIndex = page.bodyStart + i
            if let seg = doc.mapping.segment(containing: attrIndex), let start = seg.chapterStart {
                offsets.append(start + (attrIndex - seg.attrRange.location))
            } else { offsets.append(nil) }
        }
        let display = ReaderPageDisplayContent(
            chapterIndex: 0, pageIndex: 0, column: 0, scheme: .light,
            titleAttributed: page.titleAttributed, titleHeight: page.titleHeight,
            bodyAttributed: doc.styledPageBody(page: page, overlay: HighlightOverlay()),
            visibleLength: page.visibleLength, chapterOffsets: offsets,
            manualHighlights: [], contentRect: plan.geometry.contentRect(column: 0),
            bodyAvailableHeight: page.bodyAvailableHeight
        )
        let window = UIWindow(frame: CGRect(origin: .zero, size: plan.geometry.pageSize))
        window.rootViewController = UIViewController()
        let body = ReaderPageTextView(content: display)
        body.frame = CGRect(x: 0, y: 0, width: display.contentRect.width, height: display.bodyAvailableHeight)
        window.rootViewController?.view.addSubview(body)
        window.makeKeyAndVisible()
        body.layoutIfNeeded()
        // 只允许自有的 1 个双击手势处于启用状态（系统 UITextTapRecognizer req2 已禁用）。
        let enabledDoubleTaps = (body.gestureRecognizers ?? []).compactMap { $0 as? UITapGestureRecognizer }.filter { $0.isEnabled && $0.numberOfTapsRequired == 2 }
        #expect(enabledDoubleTaps.count == 1)

        // 覆盖首行全部可见字及行尾字，左/中/右三点都应命中当前字而非下一个插入点边界。
        for i in 0..<min(30, display.visibleLength) {
            guard let s = body.position(from: body.beginningOfDocument, offset: i),
                  let e = body.position(from: s, offset: 1),
                  let range = body.textRange(from: s, to: e) else { continue }
            let r = body.firstRect(for: range)
            for fx in [0.15, 0.5, 0.85] {
                let pt = CGPoint(x: r.minX + r.width * fx, y: r.midY)
                #expect(body.localCharacterIndex(at: pt) == i, "第 \(i) 字 fx=\(fx) 点 \(pt) 命中 \(String(describing: body.localCharacterIndex(at: pt)))")
            }
            // 选区映射到章节偏移也应是当前字本身，不出现 +1 偏移。
            let local = body.localCharacterIndex(at: CGPoint(x: r.maxX - 0.5, y: r.midY))
            #expect(local.flatMap { display.chapterOffset(atLocal: $0) } == display.chapterOffset(atLocal: i))
        }

        // 页面最后一个可见字：点最右边缘也不应越界到 visibleLength 之外。
        let last = display.visibleLength - 1
        guard let s = body.position(from: body.beginningOfDocument, offset: last),
              let e = body.position(from: s, offset: 1),
              let range = body.textRange(from: s, to: e) else {
            Issue.record("无法获取末字位置")
            return
        }
        let lastRect = body.firstRect(for: range)
        let hitLast = body.localCharacterIndex(at: CGPoint(x: lastRect.maxX, y: lastRect.midY))
        #expect(hitLast == last)
    }

    @Test("长按分词锚定命中字本身：点「雾」任意位置取词都为「薄雾」而非「还」")
    func localWordRangeAnchorsAtTappedCharacter() throws {
        let text = "清晨的薄雾还没有散去，青石铺成的长街上已经传来脚步声。"
        let processed = ContentProcessor.process(html: "<p>\(text)</p>", title: "标题")
        let plan = makePlan()
        let doc = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 0, plan: plan, images: [:])
        let page = try #require(doc.pages.first)
        let display = ReaderPageDisplayContent(
            chapterIndex: 0, pageIndex: 0, column: 0, scheme: .light,
            titleAttributed: page.titleAttributed, titleHeight: page.titleHeight,
            bodyAttributed: page.displayAttributed, visibleLength: page.visibleLength,
            chapterOffsets: Array(0..<page.visibleLength).map { Int?($0) },
            manualHighlights: [], contentRect: plan.geometry.contentRect(column: 0),
            bodyAvailableHeight: page.bodyAvailableHeight
        )
        let body = ReaderPageTextView(content: display)
        body.frame = CGRect(x: 0, y: 0, width: display.contentRect.width, height: display.bodyAvailableHeight)
        let ns = body.text ?? ""
        let boIdx = (ns as NSString).range(of: "薄").location
        let wuIdx = (ns as NSString).range(of: "雾").location
        #expect(boIdx != NSNotFound && wuIdx == boIdx + 1)
        let expected = NSRange(location: boIdx, length: 2)
        #expect(body.localWordRange(atLocal: boIdx) == expected)
        #expect(body.localWordRange(atLocal: wuIdx) == expected)

        // 端到端落点：取「雾」字右半矩形点 → localCharacterIndex → localWordRange 仍得「薄雾」
        guard let sPos = body.position(from: body.beginningOfDocument, offset: wuIdx),
              let ePos = body.position(from: sPos, offset: 1),
              let tRange = body.textRange(from: sPos, to: ePos) else {
            Issue.record("无法取得「雾」文本范围")
            return
        }
        let rect = body.firstRect(for: tRange)
        #expect(rect.width > 0)
        let rightPt = CGPoint(x: rect.maxX - 1, y: rect.midY)
        let hit = body.localCharacterIndex(at: rightPt)
        #expect(hit == wuIdx)
        #expect(hit.flatMap { body.localWordRange(atLocal: $0) } == expected)
    }

    @Test("TextKit 行底判界：多字号下最后一行都不越界，且正文不丢不重")
    func paginationRespectsBottomBoundaryAtAnyFontSize() throws {
        for size in [14, 18, 22, 26, 30] {
            for spacing in [10, 16, 24] {
                var config = ReadConfig()
                config.textSize = size
                config.lineSpacingExtra = spacing
                let plan = ReaderLayoutPlan.resolve(
                    config: config,
                    pageSize: CGSize(width: 440, height: 956),
                    insets: ReaderInsets(top: 62, bottom: 34),
                    scheme: .light
                )
                let limit = plan.geometry.contentHeight
                let processed = makeProcessed(paragraphCount: 20)
                let doc = ReaderTextKitContentBuilder.build(
                    processed: processed, chapterIndex: 0, plan: plan, images: [:]
                )
                var lastPosition = -1
                for page in doc.pages {
                    let bodyLines = page.textPage.lines.filter { !$0.isTitle }
                    #expect(!bodyLines.isEmpty, "字号 \(size)/行距 \(spacing) 出现空页")
                    for line in bodyLines {
                        #expect(
                            line.lineBottom <= limit + 1.0,
                            "字号 \(size)/行距 \(spacing) 行越界：\(line.lineBottom) > \(limit)"
                        )
                        #expect(
                            line.chapterPosition >= lastPosition,
                            "字号 \(size)/行距 \(spacing) 章节偏移回退"
                        )
                        lastPosition = max(lastPosition, line.chapterPosition)
                    }
                }
                // 正文没有被丢弃：最后一行应接近章节末尾。
                #expect(
                    lastPosition >= processed.bodyTextLength - 200,
                    "字号 \(size)/行距 \(spacing) 正文丢失，最后位置 \(lastPosition)/\(processed.bodyTextLength)"
                )
            }
        }
    }

    @Test("TextKit lookahead 只参与排版：可见区之后的前景色为透明")
    func lookaheadTailIsTransparent() throws {
        let plan = makePlan()
        let processed = makeProcessed(paragraphCount: 20)
        let doc = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 0, plan: plan, images: [:])
        let page = try #require(doc.pages.first { $0.visibleLength < $0.displayAttributed.length })
        let styled = doc.styledPageBody(page: page, overlay: HighlightOverlay())
        let attrs = styled.attributes(at: page.visibleLength, effectiveRange: nil)
        #expect(attrs[.foregroundColor] as? UIColor == UIColor.clear)
        #expect(attrs[.backgroundColor] as? UIColor == UIColor.clear)
    }

    @Test("内联图片：固定外框内等比缩放居中、小图不放大、留白为纸色且不改变分页")
    func inlineImageAspectFitInFixedBox() throws {
        let plan = makePlan()
        let box = CGSize(
            width: plan.geometry.columnWidth,
            height: min(plan.geometry.contentHeight * 0.65, (plan.geometry.columnWidth * 0.75).rounded())
        )
        let processed = ContentProcessor.process(
            html: "<p>前文段落。</p><img src=\"img://test\"><p>后文段落。</p>", title: "标题"
        )
        func solidImage(_ size: CGSize) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                UIColor(red: 0.1, green: 0.35, blue: 0.85, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
            }
        }
        func attachment(in doc: ReaderTextKitDocument) throws -> NSTextAttachment {
            var found: NSTextAttachment?
            doc.body.enumerateAttribute(.attachment, in: NSRange(location: 0, length: doc.body.length), options: []) { value, _, _ in
                if let att = value as? NSTextAttachment { found = att }
            }
            return try #require(found)
        }
        func scan(_ image: UIImage) throws -> (rect: CGRect, corner: (Int, Int, Int)) {
            let cg = try #require(image.cgImage)
            let w = cg.width, h = cg.height
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            return try pixels.withUnsafeMutableBytes { raw in
                let rawBase = try #require(raw.baseAddress)
                let ctx = try #require(CGContext(
                    data: rawBase, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                let base = rawBase.assumingMemoryBound(to: UInt8.self)
                let corner = (Int(base[0]), Int(base[1]), Int(base[2]))
                var minX = w, minY = h, maxX = -1, maxY = -1
                for y in 0..<h {
                    let row = y * w * 4
                    for x in 0..<w {
                        let i = row + x * 4
                        if abs(Int(base[i]) - corner.0) > 16 || abs(Int(base[i + 1]) - corner.1) > 16 || abs(Int(base[i + 2]) - corner.2) > 16 {
                            minX = min(minX, x); maxX = max(maxX, x)
                            minY = min(minY, y); maxY = max(maxY, y)
                        }
                    }
                }
                let scale = CGFloat(w) / image.size.width
                let rect = CGRect(
                    x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
                    width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale
                )
                return (rect, corner)
            }
        }
        let paper = plan.palette.background
        let paperRGB = (Int((paper.r * 255).rounded()), Int((paper.g * 255).rounded()), Int((paper.b * 255).rounded()))

        // 宽图 1200×800：缩放至框宽，高 = 框宽 × 2/3，上下居中留白且为纸色
        let wide = try attachment(in: ReaderTextKitContentBuilder.build(
            processed: processed, chapterIndex: 0, plan: plan,
            images: ["img://test": solidImage(CGSize(width: 1200, height: 800))]
        ))
        #expect(wide.bounds.size == box)
        let wideImage = try #require(wide.image)
        #expect(wideImage.size == box)
        let wideScan = try scan(wideImage)
        #expect(abs(wideScan.rect.width - box.width) <= 1)
        #expect(abs(wideScan.rect.height - box.width * 800 / 1200) <= 1)
        #expect(abs(wideScan.rect.midY - box.height / 2) <= 1)
        #expect(wideScan.corner.0 == paperRGB.0 && wideScan.corner.1 == paperRGB.1 && wideScan.corner.2 == paperRGB.2)

        // 竖图 800×1200：缩放至框高，宽 = 框高 × 2/3，左右居中留白；宽高比与原图一致不拉伸
        let portrait = try attachment(in: ReaderTextKitContentBuilder.build(
            processed: processed, chapterIndex: 0, plan: plan,
            images: ["img://test": solidImage(CGSize(width: 800, height: 1200))]
        ))
        let portraitScan = try scan(try #require(portrait.image))
        #expect(abs(portraitScan.rect.height - box.height) <= 1)
        #expect(abs(portraitScan.rect.width - box.height * 800 / 1200) <= 1)
        #expect(abs(portraitScan.rect.midX - box.width / 2) <= 1)
        #expect(abs(portraitScan.rect.width / portraitScan.rect.height - 800.0 / 1200.0) < 0.02)

        // 小图 100×100：不放大超过原始点尺寸，按 100×100 居中
        let tiny = try attachment(in: ReaderTextKitContentBuilder.build(
            processed: processed, chapterIndex: 0, plan: plan,
            images: ["img://test": solidImage(CGSize(width: 100, height: 100))]
        ))
        let tinyScan = try scan(try #require(tiny.image))
        #expect(abs(tinyScan.rect.width - 100) <= 1)
        #expect(abs(tinyScan.rect.height - 100) <= 1)
        #expect(abs(tinyScan.rect.midX - box.width / 2) <= 1)
        #expect(abs(tinyScan.rect.midY - box.height / 2) <= 1)

        // 占位与加载完成外框一致，分页与行数不因图片到达而变化
        let placeholderDoc = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 0, plan: plan, images: [:])
        let loadedDoc = ReaderTextKitContentBuilder.build(
            processed: processed, chapterIndex: 0, plan: plan,
            images: ["img://test": solidImage(CGSize(width: 800, height: 1200))]
        )
        #expect(try attachment(in: placeholderDoc).bounds.size == box)
        #expect(placeholderDoc.pages.count == loadedDoc.pages.count)
        #expect(placeholderDoc.pages.map(\.textPage.lines.count) == loadedDoc.pages.map(\.textPage.lines.count))
    }
}
