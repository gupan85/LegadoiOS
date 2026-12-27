import SwiftUI
import LegadoCore
import LegadoUI

/// 换源时把阅读进度/章节映射到新目录（对齐 Android 的 BookHelp.getDurChapter 思路）。
enum BookSourceChangeMigration {
    static func adjustedChapterIndex(oldIndex: Int, oldTitle: String?, oldCount: Int, newChapters: [BookChapter]) -> Int {
        guard !newChapters.isEmpty else { return 0 }
        if oldIndex <= 0 { return 0 }
        let newSize = newChapters.count
        var approximate = oldIndex
        if oldCount > 0 {
            approximate = Int(Double(oldIndex) * Double(newSize) / Double(oldCount))
            approximate = max(0, min(newSize - 1, approximate))
        }
        let lower = max(0, min(oldIndex, approximate) - 10)
        let upper = min(newSize - 1, max(oldIndex, approximate) + 10)
        if let oldTitle, !oldTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, lower <= upper {
            let target = normalized(oldTitle)
            if let hit = (lower...upper).first(where: { normalized(newChapters[$0].title) == target }) { return hit }
            if let hit = (lower...upper).first(where: {
                let title = normalized(newChapters[$0].title)
                return !title.isEmpty && (title.contains(target) || target.contains(title))
            }) { return hit }
            if let number = chapterNumber(oldTitle),
               let hit = (lower...upper).first(where: { chapterNumber(newChapters[$0].title) == number }) { return hit }
        }
        return max(0, min(oldIndex, newSize - 1))
    }

    private static func normalized(_ text: String) -> String {
        text.filter { !$0.isWhitespace }
    }

    private static func chapterNumber(_ title: String) -> Int? {
        guard let range = title.range(of: #"第\s*(\d+)\s*[章节回]"#, options: .regularExpression) else { return nil }
        return Int(title[range].filter(\.isNumber)) ?? nil
    }
}

extension AppEnvironment {
    /// 更换书源：用候选书源重新加载详情与目录，保留阅读进度和自定义信息，并迁移书签/高亮/笔记。
    @discardableResult
    func changeBookSource(_ oldBook: Book, to candidate: SearchBook) async throws -> Book {
        let store = try requireStore()
        guard !oldBook.isLocal else { throw LegadoError.unsupported("本地书籍不支持换源") }
        guard oldBook.bookUrl != candidate.bookUrl else { return oldBook }
        guard let source = source(for: candidate.origin) else {
            throw LegadoError.storage("未找到所选书源（可能已被删除）")
        }

        let candidateBook = candidate.asBook(sourceType: source.bookSourceType.rawValue)
        let detailed = try await webBook.bookInfo(source: source, book: candidateBook)
        var newBook = mergeBookInfo(detailed, fallback: candidateBook)
        let chapters = try await webBook.chapterList(source: source, book: newBook)
        guard !chapters.isEmpty else { throw LegadoError.parse("该来源没有可用目录") }

        let oldChapters = (try? await store.chapters(bookUrl: oldBook.bookUrl)) ?? []
        let oldCount = oldBook.totalChapterNum > 0 ? oldBook.totalChapterNum : oldChapters.count
        let migratedIndex = BookSourceChangeMigration.adjustedChapterIndex(
            oldIndex: oldBook.durChapterIndex, oldTitle: oldBook.durChapterTitle,
            oldCount: oldCount, newChapters: chapters
        )

        newBook.durChapterIndex = migratedIndex
        newBook.durChapterTitle = chapters.indices.contains(migratedIndex) ? chapters[migratedIndex].title : oldBook.durChapterTitle
        newBook.durChapterPos = oldBook.durChapterPos
        newBook.durChapterTime = oldBook.durChapterTime
        newBook.durVolumeIndex = oldBook.durVolumeIndex
        newBook.chapterInVolumeIndex = oldBook.chapterInVolumeIndex
        newBook.group = oldBook.group
        newBook.order = oldBook.order
        newBook.customCoverUrl = oldBook.customCoverUrl
        newBook.customCoverPath = oldBook.customCoverPath
        newBook.persistedCoverUrl = oldBook.persistedCoverUrl
        newBook.customIntro = oldBook.customIntro
        newBook.customTag = oldBook.customTag
        newBook.readConfig = oldBook.readConfig
        newBook.canUpdate = oldBook.canUpdate
        newBook.totalChapterNum = chapters.count

        try await store.replaceBookAfterSourceChange(from: oldBook.bookUrl, to: newBook, chapters: chapters)
        await migrateAnnotations(from: oldBook, to: newBook, oldChapters: oldChapters,
                                 newChapters: chapters, oldCount: oldCount)
        await refreshBooks()
        return newBook
    }

