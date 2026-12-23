import Foundation
import CoreGraphics
import CoreText
import LegadoCore

/// CoreText 自研行级排版内核：把 `ProcessedContent` 切成 `TextPage / TextLine / ReaderColumn`。
///
/// 对齐 Android `TextChapterLayout` 的核心行为：
/// - 标题模式（0 居左 / 1 居中 / 2 隐藏 / 3 居右）+ `splitChapterTitle` 章节号拆分；
/// - 段首缩进（`paragraphIndent` 字符数 × 字号）、行距系数（`lineSpacingExtra / 10`）、段距（`paragraphSpacing / 10 × 行高`）；
/// - 两端对齐由渲染阶段按 `textFullJustify` 执行；底部对齐（`textBottomJustify`）在最后一页按行均分剩余高度；
/// - 图片段独占一块区域（按列宽等比、默认 4:3 高），段评/按钮列模型已预留。
public struct TextChapterLayout: Sendable {
    public let plan: ReaderLayoutPlan

    public init(plan: ReaderLayoutPlan) {
        self.plan = plan
    }

    // MARK: - Paginate

    /// 同步分页：返回整章页面。
    public func paginate(processed: ProcessedContent, chapterIndex: Int) -> [TextPage] {
        let style = plan.style
        let geometry = plan.geometry
        let columnWidth = geometry.columnWidth
        let contentHeight = geometry.contentHeight

        let bodyFont = ReaderFontFactory.font(
            name: style.textFont, size: style.textSize, bold: style.textBold != 0
        )
        let titleFontName = style.titleFont.isEmpty ? style.textFont : style.titleFont
        let titleBold = style.titleBold != 0
        let titleFont = ReaderFontFactory.font(name: titleFontName, size: style.titleSize, bold: titleBold)
        let numberFont = ReaderFontFactory.font(
            name: titleFontName, size: max(10, (style.titleSize * 0.8).rounded()), bold: titleBold
        )

        let bodyMetrics = ReaderFontFactory.metrics(of: bodyFont)
        let bodyLineHeight = bodyMetrics.lineHeight * style.lineSpacingFactor
        let bodyKern = style.letterSpacing * style.textSize
        let titleMetrics = ReaderFontFactory.metrics(of: titleFont)
        let titleLineHeight = titleMetrics.lineHeight * style.lineSpacingFactor

        var pages: [TextPage] = []
        var currentLines: [TextLine] = []
        var y: CGFloat = 0

        func flush(force: Bool = false) {
            guard force || !currentLines.isEmpty else { return }
            let page = makePage(lines: currentLines, chapterIndex: chapterIndex, title: processed.title, index: pages.count)
            pages.append(page)
            currentLines = []
            y = 0
        }

        // MARK: 标题
        if style.titleMode != 2, !processed.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            y += style.titleTopSpacing
            let titleParts: [(text: String, font: CTFont, metrics: ReaderFontMetrics, role: TextFontRole)] = {
                if style.splitChapterTitle, let prefix = processed.titlePrefix, let name = processed.titleName {
                    return [(prefix, numberFont, ReaderFontFactory.metrics(of: numberFont), .titleNumber), (name, titleFont, titleMetrics, .title)]
                }
                return [(processed.title, titleFont, titleMetrics, .title)]
            }()
            for part in titleParts {
                let kern = style.letterSpacing * CTFontGetSize(part.font)
                let drafts = ReaderLineBreaker.breakLines(
                    text: part.text, font: part.font, kern: kern,
                    firstWidth: columnWidth, nextWidth: columnWidth,
                    paragraphOffset: 0
                )
                let lineH = part.metrics.lineHeight * style.lineSpacingFactor
                for (index, draft) in drafts.enumerated() {
                    let needed = lineH
                    if !currentLines.isEmpty && y + needed > contentHeight + 0.01 {
                        flush()
                    }
                    let startX: CGFloat
                    switch style.titleMode {
                    case 1: startX = max(0, (columnWidth - draft.width) / 2)
                    case 3: startX = max(0, columnWidth - draft.width)
                    default: startX = 0
                    }
                    let line = TextLine(
                        text: draft.text,
                        columns: draft.length > 0 ? [.text(TextColumn(start: 0, end: draft.length))] : [],
                        chapterPosition: 0,
                        charLength: draft.length,
                        pagePosition: 0,
                        paragraphNum: 0,
                        startX: startX,
                        lineTop: y,
                        lineBottom: y + lineH,
                        indentSize: 0,
                        indentWidth: columnWidth,
                        lineWidth: draft.width,
                        isImage: false,
                        isTitle: true,
                        isLeftLine: index == 0,
                        isParagraphEnd: index == drafts.count - 1,
                        extraLetterSpacing: 0,
                        fontRole: part.role
                    )
                    currentLines.append(line)
                    y += lineH
                }
            }
            y += style.titleBottomSpacing
        }

