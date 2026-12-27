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
    var onEditHighlightNote: ((BookHighlight) -> Void)?
    var onDeleteHighlight: ((BookHighlight) -> Void)?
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
    private var doubleTapRecognizer: UITapGestureRecognizer?
    private var longPressRecognizer: UILongPressGestureRecognizer?
    private var menuInteraction: UIEditMenuInteraction?
    /// 延迟执行的单击动作：给双击识别留出窗口，选中后取消。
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
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        // 单击等双击失败后再触发，避免双击第一下弹出调色条/翻页、第二下又清掉选区。
        tap.require(toFail: doubleTap)
        addGestureRecognizer(tap)
        addGestureRecognizer(doubleTap)
        tapRecognizer = tap
        doubleTapRecognizer = doubleTap
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        addGestureRecognizer(longPress)
        longPressRecognizer = longPress
        let menuInteraction = UIEditMenuInteraction(delegate: self)
        addInteraction(menuInteraction)
        self.menuInteraction = menuInteraction
        suppressSystemDoubleTap()
    }

    /// 接管原生双击：原生在 TextKit 2 下用 `closestPosition`（插入点边界）配合正向亲和扩展选区，
    /// 点在字右半会选中后一个字。禁用系统双击 tap 手势，保留长按选词与手柄。
    private func suppressSystemDoubleTap() {
        for recognizer in gestureRecognizers ?? [] {
            guard recognizer !== tapRecognizer, recognizer !== doubleTapRecognizer,
                  let tap = recognizer as? UITapGestureRecognizer, tap.numberOfTapsRequired == 2 else { continue }
            tap.isEnabled = false
        }
    }

    func update(content: ReaderPageDisplayContent) {
        guard content.pageIndex != self.content.pageIndex || content.column != self.content.column || content.scheme != self.content.scheme
                || content.bodyAttributed != self.content.bodyAttributed else { return }
        self.content = content
        hidePalette()
        menuInteraction?.dismissMenu()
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
                suppressSystemDoubleTap()
            }
        }
    }

    func clearSelection() {
        pendingTap?.cancel()
        pendingTap = nil
        hidePalette()
        menuInteraction?.dismissMenu()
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
        selectionMenu()
    }

    private func selectionMenu() -> UIMenu? {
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
        // 等编辑菜单本次动作与退场先结束，再由 SwiftUI 推面板，避免 UIKit 菜单退场与 sheet 转场互相等待。
        DispatchQueue.main.async { [weak self] in
            self?.onReplaceSelection?(text)
        }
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

    private func editPaletteNote() {
        guard case .existing(let item) = paletteTarget else { return }
        paletteTarget = nil
        hidePalette()
        clearSelection()
        onEditHighlightNote?(item.highlight)
    }

    private func deletePaletteHighlight() {
        guard case .existing(let item) = paletteTarget else { return }
        paletteTarget = nil
        hidePalette()
        clearSelection()
        onDeleteHighlight?(item.highlight)
    }

    private func showPalette(anchor: CGRect) {
        menuInteraction?.dismissMenu()
        hidePalette(keepTarget: true)
        let isExisting: Bool
        if case .existing = paletteTarget { isExisting = true } else { isExisting = false }
        let view = ReaderHighlightPaletteView(
            onPick: { [weak self] style in self?.applyStyle(style) },
            onEditNote: isExisting ? { [weak self] in self?.editPaletteNote() } : nil,
            onDelete: isExisting ? { [weak self] in self?.deletePaletteHighlight() } : nil
        )
        addSubview(view)
        palette = view
        layoutIfNeeded()
        let size = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let width = min(size.width, bounds.width - 8)
        let height = size.height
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

    /// 命中 point 所在字符的本地 UTF-16 下标。
    /// `closestPosition(to:)` 返回的是插入点边界（左半为 i、右半为 i+1，翻转点约在字宽中点），
    /// 不能直接当下标用；这里结合候选字矩形 `firstRect` 与行盒 Y 判定真正包含该点的字。
    func localCharacterIndex(at point: CGPoint) -> Int? {
        let limit = content.visibleLength
        guard limit > 0, let pos = closestPosition(to: point) else { return nil }
        let boundary = offset(from: beginningOfDocument, to: pos)
        let candidates = Array(Set([boundary - 1, boundary]).filter { $0 >= 0 && $0 < limit }).sorted()
        var rects: [(index: Int, rect: CGRect)] = []
        for idx in candidates {
            guard let s = position(from: beginningOfDocument, offset: idx),
                  let e = position(from: s, offset: 1),
                  let range = textRange(from: s, to: e) else { continue }
            let rect = firstRect(for: range)
            if !rect.isNull, rect.width > 0 { rects.append((idx, rect)) }
        }
        guard !rects.isEmpty else { return nil }
        let sameLine = rects.filter { point.y >= $0.rect.minY - 4 && point.y <= $0.rect.maxY + 4 }
        let pool = sameLine.isEmpty ? rects : sameLine
        if let hit = pool.first(where: { point.x >= $0.rect.minX && point.x <= $0.rect.maxX }) {
            return hit.index
        }
        func xDistance(_ rect: CGRect) -> CGFloat {
            if point.x < rect.minX { return rect.minX - point.x }
            if point.x > rect.maxX { return point.x - rect.maxX }
            return 0
        }
        return pool.min { xDistance($0.rect) < xDistance($1.rect) }?.index
    }

    private func manualHighlight(at point: CGPoint) -> ReaderPageManualHighlight? {
        guard let local = localCharacterIndex(at: point),
              let chapterOffset = content.chapterOffset(atLocal: local) else { return nil }
        return content.manualHighlights.first { chapterOffset >= $0.range.location && chapterOffset < $0.range.location + $0.range.length }
    }

    /// 以命中字符自身为锚做系统分词取词区间。
    /// 锚点是字符左边界，而边界归属取决于方向：必须向右，词首字才会归入自身所在的词；
    /// 向左会把词首字判给上一个词（实测「薄」→「的」、「还」→「薄雾」、「青」→ nil）。
    func localWordRange(atLocal local: Int) -> NSRange? {
        guard local >= 0, local < content.visibleLength else { return nil }
        var raw = NSRange(location: local, length: 1)
        if let start = position(from: beginningOfDocument, offset: local),
           let word = tokenizer.rangeEnclosingPosition(start, with: .word, inDirection: .layout(.right)) {
            let s = offset(from: beginningOfDocument, to: word.start)
            let e = offset(from: beginningOfDocument, to: word.end)
            if e > s { raw = NSRange(location: s, length: e - s) }
        }
        let clamped = content.clampedSelection(raw)
        return clamped.length > 0 ? clamped : nil
    }

    // MARK: Tap handling

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, allowsSelection else { return }
        pendingTap?.cancel()
        pendingTap = nil
        hidePalette()
        menuInteraction?.dismissMenu()
        let point = recognizer.location(in: self)
        guard let local = localCharacterIndex(at: point),
              let range = localWordRange(atLocal: local) else {
            clearSelection()
            return
        }
        // 与双击同源：系统长按也从插入点边界切词导致点右半漏选本字，故同样接管起点选词。
        if !isFirstResponder { _ = becomeFirstResponder() }
        selectedRange = range
        menuInteraction?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, allowsSelection else { return }
        pendingTap?.cancel()
        pendingTap = nil
        hidePalette()
        let point = recognizer.location(in: self)
        guard let local = localCharacterIndex(at: point) else {
            clearSelection()
            return
        }
        // 非编辑态 UITextView 需先成为 first responder 才会绘制选区；系统菜单绑定原生手势，故用自有 interaction 弹出。
        if !isFirstResponder { _ = becomeFirstResponder() }
        selectedRange = NSRange(location: local, length: 1)
        menuInteraction?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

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

// MARK: - Gesture coordination & edit menu

extension ReaderPageTextView: @MainActor UIGestureRecognizerDelegate {
    /// 让系统长按（loupe 手势）等自有长按失败后再识别：自有长按一旦识别成功，系统长按即失败退出，
    /// 避免系统从错误插入点边界再次改写选区；不直接禁用任何系统手势对象。
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === longPressRecognizer
            && otherGestureRecognizer !== longPressRecognizer
            && otherGestureRecognizer is UILongPressGestureRecognizer
    }
}

extension ReaderPageTextView: @MainActor UIEditMenuInteractionDelegate {
    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        selectionMenu()
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        targetRectFor configuration: UIEditMenuConfiguration
    ) -> CGRect {
        guard let start = position(from: beginningOfDocument, offset: selectedRange.location),
              let end = position(from: start, offset: selectedRange.length),
              let range = textRange(from: start, to: end) else { return .null }
        var union = CGRect.null
        for rect in selectionRects(for: range).map(\.rect) where !rect.isNull && rect.height > 0 {
            union = union.isNull ? rect : union.union(rect)
        }
        return union
    }
}

