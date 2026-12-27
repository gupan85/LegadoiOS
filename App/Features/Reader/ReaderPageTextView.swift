import UIKit
import LegadoCore
import LegadoReader

// MARK: - Display content

struct ReaderPageManualHighlight: Equatable {
    let highlight: BookHighlight
    let range: NSRange
    let style: HighlightStyle
}

/// 传给原生页面文本视图的一页可显示内容与选区映射。
struct ReaderPageDisplayContent {
    let chapterIndex: Int
    let pageIndex: Int
    let column: Int
    let scheme: ReaderColorScheme
    let titleAttributed: NSAttributedString?
    let titleHeight: CGFloat
    let bodyAttributed: NSAttributedString
    /// `bodyAttributed` 中属于本页、可被选中的 UTF-16 长度（其余为保持对齐的 lookahead）。
    let visibleLength: Int
    /// 每个可选中字符对应的章节 plainText UTF-16 偏移；合成字符为 nil。
    let chapterOffsets: [Int?]
    let manualHighlights: [ReaderPageManualHighlight]
    let contentRect: CGRect
    let bodyAvailableHeight: CGFloat

    func clampedSelection(_ range: NSRange) -> NSRange {
        let loc = max(0, min(range.location, visibleLength))
        let end = max(loc, min(range.location + range.length, visibleLength))
        return NSRange(location: loc, length: end - loc)
    }

    func chapterOffset(atLocal index: Int) -> Int? {
        guard index >= 0, index < chapterOffsets.count else { return nil }
        return chapterOffsets[index]
    }

    func chapterRange(forLocal range: NSRange) -> NSRange? {
        let r = clampedSelection(range)
        guard r.length > 0 else { return nil }
        var first: Int?
        var lastOffset = 0
        var hasLast = false
        for i in r.location..<(r.location + r.length) {
            guard let off = chapterOffset(atLocal: i) else { continue }
            if first == nil { first = off }
            lastOffset = off
            hasLast = true
        }
        guard let start = first, hasLast, lastOffset >= start else { return nil }
        return NSRange(location: start, length: lastOffset + 1 - start)
    }

    func localRange(forChapterRange range: NSRange) -> NSRange? {
        guard range.length > 0 else { return nil }
        var first: Int?
        var last = 0
        let count = min(visibleLength, chapterOffsets.count)
        for i in 0..<count {
            guard let off = chapterOffsets[i] else { continue }
            if off >= range.location && off < range.location + range.length {
                if first == nil { first = i }
                last = i
            }
        }
        guard let start = first else { return nil }
        return NSRange(location: start, length: last - start + 1)
    }

    func localSelectionText(_ range: NSRange) -> String {
        let r = clampedSelection(range)
        guard r.length > 0 else { return "" }
        return (bodyAttributed.string as NSString).substring(with: r)
    }
}

// MARK: - Native selectable page text view

/// 单栏正文原生文本视图：TextKit 渲染 + 原生长按选字/手柄/编辑菜单，替换净化/高亮/复制动作。
final class ReaderPageTextView: UITextView, UITextViewDelegate {
    private(set) var content: ReaderPageDisplayContent

    var onHighlightSelection: ((NSRange, HighlightStyle, String) -> Void)?
    var onDeleteSelectionHighlights: ((NSRange) -> Void)?
    var onRecolorHighlight: ((BookHighlight, HighlightStyle) -> Void)?
    var onReplaceSelection: ((String) -> Void)?
    var onCopySelection: ((String) -> Void)?
    var onSelectionStateChanged: ((Bool) -> Void)?
    /// 点击未命中高亮且无选区：把视图坐标回调给翻页/菜单逻辑。
    var onTap: ((CGPoint) -> Void)?

    private var palette: ReaderHighlightPaletteView?
    private enum PaletteTarget {
        case selection(NSRange)
        case existing(ReaderPageManualHighlight)
    }
    private var paletteTarget: PaletteTarget?
    private var isAdjustingSelection = false
    private var tapRecognizer: UITapGestureRecognizer?
    /// 延迟执行的单击动作：给原生双击选词留出识别窗口，选中后取消。
    private var pendingTap: DispatchWorkItem?

