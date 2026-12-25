import SwiftUI
import UniformTypeIdentifiers
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 订阅 Tab：文章列表（来源筛选 / 在线搜索 / 排序 / 刷新）、收藏夹、阅读记录。
struct RSSView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    let embedded: Bool

    @State private var path = NavigationPath()
    @State private var section: RssSection = .articles
    @State private var searchText = ""
    @State private var sort: RssArticleSort = .newest
    @State private var sourceFilter: String?
    @State private var isRefreshing = false
    @State private var isSearchingOnline = false
    @State private var remoteResults: [RssArticle] = []
    @State private var statusMessage: String?
    @State private var alertMessage: String?
    @State private var showFileImporter = false
    @State private var showClearRecordsConfirm = false
    @State private var refreshTask: Task<Void, Never>?

    init(embedded: Bool = false) {
        self.embedded = embedded
    }

    enum RssSection: String, CaseIterable, Identifiable {
        case articles, stars, records
        var id: String { rawValue }
        var title: String {
            switch self {
            case .articles: "文章"
            case .stars: "收藏"
            case .records: "记录"
            }
        }
    }

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack(path: $path) { content }
        }
    }

    private var content: some View {
        List {
            sectionPicker
            switch section {
            case .articles: articlesContent
            case .stars: starsContent
            case .records: recordsContent
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("订阅")
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索文章标题 / 摘要 / 来源")
        .onSubmit(of: .search) {
            Task { await performOnlineSearch() }
        }
        .toolbar { toolbarContent }
        .refreshable {
            await refreshAll()
        }
        .appRoutes()
        .navigationDestination(for: RssArticle.self) { article in
            RssReaderView(article: article)
        }
        .safeAreaInset(edge: .bottom) {
            if let statusMessage {
                statusBanner(statusMessage)
            }
        }
        .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .alert("清空阅读记录", isPresented: $showClearRecordsConfirm) {
            Button("清空 \(app.rssReadRecords.count) 条阅读记录", role: .destructive) {
                Task { await clearRecords() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清空阅读记录，不影响已收藏的文章与文章缓存。")
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.json, .plainText, .text]) { result in
            handleRssFileImport(result)
        }
        .onDisappear { refreshTask?.cancel() }
        .task {
            await app.refreshRss()
        }
    }

    // MARK: - Sections

    private var sectionPicker: some View {
        Picker("分区", selection: $section) {
            ForEach(RssSection.allCases) { item in
                Text(sectionTitle(item)).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .accessibilityIdentifier("rss.section")
    }

    private func sectionTitle(_ item: RssSection) -> String {
        switch item {
        case .articles: "文章 \(app.rssArticles.count)"
        case .stars: "收藏 \(app.rssStars.count)"
        case .records: "记录 \(app.rssReadRecords.count)"
        }
    }

    @ViewBuilder
    private var articlesContent: some View {
        if app.rssSources.isEmpty {
            emptySourcesState
        } else {
            sourceChips
            if isSearchingOnline {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("在线搜索中…")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            }
            if !remoteResults.isEmpty {
                Section {
                    ForEach(remoteResults) { article in
                        articleRow(article, showSourceName: true)
                    }
                } header: {
                    Text("在线搜索（\(remoteResults.count)）")
                } footer: {
                    Text("来自订阅源 searchUrl 模板的搜索结果，已写入文章缓存。")
                }
            }
            let list = filteredArticles
            if list.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(searchText.isEmpty ? "暂无文章缓存" : "没有匹配的文章", systemImage: "newspaper")
                    } description: {
                        Text(searchText.isEmpty
                             ? "下拉或点击右上角刷新按钮抓取订阅源文章；缓存受上限与保留天数约束，收藏文章优先保留。"
                             : "换个关键词，或选择具体订阅源后按键盘搜索键在线搜索。")
                    } actions: {
                        if searchText.isEmpty {
                            Button("刷新订阅源") { triggerRefresh() }
                                .buttonStyle(.borderedProminent)
                                .tint(theme.accent)
                        } else if canSearchOnline {
                            Button("在线搜索「\(searchText)」") {
                                Task { await performOnlineSearch() }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(list) { article in
                        articleRow(article, showSourceName: true)
                    }
                } header: {
                    HStack {
                        Text("共 \(list.count) 篇")
                        Spacer()
                        Text("排序：\(sort.label) · 缓存 \(app.rssArticles.count)")
                            .font(.caption2)
                            .foregroundStyle(theme.textSecondary)
                    }
                } footer: {
                    Text("缓存策略：每源最多 \(app.settings.rssMaxArticlesPerSource) 篇、全局最多 \(app.settings.rssMaxArticlesTotal) 篇、保留 \(app.settings.rssCacheRetentionDays) 天；收藏文章永不裁剪。")
                }
            }
        }
    }

    @ViewBuilder
    private var starsContent: some View {
        let stars = filteredStars
        if app.rssStars.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("还没有收藏文章", systemImage: "star")
                } description: {
                    Text("在文章列表或阅读页点击星标即可收藏；收藏文章在缓存清理时优先保留。")
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        } else if stars.isEmpty {
            Section {
                ContentUnavailableView.search(text: searchText)
                    .listRowBackground(Color.clear)
            }
        } else {
            Section {
                ForEach(stars) { star in
                    NavigationLink(value: star.toArticle()) {
                        starRow(star)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            Task { await removeStar(star) }
                        } label: {
                            Label("取消收藏", systemImage: "star.slash")
                        }
                        .legadoDestructiveAction()
                    }
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = star.link
                        } label: {
                            Label("复制链接", systemImage: "doc.on.doc")
                        }
                        Button(role: .destructive) {
                            Task { await removeStar(star) }
                        } label: {
                            Label("取消收藏", systemImage: "star.slash")
                        }
                        .legadoDestructiveAction()
                    }
                }
            } header: {
                Text("共 \(stars.count) 篇收藏")
            } footer: {
                Text("收藏按收藏时间倒序排列；取消收藏不会删除阅读记录。")
            }
        }
    }

    @ViewBuilder
    private var recordsContent: some View {
        let records = filteredRecords
        if app.rssReadRecords.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("暂无阅读记录", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("打开文章后会自动标记已读并写入阅读记录（订阅源可关闭「记录阅读」）。")
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        } else if records.isEmpty {
            Section {
                ContentUnavailableView.search(text: searchText)
                    .listRowBackground(Color.clear)
            }
        } else {
            Section {
                ForEach(records) { record in
                    NavigationLink(value: record.toArticle()) {
                        recordRow(record)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            Task { await deleteRecord(record) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        .legadoDestructiveAction()
                    }
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = record.record
                        } label: {
                            Label("复制链接", systemImage: "doc.on.doc")
                        }
                        Button(role: .destructive) {
                            Task { await deleteRecord(record) }
                        } label: {
                            Label("删除记录", systemImage: "trash")
                        }
                        .legadoDestructiveAction()
                    }
                }
            } header: {
                HStack {
                    Text("共 \(records.count) 条记录")
                    Spacer()
                    Button("清空") { showClearRecordsConfirm = true }
                        .font(.caption)
                        .disabled(app.rssReadRecords.isEmpty)
                        .accessibilityIdentifier("rss.records.clear")
                }
            } footer: {
                Text("阅读记录按最近阅读时间倒序，超出上限（\(app.rssCachePolicy.maxReadRecords) 条）或保留天数（\(app.rssCachePolicy.readRecordRetentionDays) 天）会自动清理。")
            }
        }
    }

    private var emptySourcesState: some View {
        Section {
            ContentUnavailableView {
                Label("还没有订阅源", systemImage: "dot.radiowaves.up.forward")
            } description: {
                Text("导入 RSS / Atom / JSON Feed 订阅源后即可刷新文章、收藏与阅读。应用不内置任何真实订阅内容。")
            } actions: {
                Button("导入内置示例订阅源") {
                    Task { await importBundled() }
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .accessibilityIdentifier("rss.empty.importBundled")
                Button("管理订阅源") { path.append(AppRoute.rssSourceList) }
                    .accessibilityIdentifier("rss.empty.manageSources")
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var sourceChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "全部来源", selected: sourceFilter == nil) {
                    sourceFilter = nil
                    remoteResults = []
                }
                ForEach(app.rssSources) { source in
                    chip(title: source.sourceName, selected: sourceFilter == source.sourceUrl) {
                        sourceFilter = (sourceFilter == source.sourceUrl) ? nil : source.sourceUrl
                        remoteResults = []
                    }
                    .accessibilityIdentifier("rss.sourceChip.\(source.sourceUrl)")
                }
            }
            .padding(.horizontal, 4)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : theme.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? theme.accent : theme.surfaceElevated, in: .capsule)
                .overlay(Capsule().strokeBorder(theme.separator, lineWidth: selected ? 0 : 0.5))
        }
        .buttonStyle(.plain)
    }

    private func statusBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(theme.accent)
            Text(message)
                .font(.footnote)
                .foregroundStyle(theme.textPrimary)
                .accessibilityIdentifier("rss.status")
            Spacer(minLength: 0)
            Button {
                statusMessage = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(theme.textSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    // MARK: - Rows

    private func articleRow(_ article: RssArticle, showSourceName: Bool) -> some View {
        let sourceName = app.rssSource(for: article.origin)?.sourceName ?? article.origin
        return NavigationLink(value: article) {
            RssArticleRowContent(
                title: article.title, sourceName: showSourceName ? sourceName : "",
                dateText: RssDateFormat.display(order: article.order, pubDate: article.pubDate),
                summary: article.description ?? RssWebBook.htmlToPlainText(article.content ?? ""),
                read: article.read, starred: app.isRssStarred(article), hasContent: !(article.content ?? "").isEmpty
            )
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task { await deleteArticle(article) }
            } label: {
                Label("删除缓存", systemImage: "trash")
            }
            .legadoDestructiveAction()
            Button {
                Task { await toggleRead(article) }
            } label: {
                Label(article.read ? "标为未读" : "标为已读", systemImage: article.read ? "envelope.badge" : "envelope.open")
            }
            .tint(.indigo)
            Button {
                Task { await toggleStar(article) }
            } label: {
                Label(app.isRssStarred(article) ? "取消收藏" : "收藏", systemImage: app.isRssStarred(article) ? "star.slash" : "star")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button {
                Task { await toggleStar(article) }
            } label: {
                Label(app.isRssStarred(article) ? "取消收藏" : "收藏", systemImage: app.isRssStarred(article) ? "star.slash" : "star")
            }
            Button {
                Task { await toggleRead(article) }
            } label: {
                Label(article.read ? "标为未读" : "标为已读", systemImage: article.read ? "envelope.badge" : "envelope.open")
            }
            Button {
                UIPasteboard.general.string = article.link
            } label: {
                Label("复制链接", systemImage: "doc.on.doc")
            }
            Divider()
            Button(role: .destructive) {
                Task { await deleteArticle(article) }
            } label: {
                Label("删除缓存", systemImage: "trash")
            }
            .legadoDestructiveAction()
        }
        .accessibilityIdentifier("rss.article.\(article.link)")
    }

    private func starRow(_ star: RssStar) -> some View {
        RssArticleRowContent(
            title: star.title.isEmpty ? star.link : star.title,
            sourceName: app.rssSource(for: star.origin)?.sourceName ?? star.origin,
            dateText: RssDateFormat.display(order: star.starTime, pubDate: nil),
            summary: star.description ?? RssWebBook.htmlToPlainText(star.content ?? ""),
            read: true, starred: true, hasContent: !(star.content ?? "").isEmpty
        )
        .accessibilityIdentifier("rss.starRow.\(star.link)")
    }

    private func recordRow(_ record: RssReadRecord) -> some View {
        RssArticleRowContent(
            title: record.title?.isEmpty == false ? (record.title ?? record.record) : record.record,
            sourceName: app.rssSource(for: record.origin)?.sourceName ?? record.origin,
            dateText: RssDateFormat.display(order: record.readTime ?? 0, pubDate: nil),
            summary: record.record,
            read: true, starred: app.rssStars.contains { $0.starKey == "\(record.origin)|\(record.record)" },
            hasContent: false
        )
        .accessibilityIdentifier("rss.recordRow.\(record.record)")
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                triggerRefresh()
            } label: {
                if isRefreshing {
                    ProgressView()
                } else {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
            }
            .disabled(isRefreshing || app.rssSources.filter(\.enabled).isEmpty)
            .accessibilityIdentifier("rss.refresh")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    triggerRefresh()
                } label: {
                    Label("刷新全部启用源", systemImage: "arrow.clockwise")
                }
                Button {
                    Task { await markAllRead() }
                } label: {
                    Label("全部标为已读", systemImage: "envelope.open")
                }
                Picker("排序方式", selection: $sort) {
                    ForEach(RssArticleSort.allCases) { item in
                        Label(item.label, systemImage: item.systemImage).tag(item)
                    }
                }
                Divider()
                Button {
                    path.append(AppRoute.rssSourceList)
                } label: {
                    Label("订阅源管理", systemImage: "dot.radiowaves.up.forward")
                }
                Button {
                    path.append(AppRoute.ruleSubs)
                } label: {
                    Label("规则订阅", systemImage: "clock.arrow.trianglehead.2.counterclockwise.rotate.90")
                }
                Button {
                    path.append(AppRoute.rssCache)
                } label: {
                    Label("缓存管理", systemImage: "internaldrive")
                }
                Divider()
                Button {
                    Task { await importBundled() }
                } label: {
                    Label("导入内置示例订阅源", systemImage: "shippingbox")
                }
                Button {
                    showFileImporter = true
                } label: {
                    Label("从文件导入订阅源", systemImage: "folder")
                }
            } label: {
                Label("更多", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("rss.more")
        }
    }

    // MARK: - Data

    private var canSearchOnline: Bool {
        let key = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }
        return app.rssSources.contains { source in
            source.enabled && !((source.searchUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                && (sourceFilter == nil || source.sourceUrl == sourceFilter)
        }
    }

    private var filteredArticles: [RssArticle] {
        let scoped = sourceFilter.map { origin in app.rssArticles.filter { $0.origin == origin } } ?? app.rssArticles
        var names: [String: String] = [:]
        for source in app.rssSources { names[source.sourceUrl] = source.sourceName }
        return AppEnvironment.filterArticles(scoped, query: searchText, sourceNames: names, sort: sort)
    }

    private var filteredStars: [RssStar] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return app.rssStars }
        return app.rssStars.filter { star in
            star.title.lowercased().contains(keyword)
                || (star.description ?? "").lowercased().contains(keyword)
                || (app.rssSource(for: star.origin)?.sourceName ?? star.origin).lowercased().contains(keyword)
        }
    }

    private var filteredRecords: [RssReadRecord] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return app.rssReadRecords }
        return app.rssReadRecords.filter { record in
            (record.title ?? "").lowercased().contains(keyword)
                || record.record.lowercased().contains(keyword)
                || (app.rssSource(for: record.origin)?.sourceName ?? record.origin).lowercased().contains(keyword)
        }
    }

    // MARK: - Actions

    private func triggerRefresh() {
        guard !isRefreshing else { return }
        refreshTask?.cancel()
        refreshTask = Task { await refreshAll() }
    }

    private func refreshAll() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let summary = await app.refreshRssAll(origin: sourceFilter)
        statusMessage = summary.summaryText
        if summary.failureCount == 0 { remoteResults = [] }
    }

    private func performOnlineSearch() async {
        let key = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let targets = app.rssSources.filter { source in
            source.enabled && !((source.searchUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                && (sourceFilter == nil || source.sourceUrl == sourceFilter)
        }
        guard !targets.isEmpty else {
            statusMessage = "当前订阅源未配置搜索 URL（searchUrl）"
            return
        }
        isSearchingOnline = true
        defer { isSearchingOnline = false }
        var collected: [RssArticle] = []
        var failures: [String] = []
        for source in targets {
            do {
                collected.append(contentsOf: try await app.searchRss(source: source, key: key))
            } catch is CancellationError {
                break
            } catch {
                failures.append("\(source.sourceName)：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)")
            }
        }
        remoteResults = collected
        if collected.isEmpty {
            statusMessage = failures.isEmpty ? "在线搜索没有结果" : "在线搜索失败：\(failures[0])"
        } else if !failures.isEmpty {
            statusMessage = "在线搜索命中 \(collected.count) 篇，\(failures.count) 个源失败"
        } else {
            statusMessage = "在线搜索命中 \(collected.count) 篇"
        }
    }

    private func toggleStar(_ article: RssArticle) async {
        do {
            let starred = try await app.toggleRssStar(article)
            statusMessage = starred ? "已收藏：\(article.title)" : "已取消收藏：\(article.title)"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func toggleRead(_ article: RssArticle) async {
        do {
            let updated = try await app.markRssRead(article, read: !article.read)
            statusMessage = updated.read ? "已标为已读" : "已标为未读"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func deleteArticle(_ article: RssArticle) async {
        do {
            try await app.deleteRssArticle(article)
            statusMessage = article.read ? "已删除文章缓存（收藏保留）" : "已删除文章缓存"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func removeStar(_ star: RssStar) async {
        do {
            try await app.removeRssStar(star)
            statusMessage = "已取消收藏"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func deleteRecord(_ record: RssReadRecord) async {
        do {
            try await app.deleteRssReadRecord(record)
            statusMessage = "已删除阅读记录"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func markAllRead() async {
        do {
            let count = try await app.markAllRssRead(origin: section == .articles ? sourceFilter : nil)
            statusMessage = count > 0 ? "已全部标为已读（\(count) 篇）" : "没有未读文章"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func clearRecords() async {
        do {
            let count = try await app.clearRssReadRecords()
            statusMessage = "已清空 \(count) 条阅读记录"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func importBundled() async {
        do {
            let result = try await app.importBundledRssSources()
            statusMessage = result.summary
        } catch {
            alertMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }

    private func handleRssFileImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            alertMessage = "读取文件失败：\(error.localizedDescription)"
        case .success(let url):
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                Task {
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

// MARK: - Row content

struct RssArticleRowContent: View {
    @Environment(\.legadoTheme) private var theme
    let title: String
    let sourceName: String
    let dateText: String
    let summary: String
    let read: Bool
    let starred: Bool
    let hasContent: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(read ? Color.clear : theme.accent)
                .frame(width: 8, height: 8)
                .padding(.top, 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title.isEmpty ? "无标题" : title)
                        .font(.subheadline.weight(read ? .regular : .semibold))
                        .foregroundStyle(read ? theme.textSecondary : theme.textPrimary)
                        .lineLimit(2)
                    if starred {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    if hasContent {
                        Image(systemName: "arrow.down.circle")
                            .font(.caption2)
                            .foregroundStyle(theme.textSecondary)
                            .accessibilityLabel("已缓存正文")
                    }
                }
                HStack(spacing: 6) {
                    if !sourceName.isEmpty {
                        Text(sourceName)
                            .lineLimit(1)
                    }
                    if !dateText.isEmpty {
                        Text("·")
                        Text(dateText)
                            .monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(theme.textSecondary)
                if !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Date format

enum RssDateFormat {
    /// 优先使用解析后的毫秒时间戳（`order`），否则回退原始 `pubDate` 文本。
    static func display(order: Int64, pubDate: String?) -> String {
        if order > 1_000_000_000_000 {
            let date = Date(timeIntervalSince1970: Double(order) / 1000)
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        if order > 1_000_000_000 {
            let date = Date(timeIntervalSince1970: Double(order))
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        return pubDate ?? ""
    }
}

#Preview {
    RSSView()
        .environment(AppEnvironment())
        .legadoTheme(.light)
}
