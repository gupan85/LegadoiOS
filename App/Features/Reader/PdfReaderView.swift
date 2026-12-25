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
    @State private var model: PdfReaderViewModel

    init(app: AppEnvironment, book: Book, startChapterIndex: Int? = nil, startChapterPos: Int? = nil) {
        _model = State(initialValue: PdfReaderViewModel(
            app: app, book: book, startChapterIndex: startChapterIndex, startChapterPos: startChapterPos
        ))
    }

    var body: some View {
        @Bindable var model = model
        let theme = app.theme(systemIsDark: systemColorScheme == .dark)

        ZStack {
            theme.background.ignoresSafeArea()
            content(theme: theme)
            VStack(spacing: 0) {
                topBar(theme: theme)
                Spacer(minLength: 0)
                if model.state == .ready {
                    bottomBar(theme: theme)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 6)

            if let toast = model.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.bottom, 130)
                        .accessibilityIdentifier("pdf.toast")
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            statusProbe
        }
        .animation(.easeInOut(duration: 0.2), value: model.toast)
        .task { await model.open() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Task { await model.persistProgressNow() } }
        }
        .onDisappear { Task { await model.persistProgressNow() } }
        .sheet(isPresented: $model.showOutline) {
            PdfOutlineSheet(model: model, theme: theme)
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
                    onPageChanged: { model.handleViewPageChange($0) }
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

    private func topBar(theme: LegadoTheme) -> some View {
        HStack(spacing: 10) {
            Button(action: closeReader) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.accent)
            .accessibilityLabel("返回")
            .accessibilityIdentifier("pdf.back")

            VStack(alignment: .leading, spacing: 2) {
                Text(model.book.name.isEmpty ? "PDF" : model.book.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Text(model.pageTitle.isEmpty ? "PDF" : model.pageTitle)
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                model.showOutline = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "list.bullet.indent").font(.footnote.weight(.medium))
                    Text("大纲").font(.caption.weight(.medium))
                }
                .foregroundStyle(theme.textPrimary)
                .padding(.horizontal, 8)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("大纲")
            .accessibilityIdentifier("pdf.outline")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func bottomBar(theme: LegadoTheme) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(model.pageTitle.isEmpty ? "第 \(model.pageIndex + 1) 页" : model.pageTitle)
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(min(model.pageIndex, max(0, model.pageCount - 1)) + 1) / \(max(1, model.pageCount))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("pdf.pageLabel")
            }

            Slider(
                value: Binding(
                    get: { Double(min(model.pageIndex, max(0, model.pageCount - 1))) },
                    set: { model.goToPage(Int($0.rounded())) }
                ),
                in: 0...Double(max(1, model.pageCount - 1)),
                step: 1
            )
            .tint(theme.accent)
            .disabled(model.pageCount <= 1)
            .accessibilityIdentifier("pdf.pageSlider")

            HStack(spacing: 6) {
                barButton(title: "上一页", icon: "chevron.left", id: "pdf.prev", theme: theme, disabled: !model.canGoPrevious) {
                    model.previousPage()
                }
                barButton(title: "页码", icon: "number", id: "pdf.pageJump", theme: theme) {
                    model.jumpPageText = ""
                    model.showPageJump = true
                }
                barButton(title: "缩小", icon: "minus.magnifyingglass", id: "pdf.zoomOut", theme: theme, disabled: model.zoom <= PdfPagePosition.minZoom + 0.001) {
                    model.zoomOut()
                }
                Button {
                    model.resetZoom()
                } label: {
                    VStack(spacing: 4) {
                        Text(model.zoomPercentText)
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .frame(height: 22)
                        Text("缩放")
                            .font(.caption2)
                    }
                    .foregroundStyle(theme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重置缩放")
                .accessibilityIdentifier("pdf.zoomReset")
                barButton(title: "放大", icon: "plus.magnifyingglass", id: "pdf.zoomIn", theme: theme, disabled: model.zoom >= PdfPagePosition.maxZoom - 0.001) {
                    model.zoomIn()
                }
                barButton(title: "下一页", icon: "chevron.right", id: "pdf.next", theme: theme, disabled: !model.canGoNext) {
                    model.nextPage()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private func barButton(
        title: String, icon: String, id: String, theme: LegadoTheme, disabled: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.body.weight(.medium)).frame(height: 22)
                Text(title).font(.caption2)
            }
            .foregroundStyle(disabled ? theme.textSecondary.opacity(0.45) : theme.textPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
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
    final class Coordinator: NSObject {
        var parent: PdfKitView
        weak var view: FitPDFView?
        private var appliedPage = -1
        private var appliedZoom: Double = -1
        private var targetZoom: Double = 1

        init(_ parent: PdfKitView) {
            self.parent = parent
        }

        func observe(_ view: FitPDFView) {
            NotificationCenter.default.addObserver(
                self, selector: #selector(pageChanged(_:)), name: .PDFViewPageChanged, object: view
            )
        }

        func stopObserving() {
            NotificationCenter.default.removeObserver(self)
        }

        func resetApplied() {
            appliedPage = -1
            appliedZoom = -1
        }

        /// 页码同步：仅在目标页与当前已应用页不同时调用 `go(to:)`，避免与通知回调互相触发。
        func apply(pageIndex: Int, zoom: Double) {
            targetZoom = zoom
            guard let view, let doc = view.document, doc.pageCount > 0 else { return }
            let clamped = min(max(0, pageIndex), doc.pageCount - 1)
            if appliedPage != clamped {
                if let page = doc.page(at: clamped) {
                    view.go(to: page)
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
            if abs(view.scaleFactor - desired) > 0.01 || appliedZoom != targetZoom {
                view.scaleFactor = desired
                appliedZoom = targetZoom
            }
        }

        @objc private func pageChanged(_ note: Notification) {
            guard let view, let doc = view.document, let page = view.currentPage else { return }
            let index = doc.index(for: page)
            guard index != NSNotFound, index != appliedPage else { return }
            appliedPage = index
            parent.onPageChanged(index)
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
        model.outlineRows.enumerated().map { (offset: $0.offset, node: $0.element.node, depth: $0.element.depth) }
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
    .legadoTheme(.light)
}
