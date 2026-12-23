import UIKit
import CoreText
import LegadoCore
import LegadoReader

/// 渲染一页所需的上下文（章节/进度/页眉页脚模板/时间电量）。
struct ReaderRenderInfo: Sendable {
    var bookName: String
    var chapterTitle: String
    var chapterIndex: Int
    var chapterCount: Int
    var pageIndex: Int
    var totalPages: Int
    var chapterProgress: Double
    var bookProgress: Double
    var timeText: String
    var batteryPercent: Int
    /// 页眉 3 槽位模板（左/中/右，变量见 `ReaderInfoTemplate`）。
    var headerTemplates: [String]
    /// 页脚 3 槽位模板（左/中/右）。
    var footerTemplates: [String]
    var isBlank: Bool
}

extension UIColor {
    convenience init(_ rgba: ReaderRGBA) {
        self.init(red: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
    }
}

/// 图片加载：本地（EPUB 资源/本地文件）同步读 + 内存缓存；网络图异步下载后回调刷新。
@MainActor
final class ReaderImageLoader {
    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: Set<String> = []
    var onImageLoaded: (() -> Void)?

    init() {
        cache.countLimit = 48
    }

    func cachedImage(for src: String) -> UIImage? {
        cache.object(forKey: src as NSString)
    }

    /// 同步返回可用图片；网络图首次返回 nil 并在后台下载。
    func image(for src: String, bookUrl: String) -> UIImage? {
        guard !src.isEmpty else { return nil }
        let key = src as NSString
        if let cached = cache.object(forKey: key) { return cached }
        if src.hasPrefix("epub-resource://") {
            let path = String(src.dropFirst("epub-resource://".count))
            guard let url = LocalBookImporter.resourceURL(bookUrl: bookUrl, resourcePath: path),
                  let image = UIImage(contentsOfFile: url.path) else { return nil }
            cache.setObject(image, forKey: key)
            return image
        }
        if src.hasPrefix("file://") || src.hasPrefix("/") {
            let path = src.hasPrefix("file://") ? (URL(string: src)?.path ?? src) : src
            guard let image = UIImage(contentsOfFile: path) else { return nil }
            cache.setObject(image, forKey: key)
            return image
        }
        if src.hasPrefix("http://") || src.hasPrefix("https://") {
            guard let url = URL(string: src), !inFlight.contains(src) else { return nil }
            inFlight.insert(src)
            Task { [weak self] in
                let data = await Self.fetchImageData(url)
                guard let self else { return }
                self.inFlight.remove(src)
                guard let data, let image = UIImage(data: data) else { return }
                self.cache.setObject(image, forKey: src as NSString)
                self.onImageLoaded?()
            }
        }
        return nil
    }

    private nonisolated static func fetchImageData(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        return data
    }
}

/// 自绘页面：CoreText 逐行绘制（两端对齐/下划线/图片列）+ 页眉页脚 + 电池图标。
/// 纯绘制（只依赖传入的文本/排版快照与已解析图片），可在后台线程执行，不阻塞主线程翻页动画。
enum ReaderPageRenderer {
    /// UIKit 绘图上下文 y 轴向下，CoreText 需翻转字形矩阵才正向显示。
    private static let textMatrix = CGAffineTransform(scaleX: 1, y: -1)

    /// 渲染一个展示单元：单页模式 1 页（column 0）；双页模式 2 页（column 0/1 同幅双栏）。
    /// - Parameters:
    ///   - images: 预先在主线程解析好的图片（key 为图片列 `src`）；缺失时绘制占位块。
    ///   - scale: 位图缩放（调用方在主线程读取屏幕 scale 后传入，后台线程不访问 `UIScreen`）。
    static func render(
        pages: [TextPage],
        infos: [ReaderRenderInfo],
        plan: ReaderLayoutPlan,
        images: [String: UIImage],
        scale: CGFloat,
        overlay: HighlightOverlay = .empty
    ) -> UIImage? {
        let geometry = plan.geometry
        let size = geometry.pageSize
        guard size.width > 1, size.height > 1, !pages.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(3, max(1, scale))
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { rendererContext in
            let cg = rendererContext.cgContext
            UIColor(plan.palette.background).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            let count = min(pages.count, infos.count)
            for index in 0..<count {
                let info = infos[index]
                guard !info.isBlank else { continue }
                let column = geometry.doublePage ? index : 0
                drawHeaderFooter(in: cg, plan: plan, info: info, column: column)
                drawBody(in: cg, page: pages[index], plan: plan, column: column, images: images, overlay: overlay)
            }
        }
    }

