import SwiftUI
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 目录页：加载章节列表、标记 VIP/付费/分卷、本地搜索章节、点击章节预览正文。
struct TocView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var book: Book
    @State private var chapters: [BookChapter] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var filter = ""
    @State private var isAdding = false
    @State private var didLoad = false

    init(book: Book) {
        _book = State(initialValue: book)
    }

    var body: some View {
        Group {
            if isLoading && chapters.isEmpty {
                VStack(spacing: 10) {
                    ProgressView().tint(theme.accent)
                    Text("正在加载目录…")
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if chapters.isEmpty, let errorMessage {
                ContentUnavailableView {
                    Label("目录加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") {
                        didLoad = false
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                }
            } else if chapters.isEmpty {
                ContentUnavailableView {
                    Label("目录为空", systemImage: "list.bullet.indent")
                } description: {
                    Text("书源目录规则可能未匹配到章节，可在书源调试页的「目录」步骤检查。")
                } actions: {
                    Button("重试") {
                        didLoad = false
                        Task { await load() }
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                chapterList
            }
        }
        .background(theme.background)
        .navigationTitle(book.name.isEmpty ? "目录" : "\(book.name) · 目录")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索章节")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !app.isOnBookshelf(bookUrl: book.bookUrl) {
                    Button {
                        Task { await addToShelf() }
                    } label: {
                        if isAdding {
                            ProgressView()
                        } else {
                            Label("加入书架", systemImage: "plus.circle")
                        }
                    }
                    .disabled(isAdding)
                }
            }
        }
        .task { await load() }
        .onAppear { syncBookFromShelf() }
    }

    /// 加入书架后同步为最新的书籍记录（含进度字段）。
    private func syncBookFromShelf() {
        if let shelf = app.books.first(where: { $0.bookUrl == book.bookUrl }) {
            book = shelf
        }
    }

    // MARK: - List

    private var filteredChapters: [BookChapter] {
        let keyword = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return chapters }
        return chapters.filter { $0.title.localizedCaseInsensitiveContains(keyword) }
    }

    private var vipCount: Int {
        chapters.filter(\.isVip).count
    }

    private var chapterList: some View {
        List {
            Section {
                ForEach(filteredChapters) { chapter in
                    if chapter.isVolume {
                        chapterRow(chapter)
                            .listRowBackground(theme.background)
                    } else {
                        Button {
                            app.openReader(book, startChapterIndex: chapter.index, startChapterPos: 0)
                        } label: {
                            chapterRow(chapter)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(theme.background)
                        .accessibilityIdentifier("toc.chapter.\(chapter.index)")
                    }
                }
            } header: {
                Text(sectionHeader)
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private var sectionHeader: String {
        var parts = ["共 \(chapters.count) 章"]
        if vipCount > 0 { parts.append("VIP \(vipCount) 章") }
        let keyword = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyword.isEmpty { parts.append("匹配 \(filteredChapters.count) 章") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func chapterRow(_ chapter: BookChapter) -> some View {
        if chapter.isVolume {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.footnote)
                    .foregroundStyle(theme.accent)
                Text(chapter.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(chapter.index + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
                    .frame(minWidth: 30, alignment: .trailing)
                Text(chapter.title.isEmpty ? "第 \(chapter.index + 1) 章" : chapter.title)
                    .font(.subheadline)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if chapter.isVip {
                    LegadoTag("VIP")
                }
                if chapter.isPay {
                    LegadoTag("付费")
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Actions

    private func load() async {
        guard !didLoad else { return }
        didLoad = true
        guard let source = app.source(for: book.origin) else {
            errorMessage = "未找到该书源（可能已被删除），无法加载目录。"
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            var detail = book
            if detail.tocUrl.isEmpty || detail.tocUrl == detail.bookUrl {
                if let info = try? await app.webBook.bookInfo(source: source, book: detail) {
                    detail = info
                }
            }
            if detail.tocUrl.isEmpty { detail.tocUrl = detail.bookUrl }
            book = detail
            chapters = try await app.webBook.chapterList(source: source, book: detail)
        } catch {
            errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
        isLoading = false
    }

    private func addToShelf() async {
        isAdding = true
        defer { isAdding = false }
        do {
            book = try await app.addToBookshelf(book)
        } catch {
            errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }
}

#Preview {
    NavigationStack {
        TocView(book: Book(bookUrl: "https://example.com/book/1", origin: "https://example.com", originName: "示例源", name: "示例书籍"))
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
