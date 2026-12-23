import Foundation
import LegadoCore
import LegadoNetwork

/// JS 单文件书源业务编排（对齐 Android `JsSourceBook` + `JsSourceReview`）。
///
/// 搜索 / 发现 / 详情 / 目录 / 正文 / 批量正文 / 段评均通过 `JsSourceEngine` 调用脚本顶层函数；
/// 每次调用新建 scope，书源之间与并发调用之间互不污染。
public struct JsSourceBook: Sendable {
    public let context: RuleEngineContext

    public init(context: RuleEngineContext) {
        self.context = context
    }

    private func engine(for source: BookSource) -> JsSourceEngine {
        JsSourceEngine(source: source, context: context)
    }

    // MARK: - Search / Explore

    public func search(
        source: BookSource, key: String, page: Int = 1,
        filter: (@Sendable (_ name: String, _ author: String, _ kind: String?) -> Bool)? = nil,
        shouldBreak: (@Sendable (_ count: Int) -> Bool)? = nil
    ) async throws -> [SearchBook] {
        let result = try engine(for: source).callFunction("search", args: [("key", key), ("page", page)])
        let books = try JsSourceMarshaller.parseSearchBooks(result, source: source)
        var filtered = books
        if let filter { filtered = filtered.filter { filter($0.name, $0.author, $0.kind) } }
        if let shouldBreak, let first = filtered.first, shouldBreak(1) {
            return [first]
        }
        return filtered
    }

    public func explore(
        source: BookSource, url: String, page: Int = 1,
        filter: (@Sendable (_ name: String, _ author: String, _ kind: String?) -> Bool)? = nil
    ) async throws -> [SearchBook] {
        let result = try engine(for: source).callFunction("explore", args: [("url", url), ("page", page)])
        let books = try JsSourceMarshaller.parseSearchBooks(result, source: source)
        if let filter { return books.filter { filter($0.name, $0.author, $0.kind) } }
        return books
    }

    // MARK: - Book info

    public func bookInfo(source: BookSource, book: Book, canReName: Bool = true) async throws -> Book {
        var updated = book
        if updated.origin.isEmpty || updated.origin == Book.localOrigin { updated.origin = source.bookSourceUrl }
        if updated.originName.isEmpty { updated.originName = source.bookSourceName }
        updated.type = source.bookSourceType.rawValue
        let result = try engine(for: source).callOptionalFunction("getBookInfo", args: [("book", AnalyzeRule.bookDictionary(updated))])
        if result.exists, let json = result.value {
            try JsSourceMarshaller.mergeBookInfo(&updated, json: json, source: source, canReName: canReName)
        }
        if updated.tocUrl.isEmpty { updated.tocUrl = updated.bookUrl }
        return updated
    }

    // MARK: - Chapters

    public func chapterList(source: BookSource, book: Book) async throws -> [BookChapter] {
        let result = try engine(for: source).callFunction("getChapters", args: [("book", AnalyzeRule.bookDictionary(book))])
        let chapters = try JsSourceMarshaller.parseChapters(result, book: book, source: source)
        if chapters.isEmpty { throw LegadoError.parse("目录为空：\(source.bookSourceName)") }
        return chapters
    }

    // MARK: - Content

