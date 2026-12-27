import SwiftUI
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 发现：多源并发搜索（进度/取消/历史/失败重试）+ 分类发现（分页/批量加入书架）。
struct ExploreView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase

    @State private var model = ExploreModel()
    @State private var path = NavigationPath()
    let batchBridge: ExploreBatchBridge
    let searchBridge: ExploreSearchBridge
    @State private var isBatchSelecting = false
    @State private var selectedBookIDs = Set<String>()
    @State private var isAddingBatch = false
    @State private var alertMessage: String?
    /// 搜索结果一次只渲染前面一小段；其余通过「显示更多」逐段加载。
    /// 避免 1 万+ 条结果每次 5 秒批刷新都让 LazyVStack 做一次全量 diff。
    @State private var resultDisplayLimit = 80
    @State private var exploreScrollPosition = ScrollPosition(edge: .top)

    private var exploreFilterScrollToken: String {
        "\(model.selectedSourceUrl ?? "")|\(model.selectedKind?.id ?? "")"
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            Group {
                if model.submittedQuery.isEmpty {
                    exploreContent
                } else {
                    searchContent
                }
            }
            .background(theme.background)
            .opaqueTopChrome(theme)
            .background { SearchQueryResetObserver(model: model) }
            .navigationTitle("发现")
            .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "书名 / 作者")
            .onSubmit(of: .search) {
                model.submitSearch(model.query, app: app)
            }
            .onChange(of: model.submittedQuery) { _, _ in
                resultDisplayLimit = 80
            }
            .onChange(of: searchBridge.pendingKeyword) { _, _ in
                consumePendingSearch()
            }
            .appRoutes()
            .toolbar { toolbarContent }
            .task {
                wireBatchBridge()
                consumePendingSearch()
            }
            .onChange(of: isBatchSelecting, initial: true) { _, _ in syncBatchBridge() }
            .onChange(of: selectedBookIDs) { _, _ in syncBatchBridge() }
            .onChange(of: isAddingBatch) { _, _ in syncBatchBridge() }
            .onChange(of: model.books.count) { _, _ in syncBatchBridge() }
            .task {
                await model.loadHistory(app: app)
                model.loadFilterPreference(app: app)
            }
            .task(id: app.bookSourceRevision) {
                model.syncExploreSources(app: app)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    model.renewSearchBackgroundTaskIfNeeded()
                }
            }
            .onChange(of: app.readerPresentation) { _, presentation in
                // 进入阅读器时结束仍在后台跑的全源搜索，避免与阅读加载争抢网络/CPU/内存。
                if presentation != nil, model.isSearching {
                    model.cancelSearch()
                }
            }
            .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    // MARK: - Computed

    private var exploreSources: [BookSource] {
        app.exploreSources
    }

    private var searchFilterBinding: Binding<ExploreModel.SearchFilter> {
        Binding(get: { model.searchFilter }, set: { model.searchFilter = $0 })
    }

    private var titleFilterBinding: Binding<Bool> {
        Binding(get: { model.filtersUnmatchedResults }, set: { model.setFiltersUnmatchedResults($0, app: app) })
    }

    // MARK: - Toolbar / batch bar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if model.submittedQuery.isEmpty, !exploreSources.isEmpty {
                Button {
                    isBatchSelecting.toggle()
                    selectedBookIDs.removeAll()
                } label: {
                    // 用图标形式：在 iPhone Duo 右侧竖向栏中图标项才会迁入；Label 保留「批量/完成」无障碍名称供测试与读屏使用。
                    Label(isBatchSelecting ? "完成" : "批量", systemImage: isBatchSelecting ? "checkmark" : "checklist")
                }
            }
        }
    }

    // MARK: - Bottom accessory bridge

    /// 消费榜单页发来的搜书请求：回到发现页根并沿用现有全源搜索（不写入搜索历史）。
    private func consumePendingSearch() {
        guard let keyword = searchBridge.consumePendingKeyword() else { return }
        path = NavigationPath()
        isBatchSelecting = false
        selectedBookIDs.removeAll()
        model.submitSearch(keyword, app: app, recordsHistory: false)
    }

    private func wireBatchBridge() {
        batchBridge.onToggleSelectAll = {
            if !model.books.isEmpty, selectedBookIDs.count == model.books.count {
                selectedBookIDs.removeAll()
            } else {
                selectedBookIDs = Set(model.books.map(\.id))
            }
        }
        batchBridge.onAddToShelf = {
            Task { await addSelectedToShelf() }
        }
    }

    private func syncBatchBridge() {
        batchBridge.isPresented = isBatchSelecting
        batchBridge.selectedCount = selectedBookIDs.count
        batchBridge.isAllSelected = !model.books.isEmpty && selectedBookIDs.count == model.books.count
        batchBridge.isAdding = isAddingBatch
    }

    // MARK: - Search content

    private var searchContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if model.isSearching {
                    SearchProgressCard(model: model)
                }
                if model.outcomes.isEmpty && !model.isSearching {
                    if let notice = model.searchNotice {
                        ContentUnavailableView {
                            Label("搜索未完成", systemImage: "exclamationmark.magnifyingglass")
                        } description: {
                            Text(notice)
                        } actions: {
                            Button("重新搜索") {
                                model.submitSearch(model.query.isEmpty ? model.submittedQuery : model.query, app: app)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(theme.accent)
                        }
                        .padding(.top, 36)
                    } else {
                        ContentUnavailableView.search(text: model.submittedQuery)
                            .padding(.top, 36)
                    }
                } else {
                    searchSummary
                    if model.searchFilter == .failed {
                        failedSourcesSection
                    } else {
                        resultsSection
                    }
                }
            }
            .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var searchSummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("「\(model.submittedQuery)」找到 \(model.resultBooks.count) 本")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if !model.outcomes.isEmpty {
                    Text("\(model.successCount)/\(model.outcomes.count) 源成功")
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                }
            }
            if model.failedOutcomes.isEmpty {
                Picker("筛选", selection: searchFilterBinding) {
                    Text("搜索结果（\(model.resultBooks.count)）").tag(ExploreModel.SearchFilter.results)
                }
                .pickerStyle(.segmented)
            } else {
                Picker("筛选", selection: searchFilterBinding) {
                    Text("搜索结果（\(model.resultBooks.count)）").tag(ExploreModel.SearchFilter.results)
                    Text("失败书源（\(model.failedOutcomes.count)）").tag(ExploreModel.SearchFilter.failed)
                }
                .pickerStyle(.segmented)
            }
            if model.allResultBooks.count > 0 {
                Toggle(isOn: titleFilterBinding) {
                    Text("只看书名/作者/分类含「\(model.submittedQuery)」")
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("search.titleFilter")
                if model.filtersUnmatchedResults && model.unmatchedResultCount > 0 {
                    Text("已隐藏 \(model.unmatchedResultCount) 本不匹配的结果")
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                }
            }
        }
    }

    @ViewBuilder
    private var resultsSection: some View {
        if model.resultBooks.isEmpty {
            if model.isSearching {
                Text("正在等待书源返回结果…")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 24)
            } else if model.unmatchedResultCount > 0 {
                VStack(spacing: 12) {
                    ContentUnavailableView {
                        Label("已隐藏不匹配的结果", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("书源返回了 \(model.allResultBooks.count) 本结果，但书名、作者和分类都不含「\(model.submittedQuery)」。")
                    }
                    Button("显示全部 \(model.allResultBooks.count) 本") {
                        model.setFiltersUnmatchedResults(false, app: app)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 24)
            } else {
                VStack(spacing: 12) {
                    ContentUnavailableView {
                        Label("没有找到相关书籍", systemImage: "book.closed")
                    } description: {
                        Text(model.failedOutcomes.isEmpty ? "换个关键词试试。" : "所有书源均未返回结果，可在「失败书源」查看原因并重试。")
                    }
                    Button("重试搜索") {
                        model.submitSearch(model.submittedQuery, app: app)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 24)
            }
        } else {
            let allBooks = model.resultBooks
            let shownBooks = Array(allBooks.prefix(resultDisplayLimit))
            ForEach(shownBooks) { book in
                searchBookCard(book)
            }
            if allBooks.count > shownBooks.count {
                Button {
                    resultDisplayLimit = min(resultDisplayLimit + 80, allBooks.count)
                } label: {
                    VStack(spacing: 2) {
                        Text("显示更多")
                            .font(.subheadline.weight(.semibold))
                        Text("已显示 \(shownBooks.count) / \(allBooks.count) 本")
                            .font(.caption2)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .tint(theme.accent)
                .accessibilityIdentifier("search.showMore")
            }
        }
    }

    private func searchBookCard(_ book: SearchBook) -> some View {
        HStack(alignment: .center, spacing: 10) {
            NavigationLink(value: AppRoute.bookDetail(book.asBook(sourceType: sourceType(for: book)))) {
                HStack(alignment: .top, spacing: 12) {
                    BookCoverView(
                        urlString: book.coverUrl,
                        title: book.name,
                        author: book.author,
                        width: BookCoverView.listSize.width,
                        height: BookCoverView.listSize.height,
                        cornerRadius: 6
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.name.isEmpty ? "未命名" : book.name)
                            .font(.headline)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if !book.author.isEmpty {
                            Text(book.author)
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                        }
                        if let kind = book.kind, !kind.isEmpty {
                            Text(kind)
                                .font(.caption)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                        }
                        if let latest = book.lastChapter, !latest.isEmpty {
                            Label(latest, systemImage: "clock")
                                .font(.caption)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                        }
                        HStack(spacing: 6) {
                            LegadoTag(originTag(for: book), systemImage: "square.stack.3d.up")
                            // 对齐 Android SearchAdapter 的 BadgeView：来源数量始终显示，
                            // 多源合并后的搜索结果能直接看出这条记录汇集了多少个书源。
                            Text("\(book.originCount)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(theme.accent))
                                .accessibilityLabel("\(book.originCount) 个来源")
                                .accessibilityIdentifier("search.originCount")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
            addButton(for: book)
        }
        .padding(12)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
    }

    @ViewBuilder
    private func addButton(for book: SearchBook) -> some View {
        if app.isOnBookshelf(book) {
            Label("已在", systemImage: "checkmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(theme.textSecondary)
                .labelStyle(.titleAndIcon)
        } else {
            Button {
                Task { await addToShelf(book) }
            } label: {
                Label("加入", systemImage: "plus")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(theme.accent)
            .controlSize(.small)
            .accessibilityLabel("加入书架")
        }
    }

    @ViewBuilder
    private var failedSourcesSection: some View {
        if model.failedOutcomes.isEmpty {
            ContentUnavailableView("没有失败的书源", systemImage: "checkmark.circle")
                .padding(.top, 24)
        } else {
            ForEach(model.failedOutcomes) { outcome in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(theme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(outcome.sourceName.isEmpty ? outcome.sourceUrl : outcome.sourceName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(outcome.durationMilliseconds) ms")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(theme.textSecondary)
                        }
                        Text(outcome.errorMessage ?? "未知错误")
                            .font(.caption)
                            .foregroundStyle(theme.textSecondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
            }
            if !model.isSearching {
                Button {
                    model.retryFailed(app: app)
                } label: {
                    Label("重试失败书源（\(model.failedOutcomes.count)）", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Explore content

    @ViewBuilder
    private var exploreContent: some View {
        if exploreSources.isEmpty {
            // 无可用发现书源时与书源管理/书架空态一致：原生分组 List 头行 + 原生导入/管理按钮行。
            List {
                if !model.history.isEmpty {
                    Section {
                        historySection
                            .legadoClearEmptyRow()
                    }
                }
                emptySourcesState
            }
            .legadoEmptyStateList(theme)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            if !model.history.isEmpty {
                                historySection
                                    .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
                            }
                            exploreBody
                                .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
                        }
                    } header: {
                        PinnedFilterHeader {
                            sourceChips
                            if !selectableKinds.isEmpty {
                                kindChips
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollToTop(when: exploreFilterScrollToken, position: $exploreScrollPosition)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("最近搜索")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Button("清除", role: .destructive) { Task { await model.clearHistory(app: app) } }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                    .legadoInlineDestructiveAction()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LegadoManageMetrics.chipSpacing) {
                    ForEach(model.history, id: \.self) { keyword in
                        LegadoManageChip(keyword, selected: false, systemImage: "clock.arrow.circlepath") {
                            model.submitSearch(keyword, app: app)
                        }
                    }
                }
            }
        }
    }

    private var emptySourcesState: some View {
        Group {
            Section {
                ContentUnavailableView {
                    Label("暂无可用的发现书源", systemImage: "square.grid.2x2")
                } description: {
                    Text("导入书源并启用带「发现」规则的书源后，可在此按分类浏览。")
                }
                .legadoClearEmptyRow()
            }
            Section {
                Button {
                    path.append(AppRoute.sourceList)
                } label: {
                    Label("管理书源", systemImage: "square.stack.3d.up")
                }
                Button {
                    Task { await importBundled() }
                } label: {
                    Label("导入内置示例书源", systemImage: "shippingbox")
                }
            }
        }
    }

    private var sourceChips: some View {
        ChipRow(
            items: exploreSources,
            title: { $0.bookSourceName.isEmpty ? "未命名书源" : $0.bookSourceName },
            isSelected: { model.selectedSourceUrl == $0.bookSourceUrl },
            horizontalContentInset: LegadoLayoutMetrics.contentHorizontalInset,
            onSelect: { source in
                guard model.selectedSourceUrl != source.bookSourceUrl else { return }
                isBatchSelecting = false
                selectedBookIDs.removeAll()
                model.selectSource(source, app: app)
            }
        )
    }

    private var selectableKinds: [ExploreKind] {
        model.kinds.filter { !($0.url ?? "").isEmpty }
    }

    private var kindChips: some View {
        ChipRow(
            items: selectableKinds,
            title: \.title,
            isSelected: { model.selectedKind?.id == $0.id },
            horizontalContentInset: LegadoLayoutMetrics.contentHorizontalInset,
            onSelect: { kind in
                isBatchSelecting = false
                selectedBookIDs.removeAll()
                model.selectKind(kind, app: app)
            }
        )
    }

    @ViewBuilder
    private var exploreBody: some View {
        if model.isLoading {
            VStack(spacing: 10) {
                ProgressView().tint(theme.accent)
                Text("正在加载…")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
        } else if let error = model.exploreError {
            LegadoLoadErrorView(message: error) {
                model.retryExplore(app: app)
            }
            .padding(.top, 32)
        } else if model.books.isEmpty {
            ContentUnavailableView {
                Label("该分类暂无内容", systemImage: "books.vertical")
            } description: {
                Text("可以切换分类或书源重试。")
            }
            .padding(.top, 32)
        } else {
            BookGridView {
                ForEach(model.books) { book in
                    exploreCard(book)
                }
            }
            exploreFooter
        }
    }

    @ViewBuilder
    private func exploreCard(_ book: SearchBook) -> some View {
        let onShelf = app.isOnBookshelf(book)
        let card = BookGridCard(
            urlString: book.coverUrl,
            title: book.name,
            author: book.author,
            isSelecting: isBatchSelecting,
            isSelected: isBatchSelecting && selectedBookIDs.contains(book.id),
            badge: {
                if onShelf {
                    Text("在架")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.accent.opacity(0.92), in: .capsule)
                        .padding(5)
                }
            },
            footer: {
                Text(book.name.isEmpty ? "未命名" : book.name)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !book.author.isEmpty {
                    Text(book.author)
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
            }
        )
        if isBatchSelecting {
            Button {
                toggleSelection(book)
            } label: {
                card
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: AppRoute.bookDetail(book.asBook(sourceType: sourceType(for: book)))) {
                card
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    Task { await addToShelf(book) }
                } label: {
                    Label("加入书架", systemImage: "plus.circle")
                }
                Button {
                    path.append(AppRoute.bookDetail(book.asBook(sourceType: sourceType(for: book))))
                } label: {
                    Label("查看详情", systemImage: "info.circle")
                }
            }
        }
    }

    @ViewBuilder
    private var exploreFooter: some View {
        if model.isLoadingMore {
            HStack(spacing: 8) {
                ProgressView()
                Text("正在加载更多…")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else if let error = model.loadMoreError {
            VStack(spacing: 8) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                Button("重试加载更多") {
                    model.loadMore(app: app)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
        } else if model.hasMore {
            Button {
                model.loadMore(app: app)
            } label: {
                Label("加载更多", systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .padding(.top, 4)
        } else {
            Text("没有更多了")
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
    }

    // MARK: - Actions

    private func sourceType(for book: SearchBook) -> Int {
        app.source(for: book.origin)?.bookSourceType.rawValue ?? 0
    }

    private func originTag(for book: SearchBook) -> String {
        // 来源数量由旁边的数字徽标单独展示（对齐 Android SearchAdapter），这里只放源名称。
        book.originName.isEmpty ? "未知来源" : book.originName
    }

    private func toggleSelection(_ book: SearchBook) {
        if selectedBookIDs.contains(book.id) {
            selectedBookIDs.remove(book.id)
        } else {
            selectedBookIDs.insert(book.id)
        }
    }

    private func addToShelf(_ book: SearchBook) async {
        do {
            _ = try await app.addToBookshelf(book)
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func addSelectedToShelf() async {
        isAddingBatch = true
        let selected = model.books.filter { selectedBookIDs.contains($0.id) }
        var added = 0
        var firstError: String?
        for book in selected {
            do {
                _ = try await app.addToBookshelf(book)
                added += 1
            } catch {
                if firstError == nil {
                    firstError = (error as? LegadoError)?.userMessage ?? error.localizedDescription
                }
            }
        }
        isAddingBatch = false
        isBatchSelecting = false
        selectedBookIDs.removeAll()
        if let firstError {
            alertMessage = "已加入 \(added) 本，\(selected.count - added) 本失败：\(firstError)"
        } else {
            alertMessage = "已加入书架 \(added) 本"
        }
    }

    private func importBundled() async {
        do {
            let result = try await app.importBundledSources()
            alertMessage = result.summary
        } catch {
            alertMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }
}

@MainActor
@Observable
final class ExploreBatchBridge {
    var isPresented = false
    var isAllSelected = false
    var selectedCount = 0
    var isAdding = false
    var onToggleSelectAll: @MainActor () -> Void = {}
    var onAddToShelf: @MainActor () -> Void = {}
}

/// 渲染在 RootTabView 的 .tabViewBottomAccessory 系统玻璃容器内：不自带背景，按钮语言对齐阅读附属条。
struct ExploreBatchBarContent: View {
    @Environment(\.legadoTheme) private var theme
    let bridge: ExploreBatchBridge

    var body: some View {
        HStack(spacing: LegadoAccessoryBarMetrics.rowSpacing) {
            Button(bridge.isAllSelected ? "取消全选" : "全选") {
                bridge.onToggleSelectAll()
            }
            .buttonStyle(.plain)
            .font(LegadoAccessoryBarMetrics.actionFont.weight(.semibold))
            .foregroundStyle(theme.accent)
            .frame(minHeight: LegadoAccessoryBarMetrics.minButtonHeight)
            .accessibilityIdentifier("explore.selectAll")

            Spacer(minLength: 8)

            Button {
                bridge.onAddToShelf()
            } label: {
                Group {
                    if bridge.isAdding {
                        ProgressView()
                            .tint(theme.accent)
                    } else {
                        Label("加入书架（\(bridge.selectedCount)）", systemImage: "plus.circle.fill")
                    }
                }
                .font(LegadoAccessoryBarMetrics.actionFont.weight(.medium))
                .foregroundStyle(theme.accent)
                .frame(minHeight: LegadoAccessoryBarMetrics.minButtonHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(bridge.isAdding || bridge.selectedCount == 0)
            .accessibilityIdentifier("explore.batchAdd")
        }
        .padding(.horizontal, LegadoAccessoryBarMetrics.horizontalPadding)
    }
}

#Preview {
    ExploreView(batchBridge: ExploreBatchBridge(), searchBridge: ExploreSearchBridge()).environment(AppEnvironment()).legadoTheme(.light)
}

/// 独立子视图：只有它观察 `model.query`，输入时不会把含书源 chips / 结果列表的 ExploreView body 一起标脏。
private struct SearchQueryResetObserver: View {
    let model: ExploreModel

    var body: some View {
        Color.clear
            .onChange(of: model.query) { _, _ in
                model.queryDidChange()
            }
    }
}

/// 独立子视图：只有它读取 `model.progress`，因此每秒 4 次的进度更新只重算这张卡片，
/// 不会把搜索摘要 / 16627 条结果列表所在的 ExploreView body 一起标脏。
private struct SearchProgressCard: View {
    let model: ExploreModel
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label(model.isRetrying ? "正在重试失败书源" : "正在搜索「\(model.submittedQuery)」", systemImage: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("取消") { model.cancelSearch() }
                        .font(.footnote)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                if let progress = model.progress {
                    ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                        .tint(theme.accent)
                    Text("已完成 \(progress.completed)/\(progress.total) 个书源 · 已找到 \(progress.found) 本"
                         + (progress.lastSourceName.isEmpty ? "" : " · 最近：\(progress.lastSourceName)"))
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(2)
                } else {
                    ProgressView().tint(theme.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