/// 高亮调色条：小色圆横向胶囊；已有标注时附带笔记与删除按钮（onEditNote/onDelete 非空即显示）。
final class ReaderHighlightPaletteView: UIView {
    var onPick: ((HighlightStyle) -> Void)?
    var onEditNote: (() -> Void)?
    var onDelete: (() -> Void)?

    init(onPick: @escaping (HighlightStyle) -> Void, onEditNote: (() -> Void)? = nil, onDelete: (() -> Void)? = nil) {
        self.onPick = onPick
        self.onEditNote = onEditNote
        self.onDelete = onDelete
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        accessibilityIdentifier = "reader.highlight.palette"
        let height: CGFloat = 36
        layer.cornerRadius = height / 2
        layer.cornerCurve = .continuous
        layer.masksToBounds = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        blur.layer.cornerRadius = height / 2
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        blur.contentView.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.88)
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
        stack.spacing = 11
        stack.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 13),
            stack.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -13),
            stack.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -8),
        ])
        for (index, preset) in HighlightStyle.manualPresets.enumerated() {
            let button = UIButton(type: .custom)
            button.tag = index
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 24),
                button.heightAnchor.constraint(equalToConstant: 24),
            ])
            let dot = UIView()
            dot.isUserInteractionEnabled = false
            dot.translatesAutoresizingMaskIntoConstraints = false
            let color = UIColor(preset.style.fillRGBA ?? ReaderRGBA(r: 1, g: 0.9, b: 0.4))
            dot.backgroundColor = color
            dot.layer.cornerRadius = 10
            dot.layer.borderWidth = 1
            dot.layer.borderColor = UIColor.label.withAlphaComponent(0.25).cgColor
            button.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: 20),
                dot.heightAnchor.constraint(equalToConstant: 20),
            ])
            button.accessibilityLabel = "高亮\(preset.name)"
            button.accessibilityIdentifier = "reader.highlight.color.\(index)"
            button.addTarget(self, action: #selector(didTapColor(_:)), for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
        if onEditNote != nil {
            stack.addArrangedSubview(iconButton(
                systemName: "note.text", tint: .label,
                label: "编辑笔记", identifier: "reader.highlight.palette.note",
                action: #selector(didTapNote)
            ))
        }
        if onDelete != nil {
            stack.addArrangedSubview(iconButton(
                systemName: "trash", tint: .systemRed,
                label: "删除标记", identifier: "reader.highlight.palette.delete",
                action: #selector(didTapDelete)
            ))
        }
    }

    private func iconButton(
        systemName: String, tint: UIColor, label: String, identifier: String, action: Selector
    ) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: systemName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)), for: .normal)
        button.tintColor = tint
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.addTarget(self, action: action, for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 20),
            button.heightAnchor.constraint(equalToConstant: 20),
        ])
        return button
    }

    @objc private func didTapColor(_ sender: UIButton) {
        guard HighlightStyle.manualPresets.indices.contains(sender.tag) else { return }
        onPick?(HighlightStyle.manualPresets[sender.tag].style)
    }

    @objc private func didTapNote() { onEditNote?() }
    @objc private func didTapDelete() { onDelete?() }
}