        // MARK: 正文
        let punctuationCompressor = style.punctuationCompress.enabled
            ? PunctuationCompressor(font: bodyFont) : nil
        let bodyParagraphs = processed.paragraphs
        for (offset, paragraph) in bodyParagraphs.enumerated() {
            let paragraphNum = offset + 1
            switch paragraph.kind {
            case .image(let src, _):
                let imageWidth = columnWidth
                let imageHeight = min(contentHeight * 0.65, (columnWidth * 0.75).rounded())
                if !currentLines.isEmpty && y + imageHeight > contentHeight + 0.01 {
                    flush()
                }
                let line = TextLine(
                    text: "",
                    columns: [.image(ImageColumn(src: src, width: imageWidth, height: imageHeight))],
                    chapterPosition: paragraph.utf16Offset,
                    charLength: 0,
                    pagePosition: 0,
                    paragraphNum: paragraphNum,
                    startX: 0,
                    lineTop: y,
                    lineBottom: y + imageHeight,
                    indentSize: 0,
                    indentWidth: columnWidth,
                    lineWidth: columnWidth,
                    isImage: true,
                    isTitle: false,
                    isLeftLine: true,
                    isParagraphEnd: true,
                    extraLetterSpacing: 0
                )
                currentLines.append(line)
                y += imageHeight

            case .text:
                let indentPts = min(style.indentWidth, columnWidth)
                let indentChars = style.indentCharCount
                // 段首标点悬挂：开引号挂进缩进区，正文首字与其他段落对齐（非 RTL 文本）。
                var firstStartX = indentPts
                if style.hangingPunctuation, indentPts > 0,
                   HangingPunctuationRule.shouldHang(text: paragraph.text) {
                    let hangWidth = HangingPunctuationRule.hangingWidth(
                        text: paragraph.text, font: bodyFont, kern: bodyKern
                    )
                    firstStartX = max(0, indentPts - min(indentPts, hangWidth))
                }
                let firstWidth = max(20, columnWidth - firstStartX)
                let drafts = ReaderLineBreaker.breakLines(
                    text: paragraph.text, font: bodyFont, kern: bodyKern,
                    firstWidth: firstWidth, nextWidth: columnWidth,
                    paragraphOffset: paragraph.utf16Offset,
                    punctuation: punctuationCompressor,
                    punctuationMode: style.punctuationCompress
                )
                let paragraphGap = bodyLineHeight * style.paragraphSpacingFactor
                for (index, draft) in drafts.enumerated() {
                    let isFirst = index == 0
                    var gap: CGFloat = (isFirst && !currentLines.isEmpty) ? paragraphGap : 0
                    if !currentLines.isEmpty && y + gap + bodyLineHeight > contentHeight + 0.01 {
                        flush()
                        gap = 0
                    }
                    if currentLines.isEmpty { gap = 0 }
                    if gap > 0 { y += gap }
                    let startX = isFirst ? firstStartX : 0
                    let available = isFirst ? firstWidth : columnWidth
                    let line = TextLine(
                        text: draft.text,
                        columns: draft.length > 0 ? [.text(TextColumn(start: 0, end: draft.length))] : [],
                        chapterPosition: draft.startOffset,
                        charLength: draft.length,
                        pagePosition: 0,
                        paragraphNum: paragraphNum,
                        startX: startX,
                        lineTop: y,
                        lineBottom: y + bodyLineHeight,
                        indentSize: isFirst ? indentChars : 0,
                        indentWidth: available,
                        lineWidth: draft.width,
                        isImage: false,
                        isTitle: false,
                        isLeftLine: isFirst,
                        isParagraphEnd: draft.isParagraphEnd,
                        extraLetterSpacing: 0,
                        punctuationKerns: draft.kerns
                    )
                    currentLines.append(line)
                    y += bodyLineHeight
                }
            }
        }

        flush(force: pages.isEmpty && currentLines.isEmpty)
        if pages.isEmpty {
            pages.append(TextPage(index: 0, text: "", title: processed.title, chapterIndex: chapterIndex, height: 0, leftLineSize: 0, lines: [], doublePage: geometry.doublePage, isChapterEnd: true))
        }