    // MARK: - Header / Footer

    private static func drawHeaderFooter(in cg: CGContext, plan: ReaderLayoutPlan, info: ReaderRenderInfo, column: Int) {
        let geometry = plan.geometry
        let palette = plan.palette
        let values = readerInfoValues(info)

        if geometry.headerVisible {
            let rect = geometry.headerRect(column: column)
            let inner = rect.inset(by: UIEdgeInsets(
                top: geometry.headerPaddingTop,
                left: geometry.headerPaddingLeft,
                bottom: geometry.headerPaddingBottom,
                right: geometry.headerPaddingRight
            ))
            drawTips(info.headerTemplates, in: inner, plan: plan, values: values, context: cg)
            if geometry.showHeaderLine {
                cg.setFillColor(UIColor(palette.divider).cgColor)
                cg.fill(CGRect(x: rect.minX, y: rect.maxY - 0.5, width: rect.width, height: 0.5))
            }
        }
        if geometry.footerVisible {
            let rect = geometry.footerRect(column: column)
            if geometry.showFooterLine {
                cg.setFillColor(UIColor(palette.divider).cgColor)
                cg.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 0.5))
            }
            let inner = rect.inset(by: UIEdgeInsets(
                top: geometry.footerPaddingTop,
                left: geometry.footerPaddingLeft,
                bottom: geometry.footerPaddingBottom,
                right: geometry.footerPaddingRight
            ))
            drawTips(info.footerTemplates, in: inner, plan: plan, values: values, context: cg)
        }
    }

    /// 从渲染上下文构造页眉/页脚模板变量值（页码/章节序号从 1 开始，进度为百分比字符串）。
    private static func readerInfoValues(_ info: ReaderRenderInfo) -> ReaderInfoValues {
        let progress = min(1, max(0, info.bookProgress)) * 100
        return ReaderInfoValues(
            bookName: info.bookName,
            chapterTitle: info.chapterTitle,
            time: info.timeText,
            battery: info.batteryPercent,
            page: "\(info.pageIndex + 1)",
            totalPages: "\(max(1, info.totalPages))",
            readProgress: String(format: "%.1f%%", progress),
            chapter: "\(info.chapterIndex + 1)",
            totalChapters: "\(max(1, info.chapterCount))"
        )
    }

    private struct BatteryMetrics {
        let size: CGSize
        let strokeWidth: CGFloat
        let nubWidth: CGFloat
        let nubGap: CGFloat
        let nubHeightRatio: CGFloat
        let showLevel: Bool
    }

    private static func batteryMetrics(tipFont: CGFloat, digitFont: CTFont?, showLevel: Bool) -> BatteryMetrics {
        let gap = max(0.6, tipFont * 0.04)
        if showLevel, let digitFont {
            let height = max(ceil(tipFont * 0.68), ceil(CTFontGetAscent(digitFont) + CTFontGetDescent(digitFont) + 2))
            let stroke = max(1, ceil(tipFont * 0.07))
            let digits = makeLine(text: "100", font: digitFont, color: UIColor.black.cgColor)
            let digitsWidth = CGFloat(CTLineGetTypographicBounds(digits, nil, nil, nil))
            let bodyWidth = max(ceil(tipFont * 1.15), ceil(digitsWidth + stroke * 2 + 2))
            let nubWidth = max(1.5, ceil(height * 0.16))
            return BatteryMetrics(
                size: CGSize(width: bodyWidth + nubWidth + gap, height: height),
                strokeWidth: stroke, nubWidth: nubWidth, nubGap: gap,
                nubHeightRatio: 0.4, showLevel: true
            )
        }
        let height = max(2, ceil(tipFont * 0.62))
        let bodyWidth = ceil(height * 1.68)
        let nubWidth = max(1.2, ceil(height * 0.16))
        return BatteryMetrics(
            size: CGSize(width: bodyWidth + gap + nubWidth, height: height),
            strokeWidth: max(0.8, height * 0.09), nubWidth: nubWidth, nubGap: gap,
            nubHeightRatio: 0.4, showLevel: false
        )
    }

    private enum TipSegment {
        case text(CTLine, CGFloat)
        case battery(BatteryMetrics)
    }

    /// 绘制 3 个槽位（左/中/右对齐）：模板可混排文本与内联电量图标，超宽按槽位宽度截断。
    private static func drawTips(
        _ templates: [String], in inner: CGRect, plan: ReaderLayoutPlan,
        values: ReaderInfoValues, context cg: CGContext
    ) {
        let style = plan.style
        let tipFontSize = plan.geometry.tipFontSize
        let font = ReaderFontFactory.font(name: style.textFont, size: tipFontSize, bold: false)
        let digitFont = ReaderFontFactory.font(name: style.textFont, size: max(7, tipFontSize * 0.56), bold: true)
        let metrics = ReaderFontFactory.metrics(of: font)
        let baselineY = inner.midY - metrics.lineHeight / 2 + metrics.ascent
        let maxWidth = max(20, inner.width / 3 - 8)
        let color = UIColor(plan.palette.tip)
        let cgColor = color.cgColor
        let iconGap = max(1.5, ceil(tipFontSize * 0.12))

        for (index, template) in templates.enumerated() where index < 3 {
            guard !template.isEmpty else { continue }
            let parts = ReaderInfoTemplate.parse(template, values: values)
            guard !parts.isEmpty else { continue }
            var segments: [TipSegment] = []
            var used: CGFloat = 0
            for part in parts {
                switch part {
                case .text(let raw):
                    guard !raw.isEmpty else { continue }
                    let remaining = maxWidth - used
                    guard remaining >= 6 else { continue }
                    let line = makeLine(text: raw, font: font, color: cgColor)
                    let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                    if width <= remaining {
                        segments.append(.text(line, width))
                        used += width
                    } else {
                        let shortened = makeLine(text: truncate(raw, font: font, maxWidth: remaining), font: font, color: cgColor)
                        let w = min(remaining, CGFloat(CTLineGetTypographicBounds(shortened, nil, nil, nil)))
                        segments.append(.text(shortened, w))
                        used += w
                    }
                case .batteryIcon(_, let showLevel):
                    let m = batteryMetrics(tipFont: tipFontSize, digitFont: digitFont, showLevel: showLevel)
                    let segmentWidth = m.size.width + iconGap * 2
                    guard used + segmentWidth <= maxWidth else { continue }
                    segments.append(.battery(m))
                    used += segmentWidth
                }
            }
            guard used > 0 else { continue }
            var cursor: CGFloat
            switch index {
            case 0: cursor = inner.minX
            case 1: cursor = inner.midX - used / 2
            default: cursor = inner.maxX - used
            }
            for segment in segments {
                switch segment {
                case .text(let line, let width):
                    cg.textMatrix = Self.textMatrix
                    cg.textPosition = CGPoint(x: cursor, y: baselineY)
                    CTLineDraw(line, cg)
                    cursor += width
                case .battery(let m):
                    let origin = CGPoint(x: cursor + iconGap, y: inner.midY - m.size.height / 2)
                    drawBattery(in: cg, origin: origin, metrics: m, percent: values.battery, color: color, digitFont: digitFont)
                    cursor += m.size.width + iconGap * 2
                }
            }
        }
    }

    private static func drawBattery(
        in cg: CGContext, origin: CGPoint, metrics: BatteryMetrics,
        percent: Int, color: UIColor, digitFont: CTFont?
    ) {
        let clamped = min(100, max(0, percent))
        let bodyWidth = metrics.size.width - metrics.nubWidth - metrics.nubGap
        let bodyRect = CGRect(origin: origin, size: CGSize(width: bodyWidth, height: metrics.size.height))
        let nubHeight = metrics.size.height * metrics.nubHeightRatio
        let nubRect = CGRect(
            x: bodyRect.maxX + metrics.nubGap, y: bodyRect.midY - nubHeight / 2,
            width: metrics.nubWidth, height: nubHeight
        )
        let lineWidth = metrics.strokeWidth
        cg.saveGState()
        cg.setStrokeColor(color.cgColor)
        cg.setLineWidth(lineWidth)
        let bodyPath = CGPath(
            roundedRect: bodyRect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2),
            cornerWidth: metrics.size.height * 0.18, cornerHeight: metrics.size.height * 0.18, transform: nil
        )
        cg.addPath(bodyPath)
        cg.strokePath()
        cg.setFillColor(color.cgColor)
        let nubPath = CGPath(roundedRect: nubRect, cornerWidth: 0.5, cornerHeight: 0.5, transform: nil)
        cg.addPath(nubPath)
        cg.fillPath()
        if metrics.showLevel, let digitFont {
            let line = makeLine(text: "\(clamped)", font: digitFont, color: color.cgColor)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let ascent = CTFontGetAscent(digitFont)
            let descent = CTFontGetDescent(digitFont)
            cg.textMatrix = Self.textMatrix
            cg.textPosition = CGPoint(x: bodyRect.midX - width / 2, y: bodyRect.midY + (ascent - descent) / 2)
            CTLineDraw(line, cg)
        } else {
            let inset = lineWidth * 1.5
            let innerRect = bodyRect.insetBy(dx: inset, dy: inset)
            let fillWidth = innerRect.width * CGFloat(clamped) / 100
            if fillWidth > 0.5 {
                let fillRect = CGRect(x: innerRect.minX, y: innerRect.minY, width: fillWidth, height: innerRect.height)
                let fillPath = CGPath(
                    roundedRect: fillRect,
                    cornerWidth: min(1, fillRect.height * 0.15), cornerHeight: min(1, fillRect.height * 0.15), transform: nil
                )
                cg.addPath(fillPath)
                cg.fillPath()
            }
        }
        cg.restoreGState()
    }

    // MARK: - Body

    private static func drawBody(
        in cg: CGContext, page: TextPage, plan: ReaderLayoutPlan, column: Int,
        images: [String: UIImage], overlay: HighlightOverlay
    ) {
        let style = plan.style
        let geometry = plan.geometry
        let content = geometry.contentRect(column: column)
        let palette = plan.palette

        let bodyFont = ReaderFontFactory.font(name: style.textFont, size: style.textSize, bold: style.textBold != 0)
        let titleFontName = style.titleFont.isEmpty ? style.textFont : style.titleFont
        let titleFont = ReaderFontFactory.font(name: titleFontName, size: style.titleSize, bold: style.titleBold != 0)
        let numberFont = ReaderFontFactory.font(name: titleFontName, size: max(10, (style.titleSize * 0.8).rounded()), bold: style.titleBold != 0)
        // 标题在章节内只出现在首页，按行累加 UTF-16 偏移即可与规则标题区间对齐。
        var titleOffset = 0

        for line in page.lines {
            if line.isImage {
                drawImageLine(in: cg, line: line, content: content, images: images, palette: palette)
                continue
            }
            let font: CTFont
            let color: ReaderRGBA
            let kern: CGFloat
            switch line.fontRole {
            case .body:
                font = bodyFont
                color = palette.text
                kern = style.letterSpacing * style.textSize
            case .title:
                font = titleFont
                color = palette.title
                kern = style.letterSpacing * style.titleSize
            case .titleNumber:
                font = numberFont
                color = palette.title
                kern = style.letterSpacing * CTFontGetSize(numberFont)
            }
            let runs: [HighlightRuleEngine.HighlightRun]
            if line.isTitle {
                runs = HighlightRuleEngine.runs(
                    inLineLength: line.charLength, baseOffset: titleOffset,
                    ranges: overlay.titleRanges, isTitle: true
                )
                titleOffset += line.charLength
            } else {
                runs = HighlightRuleEngine.runs(
                    inLineLength: line.charLength, baseOffset: line.chapterPosition,
                    ranges: overlay.bodyRanges, isTitle: false
                )
            }
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
                NSAttributedString.Key(rawValue: kCTKernAttributeName as String): NSNumber(value: Double(kern)),
                NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): UIColor(color).cgColor
            ]
            let attributed = NSMutableAttributedString(string: line.text, attributes: attributes)
            let textLength = (line.text as NSString).length
            for run in runs {
                let start = max(0, min(run.start, textLength))
                let end = max(start, min(run.end, textLength))
                guard end > start else { continue }
                let range = NSRange(location: start, length: end - start)
                if let foreground = run.style.textRGBA {
                    attributed.addAttribute(
                        NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String),
                        value: UIColor(foreground).cgColor, range: range
                    )
                }
                if run.style.bold || run.style.italic {
                    let styled = styledFont(base: font, bold: run.style.bold, italic: run.style.italic)
                    attributed.addAttribute(
                        NSAttributedString.Key(rawValue: kCTFontAttributeName as String),
                        value: styled, range: range
                    )
                }
            }
            // 标点挤压：把排版阶段给出的逐字字距增量叠加到基准字距上（与断行测量一致）
            if !line.punctuationKerns.isEmpty {
                let kernKey = NSAttributedString.Key(rawValue: kCTKernAttributeName as String)
                for adjustment in line.punctuationKerns
                where adjustment.location >= 0 && adjustment.location < textLength {
                    attributed.addAttribute(
                        kernKey, value: NSNumber(value: Double(kern + adjustment.kern)),
                        range: NSRange(location: adjustment.location, length: 1)
                    )
                }
            }
            let ctLine = CTLineCreateWithAttributedString(attributed)

            let metrics = ReaderFontFactory.metrics(of: font)
            let lineBox = line.lineBottom - line.lineTop
            let baselineY = content.minY + line.lineTop + (lineBox - (metrics.ascent + metrics.descent)) / 2 + metrics.ascent
            var drawLine: CTLine = ctLine
            let drawX = content.minX + line.startX
            var drawnWidth = line.lineWidth

            let shouldJustify = style.textFullJustify
                && line.fontRole == .body
                && !line.isParagraphEnd
                && line.charLength > 1
                && line.lineWidth < line.indentWidth - 0.5
            if shouldJustify, let justified = CTLineCreateJustifiedLine(ctLine, 1.0, Double(line.indentWidth)) {
                drawLine = justified
                drawnWidth = line.indentWidth
            }

            // 高亮底色（在文字下层绘制，按行内片段分别定位）
            if !runs.isEmpty {
                let top = content.minY + line.lineTop + 1.5
                let bottom = content.minY + line.lineBottom - 1
                for run in runs where run.style.fill != 0 {
                    guard let fill = run.style.fillRGBA else { continue }
                    let x0 = drawX + offset(for: run.start, in: drawLine, length: textLength)
                    let x1 = drawX + offset(for: run.end, in: drawLine, length: textLength)
                    guard x1 > x0, bottom > top else { continue }
                    let rect = CGRect(x: x0, y: top, width: x1 - x0, height: bottom - top)
                    let shape = (run.style.fillShape ?? "rectangle").lowercased()
                    cg.saveGState()
                    cg.setFillColor(UIColor(fill).cgColor)
                    if shape == "rounded" || shape == "pill" || shape == "marker" {
                        let radius = shape == "pill" ? rect.height / 2 : min(4, rect.height / 2)
                        cg.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                        cg.fillPath()
                    } else if shape == "half" {
                        cg.fill(CGRect(x: x0, y: rect.midY, width: rect.width, height: rect.height / 2))
                    } else {
                        cg.fill(rect)
                    }
                    cg.restoreGState()
                }
            }

            cg.saveGState()
            cg.textMatrix = Self.textMatrix
            cg.textPosition = CGPoint(x: drawX, y: baselineY)
            CTLineDraw(drawLine, cg)
            cg.restoreGState()

            // 高亮文字装饰：下划线 / 删除线 / 外框
            if !runs.isEmpty {
                let top = content.minY + line.lineTop
                let bottom = content.minY + line.lineBottom
                for run in runs {
                    let x0 = drawX + offset(for: run.start, in: drawLine, length: textLength)
                    let x1 = drawX + offset(for: run.end, in: drawLine, length: textLength)
                    guard x1 > x0 + 0.5 else { continue }
                    if let underline = run.style.underline, let stroke = run.style.underlineRGBA {
                        let y = baselineY + CGFloat(underline.distance) + 2
                        drawDecorationLine(
                            in: cg, from: CGPoint(x: x0, y: y), to: CGPoint(x: x1, y: y),
                            color: UIColor(stroke), width: max(0.8, CGFloat(underline.width)), kind: underline.kind
                        )
                    }
                    if let strike = run.style.strikeRGBA {
                        let y = baselineY - metrics.ascent * 0.35
                        cg.saveGState()
                        cg.setStrokeColor(UIColor(strike).cgColor)
                        cg.setLineWidth(1)
                        cg.move(to: CGPoint(x: x0, y: y))
                        cg.addLine(to: CGPoint(x: x1, y: y))
                        cg.strokePath()
                        cg.restoreGState()
                    }
                    if let box = run.style.boxRGBA {
                        let rect = CGRect(x: x0, y: top + 1, width: x1 - x0, height: max(2, bottom - top - 2))
                        cg.saveGState()
                        cg.setStrokeColor(UIColor(box).cgColor)
                        cg.setLineWidth(1)
                        cg.addPath(CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil))
                        cg.strokePath()
                        cg.restoreGState()
                    }
                }
            }

            // 下划线（对齐 Android underlineMode：0 无 / 1 实线）
            if style.underlineMode != 0, line.fontRole == .body, drawnWidth > 1 {
                let y = baselineY + style.underlineDistance
                cg.saveGState()
                cg.setStrokeColor(UIColor(palette.text).cgColor)
                cg.setLineWidth(max(0.6, style.underlineWidth * 0.6))
                cg.move(to: CGPoint(x: drawX, y: y))
                cg.addLine(to: CGPoint(x: drawX + drawnWidth, y: y))
                cg.strokePath()
                cg.restoreGState()
            }
        }
    }

    /// 字符串下标（UTF-16）在已绘制行中的 x 偏移；行尾返回整行宽度。
    private static func offset(for index: Int, in line: CTLine, length: Int) -> CGFloat {
        if index <= 0 { return 0 }
        if index >= length { return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }
        return CGFloat(CTLineGetOffsetForStringIndex(line, index, nil))
    }

    private static func styledFont(base: CTFont, bold: Bool, italic: Bool) -> CTFont {
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.boldTrait) }
        if italic { traits.insert(.italicTrait) }
        guard !traits.isEmpty else { return base }
        return CTFontCreateCopyWithSymbolicTraits(base, CTFontGetSize(base), nil, traits, traits) ?? base
    }

    private static func drawDecorationLine(
        in cg: CGContext, from: CGPoint, to: CGPoint, color: UIColor, width: CGFloat, kind: HighlightStyle.Underline.Kind
    ) {
        cg.saveGState()
        cg.setStrokeColor(color.cgColor)
        cg.setLineWidth(width)
        switch kind {
        case .solid:
            break
        case .dashed:
            cg.setLineDash(phase: 0, lengths: [4, 2])
        case .dotted:
            cg.setLineDash(phase: 0, lengths: [1, 2])
        case .wavy:
            cg.setLineDash(phase: 0, lengths: [3, 1.5])
        case .double:
            // 双线：在原线下方再画一条偏移线
            cg.move(to: from)
            cg.addLine(to: to)
            cg.move(to: CGPoint(x: from.x, y: from.y + 2))
            cg.addLine(to: CGPoint(x: to.x, y: to.y + 2))
            cg.strokePath()
            cg.restoreGState()
            return
        }
        cg.move(to: from)
        cg.addLine(to: to)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func drawImageLine(
        in cg: CGContext, line: TextLine, content: CGRect,
        images: [String: UIImage], palette: ReaderPalette
    ) {
        guard case .image(let column)? = line.columns.first else { return }
        let target = CGRect(
            x: content.minX + line.startX,
            y: content.minY + line.lineTop,
            width: min(column.width, content.width),
            height: line.lineBottom - line.lineTop
        )
        if let image = images[column.src] {
            let size = image.size
            guard size.width > 0, size.height > 0 else { return }
            let scale = min(target.width / size.width, target.height / size.height)
            let drawSize = CGSize(width: size.width * scale, height: size.height * scale)
            let rect = CGRect(
                x: target.midX - drawSize.width / 2,
                y: target.midY - drawSize.height / 2,
                width: drawSize.width, height: drawSize.height
            )
            image.draw(in: rect)
        } else {
            // 占位（网络图加载中/失败或资源缺失）：不依赖 SF Symbol，便于后台线程绘制。
            cg.saveGState()
            let path = CGPath(roundedRect: target, cornerWidth: 6, cornerHeight: 6, transform: nil)
            cg.setFillColor(UIColor(palette.text).withAlphaComponent(0.06).cgColor)
            cg.addPath(path)
            cg.fillPath()
            cg.setStrokeColor(UIColor(palette.tip).withAlphaComponent(0.35).cgColor)
            cg.setLineWidth(1)
            cg.addPath(path)
            cg.strokePath()
            cg.restoreGState()
        }
    }

    // MARK: - Text helpers

    private static func makeLine(text: String, font: CTFont, color: CGColor) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): color
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func truncate(_ text: String, font: CTFont, maxWidth: CGFloat) -> String {
        guard maxWidth > 8 else { return "" }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font
        ]
        func width(_ string: String) -> CGFloat {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
            return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
        if width(text) <= maxWidth { return text }
        var chars = Array(text)
        while chars.count > 1 {
            chars.removeLast()
            let candidate = String(chars) + "…"
            if width(candidate) <= maxWidth { return candidate }
        }
        return "…"
    }
}