    init(content: ReaderPageDisplayContent) {
        self.content = content
        super.init(frame: content.contentRect, textContainer: nil)
        commonInit()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func commonInit() {
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = .byWordWrapping
        textDragInteraction?.isEnabled = false
        dataDetectorTypes = []
        clipsToBounds = false
        delegate = self
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        adjustsFontForContentSizeCategory = false
        attributedText = content.bodyAttributed
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
        tapRecognizer = tap
    }

    func update(content: ReaderPageDisplayContent) {
        guard content.pageIndex != self.content.pageIndex || content.column != self.content.column || content.scheme != self.content.scheme
                || content.bodyAttributed != self.content.bodyAttributed else { return }
        self.content = content
        hidePalette()
        isAdjustingSelection = true
        selectedRange = NSRange(location: 0, length: 0)
        isAdjustingSelection = false
        attributedText = content.bodyAttributed
        frame = content.contentRect
    }

    /// 阅读器锁定时禁止进入选字（翻页/重排中）。
    var allowsSelection: Bool = true {
        didSet {
            guard allowsSelection != oldValue else { return }
            if !allowsSelection {
                hidePalette()
                if selectedRange.length > 0 { clearSelection() }
                isSelectable = false
            } else {
                isSelectable = true
            }
        }
    }

    func clearSelection() {
        pendingTap?.cancel()
        pendingTap = nil
        hidePalette()
        isAdjustingSelection = true
        if selectedRange.length > 0 { selectedRange = NSRange(location: 0, length: 0) }
        isAdjustingSelection = false
        onSelectionStateChanged?(false)
    }

    // MARK: UITextViewDelegate

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !isAdjustingSelection else { return }
        let clamped = content.clampedSelection(selectedRange)
        if clamped != selectedRange {
            isAdjustingSelection = true
            selectedRange = clamped
            isAdjustingSelection = false
        }
        if clamped.length > 0 {
            pendingTap?.cancel()
            pendingTap = nil
            onSelectionStateChanged?(true)
        } else {
            hidePalette()
            onSelectionStateChanged?(false)
        }
    }

    func textView(
        _ textView: UITextView,
        editMenuForTextInRanges ranges: [NSValue],
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        let local = content.clampedSelection(selectedRange)
        guard local.length > 0, let chapterRange = content.chapterRange(forLocal: local) else { return nil }
        let hasHighlight = content.manualHighlights.contains { NSIntersectionRange($0.range, chapterRange).length > 0 }

        let highlightAction = UIAction(title: "高亮标记", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.presentPaletteForSelection()
        }
        let replaceAction = UIAction(title: "替换净化", image: UIImage(systemName: "wand.and.stars")) { [weak self] _ in
            self?.performReplace()
        }
        let copyAction = UIAction(title: "复制", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            self?.performCopy()
        }
        var children: [UIMenuElement] = [highlightAction, replaceAction, copyAction]
        if hasHighlight {
            let delete = UIAction(title: "删除标记", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.performDelete(localRange: local)
            }
            children.append(UIMenu(title: "", options: .displayInline, children: [delete]))
        }
        return UIMenu(title: "", children: children)
    }

    // MARK: Actions

    private func performReplace() {
        let local = content.clampedSelection(selectedRange)
        let text = content.localSelectionText(local).trimmingCharacters(in: .whitespacesAndNewlines)
        clearSelection()
        guard !text.isEmpty else { return }
        onReplaceSelection?(text)
    }

    private func performCopy() {
        let local = content.clampedSelection(selectedRange)
        let text = content.localSelectionText(local).trimmingCharacters(in: .whitespacesAndNewlines)
        clearSelection()
        guard !text.isEmpty else { return }
        onCopySelection?(text)
    }

    private func performDelete(localRange: NSRange) {
        guard let chapterRange = content.chapterRange(forLocal: localRange) else { return }
        clearSelection()
        onDeleteSelectionHighlights?(chapterRange)
    }

    private func applyStyle(_ style: HighlightStyle) {
        guard let target = paletteTarget else { return }
        paletteTarget = nil
        switch target {
        case .selection(let local):
            guard let chapterRange = content.chapterRange(forLocal: local) else { hidePalette(); return }
            let text = content.localSelectionText(local).trimmingCharacters(in: .whitespacesAndNewlines)
            hidePalette()
            clearSelection()
            onHighlightSelection?(chapterRange, style, text)
        case .existing(let item):
            hidePalette()
            clearSelection()
            onRecolorHighlight?(item.highlight, style)
        }
    }

    // MARK: Palette

    private func presentPaletteForSelection() {
        let local = content.clampedSelection(selectedRange)
        guard local.length > 0 else { return }
        paletteTarget = .selection(local)
        showPalette(anchor: rectForLocalRange(local))
    }

    private func presentPalette(for highlight: ReaderPageManualHighlight) {
        paletteTarget = .existing(highlight)
        let rect = content.localRange(forChapterRange: highlight.range).map(rectForLocalRange) ?? .zero
        showPalette(anchor: rect)
    }

