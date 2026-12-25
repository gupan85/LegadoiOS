import Foundation
import LegadoCore
import LegadoRuleEngine
import LegadoStorage
import LegadoWebService

/// Phase 10 的 LegadoWebService 包基于 99dd09f 开发，不带 Phase 7 / Phase 9 的 App 层能力。
/// 这里在 App 侧把已实现的 RSS、JS 单文件书源与段评能力接进 WebServiceHooks。
@MainActor
extension WebServiceHub {
    func installPhaseHooks(into hooks: inout WebServiceHooks) {
        hooks.jsSourceImporter = { script in
            let parsed = try SourceImportExport.parseJsSource(text: script)
            guard let source = parsed.sources.first else {
                throw SourceImportError.noValidSources
            }
            return source
        }
        hooks.reviewHandler = { [weak self] action, params in
            guard let self else { return Self.webReviewFailure("服务已关闭") }
            return await self.webReview(action: action, params: params)
        }
        hooks.rssArticleContent = { [weak self] id in
            guard let self else { return nil }
            return await self.webRssArticleContent(id: id)
        }
        hooks.rssSourceDebug = { [weak self] sourceURL, key in
            guard let self else { return ["服务已关闭"] }
            return await self.webRssSourceDebug(sourceURL: sourceURL, key: key)
        }
        // 不设置 sourceChecker：默认的 WebBookSourceChecker 会使用接口传入的 keyword，
        // App 侧没有等价的带 keyword 入口，覆盖反而会丢掉搜索词。
    }

    // MARK: - Review

    nonisolated private static func webReviewFailure(_ message: String) -> (status: Int, body: Data) {
        let object: [String: Any] = ["isSuccess": false, "errorMsg": message, "data": NSNull()]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data("{\"isSuccess\":false,\"errorMsg\":\"响应序列化失败\",\"data\":null}".utf8)
        return (200, data)
    }

