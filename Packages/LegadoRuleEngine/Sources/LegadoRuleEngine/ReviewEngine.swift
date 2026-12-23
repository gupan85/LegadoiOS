import Foundation
import LegadoCore
import LegadoNetwork

/// 段评业务编排（Phase 9）：统计 / 详情 / 回复 / 点赞点踩 / 发评 / 删除。
///
/// - 声明式书源：按 `ReviewRule` 的 `reviewSummaryUrl / reviewDetailUrl / reviewQuoteUrl /
///   voteUpUrl / voteDownUrl / postReviewUrl / postQuoteUrl / deleteUrl` 请求并解析；
/// - JS 单文件书源：优先走 `getReviewSummary / getReviewDetail / getReviewReplies`（对齐 Android `JsSourceReview`），
///   互动能力允许脚本声明 `voteUp / voteDown / postReview / deleteReview` 可选函数。
public struct ReviewEngine: Sendable {
    public let webBook: WebBook

    public init(webBook: WebBook) {
        self.webBook = webBook
    }

    private var context: RuleEngineContext { webBook.context }

    // MARK: - Capability

    /// 是否配置了段评统计（对齐 `ReviewRule.configuredSummaryUrl`）。
    public static func isSummaryConfigured(source: BookSource) -> Bool {
        if source.isJsSource {
            return JsSourceConfig.declaresReviewFunctions(source.mainJs ?? "")
        }
        guard let rule = source.ruleReview, rule.enabled == true else { return false }
        let list = (rule.summaryListRule ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let index = (rule.summaryParagraphIndexRule ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let count = (rule.summaryCountRule ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let url = (rule.reviewSummaryUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !list.isEmpty && !index.isEmpty && !count.isEmpty && !url.isEmpty
    }

    /// 是否支持独立回复页（`reviewQuoteUrl` 非空或 JS 声明 `getReviewReplies`）。
    public static func supportsStandaloneReplies(source: BookSource) -> Bool {
        if source.isJsSource {
            return (source.mainJs ?? "").range(of: "getReviewReplies", options: .literal) != nil
        }
        return !((source.ruleReview?.reviewQuoteUrl ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
    }

    public static func isVoteConfigured(source: BookSource) -> Bool {
        guard let rule = source.ruleReview else { return false }
        return !((rule.voteUpUrl ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
            || !((rule.voteDownUrl ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
    }

    public static func isPostConfigured(source: BookSource) -> Bool {
        if source.isJsSource {
            return (source.mainJs ?? "").range(of: "postReview", options: .literal) != nil
        }
        return !((source.ruleReview?.postReviewUrl ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
    }

    // MARK: - Summary

    public func summary(source: BookSource, book: Book, chapter: BookChapter) async throws -> ReviewRuleParser.SummaryResult? {
        if source.isJsSource {
            return try await JsSourceBook(context: context).reviewSummary(source: source, book: book, chapter: chapter)
        }
        guard let rule = source.ruleReview, Self.isSummaryConfigured(source: source),
              let urlRule = rule.reviewSummaryUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !urlRule.isEmpty else {
            return nil
        }
        let page = try await webBook.fetch(
            ruleUrl: urlRule, baseUrl: chapter.url, source: source, book: book, chapter: chapter
        )
        let runtime = context.runtime(for: source)
        return ReviewRuleParser.parseSummary(
            body: page.body, rule: rule, source: source, book: book, chapter: chapter,
            baseUrl: page.url, runtime: runtime, variables: runtime.variables
        )
    }

    // MARK: - Detail

    public func detail(
        source: BookSource, book: Book, chapter: BookChapter,
        paraIndex: Int, paraData: String, page: Int
    ) async throws -> ReviewRuleParser.DetailPage? {
        if source.isJsSource {
            return try await JsSourceBook(context: context).reviewDetail(
                source: source, book: book, chapter: chapter, paraIndex: paraIndex, paraData: paraData, page: page
            )
        }
        guard let rule = source.ruleReview else { return nil }
        let urlRule = (rule.reviewDetailUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlRule.isEmpty else { return nil }
        let locals = ["paraIndex": "\(paraIndex)", "paraData": paraData, "page": "\(page)"]
        let fetched = try await webBook.fetch(
            ruleUrl: urlRule, baseUrl: chapter.url, source: source, book: book, chapter: chapter,
            locals: locals
        )
        let runtime = context.runtime(for: source)
        return ReviewRuleParser.parseDetailPage(
            body: fetched.body, rule: rule, nextPageRule: rule.reviewDetailNextPageUrl,
            baseUrl: fetched.url, source: source, book: book, chapter: chapter,
            runtime: runtime, variables: runtime.variables,
            paraIndex: "\(paraIndex)", paraData: paraData, page: "\(page)"
        )
    }

    /// 拉取详情下一页（`nextPageUrl` 已由 `parseDetailPage` 解析为绝对/模板地址）。
    public func detailNextPage(
        source: BookSource, book: Book, chapter: BookChapter, nextPageUrl: String,
        paraIndex: Int, paraData: String, page: Int
    ) async throws -> ReviewRuleParser.DetailPage? {
        if source.isJsSource {
            return try await JsSourceBook(context: context).reviewDetail(
                source: source, book: book, chapter: chapter, paraIndex: paraIndex, paraData: paraData, page: page
            )
        }
        guard let rule = source.ruleReview else { return nil }
        let locals = ["paraIndex": "\(paraIndex)", "paraData": paraData, "page": "\(page)"]
        let fetched = try await webBook.fetch(
            ruleUrl: nextPageUrl, baseUrl: chapter.url, source: source, book: book, chapter: chapter,
            locals: locals
        )
        let runtime = context.runtime(for: source)
        return ReviewRuleParser.parseDetailPage(
            body: fetched.body, rule: rule, nextPageRule: rule.reviewDetailNextPageUrl,
            baseUrl: fetched.url, source: source, book: book, chapter: chapter,
            runtime: runtime, variables: runtime.variables,
            paraIndex: "\(paraIndex)", paraData: paraData, page: "\(page)"
        )
    }

    // MARK: - Replies

    public func replies(
        source: BookSource, book: Book, chapter: BookChapter,
        paraIndex: Int, paraData: String, reviewId: String, page: Int
    ) async throws -> [ReviewRuleParser.DetailItem]? {
        if source.isJsSource {
            return try await JsSourceBook(context: context).reviewReplies(
                source: source, book: book, chapter: chapter, paraIndex: paraIndex,
                paraData: paraData, reviewId: reviewId, page: page
            )
        }
        guard let rule = source.ruleReview else { return nil }
        let urlRule = (rule.reviewQuoteUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlRule.isEmpty else { return nil }
        let locals = [
            "paraIndex": "\(paraIndex)", "paraData": paraData, "page": "\(page)",
            "reviewId": reviewId, "quoteId": reviewId
        ]
        let fetched = try await webBook.fetch(
            ruleUrl: urlRule, baseUrl: chapter.url, source: source, book: book, chapter: chapter,
            locals: locals
        )
        let runtime = context.runtime(for: source)
        return try ReviewRuleParser.parseReplyPage(
            body: fetched.body, rule: rule, baseUrl: fetched.url, source: source, book: book, chapter: chapter,
            runtime: runtime, variables: runtime.variables,
            paraIndex: "\(paraIndex)", paraData: paraData, page: "\(page)"
        )
    }

    // MARK: - Interactions

    public enum VoteDirection: String, Sendable {
        case up, down
    }

    /// 点赞 / 点踩。成功返回 true（HTTP 2xx）。
    @discardableResult
    public func vote(
        source: BookSource, book: Book, chapter: BookChapter,
        paraIndex: Int, paraData: String, reviewId: String, direction: VoteDirection
    ) async throws -> Bool {
        let locals: [String: String] = [
            "paraIndex": "\(paraIndex)", "paraData": paraData, "page": "1",
            "reviewId": reviewId, "quoteId": reviewId, "commentId": reviewId,
            "type": direction == .up ? "up" : "down"
        ]
        if source.isJsSource {
            let fn = direction == .up ? "voteUp" : "voteDown"
            let call = try JsSourceEngine(source: source, context: context).callOptionalFunction(
                fn,
                args: [
                    ("chapter", AnalyzeRule.chapterDictionary(chapter)), ("book", AnalyzeRule.bookDictionary(book)),
                    ("paraIndex", paraIndex), ("paraData", paraData), ("reviewId", reviewId)
                ]
            )
            guard call.exists else {
                throw LegadoError.rule("当前 JS 书源未声明 \(fn) 函数，暂不支持\(direction == .up ? "点赞" : "点踩")")
            }
            return true
        }
        guard let rule = source.ruleReview else { throw LegadoError.rule("当前书源未配置段评规则") }
        let urlRule = (direction == .up ? rule.voteUpUrl : rule.voteDownUrl)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !urlRule.isEmpty else {
            throw LegadoError.rule("当前书源未配置\(direction == .up ? "点赞" : "点踩") URL")
        }
        _ = try await webBook.fetch(
            ruleUrl: urlRule, baseUrl: chapter.url, source: source, book: book, chapter: chapter, locals: locals
        )
        return true
    }

    /// 发表段评 / 回复。`replyToId` 非空时优先走 `postQuoteUrl`（回复某条段评），否则 `postReviewUrl`。
    @discardableResult
    public func postReview(
        source: BookSource, book: Book, chapter: BookChapter,
        paraIndex: Int, paraData: String, content: String, replyToId: String? = nil
    ) async throws -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LegadoError.rule("段评内容不能为空") }
        let locals: [String: String] = [
            "paraIndex": "\(paraIndex)", "paraData": paraData, "page": "1",
            "content": trimmed, "postContent": trimmed, "replyToId": replyToId ?? "",
            "reviewId": replyToId ?? "", "quoteId": replyToId ?? ""
        ]
        if source.isJsSource {
            let call = try JsSourceEngine(source: source, context: context).callOptionalFunction(
                "postReview",
                args: [
                    ("chapter", AnalyzeRule.chapterDictionary(chapter)), ("book", AnalyzeRule.bookDictionary(book)),
                    ("paraIndex", paraIndex), ("paraData", paraData), ("content", trimmed),
                    ("replyToId", replyToId ?? "")
                ]
            )
            guard call.exists else { throw LegadoError.rule("当前 JS 书源未声明 postReview 函数，暂不支持发评") }
            return true
        }
        guard let rule = source.ruleReview else { throw LegadoError.rule("当前书源未配置段评规则") }
        let quoteUrl = (rule.postQuoteUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let reviewUrl = (rule.postReviewUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let urlRule: String
        if let replyToId, !replyToId.isEmpty, !quoteUrl.isEmpty {
            urlRule = quoteUrl
        } else if !reviewUrl.isEmpty {
            urlRule = reviewUrl
        } else if !quoteUrl.isEmpty {
            urlRule = quoteUrl
        } else {
            throw LegadoError.rule("当前书源未配置发评 URL")
        }
        _ = try await webBook.fetch(
            ruleUrl: urlRule, baseUrl: chapter.url, source: source, book: book, chapter: chapter, locals: locals
        )
        return true
    }

    /// 删除段评。
    @discardableResult
    public func deleteReview(
        source: BookSource, book: Book, chapter: BookChapter,
        paraIndex: Int, paraData: String, reviewId: String
    ) async throws -> Bool {
        let locals: [String: String] = [
            "paraIndex": "\(paraIndex)", "paraData": paraData, "page": "1",
            "reviewId": reviewId, "quoteId": reviewId, "commentId": reviewId
        ]
        if source.isJsSource {
            let call = try JsSourceEngine(source: source, context: context).callOptionalFunction(
                "deleteReview",
                args: [
                    ("chapter", AnalyzeRule.chapterDictionary(chapter)), ("book", AnalyzeRule.bookDictionary(book)),
                    ("paraIndex", paraIndex), ("paraData", paraData), ("reviewId", reviewId)
                ]
            )
            guard call.exists else { throw LegadoError.rule("当前 JS 书源未声明 deleteReview 函数，暂不支持删除") }
            return true
        }
        guard let rule = source.ruleReview else { throw LegadoError.rule("当前书源未配置段评规则") }
        let urlRule = (rule.deleteUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlRule.isEmpty else { throw LegadoError.rule("当前书源未配置删除段评 URL") }
        _ = try await webBook.fetch(
            ruleUrl: urlRule, baseUrl: chapter.url, source: source, book: book, chapter: chapter, locals: locals
        )
        return true
    }
}