    /// 详情规则未解析出的字段回退为搜索/旧书中的已有数据。
    private func mergeBookInfo(_ detailed: Book, fallback: Book) -> Book {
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

    private func migrateAnnotations(from oldBook: Book, to newBook: Book, oldChapters: [BookChapter],
                                    newChapters: [BookChapter], oldCount: Int) async {
        guard let store else { return }
        let oldURL = oldBook.bookUrl
        let newURL = newBook.bookUrl

        if let bookmarks = try? await store.bookmarks(bookUrl: oldURL) {
            for old in bookmarks {
                var bookmark = old
                let oldChapterTitle = oldChapters.indices.contains(old.chapterIndex) ? oldChapters[old.chapterIndex].title : nil
                bookmark.bookUrl = newURL
                bookmark.bookName = newBook.name
                bookmark.bookAuthor = newBook.author
                bookmark.chapterIndex = BookSourceChangeMigration.adjustedChapterIndex(
                    oldIndex: old.chapterIndex, oldTitle: oldChapterTitle,
                    oldCount: oldCount, newChapters: newChapters
                )
                try? await store.saveBookmark(bookmark)
                try? await store.deleteBookmark(id: old.id)
            }
        }

        if let highlights = try? await store.highlights(bookUrl: oldURL) {
            for old in highlights {
                var highlight = old
                let oldId = old.id ?? "\(old.bookUrl)|\(old.chapterIndex)|\(old.chapterPos)|\(old.chapterPosEnd)"
                let oldChapterTitle = oldChapters.indices.contains(old.chapterIndex) ? oldChapters[old.chapterIndex].title : old.chapterName
                let index = BookSourceChangeMigration.adjustedChapterIndex(
                    oldIndex: old.chapterIndex, oldTitle: oldChapterTitle,
                    oldCount: oldCount, newChapters: newChapters
                )
                highlight.bookUrl = newURL
                highlight.bookName = newBook.name
                highlight.bookAuthor = newBook.author
                highlight.chapterIndex = index
                if newChapters.indices.contains(index) {
                    highlight.chapterName = newChapters[index].title
                    highlight.chapterUrl = newChapters[index].url
                }
                highlight.id = "\(newURL)|\(index)|\(highlight.chapterPos)|\(highlight.chapterPosEnd)"
                try? await store.saveHighlight(highlight)
                try? await store.deleteHighlight(id: oldId)
            }
        }

        if let memo = try? await store.memo(bookUrl: oldURL) {
            try? await store.saveMemo(BookMemo(bookUrl: newURL, content: memo.content, updatedAt: memo.updatedAt))
        }
    }
}

/// 换源面板：按书名+作者搜索其它已启用书源，选中后确认更换。
struct ChangeBookSourceView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    let book: Book
    let onChanged: (Book) -> Void

    @State private var isSearching = false
    @State private var hasStarted = false
    @State private var completed = 0
    @State private var total = 0
    @State private var failedSources = 0
    @State private var candidates: [SearchBook] = []
    @State private var errorMessage: String?
    @State private var applyingURL: String?
    @State private var pending: SearchBook?
    @State private var confirmPresented = false
    @State private var searchTask: Task<Void, Never>?
    @State private var searchGeneration = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("《\(book.name)》 · \(book.author)")
                        .font(.subheadline)
                        .foregroundStyle(theme.textSecondary)
                    Text("只能换到书名相同、作者相同的其它书源。")
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)

