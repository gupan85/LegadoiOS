import Foundation
import LegadoCore
import LegadoReader

/// 全屏阅读器呈现请求：书籍 + 可选起始章节/字符偏移（nil 表示从上次进度继续）。
struct ReaderPresentation: Identifiable, Hashable {
    let id = UUID()
    var book: Book
    var startChapterIndex: Int?
    var startChapterPos: Int?
}

/// AppEnvironment 的阅读器相关扩展：目录加载、章节正文取数、本地书导入。
extension AppEnvironment {
    /// 全屏打开阅读器（覆盖 Tab 底栏与底部附属条）。
    func openReader(_ book: Book, startChapterIndex: Int? = nil, startChapterPos: Int? = nil) {
        readerPresentation = ReaderPresentation(
            book: book, startChapterIndex: startChapterIndex, startChapterPos: startChapterPos
        )
    }

    /// 读取/拉取目录：本地书读数据库；网络书优先读缓存的 chapters 表，无则按书源规则拉取并落库。
    func readingChapters(for book: Book) async throws -> [BookChapter] {
        let store = try requireStore()
        let existing = try await store.chapters(bookUrl: book.bookUrl)
        if !existing.isEmpty { return existing }
        guard !book.isLocal else { return [] }
        guard let source = source(for: book.origin) else {
            throw LegadoError.rule("未找到书源「\(book.originName)」，无法加载目录")
        }
        let loaded = try await webBook.chapterList(source: source, book: book)
        guard !loaded.isEmpty else { throw LegadoError.parse("目录为空，书源规则可能已失效") }
        try await store.saveChapters(bookUrl: book.bookUrl, loaded)
        if var updated = try await store.book(bookUrl: book.bookUrl) {
            updated.totalChapterNum = loaded.count
            updated.latestChapterTitle = loaded.last?.title ?? updated.latestChapterTitle
            try await store.saveBook(updated)
            await refreshBooks()
        }
        return loaded
    }

    /// 章节正文：本地书读 local_contents；网络书走 WebBook.content（与现网书源规则一致）。
    func readerContent(book: Book, chapter: BookChapter, chapters: [BookChapter]) async throws -> (title: String, content: String) {
        let store = try requireStore()
        if book.isLocal {
            guard let content = try await store.localContent(bookUrl: book.bookUrl, index: chapter.index) else {
                throw LegadoError.reader("本地章节内容缺失：\(chapter.title)")
            }
            return (chapter.title, content)
        }
        guard let source = source(for: book.origin) else {
            throw LegadoError.reader("未找到书源「\(book.originName)」")
        }
        let nextUrl = chapters.first(where: { $0.index == chapter.index + 1 })?.url
        let content = try await webBook.content(source: source, book: book, chapter: chapter, nextChapterUrl: nextUrl)
        let title = content.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? chapter.title : content.title
        return (title, content.text)
    }

    /// 导入本地 TXT/EPUB：解析、落盘、入库书架。
    @discardableResult
    func importLocalBook(data: Data, fileName: String) async throws -> Book {
        let store = try requireStore()
        let parsed = try await LocalBookImporter.parse(data: data, fileName: fileName)
        let book = try await LocalBookImporter.persist(parsed: parsed, fileName: fileName, store: store)
        await refreshBooks()
        return book
    }
}
