import UIKit
import LegadoCore
import LegadoReader

// MARK: - Mapping

/// 正文 attributed 坐标 ↔ 章节 plainText UTF-16 偏移的映射。
/// 文本段落按字符线性映射；图片附件与段落分隔换行属于合成字符（无章节偏移）。
struct ReaderTextKitMapping {
    struct Segment {
        let attrRange: NSRange
        /// 非 nil：该段每个 UTF-16 字符线性映射到 chapterStart + offset。
        let chapterStart: Int?
        /// 段落序号（`ProcessedContent.paragraphs` 下标，0 起）。
        let paragraphIndex: Int
    }

    let segments: [Segment]

    func segment(containing attrIndex: Int) -> Segment? {
        var lo = 0
        var hi = segments.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let seg = segments[mid]
            if attrIndex < seg.attrRange.location {
                hi = mid - 1
            } else if attrIndex >= seg.attrRange.location + seg.attrRange.length {
                lo = mid + 1
            } else {
                return seg
            }
        }
        return nil
    }

    /// 区间内第一个有章节映射的字符偏移；directionForward=false 取最后一个。
    func chapterPosition(forAttrIndex index: Int, forward: Bool = true) -> Int? {
        guard !segments.isEmpty else { return nil }
        if let seg = segment(containing: index), let start = seg.chapterStart {
            return start + (index - seg.attrRange.location)
        }
        if forward {
            for seg in segments where seg.attrRange.location + seg.attrRange.length > index {
                guard let start = seg.chapterStart else { continue }
                let idx = max(index, seg.attrRange.location)
                if idx < seg.attrRange.location + seg.attrRange.length {
                    return start + (idx - seg.attrRange.location)
                }
            }
            return nil
        } else {
            for seg in segments.reversed() where seg.attrRange.location < index {
                guard let start = seg.chapterStart else { continue }
                let end = min(index, seg.attrRange.location + seg.attrRange.length)
                if end > seg.attrRange.location {
                    return start + (end - 1 - seg.attrRange.location) + 1
                }
            }
            return nil
        }
    }

    /// 把 attributed 区间转换为章节区间（首尾有映射字符之间）。
    func chapterRange(forAttrRange range: NSRange) -> NSRange? {
        guard range.length > 0, let start = chapterPosition(forAttrIndex: range.location, forward: true) else { return nil }
        let endIdx = range.location + range.length
        guard let end = chapterPosition(forAttrIndex: endIdx, forward: false), end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    func paragraphIndex(forAttrIndex index: Int) -> Int? {
        if let seg = segment(containing: index) { return seg.paragraphIndex }
        // 落在段间空白：向前取最近的段
        var best: Segment?
        for seg in segments where seg.attrRange.location <= index {
            best = seg
        }
        return best?.paragraphIndex
    }

    /// attributed 绝对区间 → 章节区间映射所需的文本段。
    func mappedRuns(in attrRange: NSRange) -> [NSRange] {
        var result: [NSRange] = []
        for seg in segments where seg.chapterStart != nil {
            let inter = NSIntersectionRange(seg.attrRange, attrRange)
            if inter.length > 0 { result.append(inter) }
        }
        return result
    }
}

// MARK: - Document models

struct ReaderTextKitLineBox {
    let range: NSRange          // 输入 attributed 文本内的 UTF-16 区间
    let frame: CGRect           // 容器坐标（相对正文左上角）
}

struct ReaderTextKitPage {
    let index: Int
    let textPage: TextPage
    /// `displayAttributed` 在整章正文 attributed 中的起始下标。
    let bodyStart: Int
    /// 页面正文的 attributed 文本（可含超出可视区的同段 lookahead，用于保持末行两端对齐一致）。
    let displayAttributed: NSAttributedString
    /// `displayAttributed` 中属于本页、可被选中的 UTF-16 长度。
    let visibleLength: Int
    /// 本页显示标题时（通常仅首页）的标题富文本与高度。
    let titleAttributed: NSAttributedString?
    let titleHeight: CGFloat
    let bodyAvailableHeight: CGFloat
}

