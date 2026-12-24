import SwiftUI
import UniformTypeIdentifiers
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 订阅源管理：搜索、分组筛选、启停、排序（编辑排序值）、左滑编辑/调试/登录/删除、导入导出。
struct RssSourceListView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var searchText = ""
    @State private var groupFilter: String?
    @State private var showNewEditor = false
    @State private var showFileImporter = false
    @State private var editingSource: RssSource?
    @State private var debugSource: RssSource?
    @State private var loginSource: RssSource?
    @State private var pendingDelete: RssSource?
    @State private var showPasteSheet = false
    @State private var statusMessage: String?
    @State private var alertMessage: String?
    @State private var isWorking = false
    @State private var deleteAnchorPoint: CGPoint?
    @State private var rowAnchorCache = AnchoredPopoverRowCache()

    var body: some View {
        GeometryReader { geometry in
            rssSourceList(geometry: geometry)
        }
        .coordinateSpace(name: "rssSources")
    }

    private func rssSourceList(geometry: GeometryProxy) -> some View {
        let placement = AnchoredPopoverPlacement(midPoint: deleteAnchorPoint, in: geometry.size)
        return List {
            if !groups.isEmpty {
                groupChips
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("rssSourceList.status")
                }
            }
            if filteredSources.isEmpty {
                emptyState
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(filteredSources) { source in
                        NavigationLink(value: source) {
                            RssSourceRow(source: source, isOn: enabledBinding(for: source))
                        }
                        .anchoredPopoverRow(source.sourceUrl, in: "rssSources", cache: rowAnchorCache)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deleteAnchorPoint = rowAnchorCache[source.sourceUrl]
                                pendingDelete = source
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                editingSource = source
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(.blue)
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
                            if let loginUrl = source.loginUrl, !loginUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button {
                                    loginSource = source
                                } label: {
                                    Label("WebView 登录", systemImage: "person.badge.key")
                                }
                            }
                            Button {
                                Task { await toggle(source) }
                            } label: {
                                Label(source.enabled ? "停用" : "启用", systemImage: source.enabled ? "pause.circle" : "play.circle")
                            }
                            Button {
                                UIPasteboard.general.string = source.sourceUrl
                            } label: {
                                Label("复制 URL", systemImage: "doc.on.doc")
                            }
                            Divider()
                            Button(role: .destructive) {
                                deleteAnchorPoint = rowAnchorCache[source.sourceUrl]
                                pendingDelete = source
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                } footer: {
                    Text("删除订阅源会同时删除其文章缓存、收藏与阅读记录。启用开关关闭后刷新会跳过该源。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "名称 / 分组 / URL")
        .navigationTitle("订阅源管理")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: RssSource.self) { source in
            RssSourceEditorView(source: source)
        }
        .navigationDestination(item: $editingSource) { source in
            RssSourceEditorView(source: source)
        }
        .navigationDestination(isPresented: $showNewEditor) {
            RssSourceEditorView(source: nil)
        }
        .navigationDestination(item: $debugSource) { source in
            RssSourceDebugView(source: source)
        }
        .sheet(item: $loginSource) { source in
            WebLoginView(source: source)
                .environment(app)
        }
        .sheet(isPresented: $showPasteSheet) {
            RssPasteImportSheet { text in
                await importText(text)
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.json, .plainText, .text]) { result in
            handleFileImport(result)
        }
        .toolbar { toolbarContent }
        .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .popover(
            isPresented: deletePresented,
            attachmentAnchor: placement.anchor,
            arrowEdge: placement.arrowEdge
        ) {
            if let source = pendingDelete {
                AnchoredConfirmPopover(
                    title: "删除订阅源",
                    subject: source.sourceName,
                    message: "将同时删除该订阅源的 \(articleCount(for: source)) 篇缓存文章、收藏与阅读记录。",
                    confirmTitle: "删除「\(source.sourceName)」",
                    onCancel: { dismissDelete() },
                    onConfirm: {
                        let deleting = source
                        dismissDelete()
                        Task { await deleteSource(deleting) }
                    }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
        .task {
            await app.refreshRss()
        }
    }

    private var deletePresented: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { isPresented in
                if !isPresented { dismissDelete() }
            }
        )
    }

    private func dismissDelete() {
        pendingDelete = nil
        deleteAnchorPoint = nil
    }

    // MARK: - Data

    private var groups: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for source in app.rssSources {
            for group in source.groups where seen.insert(group).inserted { result.append(group) }
        }
        return result.sorted()
    }

    private var filteredSources: [RssSource] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return app.rssSources.filter { source in
            if let groupFilter, !source.groups.contains(groupFilter) { return false }
            guard !query.isEmpty else { return true }
            return source.sourceName.lowercased().contains(query)
                || source.sourceUrl.lowercased().contains(query)
                || (source.sourceGroup ?? "").lowercased().contains(query)
                || (source.sourceComment ?? "").lowercased().contains(query)
        }
    }

    private func articleCount(for source: RssSource) -> Int {
        app.rssArticles.filter { $0.origin == source.sourceUrl }.count
    }

    private func enabledBinding(for source: RssSource) -> Binding<Bool> {
        Binding(
            get: { app.rssSource(for: source.sourceUrl)?.enabled ?? source.enabled },
            set: { newValue in Task { await setEnabled([source.sourceUrl], enabled: newValue) } }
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
            Label(app.rssSources.isEmpty ? "还没有订阅源" : "没有匹配的订阅源", systemImage: "dot.radiowaves.up.forward")
        } description: {
            Text(app.rssSources.isEmpty
                 ? "新建订阅源并填写文章列表规则，或导入 JSON 订阅源（rssSources.json）。应用不内置真实订阅内容。"
                 : "换个关键词或分组试试。")
        } actions: {
            if app.rssSources.isEmpty {
                Button("新建订阅源") { showNewEditor = true }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                Button("导入内置示例订阅源") { Task { await importBundled() } }
                Button("从文件导入 JSON") { showFileImporter = true }
            }
        }
        .padding(.top, 24)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showNewEditor = true
            } label: {
                Label("新建订阅源", systemImage: "plus")
            }
            .accessibilityIdentifier("rssSources.add")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    Task { await importBundled() }
                } label: {
                    Label("导入内置示例订阅源", systemImage: "shippingbox")
                }
                Button {
                    showFileImporter = true
                } label: {
                    Label("从文件导入 JSON", systemImage: "folder")
                }
                Button {
                    showPasteSheet = true
                } label: {
                    Label("粘贴 JSON 导入", systemImage: "doc.on.clipboard")
                }
                Divider()
                if !app.rssSources.isEmpty, let text = try? app.exportRssSourcesText(app.rssSources) {
                    ShareLink(item: text) {
                        Label("导出全部订阅源（\(app.rssSources.count)）", systemImage: "square.and.arrow.up")
                    }
                }
            } label: {
                if isWorking { ProgressView() } else { Label("更多", systemImage: "ellipsis.circle") }
            }
        }
    }

    // MARK: - Actions

    private func toggle(_ source: RssSource) async {
        await setEnabled([source.sourceUrl], enabled: !source.enabled)
    }

    private func setEnabled(_ urls: Set<String>, enabled: Bool) async {
        do {
            try await app.setRssSourcesEnabled(urls, enabled: enabled)
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func deleteSource(_ source: RssSource) async {
        pendingDelete = nil
        do {
            try await app.deleteRssSources([source.sourceUrl])
            statusMessage = "已删除订阅源「\(source.sourceName)」及其缓存/收藏/记录"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func importBundled() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await app.importBundledRssSources()
            statusMessage = result.summary
        } catch {
            alertMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }

    private func importText(_ text: String) async -> String {
        do {
            let result = try await app.importRssSources(from: Data(text.utf8))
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
                        let result = try await app.importRssSources(from: data)
                        statusMessage = result.summary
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

private struct RssSourceRow: View {
    let source: RssSource
    @Binding var isOn: Bool
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            sourceIcon
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(source.sourceName.isEmpty ? "未命名订阅源" : source.sourceName)
                        .font(.headline)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    if source.enableReadRecord {
                        LegadoTag("记录", systemImage: "clock")
                    }
                    if let loginUrl = source.loginUrl, !loginUrl.isEmpty {
                        LegadoTag("登录", systemImage: "person.badge.key")
                    }
                }
                Text(source.sourceUrl)
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    ForEach(source.groups, id: \.self) { group in
                        LegadoTag(group, systemImage: "folder")
                    }
                    if source.enableJs {
                        LegadoTag("JS", systemImage: "curlybraces")
                    }
                    LegadoTag("排序 \(source.customOrder)")
                }
            }
            Spacer(minLength: 0)
            Toggle("启用", isOn: $isOn)
                .labelsHidden()
                .tint(theme.accent)
                .accessibilityLabel("启用 \(source.sourceName)")
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var sourceIcon: some View {
        if let icon = source.sourceIcon?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty, let url = URL(string: icon) {
            AsyncImage(url: url) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    placeholderIcon
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            placeholderIcon
        }
    }

    private var placeholderIcon: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(theme.surfaceElevated)
            .frame(width: 40, height: 40)
            .overlay(
                Image(systemName: "dot.radiowaves.up.forward")
                    .font(.body)
                    .foregroundStyle(theme.accent)
            )
    }
}

// MARK: - Paste import sheet

private struct RssPasteImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme
    let onImport: (String) async -> String

    @State private var text = ""
    @State private var message: String?
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("粘贴订阅源 JSON（数组或单个对象，字段与 Android rssSources.json 兼容）。")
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
            .navigationTitle("粘贴导入订阅源")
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
        RssSourceListView()
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