    private func showPalette(anchor: CGRect) {
        hidePalette(keepTarget: true)
        let view = ReaderHighlightPaletteView { [weak self] style in
            self?.applyStyle(style)
        }
        addSubview(view)
        palette = view
        layoutIfNeeded()
        let size = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let width = max(size.width, 190)
        let height = max(size.height, 46)
        let midX = anchor.isNull ? bounds.midX : anchor.midX
        let x = max(4, min(midX - width / 2, max(4, bounds.width - width - 4)))
        var y = anchor.isNull ? 8 : anchor.minY - height - 8
        if y < -16 { y = anchor.maxY + 8 }
        view.frame = CGRect(x: x, y: y, width: width, height: height)
    }

    private func hidePalette(keepTarget: Bool = false) {
        palette?.removeFromSuperview()
        palette = nil
        if !keepTarget { paletteTarget = nil }
    }

    private func rectForLocalRange(_ local: NSRange) -> CGRect {
        guard let start = position(from: beginningOfDocument, offset: local.location),
              let end = position(from: beginningOfDocument, offset: local.location + local.length),
              let textRange = textRange(from: start, to: end) else { return .zero }
        let rects = selectionRects(for: textRange).map(\.rect).filter { !$0.isNull && $0.width > 0 }
        guard var union = rects.first else { return .zero }
        for rect in rects.dropFirst() { union = union.union(rect) }
        return union
    }

    private func manualHighlight(at point: CGPoint) -> ReaderPageManualHighlight? {
        guard let position = closestPosition(to: point) else { return nil }
        let offset = self.offset(from: beginningOfDocument, to: position)
        guard let chapterOffset = content.chapterOffset(atLocal: offset) else { return nil }
        return content.manualHighlights.first { chapterOffset >= $0.range.location && chapterOffset < $0.range.location + $0.range.length }
    }

    // MARK: Tap handling

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let point = recognizer.location(in: self)
        if let palette, palette.frame.contains(point) {
            // 点在调色条上：交给按钮处理，不能先清掉选区/收起调色条。
            return
        }
        if palette != nil {
            clearSelection()
            return
        }
        if selectedRange.length > 0 {
            clearSelection()
            return
        }
        if let hit = manualHighlight(at: point) {
            presentPalette(for: hit)
            return
        }
        pendingTap?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingTap = nil
            guard self.selectedRange.length == 0, self.palette == nil else { return }
            self.onTap?(point)
        }
        pendingTap = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

}

// MARK: - Highlight color palette

/// 5 个高亮颜色小圆的横向胶囊条（高亮标记/点击已有高亮时显示）。
final class ReaderHighlightPaletteView: UIView {
    var onPick: ((HighlightStyle) -> Void)?

    init(onPick: @escaping (HighlightStyle) -> Void) {
        self.onPick = onPick
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        accessibilityIdentifier = "reader.highlight.palette"
        layer.cornerRadius = 23
        layer.cornerCurve = .continuous
        layer.masksToBounds = false
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        blur.layer.cornerRadius = 23
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)
        NSLayoutConstraint.activate([
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -10),
        ])
        for (index, preset) in HighlightStyle.manualPresets.enumerated() {
            let button = UIButton(type: .custom)
            button.tag = index
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 28),
                button.heightAnchor.constraint(equalToConstant: 28),
            ])
            let color = UIColor(preset.style.fillRGBA ?? ReaderRGBA(r: 1, g: 0.9, b: 0.4))
            let image = Self.circleImage(color: color, diameter: 26)
            button.setImage(image, for: .normal)
            button.accessibilityLabel = "高亮\(preset.name)"
            button.accessibilityIdentifier = "reader.highlight.color.\(index)"
            button.addTarget(self, action: #selector(didTapColor(_:)), for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
    }

    @objc private func didTapColor(_ sender: UIButton) {
        guard HighlightStyle.manualPresets.indices.contains(sender.tag) else { return }
        onPick?(HighlightStyle.manualPresets[sender.tag].style)
    }

    private static func circleImage(color: UIColor, diameter: CGFloat) -> UIImage {
        let size = CGSize(width: diameter + 2, height: diameter + 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let rect = CGRect(x: 1, y: 1, width: diameter, height: diameter)
            ctx.cgContext.setFillColor(color.cgColor)
            ctx.cgContext.fillEllipse(in: rect)
            ctx.cgContext.setStrokeColor(UIColor.label.withAlphaComponent(0.25).cgColor)
            ctx.cgContext.setLineWidth(1)
            ctx.cgContext.strokeEllipse(in: rect)
        }
    }
}
