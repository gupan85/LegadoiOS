import SwiftUI
import PDFKit
import LegadoCore
import LegadoReader
import LegadoUI

/// PDF 阅读器：PDFKit 渲染原文件 + 缩放/大纲/页码定位/进度恢复（与文本阅读器共用书架进度字段）。
struct PdfReaderView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(DevicePosture.self) private var posture
    @State private var model: PdfReaderViewModel
    /// 顶底栏显隐：点击 PDF 页面切换；显示时不叠遮罩。
    @State private var chromeVisible = true

    init(app: AppEnvironment, book: Book, startChapterIndex: Int? = nil, startChapterPos: Int? = nil) {
        _model = State(initialValue: PdfReaderViewModel(
            app: app, book: book, startChapterIndex: startChapterIndex, startChapterPos: startChapterPos
        ))
    }

    var body: some View {
        @Bindable var model = model
        let theme = app.theme(systemIsDark: systemColorScheme == .dark)
        let isHingedDevice = posture.isHingedDevice

        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()
                content(theme: theme)
                // 点击页面切换顶底栏显隐；不叠全屏遮罩，避免压暗 PDF 页面。
                ReaderBarsScaffold(
                    showsScrim: false,
                    isVisible: chromeVisible,
                    statusBarHidden: isHingedDevice,
                    bottomBar: {
                        if model.state == .ready {
                            bottomBar()
                        }
                    }
                )

                if let toast = model.toast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .glassEffect(.regular, in: Capsule())
                            .padding(.bottom, chromeVisible ? 160 : 40)
                            .accessibilityIdentifier("pdf.toast")
                    }
                    .environment(\.colorScheme, theme.isDark ? .dark : .light)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                statusProbe
            }
            .toolbar(chromeVisible ? .visible : .hidden, for: .navigationBar)
            .toolbar { pdfToolbar }
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
        }
        .legadoTheme(theme)
        // Duo 内屏/外屏均隐藏系统状态栏，完全利用屏幕空间；底栏全宽居中。
        .statusBarHidden(isHingedDevice)
        .animation(.easeInOut(duration: 0.2), value: model.toast)
        .animation(.easeInOut(duration: 0.2), value: chromeVisible)
        .task { await model.open() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Task { await model.persistProgressNow() } }
        }
        .onDisappear { Task { await model.persistProgressNow() } }
        .sheet(isPresented: $model.showOutline) {
            PdfOutlineSheet(model: model, theme: theme)
                .tint(theme.accent)
                .legadoTheme(theme)
                .preferredColorScheme(theme.isDark ? .dark : .light)
        }
        .sheet(isPresented: $model.showPageJump) {
            PdfPageJumpSheet(model: model, theme: theme)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(theme: LegadoTheme) -> some View {
        switch model.state {
        case .idle, .loading:
            loadingView(theme: theme)
        case .failed(let message):
            failureView(message: message, theme: theme)
        case .ready:
            if let document = model.document {
                PdfKitView(
                    document: document,
                    pageIndex: model.pageIndex,
                    zoom: model.zoom,
                    onPageChanged: { model.handleViewPageChange($0) },
                    onZoomChanged: { model.setZoom($0) },
                    onTap: {
                        withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() }
                    }
                )
                .ignoresSafeArea()
                .accessibilityIdentifier("pdf.view")
            }
        }
    }

    private func loadingView(theme: LegadoTheme) -> some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.regular).tint(theme.accent)
            Text(model.book.name.isEmpty ? "正在打开 PDF…" : "正在打开《\(model.book.name)》…")
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background.ignoresSafeArea())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pdf.loading")
    }

    private func failureView(message: String, theme: LegadoTheme) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(theme.accent)
            Text("打开失败")
                .font(.headline)
                .foregroundStyle(theme.textPrimary)
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(theme.textSecondary)
                .padding(.horizontal, 28)
            HStack(spacing: 12) {
                Button("返回") { closeReader() }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("pdf.fail.back")
                Button("重试") { model.retry() }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                    .accessibilityIdentifier("pdf.fail.retry")
            }
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background.ignoresSafeArea())
        .accessibilityIdentifier("pdf.failed")
    }

    // MARK: - Bars

    @ToolbarContentBuilder
    private var pdfToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: closeReader) {
                // 用图标 Label：在 iPhone Duo 右侧竖向栏中图标项才会迁入。
                Label("返回", systemImage: "chevron.left")
            }
            .accessibilityIdentifier("pdf.back")
        }
        if model.state == .ready {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    model.showOutline = true
                } label: {
                    Label("大纲", systemImage: "list.bullet.indent")
                }
                .accessibilityIdentifier("pdf.outline")
                Button {
                    model.jumpPageText = ""
                    model.showPageJump = true
                } label: {
                    Label("页码", systemImage: "number")
                }
                .accessibilityIdentifier("pdf.pageJump")
            }
        }
    }

    private func bottomBar() -> some View {
        ReaderBottomBarSurface {
            ReaderBottomProgress(
                title: model.book.name.isEmpty ? "PDF" : model.book.name,
                pageIndex: model.pageIndex,
                pageCount: max(1, model.pageCount),
                sliderID: "pdf.pageSlider",
                sliderLabel: "PDF 页码",
                pageLabelID: "pdf.pageLabel",
                titleID: "pdf.fileName",
                onSeek: { model.goToPage($0, persist: false) },
                onSeekEnded: { Task { await model.persistProgressNow() } },
                leading: {
                    ReaderProgressStepButton(
                        shortTitle: "上页",
                        pointsLeft: true,
                        label: "上一页",
                        id: "pdf.prev",
                        enabled: model.canGoPrevious
                    ) {
                        model.previousPage()
                    }
                },
                trailing: {
                    ReaderProgressStepButton(
                        shortTitle: "下页",
                        pointsLeft: false,
                        label: "下一页",
                        id: "pdf.next",
                        enabled: model.canGoNext
                    ) {
                        model.nextPage()
                    }
                }
            )
        }
    }

    /// 供 XCUITest 读取的状态探针（视觉不可见，不参与交互）。
    private var statusProbe: some View {
        Text(model.statusProbe)
            .font(.system(size: 2))
            .foregroundStyle(.clear)
            .frame(width: 2, height: 2)
            .opacity(0.02)
            .allowsHitTesting(false)
            .accessibilityIdentifier("pdf.status")
    }

    private func closeReader() {
        Task { await model.persistProgressNow() }
        dismiss()
    }
}

