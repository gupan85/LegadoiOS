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
    /// 当前网络类型（页眉 `{网络图标}` 使用）。
    var networkKind: ReaderNetworkKind = .none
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

/// 页面底图绘制：只画背景、页眉页脚与电池图标；正文由原生 TextKit 页面视图绘制。
enum ReaderPageRenderer {
    /// UIKit 绘图上下文 y 轴向下，CoreText 需翻转字形矩阵才正向显示。
    private static let textMatrix = CGAffineTransform(scaleX: 1, y: -1)

    /// 渲染一个展示单元：单页模式 1 页（column 0）；双页模式 2 页（column 0/1 同幅双栏）。
    /// - Parameters:
    ///   - images: 预先在主线程解析好的图片（key 为图片列 `src`）；缺失时绘制占位块。
    ///   - scale: 位图缩放（调用方在主线程读取屏幕 scale 后传入，后台线程不访问 `UIScreen`）。
    static func renderChrome(
        pages: [TextPage],
        infos: [ReaderRenderInfo],
        plan: ReaderLayoutPlan,
        scale: CGFloat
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
            if let info = spreadChromeInfo(infos: Array(infos.prefix(pages.count)), doublePage: geometry.doublePage) {
                drawHeaderFooter(in: cg, plan: plan, info: info)
            }
        }
    }

    /// 选择本展示单元绘制页眉/页脚所用的信息：
    /// - 双页跨页只画一份页眉页脚；左右任一页为空（如末页补白）时仍取另一页信息照常绘制，两页皆空才回退首页信息。
    /// - 单页模式保持原行为：空白页不绘制页眉页脚。
    static func spreadChromeInfo(infos: [ReaderRenderInfo], doublePage: Bool) -> ReaderRenderInfo? {
        if doublePage {
            return infos.prefix(2).first(where: { !$0.isBlank }) ?? infos.first
        }
        return infos.first.flatMap { $0.isBlank ? nil : $0 }
    }

    // MARK: - Header / Footer

    private static func drawHeaderFooter(in cg: CGContext, plan: ReaderLayoutPlan, info: ReaderRenderInfo) {
        let geometry = plan.geometry
        let palette = plan.palette
        let values = readerInfoValues(info)

        if geometry.headerVisible {
            let rect = geometry.headerRect()
            drawTips(info.headerTemplates, in: geometry.headerTextRect(), plan: plan, values: values, context: cg)
            if geometry.showHeaderLine {
                cg.setFillColor(UIColor(palette.divider).cgColor)
                cg.fill(CGRect(x: rect.minX, y: rect.maxY - 0.5, width: rect.width, height: 0.5))
            }
        }
        if geometry.footerVisible {
            let rect = geometry.footerRect()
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
            totalChapters: "\(max(1, info.chapterCount))",
            network: info.networkKind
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

    private struct NetworkMetrics {
        let kind: ReaderNetworkKind
        let size: CGSize
        /// 蜂窝网络「5G」文字行；Wi-Fi 为 nil。
        let line: CTLine?
        /// 文字基线相对图标顶部偏移（Wi-Fi 为 0）。
        let baselineOffset: CGFloat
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
        case network(NetworkMetrics)
    }

    private static func networkMetrics(
        kind: ReaderNetworkKind, tipFont: CGFloat, font: CTFont, color: CGColor
    ) -> NetworkMetrics {
        switch kind {
        case .wifi:
            let height = ceil(tipFont * 0.82)
            let width = ceil(height * 1.22)
            return NetworkMetrics(
                kind: .wifi, size: CGSize(width: width, height: height), line: nil, baselineOffset: 0
            )
        case .cellular:
            let line = makeLine(text: "5G", font: font, color: color)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let ascent = CTFontGetAscent(font)
            let descent = CTFontGetDescent(font)
            let height = ceil(ascent + descent)
            return NetworkMetrics(
                kind: .cellular,
                size: CGSize(width: ceil(width), height: height),
                line: line,
                baselineOffset: height / 2 + (ascent - descent) / 2
            )
        case .none:
            return NetworkMetrics(kind: .none, size: .zero, line: nil, baselineOffset: 0)
        }
    }

    /// 绘制页眉网络图标：Wi-Fi 为三段圆弧 + 圆点，移动数据统一显示加粗「5G」。
    private static func drawNetwork(
        in cg: CGContext, origin: CGPoint, metrics: NetworkMetrics, color: UIColor
    ) {
        switch metrics.kind {
        case .wifi:
            let lineWidth = max(1, metrics.size.height * 0.13)
            let center = CGPoint(
                x: origin.x + metrics.size.width / 2,
                y: origin.y + metrics.size.height - lineWidth / 2
            )
            let maxRadius = metrics.size.height - lineWidth
            cg.saveGState()
            cg.setStrokeColor(color.cgColor)
            cg.setFillColor(color.cgColor)
            cg.setLineWidth(lineWidth)
            cg.setLineCap(.round)
            for factor in [0.34, 0.62, 0.92] as [CGFloat] {
                cg.addArc(
                    center: center, radius: maxRadius * factor,
                    startAngle: -.pi * 0.75, endAngle: -.pi * 0.25, clockwise: false
                )
                cg.strokePath()
            }
            let dotRadius = lineWidth * 0.62
            cg.fillEllipse(in: CGRect(
                x: center.x - dotRadius, y: center.y - dotRadius,
                width: dotRadius * 2, height: dotRadius * 2
            ))
            cg.restoreGState()
        case .cellular:
            guard let line = metrics.line else { return }
            cg.saveGState()
            cg.textMatrix = Self.textMatrix
            cg.textPosition = CGPoint(x: origin.x, y: origin.y + metrics.baselineOffset)
            CTLineDraw(line, cg)
            cg.restoreGState()
        case .none:
            break
        }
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
        let networkFont = ReaderFontFactory.font(name: style.textFont, size: max(7, tipFontSize * 0.68), bold: true)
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
            // `{网络图标}` 在无网络时不占宽度；同时吞掉紧随其后的分隔空白，避免留下成对多余空格。
            var trimLeadingSeparator = false
            for part in parts {
                switch part {
                case .text(let raw):
                    let text = trimLeadingSeparator
                        ? String(raw.drop(while: { $0 == " " || $0 == "\t" }))
                        : raw
                    trimLeadingSeparator = false
                    guard !text.isEmpty else { continue }
                    let remaining = maxWidth - used
                    guard remaining >= 6 else { continue }
                    let line = makeLine(text: text, font: font, color: cgColor)
                    let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                    if width <= remaining {
                        segments.append(.text(line, width))
                        used += width
                    } else {
                        let shortened = makeLine(text: truncate(text, font: font, maxWidth: remaining), font: font, color: cgColor)
                        let w = min(remaining, CGFloat(CTLineGetTypographicBounds(shortened, nil, nil, nil)))
                        segments.append(.text(shortened, w))
                        used += w
                    }
                case .batteryIcon(_, let showLevel):
                    trimLeadingSeparator = false
                    let m = batteryMetrics(tipFont: tipFontSize, digitFont: digitFont, showLevel: showLevel)
                    let segmentWidth = m.size.width + iconGap * 2
                    guard used + segmentWidth <= maxWidth else { continue }
                    segments.append(.battery(m))
                    used += segmentWidth
                case .networkIcon(let kind):
                    guard kind != .none else {
                        trimLeadingSeparator = true
                        continue
                    }
                    trimLeadingSeparator = false
                    let m = networkMetrics(kind: kind, tipFont: tipFontSize, font: networkFont, color: cgColor)
                    let segmentWidth = m.size.width + iconGap * 2
                    guard used + segmentWidth <= maxWidth else { continue }
                    segments.append(.network(m))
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
                case .network(let m):
                    let origin = CGPoint(x: cursor + iconGap, y: inner.midY - m.size.height / 2)
                    drawNetwork(in: cg, origin: origin, metrics: m, color: color)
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