        // 标记章末页 & 底部对齐
        if var last = pages.last {
            pages.removeLast()
            last.isChapterEnd = true
            if style.textBottomJustify {
                last = Self.applyBottomJustify(to: last, contentHeight: contentHeight)
            }
            last.height = last.lines.last?.lineBottom ?? 0
            pages.append(last)
        }
        // 重新编号（防御）
        for index in pages.indices where pages[index].index != index {
            pages[index].index = index
        }
        return pages
    }

    /// 流式分页：逐页产出（首屏只需等待第一页）。
    public func paginateStream(processed: ProcessedContent, chapterIndex: Int) -> AsyncStream<TextPage> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                let pages = self.paginate(processed: processed, chapterIndex: chapterIndex)
                for page in pages {
                    if Task.isCancelled { break }
                    continuation.yield(page)
                    await Task.yield()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 章节偏移 → 页码（用于进度恢复 / 书签跳转）。
    public func pageIndex(forChapterPosition position: Int, in pages: [TextPage]) -> Int {
        guard !pages.isEmpty else { return 0 }
        let pos = max(0, position)
        for page in pages {
            let end = page.chapterPositionEnd
            let start = page.chapterPosition
            if end > start, pos < end { return page.index }
        }
        return pages.last?.index ?? 0
    }

    // MARK: - Helpers

    private func makePage(lines: [TextLine], chapterIndex: Int, title: String, index: Int) -> TextPage {
        var pageText = ""
        var output: [TextLine] = []
        output.reserveCapacity(lines.count)
        for var line in lines {
            if line.isTitle {
                line.pagePosition = 0
            } else if line.isImage {
                line.pagePosition = pageText.utf16.count
            } else {
                if !pageText.isEmpty { pageText += "\n" }
                line.pagePosition = pageText.utf16.count
                pageText += line.text
            }
            output.append(line)
        }
        return TextPage(
            index: index,
            text: pageText,
            title: title,
            chapterIndex: chapterIndex,
            height: output.last?.lineBottom ?? 0,
            leftLineSize: output.count,
            lines: output,
            doublePage: plan.geometry.doublePage,
            isChapterEnd: false
        )
    }

    /// 底部对齐：把最后一页剩余高度按行均分到各行之间。
    static func applyBottomJustify(to page: TextPage, contentHeight: CGFloat) -> TextPage {
        var result = page
        guard result.lines.count >= 2 else { return result }
        let used = result.lines.last?.lineBottom ?? 0
        let leftover = contentHeight - used
        guard leftover > 0.5 else { return result }
        let gapCount = result.lines.count - 1
        let extra = leftover / CGFloat(gapCount)
        for index in result.lines.indices {
            let shift = extra * CGFloat(index)
            result.lines[index].lineTop += shift
            result.lines[index].lineBottom += shift
        }
        return result
    }
}

// MARK: - Fonts

public struct ReaderFontMetrics: Sendable {
    public var ascent: CGFloat
    public var descent: CGFloat
    public var leading: CGFloat
    public var lineHeight: CGFloat { ascent + descent + leading }

    public init(ascent: CGFloat, descent: CGFloat, leading: CGFloat) {
        self.ascent = ascent
        self.descent = descent
        self.leading = leading
    }
}

/// 字体构造：标题/正文渲染与排版共用，保证度量一致。
///
/// 仅使用 `ReaderFontCatalog` 中的系统字体（苹方 / 宋体 / 楷体 / 圆体）；
/// 字体尚未下载或名称未知时回退系统字体（中文由苹方承载），
/// 避免 `CTFontCreateWithName` 对缺失字体回落到 Helvetica 污染排版度量。
public enum ReaderFontFactory {
    public static func font(name: String, size: CGFloat, bold: Bool) -> CTFont {
        let pointSize = max(1, size)
        let uiType: CTFontUIFontType = bold ? .emphasizedSystem : .system
        let fallback = CTFontCreateUIFontForLanguage(uiType, pointSize, "zh-Hans" as CFString)
            ?? CTFontCreateWithName("PingFangSC-Regular" as CFString, pointSize, nil)
        // 空串 = 苹方（系统字体）：保持历史度量与 SF/PingFang 混排效果。
        guard !name.isEmpty else { return fallback }
        if let postScript = ReaderFontCatalog.postScriptName(for: name, bold: bold),
           ReaderFontCatalog.isFontActive(postScript) {
            return CTFontCreateWithName(postScript as CFString, pointSize, nil)
        }
        return fallback
    }

