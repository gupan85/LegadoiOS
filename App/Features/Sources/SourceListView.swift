import SwiftUI
import UniformTypeIdentifiers
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 书源管理：分组筛选、搜索、启停、排序、批量操作、导入/导出、JS 标识。
struct SourceListView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var searchText = ""
    @State private var groupFilter: String?
    @State private var selection = Set<String>()
    @State private var editMode: EditMode = .inactive
    @State private var showPasteSheet = false
    @State private var showFileImporter = false
    @State private var showNewEditor = false
    @State private var debugSource: BookSource?
    @State private var alertMessage: String?
    @State private var pendingDelete: [String] = []
    @State private var showDeleteConfirm = false
    /// 单个书源删除确认：popover 挂在整张 List 上，横向锚定屏幕中线、纵向跟随被操作行。
    /// 不能用被 swipe offset 影响的行 bounds 作为锚点，否则弹窗会跟着左滑行一起偏左。
    @State private var deletePopoverSourceURL: String?
    @State private var deleteAnchorMidY: CGFloat?
    @State private var rowMidYCache = SourceRowMidYCache()
    @State private var isWorking = false

    var body: some View {
        GeometryReader { geometry in
            sourceList(geometry: geometry)
        }
        .coordinateSpace(name: "sourceList")
    }

    private func sourceList(geometry: GeometryProxy) -> some View {
        List(selection: $selection) {
            if !groups.isEmpty {
                // groupChips 必须放在独立 Section：否则它会占用 insetGrouped 分组的第一行，
                // 真正的第一条书源变成「中间行」，顶部圆角就丢了（书源行上方出现直角）。
                Section {
                    groupChips
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            if filteredSources.isEmpty {
                Section {
                    emptyState
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(filteredSources) { source in
                        NavigationLink(value: source) {
                            SourceRow(source: source, isOn: enabledBinding(for: source))
                        }
                        .tag(source.bookSourceUrl)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDelete = [source.bookSourceUrl]
                                deleteAnchorMidY = rowMidYCache.midY[source.bookSourceUrl]
                                deletePopoverSourceURL = source.bookSourceUrl
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                debugSource = source
                            } label: {
                                Label("调试", systemImage: "ladybug")
                            }
                            .tint(.indigo)
                        }
                        .contextMenu {
                            Button {
                                debugSource = source
                            } label: {
                                Label("调试", systemImage: "ladybug")
                            }
                            Button {
                                UIPasteboard.general.string = source.bookSourceUrl
                            } label: {
                                Label("复制 URL", systemImage: "doc.on.doc")
                            }
                            Button {
                                Task { await toggle(source) }
                            } label: {
                                Label(source.enabled ? "禁用" : "启用", systemImage: source.enabled ? "pause.circle" : "play.circle")
                            }
                            Divider()
                            Button(role: .destructive) {
                                pendingDelete = [source.bookSourceUrl]
                                deleteAnchorMidY = rowMidYCache.midY[source.bookSourceUrl]
                                deletePopoverSourceURL = source.bookSourceUrl
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.frame(in: .named("sourceList")).midY
                        } action: { midY in
                            rowMidYCache.midY[source.bookSourceUrl] = midY
                        }
                    }
                    .onMove(perform: moveSources)
                }
            }
        }
        .environment(\.editMode, $editMode)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "名称 / 分组 / URL")
        .navigationTitle("书源管理")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: BookSource.self) { source in
            SourceEditorView(source: source)
        }
        .navigationDestination(item: $debugSource) { source in
            SourceDebugView(source: source)
        }
        .navigationDestination(isPresented: $showNewEditor) {
            SourceEditorView(source: nil)
        }
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) {
            if editMode.isEditing && !selection.isEmpty {
                batchBar
            }
        }
        .background(theme.background)
        .sheet(isPresented: $showPasteSheet) {
            PasteImportSheet { text in
                await importText(text)
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.json, .plainText, .text, .data]) { result in
            handleFileImport(result)
        }
        .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .confirmationDialog("删除书源", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除 \(pendingDelete.count) 个书源", role: .destructive) {
                Task { await deleteSources(pendingDelete) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后该源的书源规则与变量将一并移除，书架中已加入的书籍不受影响。")
        }
        .popover(
            isPresented: deletePopoverPresented,
            attachmentAnchor: deletePopoverAnchor(geometry),
            arrowEdge: deletePopoverArrowEdge(geometry)
        ) {
            if let source = app.bookSources.first(where: { $0.bookSourceUrl == deletePopoverSourceURL }) {
                DeleteSourcePopover(
                    sourceName: source.bookSourceName,
                    count: 1,
                    onCancel: dismissDeletePopover,
                    onConfirm: {
                        let urls = pendingDelete
                        dismissDeletePopover()
                        Task { await deleteSources(urls) }
                    }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
    }

    // MARK: - Data

    /// popover 挂在整张 List 上，横向永远是屏幕中线（x = 0.5），
    /// 纵向用被操作行的 midY 换算 UnitPoint；不再使用会被 swipe offset 带偏的行 bounds 做锚点。
    private func deletePopoverAnchor(_ geometry: GeometryProxy) -> PopoverAttachmentAnchor {
        let height = max(geometry.size.height, 1)
        let midY = deleteAnchorMidY ?? height / 2
        let unitY = min(max(midY / height, 0.02), 0.98)
        return .point(UnitPoint(x: 0.5, y: unitY))
    }

    /// 行靠下（下方空间不够）时箭头朝下、弹窗向上弹出；否则箭头朝上、弹窗向下弹出。
    private func deletePopoverArrowEdge(_ geometry: GeometryProxy) -> Edge {
        let height = max(geometry.size.height, 1)
        let midY = deleteAnchorMidY ?? height / 2
        return midY > height * 0.55 ? .bottom : .top
    }

    private var deletePopoverPresented: Binding<Bool> {
        Binding(
            get: { deletePopoverSourceURL != nil },
            set: { isPresented in
                if !isPresented { dismissDeletePopover() }
            }
        )
    }

    private func dismissDeletePopover() {
        deletePopoverSourceURL = nil
        deleteAnchorMidY = nil
        pendingDelete = []
    }

    private var groups: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for source in app.bookSources {
            for group in source.groups where seen.insert(group).inserted {
                result.append(group)
            }
        }
        return result.sorted()
    }

    private var filteredSources: [BookSource] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return app.bookSources.filter { source in
            if let groupFilter, !source.groups.contains(groupFilter) { return false }
            guard !query.isEmpty else { return true }
            return source.bookSourceName.lowercased().contains(query)
                || source.bookSourceUrl.lowercased().contains(query)
                || (source.bookSourceGroup ?? "").lowercased().contains(query)
                || (source.bookSourceComment ?? "").lowercased().contains(query)
        }
    }

    private func enabledBinding(for source: BookSource) -> Binding<Bool> {
        Binding(
            get: { app.bookSources.first { $0.bookSourceUrl == source.bookSourceUrl }?.enabled ?? source.enabled },
            set: { newValue in
                Task { await setEnabled([source.bookSourceUrl], enabled: newValue) }
            }
        )
    }

    // MARK: - Subviews

    private var groupChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "全部", selected: groupFilter == nil) { groupFilter = nil }
                ForEach(groups, id: \.self) { group in
                    chip(title: group, selected: groupFilter == group) {
                        groupFilter = (groupFilter == group) ? nil : group
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : theme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? theme.accent : theme.surfaceElevated, in: .capsule)
                .overlay(Capsule().strokeBorder(theme.separator, lineWidth: selected ? 0 : 0.5))
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(app.bookSources.isEmpty ? "还没有书源" : "没有匹配的书源", systemImage: "square.stack.3d.up.slash")
        } description: {
            Text(app.bookSources.isEmpty
                 ? "导入书源 JSON 后即可搜索、发现与阅读。也可以先导入内置书源体验流程。"
                 : "换个关键词或分组试试。")
        } actions: {
            if app.bookSources.isEmpty {
                Button("导入内置书源") {
                    Task { await importBundled() }
                }
                .buttonStyle(.borderedProminent)
                Button("粘贴 JSON 导入") { showPasteSheet = true }
            }
        }
        .padding(.top, 32)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            // 不用系统 EditButton：它取的是系统 UI 本地化，和 App 内中文界面不一致时会出现「Edit」。
            Button(editMode.isEditing ? "完成" : "编辑") {
                withAnimation {
                    editMode = editMode.isEditing ? .inactive : .active
                }
            }
            .accessibilityIdentifier("sources.edit")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    showNewEditor = true
                } label: {
                    Label("新建书源", systemImage: "plus")
                }
                Button {
                    Task { await importBundled() }
                } label: {
                    Label("导入内置书源", systemImage: "shippingbox")
                }
                Button {
                    showFileImporter = true
                } label: {
                    Label("从文件导入", systemImage: "folder")
                }
                Button {
                    showPasteSheet = true
                } label: {
                    Label("粘贴 JSON / JS 书源导入", systemImage: "doc.on.clipboard")
                }
                Divider()
                if let text = exportText(for: selection.isEmpty ? app.bookSources : app.bookSources.filter { selection.contains($0.bookSourceUrl) }) {
                    ShareLink(item: text) {
                        Label(selection.isEmpty ? "导出全部书源" : "导出所选 \(selection.count) 个", systemImage: "square.and.arrow.up")
                    }
                }
            } label: {
                if isWorking {
                    ProgressView()
                } else {
                    Label("更多", systemImage: "ellipsis.circle")
                }
            }
        }
    }

    private var batchBar: some View {
        HStack(spacing: 12) {
            Button {
                Task { await setEnabled(selection, enabled: true) }
            } label: {
                Label("启用", systemImage: "play.circle")
            }
            Button {
                Task { await setEnabled(selection, enabled: false) }
            } label: {
                Label("禁用", systemImage: "pause.circle")
            }
            Spacer()
            Button(role: .destructive) {
                pendingDelete = Array(selection)
                showDeleteConfirm = true
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    // MARK: - Actions

    private func exportText(for sources: [BookSource]) -> String? {
        sources.isEmpty ? nil : try? app.exportSourcesText(sources)
    }

    private func toggle(_ source: BookSource) async {
        await setEnabled([source.bookSourceUrl], enabled: !source.enabled)
    }

    private func setEnabled(_ urls: Set<String>, enabled: Bool) async {
        do {
            try await app.setSourcesEnabled(urls, enabled: enabled)
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func deleteSources(_ urls: [String]) async {
        guard !urls.isEmpty else { return }
        do {
            try await app.deleteSources(urls)
            selection.removeAll()
            pendingDelete = []
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func moveSources(from offsets: IndexSet, to destination: Int) {
        var reordered = filteredSources
        reordered.move(fromOffsets: offsets, toOffset: destination)
        // 将可见子集的相对顺序写回 customOrder，保持未显示书源不变
        let visibleURLs = Set(reordered.map(\.bookSourceUrl))
        let base = app.bookSources.filter { !visibleURLs.contains($0.bookSourceUrl) }
        let merged = base + reordered
        Task {
            do {
                for (index, var source) in merged.enumerated() {
                    guard source.customOrder != index else { continue }
                    source.customOrder = index
                    try await app.saveSource(source)
                }
            } catch {
                alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            }
        }
    }

    private func importBundled() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await app.importBundledSources()
            alertMessage = result.summary
        } catch {
            alertMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }

    private func importText(_ text: String) async -> String {
        do {
            let result = try await app.importSources(from: Data(text.utf8))
            return result.summary
        } catch {
            return "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }

    private func handleFileImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            alertMessage = "读取文件失败：\(error.localizedDescription)"
        case .success(let url):
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                Task {
                    isWorking = true
                    defer { isWorking = false }
                    do {
                        let imported = try await app.importSources(from: data)
                        alertMessage = imported.summary
                    } catch {
                        alertMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
                    }
                }
            } catch {
                alertMessage = "读取文件失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Row

/// 单个书源的删除确认。作为 popover 挂在对应行上，箭头指向被操作的书源，
/// 而不是像 confirmationDialog 那样总从屏幕底部弹出 action sheet。
private struct DeleteSourcePopover: View {
    let sourceName: String
    let count: Int
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("删除书源").font(.headline)
            if !sourceName.isEmpty {
                Text(sourceName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
            Text("删除后该源的书源规则与变量将一并移除，书架中已加入的书籍不受影响。")
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("取消", role: .cancel) { onCancel() }
                    .buttonStyle(.bordered)
                Button("删除 \(count) 个书源", role: .destructive) { onConfirm() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(width: 300)
        // 内容高度取自然高度，宽度固定 300；防止高度受限时 SwiftUI 压缩说明文字。
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 记录每行在 List 坐标系中的 midY，供 popover 的 UnitPoint 锚点使用。
/// 用普通引用类型缓存，避免滚动时几何刷新引发整套 SwiftUI 视图重绘。
@MainActor
private final class SourceRowMidYCache {
    var midY: [String: CGFloat] = [:]
}

private struct SourceRow: View {
    let source: BookSource
    @Binding var isOn: Bool
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 开关只占标题行；下面标签行独占整行宽度，避免被开关挤到「文本」逐字换行。
            HStack(alignment: .center, spacing: 6) {
                Text(source.bookSourceName.isEmpty ? "未命名书源" : source.bookSourceName)
                    .font(.headline)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                if source.isJsSource {
                    LegadoTag("JS", systemImage: "curlybraces")
                }
                Spacer(minLength: 8)
                Toggle("启用", isOn: $isOn)
                    .labelsHidden()
                    .tint(theme.accent)
                    .disabled(false)
            }
            Text(source.bookSourceUrl)
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 6) {
                LegadoTag(source.bookSourceType.label, systemImage: source.bookSourceType.systemImage)
                if source.hasExplore {
                    LegadoTag("发现", systemImage: "square.grid.2x2")
                }
                ForEach(source.groups.prefix(2), id: \.self) { group in
                    LegadoTag(group)
                }
                if source.groups.count > 2 {
                    Text("+\(source.groups.count - 2)")
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .lineLimit(1)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Paste import sheet

private struct PasteImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme
    let onImport: (String) async -> String

    @State private var text = ""
    @State private var message: String?
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("粘贴书源 JSON（数组或单个对象），或 JS 单文件书源脚本（顶层含 config/source 与 search/getChapters/getContent 函数），支持一次导入多个书源。")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                TextEditor(text: $text)
                    .font(.caption.monospaced())
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
                    .frame(minHeight: 220)
                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(theme.accent)
                }
                Button {
                    Task {
                        isImporting = true
                        message = await onImport(text)
                        isImporting = false
                        if message?.hasPrefix("导入完成") == true { dismiss() }
                    }
                } label: {
                    if isImporting {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("导入").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isImporting)
            }
            .padding(16)
            .background(theme.background)
            .navigationTitle("粘贴导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

#Preview {
    NavigationStack {
        SourceListView()
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