// MARK: - PDFKit bridge

/// 带布局回调的 PDFView：bounds 变化时按「适应页面 × 缩放倍率」重新设置 `scaleFactor`。
final class FitPDFView: PDFView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

private struct PdfKitView: UIViewRepresentable {
    let document: PDFDocument
    let pageIndex: Int
    let zoom: Double
    let onPageChanged: (Int) -> Void
    let onZoomChanged: (Double) -> Void
    let onTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> FitPDFView {
        let view = FitPDFView()
        view.displayMode = .singlePage
        view.displayDirection = .vertical
        view.autoScales = false
        view.usePageViewController(false)
        view.pageShadowsEnabled = false
        view.backgroundColor = .clear
        view.minScaleFactor = 0.05
        view.maxScaleFactor = 30
        view.onLayout = { [weak coordinator = context.coordinator] in coordinator?.applyLayout() }
        context.coordinator.view = view
        context.coordinator.observe(view)
        view.document = document
        context.coordinator.apply(pageIndex: pageIndex, zoom: zoom)
        return view
    }

    func updateUIView(_ uiView: FitPDFView, context: Context) {
        context.coordinator.parent = self
        if uiView.document !== document {
            uiView.document = document
            context.coordinator.resetApplied()
        }
        context.coordinator.apply(pageIndex: pageIndex, zoom: zoom)
    }

    static func dismantleUIView(_ uiView: FitPDFView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PdfKitView
        weak var view: FitPDFView?
        private var appliedPage = -1
        private var targetZoom: Double = 1
        /// `go(to:)` 期间 PDFKit 会先把 scaleFactor 重置为适应页面，这期间发出的缩放通知不代表用户缩放。
        private var isChangingPage = false
        private weak var tapGesture: UITapGestureRecognizer?

        init(_ parent: PdfKitView) {
            self.parent = parent
        }

        func observe(_ view: FitPDFView) {
            NotificationCenter.default.addObserver(
                self, selector: #selector(pageChanged(_:)), name: .PDFViewPageChanged, object: view
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(scaleChanged(_:)), name: .PDFViewScaleChanged, object: view
            )
            installTap(on: view)
        }

        func stopObserving() {
            NotificationCenter.default.removeObserver(self)
        }

        func resetApplied() {
            appliedPage = -1
        }

        /// 单击切换顶底栏：不拦截触摸、与 PDFKit 手势并行；PDFKit 自身双击缩放时等其失败后再触发。
        private func installTap(on view: FitPDFView) {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            view.addGestureRecognizer(tap)
            tapGesture = tap
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard gestureRecognizer === tapGesture,
                  let other = otherGestureRecognizer as? UITapGestureRecognizer else { return false }
            return other.numberOfTapsRequired >= 2
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            gestureRecognizer === tapGesture
        }

        @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? PDFView else { return }
            let point = gesture.location(in: view)
            // 点在链接/批注上时交给 PDFKit 处理，不切换顶底栏。
            if let page = view.page(for: point, nearest: true) {
                let pagePoint = view.convert(point, to: page)
                if page.annotation(at: pagePoint) != nil { return }
            }
            parent.onTap()
        }

