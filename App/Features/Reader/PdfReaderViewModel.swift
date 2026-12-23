import Foundation
import Observation
import PDFKit
import LegadoCore
import LegadoReader

/// PDF 阅读器视图模型：PDFKit 渲染原文件、缩放（相对适应页面倍率）、大纲跳转、页码定位与进度恢复。
/// 进度映射对齐 `PdfPagePosition`：`durChapterIndex = 页码`，`durChapterPos = Int(zoom * 100)`。
@MainActor
@Observable
final class PdfReaderViewModel {
    enum LoadState: Equatable {
        case idle, loading, ready, failed(String)
    }

    let book: Book
    @ObservationIgnored let app: AppEnvironment

    private(set) var state: LoadState = .idle
    private(set) var pageCount: Int = 0
    private(set) var pageIndex: Int = 0
    /// 相对「适应页面」的缩放倍率（0.5–4.0）。
    private(set) var zoom: Double = PdfPagePosition.defaultZoom
    /// 多级大纲（导入时持久化的目录；缺省回退到 PDFDocument 实时大纲与按页条目）。
    private(set) var toc: [ParsedTOCNode] = []
    private(set) var pageTitle: String = ""
    private(set) var toast: String?

    @ObservationIgnored private(set) var document: PDFDocument?
    @ObservationIgnored private(set) var documentURL: URL?
    /// 串行化进度写入（翻页/缩放连续触发时按顺序落库，避免旧位置覆盖新位置）。
    @ObservationIgnored private var persistTask: Task<Void, Never>?

    /// 大纲面板 / 页码跳转面板。
    var showOutline = false
    var showPageJump = false
    var jumpPageText = ""

    static let zoomStep: Double = 1.25

    init(app: AppEnvironment, book: Book, startChapterIndex: Int? = nil, startChapterPos: Int? = nil) {
        self.app = app
        self.book = book
        let stored = PdfPagePosition(bookChapterIndex: book.durChapterIndex, chapterPos: book.durChapterPos)
        let position = PdfPagePosition(
            pageIndex: startChapterIndex ?? stored.pageIndex,
            zoom: startChapterPos.map { Double($0) / 100.0 } ?? stored.zoom
        )
        self.pageIndex = position.pageIndex
        self.zoom = position.zoom
        self.pageTitle = book.durChapterTitle ?? ""
    }

    // MARK: - Derived

    var position: PdfPagePosition {
        PdfPagePosition(pageIndex: pageIndex, zoom: zoom)
    }

    /// 缩放百分比整数（如 100、125）。
    var zoomPercent: Int {
        Int((zoom * 100).rounded())
    }

    var zoomPercentText: String { "\(zoomPercent)%" }

    /// 阅读进度（按页，从 1 开始）。
    var progress: Double {
        guard pageCount > 0 else { return 0 }
        return Double(min(pageIndex, pageCount - 1) + 1) / Double(pageCount)
    }

    /// 供 XCUITest 读取的探针：`pdf.p<页码 1-based>/<总页数>.z<缩放百分比>`。
    var statusProbe: String {
        "pdf.p\(min(pageIndex, max(0, pageCount - 1)) + 1)/\(max(1, pageCount)).z\(zoomPercent)"
    }

    var canGoPrevious: Bool { pageIndex > 0 }
    var canGoNext: Bool { pageCount > 0 && pageIndex < pageCount - 1 }

    /// 大纲展平行（含深度），供大纲面板渲染。
    var outlineRows: [(node: ParsedTOCNode, depth: Int)] {
        toc.flatMap { $0.flattened() }
    }

    // MARK: - Open

    /// 打开 PDF 原文件并恢复进度（页码 + 缩放）。
    func open() async {
        guard state != .loading, state != .ready else { return }
        state = .loading
        guard let url = LocalBookImporter.pdfSourceURL(for: book.bookUrl) else {
            state = .failed("找不到 PDF 原文件（可能已被清理），请重新导入本书")
            return
        }
        guard let doc = PDFDocument(url: url) else {
            state = .failed("PDF 文件无法打开（文件已损坏或不是有效的 PDF）")
            return
        }
        if doc.isLocked || doc.isEncrypted {
            state = .failed("PDF 已加密（DRM），暂不支持")
            return
        }
        let count = doc.pageCount
        guard count > 0 else {
            state = .failed("PDF 没有可读页面")
            return
        }
        document = doc
        documentURL = url
        pageCount = count
        pageIndex = min(max(0, pageIndex), count - 1)
        zoom = PdfPagePosition.clampZoom(zoom)
        let stored = LocalBookImporter.tocNodes(for: book.bookUrl)
        let outline = stored.isEmpty ? PdfBookParser.outlineNodes(from: doc) : stored
        if outline.isEmpty {
            toc = (0..<count).map { ParsedTOCNode(title: "第 \($0 + 1) 页", chapterIndex: $0, pageIndex: $0) }
        } else {
            toc = outline
        }
        updatePageTitle()
        state = .ready
        await persistProgressNow()
    }