/// 单章统一排版文档：标题 + 正文 attributed、映射与分页结果。渲染、分页、命中测试共用。
struct ReaderTextKitDocument {
    let chapterIndex: Int
    let layoutKey: String
    let plan: ReaderLayoutPlan
    let titleAttributed: NSAttributedString?
    let titleHeight: CGFloat
    let body: NSAttributedString
    let mapping: ReaderTextKitMapping
    let pages: [ReaderTextKitPage]

    /// 给页面正文应用高亮叠加（按章节偏移映射到本页 attributed 区间）。
    func styledPageBody(page: ReaderTextKitPage, overlay: HighlightOverlay) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: page.displayAttributed)
        let tailStart = min(page.visibleLength, mutable.length)
        if !overlay.bodyRanges.isEmpty {
            let pageAttrRange = NSRange(location: page.bodyStart, length: page.displayAttributed.length)
            for run in overlay.bodyRanges {
                guard run.end > run.start else { continue }
                let chapterRange = NSRange(location: run.start, length: run.end - run.start)
                for mapped in mapping.mappedRuns(in: pageAttrRange) {
                    guard let seg = mapping.segment(containing: mapped.location), let segStart = seg.chapterStart else { continue }
                    let segChapterRange = NSRange(location: segStart, length: seg.attrRange.length)
                    let inter = NSIntersectionRange(chapterRange, segChapterRange)
                    guard inter.length > 0 else { continue }
                    let globalStart = (inter.location - segStart) + seg.attrRange.location
                    let localStart = globalStart - page.bodyStart
                    let length = inter.length
                    guard localStart >= 0, localStart + length <= mutable.length else { continue }
                    let range = NSRange(location: localStart, length: length)
                    Self.applyHighlightStyle(run.style, to: mutable, range: range)
                }
            }
        }
        // `visibleLength` 之后是保持末行两端对齐用的 lookahead：必须参与排版但不能画出来，
        // 否则会被画到本页末尾之外（压页脚 / 与下一页重复）。
        if tailStart < mutable.length {
            let tail = NSRange(location: tailStart, length: mutable.length - tailStart)
            mutable.removeAttribute(.attachment, range: tail)
            mutable.addAttributes([
                .foregroundColor: UIColor.clear,
                .backgroundColor: UIColor.clear,
                .underlineStyle: 0,
                .underlineColor: UIColor.clear,
                .strikethroughStyle: 0,
                .strikethroughColor: UIColor.clear
            ], range: tail)
        }
        return mutable
    }

    static func applyHighlightStyle(_ style: HighlightStyle, to text: NSMutableAttributedString, range: NSRange) {
        guard range.length > 0, range.location + range.length <= text.length else { return }
        if let fill = style.fillRGBA {
            text.addAttribute(.backgroundColor, value: UIColor(fill), range: range)
        }
        if let fg = style.textRGBA {
            text.addAttribute(.foregroundColor, value: UIColor(fg), range: range)
        }
        if style.bold || style.italic {
            text.enumerateAttribute(.font, in: range) { value, sub, _ in
                guard let font = value as? UIFont else { return }
                var traits = font.fontDescriptor.symbolicTraits
                if style.bold { traits.insert(.traitBold) }
                if style.italic { traits.insert(.traitItalic) }
                let desc = font.fontDescriptor.withSymbolicTraits(traits) ?? font.fontDescriptor
                text.addAttribute(.font, value: UIFont(descriptor: desc, size: font.pointSize), range: sub)
            }
        }
        if style.underline != nil, let color = style.underlineRGBA {
            text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            text.addAttribute(.underlineColor, value: UIColor(color), range: range)
        }
        if let strike = style.strikeRGBA {
            text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            text.addAttribute(.strikethroughColor, value: UIColor(strike), range: range)
        }
    }
}

