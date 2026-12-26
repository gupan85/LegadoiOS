import SwiftUI
import LegadoCore
import LegadoUI
import LegadoTransfer

extension SearchBook {
    /// 搜索结果转为书籍详情/书架模型（目录地址先默认指向详情页，加载详情后会更新）。
    func asBook(sourceType: Int = 0) -> Book {
        Book(
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            origin: origin,
            originName: originName,
            name: name,
            author: author,
            kind: kind,
            coverUrl: coverUrl,
            intro: intro,
            type: sourceType,
            latestChapterTitle: lastChapter,
            wordCount: wordCount
        )
    }
}

/// 书籍详情：加载书源详情规则，展示封面/元数据/简介，支持加入书架与进入目录。
struct BookDetailView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var book: Book
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isAdding = false
    @State private var introExpanded = false
    @State private var didLoad = false
    @State private var autoTaskMessage: String?
    @State private var showChangeSource = false

    init(book: Book) {
        _book = State(initialValue: book)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在加载详情…")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
                if let errorMessage {
                    errorCard(errorMessage)
                }
                actionButtons
                introCard
                infoCard
            }
            .padding(16)
        }
        .background(theme.background)
        .navigationTitle(book.name.isEmpty ? "书籍详情" : book.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadInfo() }
        .sheet(isPresented: $showChangeSource) {
            ChangeBookSourceView(book: book) { changed in
                book = changed
                errorMessage = nil
            }
        }
    }

    private var onShelf: Bool {
        app.isOnBookshelf(book)
    }

    // MARK: - Cards

    private var headerCard: some View {
        HStack(alignment: .top, spacing: 14) {
            BookCoverView(
                urlString: book.displayCover,
                title: book.name,
                author: book.author,
                width: 96,
                height: 128,
                cornerRadius: 10
            )
            VStack(alignment: .leading, spacing: 6) {
                Text(book.name.isEmpty ? "未命名书籍" : book.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(3)
                if !book.author.isEmpty {
                    Label(book.author, systemImage: "person")
                        .font(.subheadline)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                if let kind = book.kind, !kind.isEmpty {
                    Text(kind)
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(2)
                }
                if let latest = book.latestChapterTitle, !latest.isEmpty {
                    Label(latest, systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    LegadoTag(book.originName.isEmpty ? "未知来源" : book.originName, systemImage: "square.stack.3d.up")
                    if let words = book.wordCount, !words.isEmpty {
                        LegadoTag(words, systemImage: "textformat.size")
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func errorCard(_ message: String) -> some View {
        LegadoGlassCard(cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Label("详情加载失败", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.accent)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(theme.textPrimary)
                    .textSelection(.enabled)
                Button("重试") {
                    didLoad = false
                    Task { await loadInfo() }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        VStack(spacing: 10) {
            if onShelf {
                Button {
                    app.openReader(book)
                } label: {
                    Label(hasProgress ? "继续阅读" : "开始阅读", systemImage: "book")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .accessibilityIdentifier("bookDetail.read")
            }
            HStack(spacing: 12) {
                Button {
                    Task { await addToShelf() }
                } label: {
                    if isAdding {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Label(onShelf ? "已在书架" : "加入书架", systemImage: onShelf ? "checkmark.circle.fill" : "plus.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .tint(theme.accent)
                .disabled(onShelf || isAdding)

                NavigationLink(value: AppRoute.toc(book)) {
                    Label("查看目录", systemImage: "list.bullet.indent")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(theme.accent)
            }
            HStack(spacing: 12) {
                NavigationLink(value: AppRoute.cacheExport(book)) {
                    Label("缓存与导出", systemImage: "arrow.down.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(theme.accent)
                .accessibilityIdentifier("bookDetail.cacheExport")

                Button {
                    Task { await createAutoTask() }
                } label: {
                    Label("目录更新任务", systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(theme.accent)
                .accessibilityIdentifier("bookDetail.autoTask")
            }
            if !book.isLocal {
                Button {
                    showChangeSource = true
                } label: {
                    Label("换源", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(theme.accent)
                .accessibilityIdentifier("bookDetail.changeSource")
            }
            if let autoTaskMessage {
                Text(autoTaskMessage)
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 为当前书生成每天 08:00 的目录更新任务（同一本书已有任务时直接提示）。
    private func createAutoTask() async {
        if let existing = app.autoTaskRules.first(where: { $0.name == "更新《\(book.name)》" }) {
            autoTaskMessage = "已有同一本书的目录更新任务（#\(existing.id)）"
            return
        }
        let task = AutoTaskContext.bookUpdateTask(for: book)
        let ok = await app.saveAutoTaskRule(task)
        autoTaskMessage = ok ? "已创建目录更新任务，到「我的 → 自动任务」查看" : (app.transferMessage ?? "创建任务失败")
    }

    /// 已有阅读进度时显示「继续阅读」。
    private var hasProgress: Bool { (book.durChapterTime > 0) || book.durChapterIndex > 0 || book.durChapterPos > 0 }

    @ViewBuilder
    private var introCard: some View {
        if let intro = book.displayIntro?.trimmingCharacters(in: .whitespacesAndNewlines), !intro.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("简介")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Text(intro)
                    .font(.footnote)
                    .lineSpacing(4)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(introExpanded ? nil : 5)
                    .textSelection(.enabled)
                if intro.count > 120 {
                    Button(introExpanded ? "收起" : "展开") {
                        withAnimation(.snappy) { introExpanded.toggle() }
                    }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.borderless)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
        }
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("书籍信息")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
            infoRow(title: "来源", value: book.originName.isEmpty ? "—" : book.originName)
            infoRow(title: "分类", value: (book.kind?.isEmpty ?? true) ? "—" : (book.kind ?? "—"))
            infoRow(title: "字数", value: (book.wordCount?.isEmpty ?? true) ? "—" : (book.wordCount ?? "—"))
            infoRow(title: "最新章", value: (book.latestChapterTitle?.isEmpty ?? true) ? "—" : (book.latestChapterTitle ?? "—"))
            infoRow(title: "目录地址", value: book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl, monospaced: true)
            infoRow(title: "书源地址", value: book.origin.isEmpty ? "—" : book.origin, monospaced: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
    }

    private func infoRow(title: String, value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(monospaced ? .caption.monospaced() : .footnote)
                .foregroundStyle(theme.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Actions

    private func loadInfo() async {
        guard !didLoad else { return }
        didLoad = true
        // 同名同作者的书已在书架（即使来自别的书源）时，展示书架里的那一条，避免出现重复书详情。
        if !book.isLocal, let shelf = app.shelfBook(sameAs: book.name, author: book.author), !shelf.isLocal, shelf.bookUrl != book.bookUrl {
            book = shelf
        }
        guard let source = app.source(for: book.origin) else {
            errorMessage = "未找到该书源（可能已被删除），无法加载详情。"
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            let detailed = try await app.webBook.bookInfo(source: source, book: book)
            book = Self.merge(detailed, fallback: book)
            if app.isOnBookshelf(book) {
                _ = try? await app.addToBookshelf(book)
            }
        } catch {
            errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
        isLoading = false
    }

    /// 详情规则未解析出的字段回退为搜索/书架已有数据。
    private static func merge(_ detailed: Book, fallback: Book) -> Book {
        var merged = detailed
        if merged.name.isEmpty { merged.name = fallback.name }
        if merged.author.isEmpty { merged.author = fallback.author }
        if merged.kind == nil { merged.kind = fallback.kind }
        if merged.intro == nil { merged.intro = fallback.intro }
        if merged.coverUrl == nil { merged.coverUrl = fallback.coverUrl }
        if merged.latestChapterTitle == nil { merged.latestChapterTitle = fallback.latestChapterTitle }
        if merged.wordCount == nil { merged.wordCount = fallback.wordCount }
        if merged.origin.isEmpty { merged.origin = fallback.origin }
        if merged.originName.isEmpty { merged.originName = fallback.originName }
        if merged.tocUrl.isEmpty { merged.tocUrl = fallback.tocUrl.isEmpty ? merged.bookUrl : fallback.tocUrl }
        return merged
    }

    private func addToShelf() async {
        isAdding = true
        defer { isAdding = false }
        do {
            let saved = try await app.addToBookshelf(book)
            book = saved
        } catch {
            errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }
}

#Preview {
    NavigationStack {
        BookDetailView(book: Book(bookUrl: "https://example.com/book/1", origin: "https://example.com", originName: "示例源", name: "示例书籍", author: "作者"))
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