    func retry() {
        state = .idle
        Task { await open() }
    }

    // MARK: - Navigation

    /// 跳转到指定页（0-based），夹取到有效范围并保存进度。
    func goToPage(_ index: Int, persist: Bool = true) {
        guard pageCount > 0 else { return }
        let target = min(max(0, index), pageCount - 1)
        pageIndex = target
        updatePageTitle()
        if persist { persistProgress() }
    }

    /// PDFView 手势/滚动导致的页码变化回调（不回写页面，避免循环）。
    func handleViewPageChange(_ index: Int) {
        guard pageCount > 0, index != pageIndex, index >= 0, index < pageCount else { return }
        goToPage(index)
    }

    func previousPage() {
        guard canGoPrevious else {
            showToast("已是第一页")
            return
        }
        goToPage(pageIndex - 1)
    }

    func nextPage() {
        guard canGoNext else {
            showToast("已是最后一页")
            return
        }
        goToPage(pageIndex + 1)
    }

    /// 大纲跳转：优先使用节点页码，其次章节/页码兼容字段。
    func goToOutline(_ node: ParsedTOCNode) {
        showOutline = false
        guard let page = node.pageIndex ?? node.chapterIndex else { return }
        goToPage(page)
    }

    /// 页码定位：解析用户输入的 1-based 页码。
    func submitPageJump() {
        let text = jumpPageText.trimmingCharacters(in: .whitespacesAndNewlines)
        jumpPageText = ""
        showPageJump = false
        guard let value = Int(text), value >= 1, value <= pageCount else {
            showToast("请输入 1–\(max(1, pageCount)) 之间的页码")
            return
        }
        goToPage(value - 1)
    }

    // MARK: - Zoom

    func setZoom(_ value: Double) {
        guard pageCount > 0 || state == .idle else { return }
        guard value.isFinite, value > 0 else { return }
        let clamped = PdfPagePosition.clampZoom(value)
        // 保存到书架进度时按百分比取整，这里同步取整保证显示/恢复一致。
        let rounded = PdfPagePosition.clampZoom((clamped * 100).rounded() / 100)
        guard rounded != zoom else { return }
        zoom = rounded
        persistProgress()
    }

    func zoomIn() {
        setZoom(zoom * Self.zoomStep)
    }

    func zoomOut() {
        setZoom(zoom / Self.zoomStep)
    }

    func resetZoom() {
        setZoom(PdfPagePosition.defaultZoom)
    }

    // MARK: - Titles / progress

    private func updatePageTitle() {
        let flat = toc.flatMap { $0.flattened() }
        // 同一页取最深（最后出现）的大纲标题
        let title = flat.last(where: { ($0.node.pageIndex ?? $0.node.chapterIndex) == pageIndex })?.node.title
        pageTitle = (title?.isEmpty == false ? title : nil) ?? "第 \(pageIndex + 1) 页"
    }

    /// 等待已排队的进度写入完成，再写入当前最新位置（用于退出/切后台与测试）。
    func persistProgressNow() async {
        await persistTask?.value
        guard pageCount > 0 else { return }
        let saved = position.clamped(pageCount: pageCount)
        let title = pageTitle.isEmpty ? "第 \(saved.pageIndex + 1) 页" : pageTitle
        await app.saveReadingProgress(
            bookUrl: book.bookUrl,
            chapterIndex: saved.pageIndex,
            chapterPos: saved.storedChapterPos,
            chapterTitle: title
        )
    }

    /// 异步保存进度（翻页/缩放时不阻塞 UI；按调用顺序串行落库）。
    func persistProgress() {
        guard pageCount > 0 else { return }
        let saved = position.clamped(pageCount: pageCount)
        let title = pageTitle.isEmpty ? "第 \(saved.pageIndex + 1) 页" : pageTitle
        let url = book.bookUrl
        let previous = persistTask
        persistTask = Task { [app] in
            await previous?.value
            await app.saveReadingProgress(
                bookUrl: url,
                chapterIndex: saved.pageIndex,
                chapterPos: saved.storedChapterPos,
                chapterTitle: title
            )
        }
    }

    func showToast(_ message: String) {
        toast = message
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            if self?.toast == message { self?.toast = nil }
        }
    }
}
