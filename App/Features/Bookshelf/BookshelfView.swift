import SwiftUI
import UniformTypeIdentifiers
import LegadoCore
import LegadoReader
import LegadoUI

/// 书架布局：网格（2/3 列）与列表。
enum BookshelfLayout: String, CaseIterable, Identifiable {
    case grid3, grid2, list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid3: "网格 3 列"
        case .grid2: "网格 2 列"
        case .list: "列表"
        }
    }

    var icon: String {
        switch self {
        case .grid3: "square.grid.3x3"
        case .grid2: "square.grid.2x2"
        case .list: "list.bullet"
        }
    }

    var columns: Int {
        switch self {
        case .grid3: 3
        case .grid2: 2
        case .list: 1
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

/// 书架：网格/列表、分组筛选与新建/删除、排序、多选批量（移出/移动分组）、进度与继续阅读、
/// 本地 TXT/EPUB 导入、书源入口。
struct BookshelfView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @Binding var path: NavigationPath

    @AppStorage("legado.bookshelf.layout") private var layoutRaw = BookshelfLayout.grid3.rawValue
    @AppStorage("legado.bookshelf.sort") private var sortRaw = BookshelfSort.manual.rawValue

    @State private var filter: BookshelfGroupFilter = .all
    @State private var editMode: EditMode = .inactive
    @State private var selection = Set<String>()
    @State private var pendingDelete: [String] = []
    @State private var showDeleteConfirm = false
    /// 单本书移出书架时的确认 popover（锚定在对应书籍上；批量移出仍用底部确认框）。
    @State private var deletePopoverBookURL: String?
    @State private var deleteAnchorPoint: CGPoint?
    @State private var rowAnchorCache = AnchoredPopoverRowCache()
    @State private var alertMessage: String?

    @State private var showCreateGroup = false
    @State private var newGroupName = ""
    @State private var groupToDelete: BookGroup?
    @State private var groupDeleteAnchorPoint: CGPoint?
    @State private var groupAnchorCache = AnchoredPopoverRowCache()

    @State private var isImportingBundled = false
    @State private var isImportingFile = false
    @State private var showFileImporter = false

    private var layout: BookshelfLayout { BookshelfLayout(rawValue: layoutRaw) ?? .grid3 }
    private var sort: BookshelfSort { BookshelfSort(rawValue: sortRaw) ?? .manual }
    private var isUITestRun: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--uitest-reset") || args.contains("--uitest")
    }

    private static let importTypes: [UTType] = {
        var types: [UTType] = [.plainText, .text, .pdf]
        for ext in ["epub", "mobi", "azw3", "azw", "prc", "umd"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }()

    // MARK: - Body

    var body: some View {
        GeometryReader { geometry in
            bookshelfContent(geometry: geometry)
        }
        .coordinateSpace(name: "bookshelf")
    }

    private func bookshelfContent(geometry: GeometryProxy) -> some View {
        let placement = AnchoredPopoverPlacement(midPoint: deleteAnchorPoint, in: geometry.size)
        return NavigationStack(path: $path) {
            ZStack(alignment: .top) {
                theme.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    if !app.books.isEmpty {
                        groupBar
                    }
                    content
                }
            }
            .navigationTitle("书架")
            .navigationDestination(for: AppRoute.self) { route in
                AppRouteView(route: route)
            }
            .toolbar { toolbarContent }
            .safeAreaInset(edge: .bottom) {
                if editMode.isEditing, !app.books.isEmpty {
                    batchBar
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
            .confirmationDialog("移出书架", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("移出 \(pendingDelete.count) 本", role: .destructive) {
                    Task { await removeBooks(pendingDelete) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("仅从书架移除并清理阅读记录，本地导入的书会同时删除本地文件，不会删除书源。")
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
            }
            .task { await app.bootstrap() }
            .task { await app.refreshBooks() }
        }
        .environment(\.editMode, $editMode)
        .popover(
            isPresented: deletePopoverPresented,
            attachmentAnchor: placement.anchor,
            arrowEdge: placement.arrowEdge
        ) {
            if let book = app.books.first(where: { $0.bookUrl == deletePopoverBookURL }) {
                DeleteBookPopover(
                    bookName: book.name,
                    count: 1,
                    onCancel: dismissDeletePopover,
                    onConfirm: { confirmDeleteBook() }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
        .popover(
            isPresented: groupDeletePresented,
            attachmentAnchor: AnchoredPopoverPlacement(midPoint: groupDeleteAnchorPoint, in: geometry.size).anchor,
            arrowEdge: AnchoredPopoverPlacement(midPoint: groupDeleteAnchorPoint, in: geometry.size).arrowEdge
        ) {
            if let group = groupToDelete {
                AnchoredConfirmPopover(
                    title: "删除分组",
                    subject: group.groupName,
                    message: "分组内的书籍会移回默认分组，不会删除书籍。",
                    confirmTitle: "删除分组「\(group.groupName)」",
                    onCancel: { groupDeleteAnchorPoint = nil; groupToDelete = nil },
                    onConfirm: {
                        groupDeleteAnchorPoint = nil
                        Task { await deleteGroup(group) }
                    }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
    }

    private var groupDeletePresented: Binding<Bool> {
        Binding(
            get: { groupToDelete != nil },
            set: { isPresented in
                if !isPresented {
                    groupToDelete = nil
                    groupDeleteAnchorPoint = nil
                }
            }
        )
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

    private var continueReadingBook: Book? {
        app.books.filter { $0.durChapterTime > 0 }.max { $0.durChapterTime < $1.durChapterTime }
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
                        .anchoredPopoverRow("group-\(group.groupId)", in: "bookshelf", cache: groupAnchorCache)
                        .contextMenu {
                            Button(role: .destructive) {
                                groupDeleteAnchorPoint = groupAnchorCache["group-\(group.groupId)"]
                                groupToDelete = group
                            } label: {
                                Label("删除分组", systemImage: "trash")
                            }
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
            VStack(spacing: 16) {
                if let book = continueReadingBook, filter == .all, !editMode.isEditing {
                    continueCard(book)
                        .padding(.horizontal, 16)
                }
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: layout.columns),
                    spacing: 18
                ) {
                    ForEach(visibleBooks) { book in
                        bookCard(book)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.top, 4)
            .padding(.bottom, 28)
        }
        .refreshable { await app.refreshBooks() }
    }

    private var listContent: some View {
        List {
            if let book = continueReadingBook, filter == .all, !editMode.isEditing {
                Section {
                    continueCard(book)
                        .listRowBackground(theme.background)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                }
            }
            Section {
                ForEach(visibleBooks) { book in
                    Button {
                        handleBookTap(book)
                    } label: {
                        BookRow(book: book, isEditing: editMode.isEditing, isSelected: selection.contains(book.bookUrl))
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(theme.background)
                    .accessibilityIdentifier("bookshelf.book.\(book.name)")
                    .anchoredPopoverRow(book.bookUrl, in: "bookshelf", cache: rowAnchorCache)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDelete = [book.bookUrl]
                            deleteAnchorPoint = rowAnchorCache[book.bookUrl]
                            deletePopoverBookURL = book.bookUrl
                        } label: {
                            Label("移除", systemImage: "trash")
                        }
                        Button {
                            path.append(AppRoute.toc(book))
                        } label: {
                            Label("目录", systemImage: "list.bullet.indent")
                        }
                        .tint(.indigo)
                    }
                    .contextMenu { bookMenu(book) }
                }
            } header: {
                Text("共 \(visibleBooks.count) 本藏书 · 书源 \(app.bookSourceCount) 个")
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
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
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    BookCoverView(
                        urlString: book.displayCover,
                        height: layout == .grid2 ? 220 : 146,
                        cornerRadius: 10
                    )
                    .overlay(alignment: .bottom) {
                        progressStrip(book)
                    }
                    if editMode.isEditing {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(selected ? theme.accent : Color.white.opacity(0.9), selected ? Color.white : Color.black.opacity(0.35))
                            .padding(6)
                            .background(Circle().fill(selected ? theme.accent : Color.black.opacity(0.25)).padding(4))
                            .padding(4)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? theme.accent : Color.clear, lineWidth: 2)
                )
                Text(book.name.isEmpty ? "未命名书籍" : book.name)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(cardSubtitle(book))
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                if let line = progressText(book) {
                    Text(line)
                        .font(.caption2)
                        .foregroundStyle(book.durChapterTitle?.isEmpty == false ? theme.accent : theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { bookMenu(book) }
        .accessibilityIdentifier("bookshelf.book.\(book.name)")
        .anchoredPopoverRow(book.bookUrl, in: "bookshelf", cache: rowAnchorCache)
    }

    // MARK: - Continue card

    private func continueCard(_ book: Book) -> some View {
        Button {
            app.openReader(book)
        } label: {
            HStack(spacing: 12) {
                BookCoverView(urlString: book.displayCover, width: 46, height: 62, cornerRadius: 6)
                VStack(alignment: .leading, spacing: 4) {
                    Text("继续阅读")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                    Text(book.name.isEmpty ? "未命名书籍" : book.name)
                        .font(.headline)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Text(progressDetailText(book))
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                    progressBar(book)
                }
                Spacer(minLength: 6)
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(theme.accent)
            }
            .padding(12)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(theme.separator, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bookshelf.continue")
    }

    // MARK: - Progress

    /// 网格卡片副标题：本地书显示格式徽标 + 作者（PDF/EPUB/MOBI/AZW3/UMD/TXT）。
    private func cardSubtitle(_ book: Book) -> String {
        let badge = LocalBookImporter.badge(for: book)
        let author = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (badge, author.isEmpty) {
        case let (badge?, false): return "\(badge) · \(author)"
        case let (badge?, true): return badge
        case let (nil, false): return author
        case let (nil, true): return book.originName.isEmpty ? "未知来源" : book.originName
        }
    }

    private func progressFraction(_ book: Book) -> Double? {
        guard book.durChapterTime > 0 || book.durChapterIndex > 0 else { return nil }
        guard book.totalChapterNum > 0 else { return nil }
        let current = Double(min(max(0, book.durChapterIndex), book.totalChapterNum - 1))
        return min(1, max(0.02, (current + 1) / Double(book.totalChapterNum)))
    }

    private func progressPercent(_ book: Book) -> String? {
        guard let fraction = progressFraction(book) else { return nil }
        return String(format: "%.0f%%", fraction * 100)
    }

    private func progressText(_ book: Book) -> String? {
        if let percent = progressPercent(book) {
            return "已读 \(percent)"
        }
        if let latest = book.latestChapterTitle, !latest.isEmpty {
            return latest
        }
        return nil
    }

    private func progressDetailText(_ book: Book) -> String {
        let title = book.durChapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = title.isEmpty ? "尚未开始阅读" : "读到：\(title)"
        if let percent = progressPercent(book) { return "\(base) · \(percent)" }
        return base
    }

    @ViewBuilder
    private func progressBar(_ book: Book) -> some View {
        if let fraction = progressFraction(book) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.separator.opacity(0.6))
                    Capsule().fill(theme.accent).frame(width: max(4, proxy.size.width * fraction))
                }
            }
            .frame(height: 3)
        }
    }

    @ViewBuilder
    private func progressStrip(_ book: Book) -> some View {
        if let fraction = progressFraction(book) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Color.black.opacity(0.28)
                    theme.accent.frame(width: max(3, proxy.size.width * fraction))
                }
            }
            .frame(height: 3)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10))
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
        ToolbarItem(placement: .topBarLeading) {
            if !app.books.isEmpty {
                Button(editMode.isEditing ? "完成" : "编辑") {
                    withAnimation(.snappy) {
                        editMode = editMode.isEditing ? .inactive : .active
                        if !editMode.isEditing { selection.removeAll() }
                    }
                }
                .accessibilityIdentifier("bookshelf.edit")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    showFileImporter = true
                } label: {
                    Label("导入本地书籍（TXT/EPUB/PDF/MOBI/UMD）", systemImage: "square.and.arrow.down")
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

    private var batchBar: some View {
        HStack(spacing: 10) {
            Button(selection.count == visibleBooks.count && !visibleBooks.isEmpty ? "取消全选" : "全选") {
                toggleSelectAll()
            }
            .font(.footnote.weight(.medium))
            .accessibilityIdentifier("bookshelf.selectAll")

            Text("已选 \(selection.count) 本")
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Menu {
                Button("默认分组") {
                    Task { await moveSelection(to: 0) }
                }
                ForEach(sortedGroups) { group in
                    Button(group.groupName) {
                        Task { await moveSelection(to: group.groupId) }
                    }
                }
            } label: {
                Label("移动", systemImage: "folder")
                    .font(.footnote.weight(.medium))
            }
            .disabled(selection.isEmpty)
            .accessibilityIdentifier("bookshelf.moveMenu")

            Button(role: .destructive) {
                pendingDelete = Array(selection)
                showDeleteConfirm = true
            } label: {
                Label("移出", systemImage: "trash")
                    .font(.footnote.weight(.medium))
            }
            .disabled(selection.isEmpty)
            .accessibilityIdentifier("bookshelf.removeSelected")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.separator, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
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
            deleteAnchorPoint = rowAnchorCache[book.bookUrl]
            deletePopoverBookURL = book.bookUrl
        } label: {
            Label("移出书架", systemImage: "trash")
        }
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

    private func toggleSelectAll() {
        let visible = Set(visibleBooks.map(\.bookUrl))
        if selection.isSuperset(of: visible) && !visible.isEmpty {
            selection.subtract(visible)
        } else {
            selection.formUnion(visible)
        }
    }

    private func removeBooks(_ urls: [String]) async {
        guard !urls.isEmpty else { return }
        do {
            try await app.removeBooks(urls)
            selection.subtract(urls)
            pendingDelete = []
            deletePopoverBookURL = nil
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private var deletePopoverPresented: Binding<Bool> {
        Binding(
            get: { deletePopoverBookURL != nil },
            set: { isPresented in
                if !isPresented { dismissDeletePopover() }
            }
        )
    }

    private func dismissDeletePopover() {
        deletePopoverBookURL = nil
        deleteAnchorPoint = nil
        pendingDelete = []
    }

    private func confirmDeleteBook() {
        let urls = pendingDelete
        dismissDeletePopover()
        Task { await removeBooks(urls) }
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

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if isEditing {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? theme.accent : theme.textSecondary)
                    .frame(width: 24, height: 66)
            }
            BookCoverView(urlString: book.displayCover, width: 48, height: 66, cornerRadius: 6)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.name.isEmpty ? "未命名书籍" : book.name)
                    .font(.headline)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                if !book.author.isEmpty {
                    Text(book.author)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                if let reading = book.durChapterTitle, !reading.isEmpty {
                    Label("读到：\(reading)", systemImage: "bookmark.fill")
                        .font(.caption)
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                } else if let latest = book.latestChapterTitle, !latest.isEmpty {
                    Label(latest, systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let percent = Self.progressPercent(book) {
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
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private static func progressPercent(_ book: Book) -> String? {
        guard book.totalChapterNum > 0, book.durChapterTime > 0 || book.durChapterIndex > 0 else { return nil }
        let current = Double(min(max(0, book.durChapterIndex), book.totalChapterNum - 1))
        let fraction = min(1, max(0.02, (current + 1) / Double(book.totalChapterNum)))
        return String(format: "%.0f%%", fraction * 100)
    }
}

/// 单本书「移出书架」确认：锚定到被操作的书，避免底部 action sheet 不知道是哪本书。
/// 宽度固定、文案可折行但按钮单行，系统会把 popover 夹在屏幕安全区内。
private struct DeleteBookPopover: View {
    let bookName: String
    let count: Int
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("移出书架").font(.headline)
            if !bookName.isEmpty {
                Text(bookName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text("仅从书架移除并清理阅读记录，本地导入的书会同时删除本地文件，不会删除书源。")
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("取消", role: .cancel) { onCancel() }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                Button("移出 \(count) 本", role: .destructive) { onConfirm() }
                    .buttonStyle(.borderedProminent)
                    .lineLimit(1)
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(width: 300)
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

#Preview {
    BookshelfView(path: .constant(NavigationPath()))
        .environment(AppEnvironment())
        .legadoTheme(.light)
}