    public func content(source: BookSource, book: Book, chapter: BookChapter, nextChapterUrl: String? = nil) async throws -> ChapterContent {
        if chapter.isVolume && chapter.url.hasPrefix(chapter.title) {
            return ChapterContent(text: "", title: chapter.title)
        }
        var args: [(String, Any)] = [
            ("chapter", AnalyzeRule.chapterDictionary(chapter)),
            ("book", AnalyzeRule.bookDictionary(book))
        ]
        if let nextChapterUrl { args.append(("nextChapterUrl", nextChapterUrl)) }
        let text = try engine(for: source).callFunction("getContent", args: args) ?? ""
        if !chapter.isVolume && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw LegadoError.parse("内容为空：\(chapter.title)")
        }
        return ChapterContent(text: text, title: chapter.title)
    }

    /// 批量正文：调用 `getContentBatch(chapters, book)`；返回批量上下文（含未回存章节）。
    /// 函数缺失或整批失败时返回 nil，由调用方退回单章流程。
    public func contentBatch(
        source: BookSource, book: Book, chapters: [BookChapter]
    ) async throws -> BatchContentContext? {
        guard !chapters.isEmpty else { return nil }
        let batchContext = BatchContentContext(source: source, book: book, chapters: chapters)
        let args: [(String, Any)] = [
            ("chapters", JsSourceMarshaller.chapterDictionaries(chapters)),
            ("book", AnalyzeRule.bookDictionary(book))
        ]
        do {
            let call = try engine(for: source).callContentBatch(batchContext, args: args)
            defer { batchContext.close() }
            guard call.exists else { return nil }
            return batchContext
        } catch {
            batchContext.close()
            throw error
        }
    }

    // MARK: - Review（JS 单文件源段评）

    /// `getReviewSummary(chapter, book)` → 数组 `{paraIndex, count, paraData}`。
    public func reviewSummary(source: BookSource, book: Book, chapter: BookChapter) async throws -> ReviewRuleParser.SummaryResult? {
        let call = try engine(for: source).callOptionalFunction(
            "getReviewSummary",
            args: [("chapter", AnalyzeRule.chapterDictionary(chapter)), ("book", AnalyzeRule.bookDictionary(book))]
        )
        guard call.exists else { return nil }
        guard let json = call.value, !json.isEmpty,
              let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return ReviewRuleParser.SummaryResult()
        }
        var counts: [Int: Int] = [:]
        var keys: [Int: String] = [:]
        for element in array {
            guard let item = element as? [String: Any],
                  let paraIndex = ReviewRuleParser.parseInt(item["paraIndex"]) else { continue }
            let count = ReviewRuleParser.parseInt(item["count"]) ?? 0
            if (paraIndex == -1 || paraIndex > 0), count > 0 {
                counts[paraIndex] = count
                keys[paraIndex] = (item["paraData"] as? String) ?? "\(paraIndex)"
            }
        }
        return ReviewRuleParser.SummaryResult(counts: counts, keys: keys)
    }

    /// `getReviewDetail(chapter, book, paraIndex, paraData, page)` → `{items, nextPageUrl}`。
    public func reviewDetail(
        source: BookSource, book: Book, chapter: BookChapter,
        paraIndex: Int, paraData: String, page: Int
    ) async throws -> ReviewRuleParser.DetailPage? {
        let json = try engine(for: source).callFunction(
            "getReviewDetail",
            args: [
                ("chapter", AnalyzeRule.chapterDictionary(chapter)),
                ("book", AnalyzeRule.bookDictionary(book)),
                ("paraIndex", paraIndex), ("paraData", paraData), ("page", page)
            ]
        )
        guard let json, let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Self.parseDetailObject(object, baseUrl: chapter.url)
    }

    /// `getReviewReplies(chapter, book, paraIndex, paraData, reviewId, page)` → `{items}`（扁平化回复）。
    public func reviewReplies(
        source: BookSource, book: Book, chapter: BookChapter,
        paraIndex: Int, paraData: String, reviewId: String, page: Int
    ) async throws -> [ReviewRuleParser.DetailItem]? {
        let call = try engine(for: source).callOptionalFunction(
            "getReviewReplies",
            args: [
                ("chapter", AnalyzeRule.chapterDictionary(chapter)),
                ("book", AnalyzeRule.bookDictionary(book)),
                ("paraIndex", paraIndex), ("paraData", paraData),
                ("reviewId", reviewId), ("page", page)
            ]
        )
        guard call.exists else { return nil }
        guard let json = call.value, let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LegadoError.parse("JS源 getReviewReplies 返回格式错误")
        }
        guard let items = object["items"] as? [Any] else {
            throw LegadoError.parse("JS源 getReviewReplies 返回格式错误，缺少 items 数组")
        }
        return Self.flattenReplies(items, baseUrl: chapter.url)
    }

    // MARK: - JS 段评 JSON 解析（对齐 JsSourceReview）

    static func parseDetailObject(_ object: [String: Any], baseUrl: String) -> ReviewRuleParser.DetailPage? {
        guard let items = object["items"] as? [Any] else { return nil }
        let parsed = items.compactMap { element -> ReviewRuleParser.DetailItem? in
            guard let item = element as? [String: Any] else { return nil }
            let replies = flattenReplies(item["replies"] as? [Any] ?? [], baseUrl: baseUrl)
            return parseDetailItem(item, baseUrl: baseUrl, replies: replies)
        }
        let next = (object["nextPageUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ReviewRuleParser.DetailPage(items: parsed, nextPageUrl: (next?.isEmpty ?? true) ? nil : next)
    }

    static func flattenReplies(_ replies: [Any], baseUrl: String) -> [ReviewRuleParser.DetailItem] {
        var out: [ReviewRuleParser.DetailItem] = []
        var queue = replies
        var index = 0
        while index < queue.count {
            guard let item = queue[index] as? [String: Any] else { index += 1; continue }
            if let parsed = parseDetailItem(item, baseUrl: baseUrl, replies: []) { out.append(parsed) }
            if let nested = item["replies"] as? [Any] { queue.append(contentsOf: nested) }
            index += 1
        }
        return out
    }

    private static func parseDetailItem(_ item: [String: Any], baseUrl: String, replies: [ReviewRuleParser.DetailItem]) -> ReviewRuleParser.DetailItem? {
        let rawContent: String?
        if let s = item["content"] as? String {
            rawContent = s
        } else if let obj = item["content"] as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: obj) {
            rawContent = String(data: data, encoding: .utf8)
        } else {
            rawContent = nil
        }
        guard let rawContent, !rawContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let protocolValue = ReviewRuleParser.parseContentProtocol(rawContent, baseUrl: baseUrl)
        let content = protocolValue?.text ?? (protocolValue == nil ? rawContent : "")
        func absolute(_ raw: String?) -> String? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            if raw.lowercased().hasPrefix("data:") { return raw }
            return AnalyzeUrl.resolve(raw, baseUrl: baseUrl)
        }
        var badges: [String] = []
        if let list = item["badge"] as? [Any] {
            for raw in list.compactMap({ $0 as? String }) { badges.append(contentsOf: ReviewRuleParser.splitBadgeValue(raw)) }
        } else if let single = item["badge"] as? String {
            badges = ReviewRuleParser.splitBadgeValue(single)
        }
        var seen = Set<String>()
        badges = badges.filter { seen.insert($0).inserted }
        return ReviewRuleParser.DetailItem(
            id: item["id"] as? String,
            avatar: absolute(item["avatar"] as? String),
            name: item["name"] as? String,
            replyToName: protocolValue?.replyToName,
            badges: badges,
            content: content,
            imageUrl: protocolValue?.imageUrl,
            audioUrl: protocolValue?.audioUrl,
            time: protocolValue?.time,
            likeCount: protocolValue?.likeCount,
            replyCount: protocolValue?.replyCount,
            replies: replies
        )
    }
}