    public static func metrics(of font: CTFont) -> ReaderFontMetrics {
        ReaderFontMetrics(
            ascent: CTFontGetAscent(font),
            descent: CTFontGetDescent(font),
            leading: CTFontGetLeading(font)
        )
    }
}

// MARK: - Line breaker

struct LineDraft: Sendable {
    var text: String
    var width: CGFloat
    var startOffset: Int
    var length: Int
    var isParagraphEnd: Bool
    var kerns: [TextKernAdjustment] = []
}

enum ReaderLineBreaker {
    /// 用 `CTTypesetter` 按宽度断行；返回的行文本已 trim 尾部空白。
    /// - punctuation: 提供时按 `punctuationMode` 挤压标点（段落级 + 行尾），逐字字距写入 `LineDraft.kerns`。
    static func breakLines(
        text: String,
        font: CTFont,
        kern: CGFloat,
        firstWidth: CGFloat,
        nextWidth: CGFloat,
        paragraphOffset: Int,
        punctuation: PunctuationCompressor? = nil,
        punctuationMode: PunctuationCompressMode = .none
    ) -> [LineDraft] {
        let ns = text as NSString
        let total = ns.length
        guard total > 0 else { return [] }
        let kernKey = NSAttributedString.Key(rawValue: kCTKernAttributeName as String)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            kernKey: NSNumber(value: Double(kern))
        ]
        let attributed = NSMutableAttributedString(string: text, attributes: attributes)
        let paragraphAdjustment: PunctuationAdjustment = {
            guard let punctuation, punctuationMode.enabled else { return PunctuationAdjustment() }
            return punctuation.paragraphAdjustment(text: text, mode: punctuationMode)
        }()
        for (location, delta) in paragraphAdjustment.kerns where location >= 0 && location < total {
            attributed.addAttribute(
                kernKey, value: NSNumber(value: Double(kern + delta)),
                range: NSRange(location: location, length: 1)
            )
        }
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)

        var drafts: [LineDraft] = []
        var start = 0
        var guardCount = 0
        while start < total, guardCount < total + 4 {
            guardCount += 1
            let available = max(8, drafts.isEmpty ? firstWidth : nextWidth)
            var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(available))
            if count <= 0 { count = 1 }
            var trimmed = count
            while trimmed > 1 {
                let c = ns.character(at: start + trimmed - 1)
                if c == 10 || c == 13 || c == 9 || c == 32 || c == 0x3000 || c == 0xA0 || c == 0x200B {
                    trimmed -= 1
                } else {
                    break
                }
            }
            if trimmed > 0 {
                let lineText = ns.substring(with: NSRange(location: start, length: trimmed))
                if lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // 纯空白行：直接跳过
                } else {
                    let ctLine = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: trimmed))
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    var leading: CGFloat = 0
                    var width = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
                    let endOfParagraph = start + count >= total
                    var kerns: [TextKernAdjustment] = []
                    for (location, delta) in paragraphAdjustment.kerns
                    where location >= start && location < start + trimmed {
                        kerns.append(TextKernAdjustment(location: location - start, kern: delta))
                    }
                    // 行尾标点挤压：仅非段落末行，避免自然排版右边界无故缩进
                    if let punctuation, punctuationMode.compressLineEnd, !endOfParagraph {
                        let tail = punctuation.lineEndKern(
                            lineText: lineText, paragraphStartOffset: start,
                            alreadyCompressed: paragraphAdjustment.compressed, mode: punctuationMode
                        )
                        if tail.trim > 0 {
                            width -= tail.trim
                            for (location, delta) in tail.kerns where location >= 0 && location < trimmed {
                                if let existing = kerns.firstIndex(where: { $0.location == location }) {
                                    kerns[existing].kern += delta
                                } else {
                                    kerns.append(TextKernAdjustment(location: location, kern: delta))
                                }
                            }
                        }
                    }
                    kerns.sort { $0.location < $1.location }
                    drafts.append(LineDraft(
                        text: lineText,
                        width: width,
                        startOffset: paragraphOffset + start,
                        length: trimmed,
                        isParagraphEnd: endOfParagraph,
                        kerns: kerns
                    ))
                }
            }
            start += count
        }
        if let lastIndex = drafts.indices.last {
            drafts[lastIndex].isParagraphEnd = true
        }
        return drafts
    }
}
