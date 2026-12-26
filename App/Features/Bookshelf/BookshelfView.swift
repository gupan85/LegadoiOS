import SwiftUI
import UniformTypeIdentifiers
import LegadoCore
import LegadoReader
import LegadoUI

/// 书架布局：网格（按可用宽度自适应列数）与列表。
enum BookshelfLayout: String, CaseIterable, Identifiable {
    case grid, list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: "网格"
        case .list: "列表"
        }
    }

    var icon: String {
        switch self {
        case .grid: "square.grid.3x3"
        case .list: "list.bullet"
        }
    }
}

/// 书架排序方式。
enum BookshelfSort: String, CaseIterable, Identifiable {
    case manual, name, recentRead, recentUpdate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manual: "默认排序"
        case .name: "按书名"
        case .recentRead: "最近阅读"
        case .recentUpdate: "最近更新"
        }
    }
}

/// 书架分组筛选。
enum BookshelfGroupFilter: Hashable {
    case all
    case group(Int64)
}

/// 书架：网格/列表、分组筛选与新建/删除、排序、多选批量（移出/移动分组）、阅读进度、
/// 本地 TXT/EPUB 导入、书源入口；继续阅读入口由根视图底栏上方附属条提供。
struct BookshelfView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @Binding var path: NavigationPath
    let batchBridge: BookshelfBatchBridge

    @AppStorage("legado.bookshelf.layout") private var layoutRaw = BookshelfLayout.grid.rawValue
    @AppStorage("legado.bookshelf.sort") private var sortRaw = BookshelfSort.manual.rawValue
    /// 冷启动书架默认显示的分组：-1 表示「全部」，0 表示默认分组，>0 为自定义分组 groupId。
    @AppStorage("legado.bookshelf.defaultGroup") private var defaultGroupRaw = -1

    @State private var filter: BookshelfGroupFilter = .all
    @State private var didApplyDefaultGroup = false
    @State private var editMode: EditMode = .inactive
    @State private var selection = Set<String>()
    @State private var pendingDelete: [String] = []
    @State private var showDeleteConfirm = false
    @State private var alertMessage: String?

    @State private var showCreateGroup = false
    @State private var newGroupName = ""
    @State private var groupToDelete: BookGroup?

    @State private var isImportingBundled = false
    @State private var isImportingFile = false
    @State private var showFileImporter = false

    @ScaledMetric(relativeTo: .footnote) private var summaryTopSpacing: CGFloat = 4
    @ScaledMetric(relativeTo: .footnote) private var summaryBottomSpacing: CGFloat = 4

    /// 兼容历史存储值 grid2/grid3：除 list 外均按网格渲染，切换布局后即写回标准 rawValue。
    private var layout: BookshelfLayout {
        layoutRaw == BookshelfLayout.list.rawValue ? .list : .grid
    }
    private var sort: BookshelfSort { BookshelfSort(rawValue: sortRaw) ?? .manual }
    private var isUITestRun: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--uitest-reset") || args.contains("--uitest")
    }

    /// 与导入解析器共享支持扩展名白名单（txt/text、epub、pdf、mobi/prc、azw3/azw、umd），不额外放行泛文本格式。
    private static let importTypes: [UTType] = {
        var seen = Set<String>()
        return LocalBookImporter.supportedImportExtensions.compactMap { ext in
            guard let type = UTType(filenameExtension: ext), seen.insert(type.identifier).inserted else { return nil }
            return type
        }
    }()

    // MARK: - Body

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .top) {
                theme.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    if !app.books.isEmpty {
                        groupBar
                    }
                    if !visibleBooks.isEmpty {
                        summaryBar
                    }
                    content
                }
            }
            .navigationTitle("书架")
            .navigationDestination(for: AppRoute.self) { route in
                AppRouteView(route: route)
            }
            .toolbar { toolbarContent }
            .task {
                wireBatchBridge()
            }
            .onChange(of: editMode.isEditing, initial: true) { _, _ in syncBatchBridge() }
            .onChange(of: selection) { _, _ in syncBatchBridge() }
            .onChange(of: visibleBooks.map(\.bookUrl)) { _, _ in syncBatchBridge() }
            .onChange(of: app.bookGroups) { _, _ in syncBatchBridge() }
            .onChange(of: app.books.isEmpty) { _, isEmpty in
                // 编辑中把书全部移出时退出编辑，避免留下无入口退出、残留勾选的隐形编辑态。
                if isEmpty, editMode.isEditing {
                    editMode = .inactive
                    selection.removeAll()
                }
            }
            .overlay {
                if isImportingFile {
                    importingOverlay
                }
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .alert("新建分组", isPresented: $showCreateGroup) {
                TextField("分组名称", text: $newGroupName)
                Button("创建") { Task { await createGroup() } }
                Button("取消", role: .cancel) { newGroupName = "" }
            } message: {
                Text("创建后可将书籍移动到该分组")
            }
            .alert("移出书架", isPresented: $showDeleteConfirm) {
                Button("移出 \(pendingDelete.count) 本", role: .destructive) {
                    Task { await removeBooks(pendingDelete) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(deleteConfirmMessage)
            }
            .alert(
                "删除分组",
                isPresented: Binding(get: { groupToDelete != nil }, set: { if !$0 { groupToDelete = nil } }),
            ) {
                if let group = groupToDelete {
                    Button("删除分组「\(group.groupName)」", role: .destructive) {
                        Task { await deleteGroup(group) }
                    }
                }
                Button("取消", role: .cancel) { groupToDelete = nil }
            } message: {
                Text("分组内的书籍会移回默认分组，不会删除书籍。")
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: Self.importTypes,
                allowsMultipleSelection: false
            ) { result in
                handleImportSelection(result)
            }
            .onChange(of: app.bookGroups) { _, groups in
                if case .group(let id) = filter, id != 0, !groups.contains(where: { $0.groupId == id }) {
                    filter = .all
                }
                if defaultGroupRaw > 0, !groups.contains(where: { $0.groupId == Int64(defaultGroupRaw) }) {
                    defaultGroupRaw = -1
                }
                applyDefaultGroupIfNeeded()
            }
            .onChange(of: app.hasBootstrapped, initial: true) { _, _ in
                applyDefaultGroupIfNeeded()
            }
            .task { await app.bootstrap() }
            .task { await app.refreshBooks() }
        }
        .environment(\.editMode, $editMode)
    }

    // MARK: - Default group on cold launch

    /// 冷启动只应用一次默认显示分组；本次会话内用户手动切分组后，切 Tab/返回均保留当前选择。
    private func applyDefaultGroupIfNeeded() {
        guard !didApplyDefaultGroup else { return }
        if defaultGroupRaw == -1 {
            didApplyDefaultGroup = true
            return
        }
        if defaultGroupRaw == 0 {
            filter = .group(0)
            didApplyDefaultGroup = true
            return
        }
        // 自定义分组要等首屏数据加载完成后再判定，避免启动瞬间把尚未加载的分组误判为已删除。
        guard app.hasBootstrapped else { return }
        let id = Int64(defaultGroupRaw)
        if app.bookGroups.contains(where: { $0.groupId == id }) {
            filter = .group(id)
        } else {
            defaultGroupRaw = -1
        }
        didApplyDefaultGroup = true
    }

    // MARK: - Derived data

    private var sortedGroups: [BookGroup] {
        app.bookGroups.sorted {
            $0.order != $1.order ? $0.order < $1.order : $0.groupId < $1.groupId
        }
    }

    private var visibleBooks: [Book] {
        var list = app.books
        if case .group(let id) = filter {
            list = list.filter { $0.group == id }
        }
        switch sort {
        case .manual:
            list.sort {
                if $0.order != $1.order { return $0.order < $1.order }
                return $0.name.localizedCompare($1.name) == .orderedAscending
            }
        case .name:
            list.sort { $0.name.localizedCompare($1.name) == .orderedAscending }
        case .recentRead:
            list.sort {
                if $0.durChapterTime != $1.durChapterTime { return $0.durChapterTime > $1.durChapterTime }
                return $0.name.localizedCompare($1.name) == .orderedAscending
            }
        case .recentUpdate:
            list.sort {
                let l = max($0.latestChapterTime, $0.lastCheckTime)
                let r = max($1.latestChapterTime, $1.lastCheckTime)
                if l != r { return l > r }
                return $0.name.localizedCompare($1.name) == .orderedAscending
            }
        }
        return list
    }

    // MARK: - Group bar

    private var groupBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                groupChip(title: "全部", count: app.books.count, selected: filter == .all) {
                    filter = .all
                }
                .accessibilityIdentifier("bookshelf.group.all")
                if !app.bookGroups.isEmpty {
                    groupChip(
                        title: "默认",
                        count: app.books.filter { $0.group == 0 }.count,
                        selected: filter == .group(0)
                    ) {
                        filter = .group(0)
                    }
                    .accessibilityIdentifier("bookshelf.group.0")
                    ForEach(sortedGroups) { group in
                        groupChip(
                            title: group.groupName,
                            count: app.books.filter { $0.group == group.groupId }.count,
                            selected: filter == .group(group.groupId)
                        ) {
                            filter = .group(group.groupId)
                        }
                        .accessibilityIdentifier("bookshelf.group.\(group.groupId)")
                        .contextMenu {
                            Button(role: .destructive) {
                                groupToDelete = group
                            } label: {
                                Label("删除分组", systemImage: "trash")
                            }
                            .legadoDestructiveAction()
                        }
                    }
                }
                Button {
                    newGroupName = ""
                    showCreateGroup = true
                } label: {
                    Label("新建分组", systemImage: "plus")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundStyle(theme.accent)
                        .background(theme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(theme.separator, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bookshelf.group.new")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func groupChip(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .lineLimit(1)
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .opacity(0.7)
            }
            .font(.caption.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(selected ? Color.white : theme.textPrimary)
            .background(selected ? theme.accent : theme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.clear : theme.separator, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Summary

    private var summaryBar: some View {
        Text("共 \(visibleBooks.count) 本藏书 · 书源 \(app.bookSourceCount) 个")
            .font(.caption)
            .foregroundStyle(theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, summaryTopSpacing)
            .padding(.bottom, summaryBottomSpacing)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if app.books.isEmpty {
            emptyState
        } else if visibleBooks.isEmpty {
            ScrollView {
                ContentUnavailableView {
                    Label("该分组还没有书", systemImage: "folder")
                } description: {
                    Text("切换到「全部」，或在编辑模式下把书移动到这个分组。")
                }
                .padding(.top, 56)
            }
            .refreshable { await app.refreshBooks() }
        } else if layout == .list {
            listContent
        } else {
            gridContent
        }
    }

    private var gridContent: some View {
        ScrollView {
            BookGridView {
                ForEach(visibleBooks) { book in
                    bookCard(book)
                }
            }
            .padding(.horizontal, BookGridMetrics.spacing)
            .padding(.bottom, 28)
        }
        .refreshable { await app.refreshBooks() }
    }

    private var listContent: some View {
        List {
            Section {
                ForEach(visibleBooks.indices, id: \.self) { index in
                    let book = visibleBooks[index]
                    Button {
                        handleBookTap(book)
                    } label: {
                        BookRow(
                            book: book,
                            isEditing: editMode.isEditing,
                            isSelected: selection.contains(book.bookUrl),
                            showsSeparator: index < visibleBooks.count - 1
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(theme.background)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("bookshelf.book.\(book.name)")
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDelete = [book.bookUrl]
                            showDeleteConfirm = true
                        } label: {
                            Label("移除", systemImage: "trash")
                        }
                        .legadoDestructiveAction()
                        Button {
                            path.append(AppRoute.toc(book))
                        } label: {
                            Label("目录", systemImage: "list.bullet.indent")
                        }
                        .tint(.indigo)
                    }
                    .contextMenu { bookMenu(book) }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await app.refreshBooks() }
    }

    // MARK: - Grid card

    private func bookCard(_ book: Book) -> some View {
        let selected = selection.contains(book.bookUrl)
        return Button {
            handleBookTap(book)
        } label: {
            BookGridCard(
                urlString: book.displayCover,
                title: book.name,
                author: book.author,
                isSelecting: editMode.isEditing,
                isSelected: selected
            ) {
                Text(book.name.isEmpty ? "未命名书籍" : book.name)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Text(cardSubtitle(book))
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let percent = book.readingProgressPercent {
                        Text("已读 \(percent)")
                            .font(.caption2)
                            .foregroundStyle(book.durChapterTitle?.isEmpty == false ? theme.accent : theme.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { bookMenu(book) }
        .accessibilityIdentifier("bookshelf.book.\(book.name)")
    }

    // MARK: - Progress

    /// 网格卡片副标题：本地书显示格式徽标 + 作者（PDF/EPUB/MOBI/AZW3/UMD/TXT）。
    private func cardSubtitle(_ book: Book) -> String {
        let badge = LocalBookImporter.badge(for: book)
        let author = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (badge, author.isEmpty) {
        case let (badge?, false): return "\(badge) · \(author)"
        case let (badge?, true): return badge
        case (nil, false): return author
        case (nil, true): return book.originName.isEmpty ? "未知来源" : book.originName
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let error = app.storeError {
                    LegadoGlassCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("数据库打开失败", systemImage: "exclamationmark.triangle")
                                .font(.headline)
                                .foregroundStyle(theme.accent)
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                WelcomeBanner {
                    path.append(AppRoute.welcome)
                }
                ContentUnavailableView {
                    Label("书架还是空的", systemImage: "books.vertical")
                } description: {
                    Text("导入本地 TXT/EPUB/PDF/MOBI/AZW3/UMD 书籍，或导入书源后从「发现」搜索想读的书并加入书架。")
                } actions: {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("导入本地书籍（TXT/EPUB/PDF/MOBI/UMD）", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                    .accessibilityIdentifier("bookshelf.empty.importLocal")

                    if isUITestRun {
                        Button {
                            Task { await importFormatSamples() }
                        } label: {
                            Label("导入格式样书", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("bookshelf.empty.importFormats")

                        Button {
                            Task { await importTestSample() }
                        } label: {
                            Label("导入测试书", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("bookshelf.empty.importSample")
                    }

                    HStack(spacing: 12) {
                        Button("管理书源") {
                            path.append(AppRoute.sourceList)
                        }
                        .buttonStyle(.bordered)
                        Button {
                            Task { await importBundled() }
                        } label: {
                            if isImportingBundled {
                                ProgressView()
                            } else {
                                Text("导入内置书源")
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isImportingBundled)
                    }
                }
                .padding(.top, 40)

                LegadoGlassCard {
                    HStack(spacing: 20) {
                        StatBadge(title: "藏书", value: "\(app.bookCount)", systemImage: "book.closed")
                        Divider().frame(height: 32)
                        StatBadge(title: "书源", value: "\(app.bookSourceCount)", systemImage: "square.stack.3d.up")
                        Divider().frame(height: 32)
                        StatBadge(title: "分组", value: "\(app.bookGroups.count)", systemImage: "folder")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    private var importingOverlay: some View {
        ZStack {
            Color.black.opacity(0.2).ignoresSafeArea()
            VStack(spacing: 10) {
                ProgressView()
                Text("正在导入…")
                    .font(.footnote)
                    .foregroundStyle(theme.textPrimary)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
        }
        .accessibilityIdentifier("bookshelf.importing")
    }

    // MARK: - Toolbar / batch bar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if !app.books.isEmpty {
                Button {
                    withAnimation(.snappy) {
                        editMode = editMode.isEditing ? .inactive : .active
                        if !editMode.isEditing { selection.removeAll() }
                    }
                } label: {
                    // 用图标形式：在 iPhone Duo 右侧竖向栏中图标项才会迁入，纯文本会留在顶部横向栏。
                    Label(editMode.isEditing ? "完成" : "编辑", systemImage: editMode.isEditing ? "checkmark" : "pencil")
                }
                .accessibilityIdentifier("bookshelf.edit")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    showFileImporter = true
                } label: {
                    Label("导入本地书籍", systemImage: "square.and.arrow.down")
                }
                if isUITestRun {
                    Button {
                        Task { await importFormatSamples() }
                    } label: {
                        Label("导入格式样书", systemImage: "doc.on.doc")
                    }
                    Button {
                        Task { await importTestSample() }
                    } label: {
                        Label("导入测试书", systemImage: "wand.and.stars")
                    }
                }
                Divider()
                Menu {
                    ForEach(BookshelfLayout.allCases) { option in
                        Button {
                            layoutRaw = option.rawValue
                        } label: {
                            Label(option.title, systemImage: layout == option ? "checkmark" : option.icon)
                        }
                    }
                } label: {
                    Label("布局", systemImage: "square.grid.2x2")
                }
                Menu {
                    ForEach(BookshelfSort.allCases) { option in
                        Button {
                            sortRaw = option.rawValue
                        } label: {
                            Label(option.title, systemImage: sort == option ? "checkmark" : "arrow.up.arrow.down")
                        }
                    }
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                }
                Menu {
                    Button {
                        defaultGroupRaw = -1
                    } label: {
                        Label("全部", systemImage: defaultGroupRaw == -1 ? "checkmark" : "books.vertical")
                    }
                    Button {
                        defaultGroupRaw = 0
                    } label: {
                        Label("默认分组", systemImage: defaultGroupRaw == 0 ? "checkmark" : "folder")
                    }
                    ForEach(sortedGroups) { group in
                        Button {
                            defaultGroupRaw = Int(group.groupId)
                        } label: {
                            Label(group.groupName, systemImage: defaultGroupRaw == Int(group.groupId) ? "checkmark" : "folder")
                        }
                    }
                } label: {
                    Label("默认显示分组", systemImage: "house")
                }
                Divider()
                Button {
                    path.append(AppRoute.sourceList)
                } label: {
                    Label("书源管理", systemImage: "square.stack.3d.up")
                }
                Button {
                    Task { await importBundled() }
                } label: {
                    Label("导入内置书源", systemImage: "shippingbox")
                }
                Button {
                    Task { await app.refreshBooks() }
                } label: {
                    Label("刷新书架", systemImage: "arrow.clockwise")
                }
            } label: {
                Label("更多", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("bookshelf.more")
        }
    }

    // MARK: - Bottom accessory bridge

    private func wireBatchBridge() {
        batchBridge.onToggleSelectAll = {
            toggleSelectAll()
        }
        batchBridge.onMoveToGroup = { groupId in
            Task { await moveSelection(to: groupId) }
        }
        batchBridge.onRemoveSelected = {
            pendingDelete = Array(selection)
            showDeleteConfirm = true
        }
    }

    private func syncBatchBridge() {
        batchBridge.isPresented = editMode.isEditing
        batchBridge.isAllSelected = isAllVisibleSelected
        batchBridge.selectedCount = selection.count
        batchBridge.groups = sortedGroups
    }

    // MARK: - Context menu

    @ViewBuilder
    private func bookMenu(_ book: Book) -> some View {
        Button {
            app.openReader(book)
        } label: {
            Label(book.durChapterTime > 0 ? "继续阅读" : "开始阅读", systemImage: "book")
        }
        Button {
            path.append(AppRoute.bookDetail(book))
        } label: {
            Label("书籍详情", systemImage: "info.circle")
        }
        Button {
            path.append(AppRoute.toc(book))
        } label: {
            Label("查看目录", systemImage: "list.bullet.indent")
        }
        Menu {
            Button("默认分组") {
                Task { await moveBooks([book.bookUrl], to: 0) }
            }
            ForEach(sortedGroups) { group in
                Button(group.groupName) {
                    Task { await moveBooks([book.bookUrl], to: group.groupId) }
                }
            }
        } label: {
            Label("移动到分组", systemImage: "folder")
        }
        Divider()
        Button(role: .destructive) {
            pendingDelete = [book.bookUrl]
            showDeleteConfirm = true
        } label: {
            Label("移出书架", systemImage: "trash")
        }
        .legadoDestructiveAction()
    }

    // MARK: - Actions

    private func handleBookTap(_ book: Book) {
        if editMode.isEditing {
            toggleSelection(book)
        } else {
            app.openReader(book)
        }
    }

    private func toggleSelection(_ book: Book) {
        if selection.contains(book.bookUrl) {
            selection.remove(book.bookUrl)
        } else {
            selection.insert(book.bookUrl)
        }
    }

    /// 当前可见分组是否已全部选中（支持跨分组累积勾选，与 toggleSelectAll 共用同一判断）。
    private var isAllVisibleSelected: Bool {
        let visible = Set(visibleBooks.map(\.bookUrl))
        return !visible.isEmpty && selection.isSuperset(of: visible)
    }

    private func toggleSelectAll() {
        let visible = Set(visibleBooks.map(\.bookUrl))
        if isAllVisibleSelected {
            selection.subtract(visible)
        } else {
            selection.formUnion(visible)
        }
    }

    private var deleteConfirmMessage: String {
        let names = pendingDelete.compactMap { url in app.books.first(where: { $0.bookUrl == url })?.name }
        let prefix: String
        if names.count == 1 {
            prefix = "将《\(names[0])》移出书架。"
        } else {
            prefix = "将选中的 \(pendingDelete.count) 本书移出书架。"
        }
        return prefix + "仅从书架移除并清理阅读记录，本地导入的书会同时删除本地文件，不会删除书源。"
    }

    private func removeBooks(_ urls: [String]) async {
        guard !urls.isEmpty else { return }
        do {
            try await app.removeBooks(urls)
            selection.subtract(urls)
            pendingDelete = []
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func moveSelection(to groupId: Int64) async {
        let urls = Array(selection)
        guard !urls.isEmpty else { return }
        await moveBooks(urls, to: groupId)
        selection.removeAll()
        editMode = .inactive
    }

    private func moveBooks(_ urls: [String], to groupId: Int64) async {
        do {
            try await app.moveBooks(urls, toGroup: groupId)
            let name = groupId == 0 ? "默认分组" : (app.bookGroups.first(where: { $0.groupId == groupId })?.groupName ?? "分组")
            alertMessage = "已移动 \(urls.count) 本到「\(name)」"
        } catch {
            alertMessage = "移动失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }

    private func createGroup() async {
        let name = newGroupName
        newGroupName = ""
        do {
            let group = try await app.createBookGroup(name: name)
            alertMessage = "已创建分组「\(group.groupName)」"
        } catch {
            alertMessage = "创建失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }

    private func deleteGroup(_ group: BookGroup) async {
        groupToDelete = nil
        do {
            try await app.deleteBookGroup(group.groupId)
        } catch {
            alertMessage = "删除失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }

    private func importBundled() async {
        isImportingBundled = true
        defer { isImportingBundled = false }
        do {
            let result = try await app.importBundledSources()
            alertMessage = result.summary
        } catch {
            alertMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }

    // MARK: - Local import

    private func handleImportSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            alertMessage = "选择文件失败：\(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            Task { await importFile(at: url) }
        }
    }

    private func importFile(at url: URL) async {
        isImportingFile = true
        defer { isImportingFile = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty else {
                alertMessage = "导入失败：文件内容为空"
                return
            }
            let book = try await app.importLocalBook(data: data, fileName: url.lastPathComponent)
            alertMessage = LocalBookImporter.importSummary(for: book)
        } catch {
            alertMessage = "导入失败：\(importErrorMessage(error))"
        }
    }

    private func importTestSample() async {
        isImportingFile = true
        defer { isImportingFile = false }
        do {
            let text = LocalBookImporter.uiTestSampleText()
            let book = try await app.importLocalBook(data: Data(text.utf8), fileName: "测试样书.txt")
            alertMessage = LocalBookImporter.importSummary(for: book)
        } catch {
            alertMessage = "导入测试书失败：\(importErrorMessage(error))"
        }
    }

    /// UI 自动化测试专用：导入内存合成的 PDF/EPUB/MOBI/UMD 样书（走统一导入链路）。
    private func importFormatSamples() async {
        isImportingFile = true
        defer { isImportingFile = false }
        do {
            var imported: [Book] = []
            for sample in LocalBookFixtures.allSamples() {
                imported.append(try await app.importLocalBook(data: sample.data, fileName: sample.fileName))
            }
            let names = imported.map { $0.name }.joined(separator: "、")
            alertMessage = "已导入 \(imported.count) 本样书：\(names)"
        } catch {
            alertMessage = "导入格式样书失败：\(importErrorMessage(error))"
        }
    }

    private func importErrorMessage(_ error: Error) -> String {
        if let error = error as? LocalBookParseError { return error.errorDescription ?? "\(error)" }
        if let error = error as? LegadoError { return error.userMessage }
        return error.localizedDescription
    }
}

// MARK: - List row

private struct BookRow: View {
    @Environment(\.legadoTheme) private var theme
    let book: Book
    var isEditing = false
    var isSelected = false
    let showsSeparator: Bool

    /// 文字块（书名顶部 → 标签胶囊底部）的实测高度；封面高度跟随它、宽度按 3:4 推出。
    @State private var textBlockHeight: CGFloat = 72

    var body: some View {
        let coverWidth = textBlockHeight * BookCoverView.aspectRatio
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                if isEditing {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? theme.accent : theme.textSecondary)
                        .frame(width: 24, height: textBlockHeight)
                }
                BookCoverView(
                    urlString: book.displayCover,
                    title: book.name,
                    author: book.author,
                    width: coverWidth,
                    height: textBlockHeight,
                    cornerRadius: 6
                )
                .accessibilityIdentifier("bookshelf.rowCover.\(book.name)")
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.name.isEmpty ? "未命名书籍" : book.name)
                        .font(.headline)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        if !book.author.isEmpty {
                            Text(book.author)
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                        Spacer(minLength: 8)
                        if let reading = book.durChapterTitle, !reading.isEmpty {
                            HStack(spacing: 4) {
                                Text("读到：\(reading)")
                                    .lineLimit(1)
                                Image(systemName: "bookmark.fill")
                            }
                            .font(.footnote)
                            .foregroundStyle(theme.accent)
                        } else if let latest = book.latestChapterTitle, !latest.isEmpty {
                            Text(latest)
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    HStack(spacing: 6) {
                        if let percent = book.readingProgressPercent {
                            LegadoTag("已读 \(percent)", systemImage: "chart.bar.fill")
                        }
                        if let format = LocalBookImporter.badge(for: book) {
                            LegadoTag(format, systemImage: "doc")
                        }
                        LegadoTag(book.originName.isEmpty ? "未知来源" : book.originName, systemImage: "square.stack.3d.up")
                        if let words = book.wordCount, !words.isEmpty {
                            LegadoTag(words, systemImage: "textformat.size")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { _, newHeight in
                    if newHeight > 0, abs(newHeight - textBlockHeight) > 0.1 {
                        textBlockHeight = newHeight
                    }
                }
            }
            .padding(.vertical, 4)
            if showsSeparator {
                Rectangle()
                    .fill(theme.separator.opacity(0.6))
                    .frame(height: 0.5)
                    .padding(.top, 4)
            }
        }
        .contentShape(Rectangle())
    }
}

private struct StatBadge: View {
    let title: String
    let value: String
    let systemImage: String
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.subheadline)
                .foregroundStyle(theme.primary)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(theme.textPrimary)
            Text(title)
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }
}

@MainActor
@Observable
final class BookshelfBatchBridge {
    var isPresented = false
    var isAllSelected = false
    var selectedCount = 0
    var groups: [BookGroup] = []
    var onToggleSelectAll: @MainActor () -> Void = {}
    var onMoveToGroup: @MainActor (Int64) -> Void = { _ in }
    var onRemoveSelected: @MainActor () -> Void = {}
}

/// 渲染在 RootTabView 的 .tabViewBottomAccessory 系统玻璃容器内的书架 S3 批量条（不自带背景）。
struct BookshelfBatchBarContent: View {
    @Environment(\.legadoTheme) private var theme
    let bridge: BookshelfBatchBridge

    var body: some View {
        HStack(spacing: 10) {
            Button(bridge.isAllSelected ? "取消全选" : "全选") {
                bridge.onToggleSelectAll()
            }
            .buttonStyle(.plain)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(theme.accent)
            .lineLimit(1)
            .frame(minHeight: 44)
            .accessibilityIdentifier("bookshelf.selectAll")

            Text("已选 \(bridge.selectedCount) 本")
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
                .fixedSize()

            Spacer(minLength: 8)

            Menu {
                Button("默认分组") { bridge.onMoveToGroup(0) }
                ForEach(bridge.groups) { group in
                    Button(group.groupName) { bridge.onMoveToGroup(group.groupId) }
                }
            } label: {
                Label("移动", systemImage: "folder")
                    .font(.footnote.weight(.medium))
                    .frame(minHeight: 44)
            }
            .tint(theme.accent)
            .disabled(bridge.selectedCount == 0)
            .accessibilityIdentifier("bookshelf.moveMenu")

            Button {
                bridge.onRemoveSelected()
            } label: {
                Image(systemName: "trash")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.red.opacity(bridge.selectedCount > 0 ? 1 : 0.35))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(bridge.selectedCount == 0)
            .accessibilityLabel("移出")
            .accessibilityIdentifier("bookshelf.removeSelected")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
    }
}

#Preview {
    BookshelfView(path: .constant(NavigationPath()), batchBridge: BookshelfBatchBridge())
        .environment(AppEnvironment())
        .legadoTheme(.light)
}