// MARK: - TextKit measurement

enum ReaderTextKitLayout {
    /// 用 TextKit 2 对给定 attributed 文本按容器尺寸排版，返回可见行盒。
    /// 容器高度即分页高度；超出容器的内容不会出现在结果中。
    static func measureLines(
        _ attributed: NSAttributedString, width: CGFloat, height: CGFloat
    ) -> (lines: [ReaderTextKitLineBox], usedHeight: CGFloat) {
        guard attributed.length > 0, width > 1, height > 1 else { return ([], 0) }
        let storage = NSTextContentStorage()
        storage.attributedString = attributed
        let layoutManager = NSTextLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: height))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        layoutManager.textContainer = container
        storage.addTextLayoutManager(layoutManager)

        var lines: [ReaderTextKitLineBox] = []
        /// 顶部在容器内、但底部越界的行：正常分页不收入本页（否则会画到页脚带上）。
        /// 仅当整页一行都放不下时用它兜底，保证分页能继续前进。
        var overflowLine: ReaderTextKitLineBox?
        var maxY: CGFloat = 0
        layoutManager.enumerateTextLayoutFragments(
            from: nil, options: [.ensuresLayout]
        ) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY >= height - 0.5 { return false }
            let fragmentStart = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            for line in fragment.textLineFragments {
                let bounds = line.typographicBounds
                let rect = CGRect(
                    x: frame.minX + bounds.minX,
                    y: frame.minY + bounds.minY,
                    width: bounds.width,
                    height: bounds.height
                )
                if rect.minY >= height - 0.5 { continue }
                // TextKit 2 会排版“顶在容器内、底伸出去”的行：这里必须按底边判界，
                // 否则这一行会被计入本页并画进页脚区域。
                if rect.maxY > height + 0.5 {
                    if overflowLine == nil {
                        let absRange = NSRange(location: fragmentStart + line.characterRange.location, length: line.characterRange.length)
                        overflowLine = ReaderTextKitLineBox(range: absRange, frame: rect)
                    }
                    continue
                }
                // NSTextLineFragment.characterRange 相对 fragment 文本；换算为整段输入 attributed 下标。
                let absRange = NSRange(location: fragmentStart + line.characterRange.location, length: line.characterRange.length)
                lines.append(ReaderTextKitLineBox(range: absRange, frame: rect))
                maxY = max(maxY, rect.maxY)
            }
            return true
        }
        if lines.isEmpty, let overflowLine {
            lines = [overflowLine]
            maxY = overflowLine.frame.maxY
        }
        return (lines, min(maxY, height))
    }
}

// MARK: - Content builder