    nonisolated private static func webReviewSuccess(_ payload: Any) -> (status: Int, body: Data) {
        let object: [String: Any] = ["isSuccess": true, "errorMsg": "", "data": payload]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return webReviewFailure("响应序列化失败")
        }
        return (200, data)
    }

    private func webReview(action: String, params: [String: String]) async -> (status: Int, body: Data) {
        switch action {
        case "summary":
            return await webReviewSummary(params)
        case "detail":
            return await webReviewDetail(params)
        case "replies":
            return await webReviewReplies(params)
        case "openLegacy", "runLegacy":
            return Self.webReviewFailure("iOS 端暂不支持旧版段评网页接口")
        default:
            return Self.webReviewFailure("未知的段评操作：\(action)")
        }
    }

    private func webReviewContext(_ params: [String: String]) async -> (BookSource, Book, BookChapter)? {
        guard let app,
              let bookUrl = params["bookUrl"], !bookUrl.isEmpty,
              let chapterIndex = Int(params["chapterIndex"] ?? ""),
              let store = try? app.requireStore(),
              let book = try? await store.book(bookUrl: bookUrl),
              let chapters = try? await store.chapters(bookUrl: bookUrl),
              let chapter = chapters.first(where: { $0.index == chapterIndex }),
              let source = app.source(for: book.origin)
        else { return nil }
        return (source, book, chapter)
    }

    private func webReviewSummary(_ params: [String: String]) async -> (status: Int, body: Data) {
        guard let app else { return Self.webReviewFailure("服务已关闭") }
        guard let (source, book, chapter) = await webReviewContext(params) else {
            return Self.webReviewFailure("未找到书籍、章节或书源")
        }
        do {
            let summary = try await app.webBook.reviewSummary(source: source, book: book, chapter: chapter)
            var counts: [String: Int] = [:]
            var keys: [String: String] = [:]
            for (key, value) in summary?.counts ?? [:] { counts[String(key)] = value }
            for (key, value) in summary?.keys ?? [:] { keys[String(key)] = value }
            return Self.webReviewSuccess(["counts": counts, "keys": keys])
        } catch {
            return Self.webReviewFailure(error.localizedDescription)
        }
    }

    private func webReviewDetail(_ params: [String: String]) async -> (status: Int, body: Data) {
        guard let app else { return Self.webReviewFailure("服务已关闭") }
        guard let paragraphIndex = Int(params["paraIndex"] ?? ""),
              let (source, book, chapter) = await webReviewContext(params) else {
            return Self.webReviewFailure("缺少有效的 bookUrl / chapterIndex / paraIndex")
        }
        let paraData = params["paraData"] ?? String(paragraphIndex)
        let page = max(1, Int(params["page"] ?? "1") ?? 1)
        do {
            let detailPage: ReviewRuleParser.DetailPage?
            if let cursor = params["cursor"]?.trimmingCharacters(in: .whitespacesAndNewlines), !cursor.isEmpty {
                if source.isJsSource {
                    return Self.webReviewFailure("JavaScript 段评不使用分页游标")
                }
                detailPage = try await app.webBook.reviewEngine().detailNextPage(
                    source: source, book: book, chapter: chapter, nextPageUrl: cursor,
                    paraIndex: paragraphIndex, paraData: paraData, page: page
                )
            } else {
                detailPage = try await app.webBook.reviewDetail(
                    source: source, book: book, chapter: chapter,
                    paraIndex: paragraphIndex, paraData: paraData, page: page
                )
            }
            let items = (detailPage?.items ?? []).map(Self.webReviewItemJSON)
            let nextCursor = detailPage?.nextPageUrl?.isEmpty == false ? detailPage?.nextPageUrl : nil
            return Self.webReviewSuccess([
                "items": items,
                "nextCursor": (nextCursor ?? NSNull()) as Any,
                "hasMore": nextCursor != nil && !items.isEmpty
            ])
        } catch {
            return Self.webReviewFailure(error.localizedDescription)
        }
    }

    private func webReviewReplies(_ params: [String: String]) async -> (status: Int, body: Data) {
        guard let app else { return Self.webReviewFailure("服务已关闭") }
        guard let paragraphIndex = Int(params["paraIndex"] ?? ""),
              let reviewId = params["reviewId"], !reviewId.isEmpty,
              let (source, book, chapter) = await webReviewContext(params) else {
            return Self.webReviewFailure("缺少有效的 bookUrl / chapterIndex / paraIndex / reviewId")
        }
        let paraData = params["paraData"] ?? String(paragraphIndex)
        let page = max(1, Int(params["page"] ?? "1") ?? 1)
        do {
            let replies = try await app.webBook.reviewReplies(
                source: source, book: book, chapter: chapter,
                paraIndex: paragraphIndex, paraData: paraData,
                reviewId: reviewId, page: page
            )
            let items = (replies ?? []).map(Self.webReviewItemJSON)
            return Self.webReviewSuccess(["items": items, "nextCursor": NSNull(), "hasMore": false])
        } catch {
            return Self.webReviewFailure(error.localizedDescription)
        }
    }

    private static func webReviewItemJSON(_ item: ReviewRuleParser.DetailItem) -> [String: Any] {
        var object: [String: Any] = [
            "badges": item.badges,
            "replies": item.replies.map(webReviewItemJSON)
        ]
        if let id = item.id { object["id"] = id }
        if let avatar = item.avatar { object["avatar"] = avatar }
        if let name = item.name { object["name"] = name }
        if let replyToName = item.replyToName { object["replyToName"] = replyToName }
        if let content = item.content { object["content"] = content }
        if let imageUrl = item.imageUrl { object["imageUrl"] = imageUrl }
        if let audioUrl = item.audioUrl { object["audioUrl"] = audioUrl }
        if let time = item.time { object["time"] = time }
        if let likeCount = item.likeCount { object["likeCount"] = likeCount }
        if let replyCount = item.replyCount { object["replyCount"] = replyCount }
        return object
    }

    // MARK: - RSS

    private func webRssArticleContent(id: String) async -> String? {
        guard let app, let store = try? app.requireStore() else { return nil }
        do {
            guard let article = try await store.rssArticle(id: id) else { return nil }
            let loaded = try await app.loadRssArticleContent(article)
            return loaded.content
        } catch {
            return nil
        }
    }

    /// WebSocket RSS 调试的 `key` 约定（Android 原版没有该字段，iOS 路由器强制要求非空）：
    /// `sorts` → 分类；`articles:<分类名或URL>` / 任意其它文本 → 文章列表（输入为空则取第一个分类）；
    /// `content:<文章URL>` 或以 http(s) 开头的 key → 抓取该文章正文。
    private func webRssSourceDebug(sourceURL: String, key: String) async -> [String] {
        guard let app else { return ["服务已关闭"] }
        guard let source = app.rssSource(for: sourceURL) else { return ["订阅源不存在：\(sourceURL)"] }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let step: RssDebugStep
        var input = ""
        if lower == "sorts" {
            step = .sorts
        } else if lower.hasPrefix("content:") {
            step = .content
            input = String(trimmed.dropFirst("content:".count))
        } else if lower.hasPrefix("articles:") {
            step = .articles
            input = String(trimmed.dropFirst("articles:".count))
        } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            step = .content
            input = trimmed
        } else {
            step = .articles
            input = trimmed
        }
        do {
            let output = try await RssDebugger(rssWebBook: app.rssWebBook).run(step: step, source: source, input: input)
            return [output.summary] + output.lines
        } catch {
            return ["调试失败：\(error.localizedDescription)"]
        }
    }
}
