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
    @State private var pasteInitialText = ""
    @State private var showNetworkImport = false
    @State private var networkImportInitialURL = ""
    @State private var showQRScanner = false
    @State private var pendingQRImport: SourceImportLink?
    @State private var showFileImporter = false
    @State private var showNewEditor = false
    @State private var debugSource: BookSource?
    @State private var activeSource: BookSource?
    @State private var alertMessage: String?
    @State private var pendingDelete: [String] = []
    @State private var showDeleteConfirm = false
    @State private var isWorking = false

    var body: some View {
        VStack(spacing: 0) {
            if !groups.isEmpty {
                LegadoManageChipBar(hasSearchBar: true) {
                    LegadoManageChip("全部", selected: groupFilter == nil) { groupFilter = nil }
                    ForEach(groups, id: \.self) { group in
                        LegadoManageChip(group, selected: groupFilter == group) {
                            groupFilter = (groupFilter == group) ? nil : group
                        }
                    }
                }
            }
            sourceList
        }
        .background(theme.background)
    }

    private var sourceList: some View {
        List(selection: $selection) {
            if filteredSources.isEmpty {
                emptyState
            } else {
                Section {
                    ForEach(filteredSources) { source in
                        SourceRow(source: source, isOn: enabledBinding(for: source))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if !editMode.isEditing { activeSource = source }
                            }
                            .tag(source.bookSourceUrl)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDelete = [source.bookSourceUrl]
                                    showDeleteConfirm = true
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                .legadoDestructiveAction()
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
                                    showDeleteConfirm = true
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                .legadoDestructiveAction()
                            }
                    }
                    .onMove(perform: moveSources)
                }
            }
        }
        .legadoManageList(compactTop: true)
        .environment(\.editMode, $editMode)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "名称 / 分组 / URL")
        .navigationTitle("书源管理")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $activeSource) { source in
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
            if editMode.isEditing && !filteredSources.isEmpty {
                batchBar
            }
        }
        .background(theme.background)
        .sheet(isPresented: $showPasteSheet) {
            PasteImportSheet(initialText: pasteInitialText) { text in
                await importText(text)
            }
        }
        .sheet(isPresented: $showNetworkImport) {
            NetworkImportSheet(initialURL: networkImportInitialURL) { url in
                try await app.importSources(fromRemote: url)
            } onImported: { result in
                alertMessage = result.summary
            }
        }
        .fullScreenCover(isPresented: $showQRScanner, onDismiss: applyPendingQRImport) {
            SourceQRScannerView { link in
                pendingQRImport = link
                showQRScanner = false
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
        .alert("删除书源", isPresented: $showDeleteConfirm) {
            Button("删除 \(pendingDelete.count) 个书源", role: .destructive) {
                Task { await deleteSources(pendingDelete) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后该源的书源规则与变量将一并移除，书架中已加入的书籍不受影响。")
        }
    }

    // MARK: - Data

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

    @ViewBuilder
    private var emptyState: some View {
        Section {
            ContentUnavailableView {
                Label(app.bookSources.isEmpty ? "还没有书源" : "没有匹配的书源", systemImage: "square.stack.3d.up.slash")
            } description: {
                Text(app.bookSources.isEmpty
                     ? "导入书源 JSON 后即可搜索、发现与阅读。也可以先导入内置示例书源体验流程。"
                     : "换个关键词或分组试试。")
            }
            .legadoClearEmptyRow()
        }
        if app.bookSources.isEmpty {
            Section {
                sourceImportEntries
            }
        }
    }

    /// 空态导入区与右上角更多菜单共用的同一份入口（顺序、文案、图标保持一致）。
    @ViewBuilder
    private var sourceImportEntries: some View {
        Button {
            showNewEditor = true
        } label: {
            Label("新建书源", systemImage: "plus")
        }
        Button {
            Task { await importBundled() }
        } label: {
            Label("导入内置示例书源", systemImage: "shippingbox")
        }
        Button {
            showFileImporter = true
        } label: {
            Label("从文件导入", systemImage: "folder")
        }
        Button {
            pasteInitialText = ""
            showPasteSheet = true
        } label: {
            Label("粘贴JSON/JS导入", systemImage: "doc.on.clipboard")
        }
        Button {
            networkImportInitialURL = ""
            showNetworkImport = true
        } label: {
            Label("网络导入", systemImage: "globe")
        }
        Button {
            showQRScanner = true
        } label: {
            Label("二维码导入", systemImage: "qrcode")
        }
    }

    /// 扫码结束后再呈现对应导入面板，避免 fullScreenCover 与 sheet 同时切换冲突。
    private func applyPendingQRImport() {
        guard let link = pendingQRImport else { return }
        pendingQRImport = nil
        switch link {
        case .remote(let url):
            networkImportInitialURL = url.absoluteString
            showNetworkImport = true
        case .inline(let text):
            pasteInitialText = text
            showPasteSheet = true
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            // 用图标形式：在 iPhone Duo 右侧竖向栏中图标项才会迁入，纯文本会留在顶部横向栏。
            // 不用系统 EditButton：它取的是系统 UI 本地化，和 App 内中文界面不一致时会出现「Edit」。
            Button {
                withAnimation {
                    editMode = editMode.isEditing ? .inactive : .active
                }
            } label: {
                Label(editMode.isEditing ? "完成" : "编辑", systemImage: editMode.isEditing ? "checkmark" : "pencil")
            }
            .accessibilityIdentifier("sources.edit")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                sourceImportEntries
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

    private var allVisibleSelected: Bool {
        !filteredSources.isEmpty && selection.isSuperset(of: filteredSources.map(\.bookSourceUrl))
    }

    private func toggleSelectAll() {
        let visible = Set(filteredSources.map(\.bookSourceUrl))
        if allVisibleSelected {
            selection.subtract(visible)
        } else {
            selection.formUnion(visible)
        }
    }

    private var batchBar: some View {
        HStack(spacing: 10) {
            Button(allVisibleSelected ? "取消全选" : "全选") {
                toggleSelectAll()
            }
            .font(.footnote.weight(.medium))
            .accessibilityIdentifier("sources.selectAll")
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
            .legadoDestructiveAction()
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
                try await app.reorderSources(merged)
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

private struct SourceRow: View {
    let source: BookSource
    @Binding var isOn: Bool
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(source.bookSourceName.isEmpty ? "未命名书源" : source.bookSourceName)
                    .font(.headline)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                if source.isJsSource {
                    LegadoTag("JS", systemImage: "curlybraces")
                }
                Spacer(minLength: 0)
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
        .legadoManageToggle(isOn: $isOn)
    }
}

// MARK: - Paste import sheet

private struct PasteImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme
    let onImport: (String) async -> String

    @State private var text: String
    @State private var message: String?
    @State private var isImporting = false

    init(initialText: String = "", onImport: @escaping (String) async -> String) {
        self.onImport = onImport
        _text = State(initialValue: initialText)
    }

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
            .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
            .padding(.vertical, 16)
            .background(theme.background)
            .navigationTitle("粘贴导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消")
                    .accessibilityIdentifier("sourcePasteImport.cancel")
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