        /// 页码同步：仅在目标页与当前已应用页不同时调用 `go(to:)`，避免与通知回调互相触发。
        func apply(pageIndex: Int, zoom: Double) {
            targetZoom = zoom
            guard let view, let doc = view.document, doc.pageCount > 0 else { return }
            let clamped = min(max(0, pageIndex), doc.pageCount - 1)
            if appliedPage != clamped {
                if let page = doc.page(at: clamped) {
                    isChangingPage = true
                    view.go(to: page)
                    isChangingPage = false
                }
                appliedPage = clamped
            }
            applyScale()
        }

        func applyLayout() {
            applyScale()
        }

        private func applyScale() {
            guard let view, let doc = view.document, doc.pageCount > 0,
                  view.bounds.width > 1, view.bounds.height > 1 else { return }
            let fit = view.scaleFactorForSizeToFit
            guard fit > 0, fit.isFinite else { return }
            let desired = fit * CGFloat(targetZoom)
            if abs(view.scaleFactor - desired) > 0.01 {
                view.scaleFactor = desired
            }
        }

        @objc private func pageChanged(_ note: Notification) {
            guard let view, let doc = view.document, let page = view.currentPage else { return }
            let index = doc.index(for: page)
            guard index != NSNotFound, index != appliedPage else { return }
            appliedPage = index
            parent.onPageChanged(index)
        }

        /// 双指缩放/双击缩放后把相对倍率回写模型，保证进度持久化与 `.z` 探针不失真。
        @objc private func scaleChanged(_ note: Notification) {
            guard !isChangingPage, let view, let doc = view.document, doc.pageCount > 0 else { return }
            let fit = view.scaleFactorForSizeToFit
            guard fit > 0, fit.isFinite else { return }
            let zoom = Double(view.scaleFactor / fit)
            guard abs(zoom - targetZoom) > 0.01 else { return }
            parent.onZoomChanged(zoom)
        }
    }
}

// MARK: - Sheets

/// PDF 大纲面板：多级缩进显示（卷/章），点击按页码跳转。
private struct PdfOutlineSheet: View {
    let model: PdfReaderViewModel
    let theme: LegadoTheme
    @Environment(\.dismiss) private var dismiss

    private var rows: [(index: Int, node: ParsedTOCNode, depth: Int)] {
        model.outlineRows.enumerated().map { (index: $0.offset, node: $0.element.node, depth: $0.element.depth) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(rows, id: \.index) { row in
                    Button {
                        model.goToOutline(row.node)
                        dismiss()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: row.node.children.isEmpty ? "bookmark" : "folder")
                                .font(.footnote)
                                .foregroundStyle(theme.accent)
                            Text(row.node.title.isEmpty ? "未命名书签" : row.node.title)
                                .font(row.node.children.isEmpty ? .subheadline : .subheadline.weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            if let page = row.node.pageIndex ?? row.node.chapterIndex {
                                Text("第 \(page + 1) 页")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(theme.textSecondary)
                            }
                        }
                        .padding(.leading, CGFloat(row.depth) * 14)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(theme.background)
                    .accessibilityIdentifier("pdf.outline.\(row.index)")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("PDF 大纲 · 共 \(rows.count) 项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("pdf.outline.done")
                }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// 页码定位面板：输入 1-based 页码跳转（越界时提示并保持当前页）。
private struct PdfPageJumpSheet: View {
    @Bindable var model: PdfReaderViewModel
    let theme: LegadoTheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("页码（1–\(max(1, model.pageCount))）", text: $model.jumpPageText)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("pdf.pageField")
                    Button("跳转") {
                        model.submitPageJump()
                    }
                    .accessibilityIdentifier("pdf.pageGo")
                } header: {
                    Text("当前第 \(model.pageIndex + 1) 页 / 共 \(model.pageCount) 页")
                } footer: {
                    Text("输入要跳转到的页码后点击「跳转」。")
                }
            }
            .navigationTitle("跳转到页码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        model.jumpPageText = ""
                        model.showPageJump = false
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消")
                    .accessibilityIdentifier("pdf.pageCancel")
                }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.height(280)])
        .presentationDragIndicator(.visible)
    }
}

#Preview {
    PdfReaderView(
        app: AppEnvironment(),
        book: Book(bookUrl: "preview", origin: Book.localOrigin, name: "示例 PDF", kind: "pdf")
    )
    .environment(DevicePosture.shared)
    .legadoTheme(.light)
}