enum ReaderTextKitContentBuilder {
    static func font(name: String, size: CGFloat, bold: Bool) -> UIFont {
        let ct = ReaderFontFactory.font(name: name, size: size, bold: bold)
        let ps = CTFontCopyPostScriptName(ct) as String
        return UIFont(name: ps, size: size) ?? UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    static func build(
        processed: ProcessedContent,
        chapterIndex: Int,
        plan: ReaderLayoutPlan,
        images: [String: UIImage]
    ) -> ReaderTextKitDocument {
        let style = plan.style
        let geometry = plan.geometry
        let columnWidth = max(40, geometry.columnWidth)
        let contentHeight = max(40, geometry.contentHeight)

        // 标题
        let titleAttributed = buildTitle(processed: processed, style: style, palette: plan.palette)
        var titleHeight: CGFloat = 0
        var titleLines: [TextLine] = []
        if let titleAttributed {
            let measured = ReaderTextKitLayout.measureLines(titleAttributed, width: columnWidth, height: 10_000)
            titleHeight = measured.lines.map(\.frame.maxY).max() ?? 0
            for box in measured.lines {
                let raw = (titleAttributed.string as NSString).substring(with: box.range)
                let trimmed = raw.trimmingCharacters(in: CharacterSet.newlines.union(.whitespaces))
                guard !trimmed.isEmpty else { continue }
                let attrs = titleAttributed.attributes(at: box.range.location, effectiveRange: nil)
                let font = attrs[.font] as? UIFont
                let isNumber = font.map { $0.pointSize < style.titleSize - 0.5 } ?? false
                titleLines.append(TextLine(
                    text: trimmed,
                    columns: [.text(TextColumn(start: 0, end: (trimmed as NSString).length))],
                    chapterPosition: 0,
                    charLength: (trimmed as NSString).length,
                    pagePosition: 0,
                    paragraphNum: 0,
                    startX: box.frame.minX,
                    lineTop: box.frame.minY,
                    lineBottom: box.frame.maxY,
                    indentSize: 0,
                    indentWidth: columnWidth,
                    lineWidth: box.frame.width,
                    isImage: false,
                    isTitle: true,
                    isLeftLine: titleLines.isEmpty,
                    isParagraphEnd: true,
                    extraLetterSpacing: 0,
                    fontRole: isNumber ? .titleNumber : .title
                ))
            }
        }

        // 正文
        let bodyBuilt = buildBody(processed: processed, style: style, palette: plan.palette, columnWidth: columnWidth, contentHeight: contentHeight, images: images)
        let body = bodyBuilt.attributed
        let mapping = bodyBuilt.mapping
        let titleTop = titleHeight
        let firstPageBodyHeight = max(40, contentHeight - titleHeight)

        var pages: [ReaderTextKitPage] = []
        var textPages: [TextPage] = []
        var cursor = 0
        let totalLength = body.length

        while cursor < totalLength {
            let isFirst = pages.isEmpty
            let bodyTop = isFirst ? titleTop : 0
            let available = isFirst ? firstPageBodyHeight : contentHeight

            // 跳过本页开头无意义的换行（上一页已结束于段间换行）
            var pageStart = cursor
            let ns = body.string as NSString
            while pageStart < totalLength {
                let ch = ns.character(at: pageStart)
                if ch == 10 { pageStart += 1 } else { break }
            }
            if pageStart >= totalLength { break }
            cursor = pageStart

            let remainder = buildPageSlice(body: body, mapping: mapping, start: cursor, style: style, columnWidth: columnWidth)
            let measured = ReaderTextKitLayout.measureLines(remainder, width: columnWidth, height: available)
            guard !measured.lines.isEmpty else { break }

            // 本页可见字符截止（布局输入坐标）
            var localEnd = 0
            for line in measured.lines {
                localEnd = max(localEnd, line.range.location + line.range.length)
            }
            localEnd = min(localEnd, remainder.length)
            guard localEnd > 0 else { break }
            // 行范围若含段尾换行，end 指向换行之后；下一页从 localEnd 开始
            let attrEnd = cursor + localEnd

            // 去掉本页尾部换行的实际可见文本长度（供选择/复制/高亮）
            var visibleChars = localEnd
            while visibleChars > 0 {
                let ch = (remainder.string as NSString).character(at: visibleChars - 1)
                if ch == 10 || ch == 13 { visibleChars -= 1 } else { break }
            }
            visibleChars = max(1, visibleChars)

            // 生成行几何（不含行尾换行）
            var bodyLines: [TextLine] = []
            var pageBodyText = ""
            for line in measured.lines {
                let localRange = NSIntersectionRange(line.range, NSRange(location: 0, length: visibleChars))
                guard localRange.length > 0 else { continue }
                let raw = (remainder.string as NSString).substring(with: localRange)
                let isAttachmentLine = raw.contains("\u{FFFC}")
                let trimmed = raw.trimmingCharacters(in: CharacterSet.newlines.union(.whitespaces))
                let globalStart = cursor + localRange.location
                let paragraphIndex = mapping.paragraphIndex(forAttrIndex: globalStart) ?? 0
                let chapterPosition: Int = isAttachmentLine && paragraphIndex < processed.paragraphs.count
                    ? processed.paragraphs[paragraphIndex].utf16Offset
                    : (mapping.chapterPosition(forAttrIndex: globalStart, forward: true) ?? processed.paragraphs.first?.utf16Offset ?? 0)
                let lineText = isAttachmentLine ? "" : trimmed
                let seg = mapping.segment(containing: globalStart)
                let globalEnd = globalStart + localRange.length
                let isParagraphEnd = raw.contains("\n")
                    || (seg.map { globalEnd >= $0.attrRange.location + $0.attrRange.length } ?? false)
                var columns: [ReaderColumn] = []
                var isImage = false
                if isAttachmentLine {
                    isImage = true
                    let src = processed.paragraphs.indices.contains(paragraphIndex) ? Self.imageSrc(processed.paragraphs[paragraphIndex]) : ""
                    let imgWidth = columnWidth
                    let imgHeight = min(contentHeight * 0.65, (columnWidth * 0.75).rounded())
                    columns = [.image(ImageColumn(src: src ?? "", width: imgWidth, height: imgHeight))]
                } else {
                    columns = lineText.isEmpty ? [] : [.text(TextColumn(start: 0, end: (lineText as NSString).length))]
                }
                bodyLines.append(TextLine(
                    text: lineText,
                    columns: columns,
                    chapterPosition: chapterPosition,
                    charLength: (lineText as NSString).length,
                    pagePosition: (pageBodyText as NSString).length,
                    paragraphNum: paragraphIndex + 1,
                    startX: line.frame.minX,
                    lineTop: bodyTop + line.frame.minY,
                    lineBottom: bodyTop + line.frame.maxY,
                    indentSize: 0,
                    indentWidth: columnWidth,
                    lineWidth: line.frame.width,
                    isImage: isImage,
                    isTitle: false,
                    isLeftLine: false,
                    isParagraphEnd: isParagraphEnd,
                    extraLetterSpacing: 0,
                    fontRole: .body
                ))
                if !isImage {
                    if !pageBodyText.isEmpty { pageBodyText += "\n" }
                    pageBodyText += lineText
                }
            }
            guard !bodyLines.isEmpty else { break }

            // 展示用 attributed：本页可见部分 + 末段 lookahead（让末行两端对齐与整段排版一致）
            let lookaheadEnd = paragraphEnd(after: cursor + visibleChars, in: body, mapping: mapping)
            let displayRange = NSRange(location: cursor, length: max(visibleChars, lookaheadEnd - cursor))
            let displayAttributed = buildPageSlice(body: body, mapping: mapping, start: cursor, style: style, columnWidth: columnWidth, limitLength: displayRange.length)

            let pageLines = isFirst ? titleLines + bodyLines : bodyLines
            let textPage = TextPage(
                index: pages.count,
                text: pageBodyText,
                title: processed.title,
                chapterIndex: chapterIndex,
                height: bodyLines.last?.lineBottom ?? 0,
                leftLineSize: 0,
                lines: pageLines,
                doublePage: false,
                isChapterEnd: false
            )
            pages.append(ReaderTextKitPage(
                index: pages.count,
                textPage: textPage,
                bodyStart: cursor,
                displayAttributed: displayAttributed,
                visibleLength: visibleChars,
                titleAttributed: isFirst ? titleAttributed : nil,
                titleHeight: isFirst ? titleHeight : 0,
                bodyAvailableHeight: available
            ))
            textPages.append(textPage)
            if attrEnd <= cursor { break }
            cursor = attrEnd
        }

        // 标记最后一页为章末
        if let last = pages.last {
            let finalPage = ReaderTextKitPage(
                index: last.index,
                textPage: TextPage(
                    index: last.textPage.index, text: last.textPage.text, title: last.textPage.title,
                    chapterIndex: last.textPage.chapterIndex, height: last.textPage.height,
                    leftLineSize: last.textPage.leftLineSize, lines: last.textPage.lines,
                    doublePage: last.textPage.doublePage, isChapterEnd: true
                ),
                bodyStart: last.bodyStart,
                displayAttributed: last.displayAttributed,
                visibleLength: last.visibleLength,
                titleAttributed: last.titleAttributed,
                titleHeight: last.titleHeight,
                bodyAvailableHeight: last.bodyAvailableHeight
            )
            pages[pages.count - 1] = finalPage
        }
        if pages.isEmpty {
            // 极端：整章只有图片或空正文，仍给出一个空页避免崩溃
            let emptyPage = TextPage(
                index: 0, text: "", title: processed.title, chapterIndex: chapterIndex,
                height: 0, leftLineSize: 0, lines: titleLines, doublePage: false, isChapterEnd: true
            )
            pages.append(ReaderTextKitPage(
                index: 0, textPage: emptyPage,
                bodyStart: 0,
                displayAttributed: NSAttributedString(string: ""),
                visibleLength: 0, titleAttributed: titleAttributed, titleHeight: titleHeight,
                bodyAvailableHeight: firstPageBodyHeight
            ))
        }
        return ReaderTextKitDocument(
            chapterIndex: chapterIndex,
            layoutKey: plan.layoutKey,
            plan: plan,
            titleAttributed: titleAttributed,
            titleHeight: titleHeight,
            body: body,
            mapping: mapping,
            pages: pages
        )
    }

    static func imageSrc(_ paragraph: ContentParagraph) -> String? {
        if case .image(let src, _) = paragraph.kind { return src }
        return nil
    }

    // MARK: Title

    private static func buildTitle(
        processed: ProcessedContent, style: ReaderTextStyle, palette: ReaderPalette
    ) -> NSAttributedString? {
        let title = processed.title
        guard style.titleMode != 2, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let titleFontName = style.titleFont.isEmpty ? style.textFont : style.titleFont
        let titleBold = style.titleBold != 0
        let mainFont = font(name: titleFontName, size: style.titleSize, bold: titleBold)
        let numberSize = max(10, (style.titleSize * 0.8).rounded())
        let numberFont = font(name: titleFontName, size: numberSize, bold: titleBold)
        let paragraph = NSMutableParagraphStyle()
        switch style.titleMode {
        case 1: paragraph.alignment = .center
        case 3: paragraph.alignment = .right
        default: paragraph.alignment = .left
        }
        let metrics = ReaderFontFactory.metrics(of: CTFontCreateWithName(mainFont.fontName as CFString, style.titleSize, nil))
        paragraph.minimumLineHeight = max(metrics.lineHeight, style.titleSize) * style.lineSpacingFactor
        paragraph.maximumLineHeight = paragraph.minimumLineHeight
        paragraph.paragraphSpacingBefore = style.titleTopSpacing
        paragraph.paragraphSpacing = style.titleBottomSpacing
        paragraph.lineBreakMode = .byWordWrapping
        let color = UIColor(palette.title)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: mainFont,
            .foregroundColor: color,
            .kern: style.letterSpacing * style.titleSize,
            .paragraphStyle: paragraph
        ]
        let result = NSMutableAttributedString()
        if style.splitChapterTitle, let prefix = processed.titlePrefix, let name = processed.titleName {
            result.append(NSAttributedString(string: prefix, attributes: [
                .font: numberFont, .foregroundColor: color,
                .kern: style.letterSpacing * numberSize, .paragraphStyle: paragraph
            ]))
            result.append(NSAttributedString(string: name, attributes: attrs))
        } else {
            result.append(NSAttributedString(string: title, attributes: attrs))
        }
        if style.underlineMode != 0 {
            result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: result.length))
            result.addAttribute(.underlineColor, value: color, range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    // MARK: Body

    private struct BodyBuildResult {
        let attributed: NSAttributedString
        let mapping: ReaderTextKitMapping
    }

    private static func buildBody(
        processed: ProcessedContent, style: ReaderTextStyle, palette: ReaderPalette,
        columnWidth: CGFloat, contentHeight: CGFloat, images: [String: UIImage]
    ) -> BodyBuildResult {
        let bodyFont = font(name: style.textFont, size: style.textSize, bold: style.textBold != 0)
        let bodyCTFont = ReaderFontFactory.font(name: style.textFont, size: style.textSize, bold: style.textBold != 0)
        let metrics = ReaderFontFactory.metrics(of: bodyCTFont)
        let lineHeight = metrics.lineHeight * style.lineSpacingFactor
        let kern = style.letterSpacing * style.textSize
        let textColor = UIColor(palette.text)
        let paragraphSpacing = lineHeight * style.paragraphSpacingFactor
        let punctuation = style.punctuationCompress.enabled ? PunctuationCompressor(font: bodyCTFont) : nil

        let result = NSMutableAttributedString()
        var segments: [ReaderTextKitMapping.Segment] = []
        let paragraphs = processed.paragraphs
        for (index, paragraph) in paragraphs.enumerated() {
            let ps = NSMutableParagraphStyle()
            ps.alignment = style.textFullJustify ? .justified : .left
            ps.lineBreakMode = .byWordWrapping
            if paragraph.isText {
                var firstIndent = min(style.indentWidth, max(0, columnWidth - 1))
                if style.hangingPunctuation, firstIndent > 0, HangingPunctuationRule.shouldHang(text: paragraph.text) {
                    let hangWidth = HangingPunctuationRule.hangingWidth(text: paragraph.text, font: bodyCTFont, kern: kern)
                    firstIndent = max(0, firstIndent - min(firstIndent, hangWidth))
                }
                ps.firstLineHeadIndent = firstIndent
                ps.minimumLineHeight = lineHeight
                ps.maximumLineHeight = lineHeight
                ps.paragraphSpacing = paragraphSpacing
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: bodyFont,
                    .foregroundColor: textColor,
                    .kern: kern,
                    .paragraphStyle: ps
                ]
                if style.underlineMode != 0 {
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.underlineColor] = textColor
                }
                let start = result.length
                let run = NSMutableAttributedString(string: paragraph.text, attributes: attrs)
                if let punctuation,
                   style.punctuationCompress.compressAdjacent || style.punctuationCompress.compressAll {
                    let adjustment = punctuation.paragraphAdjustment(text: paragraph.text, mode: style.punctuationCompress)
                    for (location, delta) in adjustment.kerns where location >= 0 && location < run.length {
                        run.addAttribute(
                            .kern, value: NSNumber(value: Double(kern + delta)),
                            range: NSRange(location: location, length: 1)
                        )
                    }
                }
                result.append(run)
                let len = (paragraph.text as NSString).length
                if len > 0 {
                    segments.append(.init(
                        attrRange: NSRange(location: start, length: len),
                        chapterStart: paragraph.utf16Offset,
                        paragraphIndex: index
                    ))
                }
            } else if let src = imageSrc(paragraph) {
                ps.firstLineHeadIndent = 0
                ps.alignment = .center
                ps.paragraphSpacing = paragraphSpacing
                let boxSize = CGSize(width: columnWidth, height: min(contentHeight * 0.65, (columnWidth * 0.75).rounded()))
                let attachment = NSTextAttachment()
                if let image = images[src] {
                    attachment.image = Self.fittedImage(image, in: boxSize, background: palette.background)
                } else {
                    attachment.image = Self.placeholderImage(width: boxSize.width, height: boxSize.height)
                }
                attachment.bounds = CGRect(origin: .zero, size: boxSize)
                let start = result.length
                result.append(NSAttributedString(attachment: attachment))
                result.addAttributes([
                    .font: UIFont.systemFont(ofSize: 1),
                    .paragraphStyle: ps
                ], range: NSRange(location: start, length: 1))
                segments.append(.init(
                    attrRange: NSRange(location: start, length: 1),
                    chapterStart: nil,
                    paragraphIndex: index
                ))
            }
            if index < paragraphs.count - 1 {
                let sepStart = result.length
                result.append(NSAttributedString(string: "\n", attributes: [
                    .font: bodyFont,
                    .foregroundColor: textColor,
                    .kern: 0,
                    .paragraphStyle: ps
                ]))
                segments.append(.init(
                    attrRange: NSRange(location: sepStart, length: 1),
                    chapterStart: nil,
                    paragraphIndex: index
                ))
            }
        }
        return BodyBuildResult(attributed: result, mapping: ReaderTextKitMapping(segments: segments))
    }

    private static func placeholderImage(width: CGFloat, height: CGFloat) -> UIImage {
        let size = CGSize(width: max(1, width), height: max(1, height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.withAlphaComponent(0.06).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// 在固定外框内按原图宽高比等比缩放居中绘制（aspect-fit，小图不放大超过原始点尺寸），
    /// 留白填充页面纸色。外框尺寸始终不变，因此图片加载前后分页与正文位置保持稳定。
    private static func fittedImage(_ image: UIImage, in box: CGSize, background: ReaderRGBA) -> UIImage {
        let natural = image.size
        guard natural.width > 0, natural.height > 0 else {
            return placeholderImage(width: box.width, height: box.height)
        }
        let scale = min(box.width / natural.width, box.height / natural.height, 1)
        let drawn = CGSize(width: natural.width * scale, height: natural.height * scale)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = true
        return UIGraphicsImageRenderer(size: box, format: format).image { ctx in
            UIColor(background).setFill()
            ctx.fill(CGRect(origin: .zero, size: box))
            let origin = CGPoint(x: (box.width - drawn.width) / 2, y: (box.height - drawn.height) / 2)
            image.draw(in: CGRect(origin: origin, size: drawn))
        }
    }

    // MARK: Page slice

    /// 从正文 attributed 的 `start` 开始截取排版输入；若起于段中，则把首段缩进改为续行样式。
    static func buildPageSlice(
        body: NSAttributedString, mapping: ReaderTextKitMapping, start: Int,
        style: ReaderTextStyle, columnWidth: CGFloat, limitLength: Int? = nil
    ) -> NSAttributedString {
        let total = body.length - start
        guard total > 0 else { return NSAttributedString() }
        let length = min(limitLength ?? total, total)
        let slice = NSMutableAttributedString(attributedString: body.attributedSubstring(from: NSRange(location: start, length: length)))
        // 若起点位于某文本段中间（前一个字符不是段间换行），首段按续行处理：去掉首行缩进
        let continuing: Bool = {
            guard start > 0 else { return false }
            let ch = (body.string as NSString).character(at: start - 1)
            return ch != 10
        }()
        if continuing, slice.length > 0 {
            // 找到首段结束位置（首个换行或切片末尾）
            let str = slice.string as NSString
            var firstEnd = slice.length
            for i in 0..<slice.length {
                let ch = str.character(at: i)
                if ch == 10 { firstEnd = i + 1; break }
            }
            let firstRange = NSRange(location: 0, length: firstEnd)
            slice.enumerateAttribute(.paragraphStyle, in: firstRange) { value, range, _ in
                guard let old = value as? NSParagraphStyle else { return }
                let ps = old.mutableCopy() as! NSMutableParagraphStyle
                ps.firstLineHeadIndent = min(ps.headIndent, max(0, columnWidth - 1))
                ps.paragraphSpacingBefore = 0
                slice.addAttribute(.paragraphStyle, value: ps, range: range)
            }
        }
        return slice
    }

    /// 页面可见截止位置所在段落的末尾 attributed 下标（不含段尾换行）。
    private static func paragraphEnd(after index: Int, in body: NSAttributedString, mapping: ReaderTextKitMapping) -> Int {
        let str = body.string as NSString
        guard index < body.length else { return body.length }
        var i = max(0, index)
        while i < body.length {
            let ch = str.character(at: i)
            if ch == 10 { return i }
            i += 1
        }
        return body.length
    }
}