                    if isSearching {
                        GroupBox {
                            VStack(alignment: .leading, spacing: 8) {
                                ProgressView(value: Double(completed), total: Double(max(total, 1)))
                                    .tint(theme.accent)
                                Text("正在搜索书源（\(completed)/\(total)）…")
                                    .font(.footnote)
                                    .foregroundStyle(theme.textSecondary)
                                    .accessibilityIdentifier("changeSource.progress")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(theme.accent)
                            .textSelection(.enabled)
                    }

                    if !isSearching && candidates.isEmpty && errorMessage == nil && hasStarted {
                        Text("没有找到更多可换的书源。")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }

                    ForEach(candidates) { candidate in
                        candidateRow(candidate)
                    }
                }
                .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(theme.background)
            .navigationTitle("换源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("changeBookSource.close")
                }
            }
            .onAppear {
                guard !hasStarted else { return }
                hasStarted = true
                startSearch()
            }
            .onDisappear {
                searchGeneration += 1
                searchTask?.cancel()
            }
            .alert("确认更换书源？", isPresented: $confirmPresented, presenting: pending) { candidate in
                Button("换源到\(candidate.originName.isEmpty ? "所选来源" : candidate.originName)") {
                    apply(candidate)
                }
                Button("取消", role: .cancel) {}
            } message: { candidate in
                Text("《\(book.name)》将使用 \(candidate.originName) 重新加载详情与目录，阅读进度尽量保留。")
            }
        }
    }

    private func candidateRow(_ candidate: SearchBook) -> some View {
        Button {
            pending = candidate
            confirmPresented = true
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(candidate.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text("\(candidate.author) · \(candidate.originName)")
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                    if let last = candidate.lastChapter, !last.isEmpty {
                        Text(last)
                            .font(.caption)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if applyingURL == candidate.bookUrl {
                    ProgressView()
                } else {
                    Text("换源")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(applyingURL != nil)
        .accessibilityIdentifier("changeSource.row.\(candidate.origin)")
    }

    private func startSearch() {
        let name = book.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { errorMessage = "书名为空，无法换源搜索。"; return }
        let sources = SearchService.searchableSources(from: app.bookSources)
            .filter { $0.bookSourceUrl != book.origin }
        guard !sources.isEmpty else { errorMessage = "没有可用于换源的已启用书源。"; return }
        total = sources.count
        completed = 0
        failedSources = 0
        candidates = []
        errorMessage = nil
        isSearching = true
        searchGeneration += 1
        let generation = searchGeneration
        let matches: @Sendable (String, String, String?) -> Bool = { candidateName, candidateAuthor, _ in
            candidateName.trimmingCharacters(in: .whitespacesAndNewlines) == name
                && (author.isEmpty || candidateAuthor.contains(author))
        }

        searchTask = Task { @MainActor in
            _ = await SearchService.search(keyword: name, sources: sources, webBook: app.webBook,
                filter: matches,
                onOutcome: { outcome in
                    Task { @MainActor in
                        guard generation == searchGeneration else { return }
                        completed += 1
                        if outcome.isSuccess {
                            for match in outcome.books
                            where matches(match.name, match.author, nil) {
                                if !candidates.contains(where: { $0.id == match.id }) { candidates.append(match) }
                            }
                        } else {
                            failedSources += 1
                        }
                    }
                })
            guard generation == searchGeneration else { return }
            isSearching = false
            if candidates.isEmpty && errorMessage == nil {
                errorMessage = failedSources > 0
                    ? "没有找到同名同作者的书源（\(failedSources) 个书源搜索失败）。"
                    : "没有找到同名同作者的其它书源。"
            }
        }
    }

    private func apply(_ candidate: SearchBook) {
        guard applyingURL == nil else { return }
        applyingURL = candidate.bookUrl
        Task { @MainActor in
            do {
                // 取书架上最新记录：调用方持有的 book 可能是进入页面时的快照，缺少之后保存的阅读进度。
                let latest = app.books.first(where: { $0.bookUrl == book.bookUrl }) ?? book
                let updated = try await app.changeBookSource(latest, to: candidate)
                applyingURL = nil
                onChanged(updated)
                dismiss()
            } catch {
                applyingURL = nil
                errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            }
        }
    }
}
