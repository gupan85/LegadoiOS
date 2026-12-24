import Foundation
import LegadoCore
import LegadoReader

/// 进入阅读器后自动执行的朗读动作（来自底栏附属条的朗读控件）。
enum ReaderAutoReadAloudAction: Hashable {
    case none
    case play
    case previousSentence
    case nextSentence
}

/// 全屏阅读器呈现请求：书籍 + 可选起始章节/字符偏移（nil 表示从上次进度继续）。
struct ReaderPresentation: Identifiable, Hashable {
    let id = UUID()
    var book: Book
    var startChapterIndex: Int?
    var startChapterPos: Int?
    var autoReadAloudAction: ReaderAutoReadAloudAction = .none
}

/// AppEnvironment 的阅读器相关扩展：目录加载、章节正文取数、本地书导入。
extension AppEnvironment {
    /// 全屏打开阅读器（覆盖 Tab 底栏与底部附属条）。
    func openReader(
        _ book: Book,
        startChapterIndex: Int? = nil,
        startChapterPos: Int? = nil,
        autoReadAloudAction: ReaderAutoReadAloudAction = .none
    ) {
        readerPresentation = ReaderPresentation(
            book: book,
            startChapterIndex: startChapterIndex,
            startChapterPos: startChapterPos,
            autoReadAloudAction: autoReadAloudAction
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
    func readerContent(book: Book, chapter: BookChapter, chapters: [BookChapter], preferCache: Bool = true) async throws -> (title: String, content: String) {
        let store = try requireStore()
        if preferCache, let cached = try? await store.cachedChapter(bookUrl: book.bookUrl, chapterIndex: chapter.index) {
            try? await store.touchCachedChapter(bookUrl: book.bookUrl, chapterIndex: chapter.index)
            return (cached.title, cached.content)
        }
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

    /// 导入本地书（TXT/EPUB/PDF/MOBI/AZW3/UMD）：统一解析、落盘（资源/封面/PDF 原文件/多级目录）、入库书架。
    @discardableResult
    func importLocalBook(data: Data, fileName: String) async throws -> Book {
        let store = try requireStore()
        // 数据库有 TXT 目录规则时使用用户管理的规则，否则回退到内置默认规则（Phase 7）。
        let storedRules = (try? await store.txtTocRules()) ?? []
        let rules = storedRules.isEmpty ? nil : storedRules
        let parsed = try await LocalBookImporter.parse(data: data, fileName: fileName, rules: rules)
        let book = try await LocalBookImporter.persist(parsed: parsed, fileName: fileName, store: store, originalData: data)
        await refreshBooks()
        return book
    }

    /// 本地书持久化的多级目录（EPUB/MOBI/PDF 层级；TXT 为扁平章节）；非本地书返回空。
    func localBookTOC(for book: Book) async -> [ParsedTOCNode] {
        guard book.isLocal else { return [] }
        return LocalBookImporter.tocNodes(for: book.bookUrl)
    }

    /// 修改本书级配置（`Book.readConfig`）并持久化。
    @discardableResult
    func saveBookReadConfig(bookUrl: String, mutate: (inout BookReadConfig) -> Void) async throws -> Book? {
        let store = try requireStore()
        guard var book = try await store.book(bookUrl: bookUrl) else { return nil }
        var config = book.readConfig ?? BookReadConfig()
        mutate(&config)
        book.readConfig = config
        try await store.saveBook(book)
        await refreshBooks()
        return book
    }

    /// 开启/关闭本书独立排版配置；开启时写入当前全局排版快照。
    @discardableResult
    func setBookUseIndependentConfig(bookUrl: String, enabled: Bool, snapshot: ReadConfig) async throws -> Book? {
        try await saveBookReadConfig(bookUrl: bookUrl) { config in
            config.useIndependentConfig = enabled
            if enabled { config.independentReadConfig = snapshot }
        }
    }

    /// 便捷：直接修改本书排版快照（保留其他 `BookReadConfig` 字段）。
    func persistBookIndependentConfig(bookUrl: String, snapshot: ReadConfig) async {
        _ = try? await saveBookReadConfig(bookUrl: bookUrl) { config in
            config.independentReadConfig = snapshot
        }
    }

    /// 设置本书目录反转顺序。
    @discardableResult
    func setBookReverseToc(bookUrl: String, enabled: Bool) async throws -> Book? {
        try await saveBookReadConfig(bookUrl: bookUrl) { $0.reverseToc = enabled }
    }

    /// 本书备忘（BookMemo）。
    func memo(bookUrl: String) async -> BookMemo? {
        guard let store = try? requireStore() else { return nil }
        return try? await store.memo(bookUrl: bookUrl)
    }

    func saveMemo(_ memo: BookMemo) async throws {
        try await requireStore().saveMemo(memo)
    }
}
