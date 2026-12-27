import Foundation
import Observation
import SwiftUI
import LegadoCore
import LegadoRuleEngine

/// 阅读器段评状态机（Phase 9）：按当前章节加载统计 → 段落详情（分页）→ 回复 / 点赞点踩 / 发评 / 删除。
///
/// 只依赖 `WebBook` 与 `ReviewEngine`，与 UI 解耦；未配置段评的书源保持 `.idle` 且不发起任何请求。
@MainActor
@Observable
final class ReaderReviewModel {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    // MARK: - 统计（章节级）

    private(set) var summary = ReviewRuleParser.SummaryResult()
    private(set) var summaryPhase: Phase = .idle

    // MARK: - 详情（段落级）

    private(set) var detailItems: [ReviewRuleParser.DetailItem] = []
    private(set) var detailNextPageUrl: String?
    private(set) var detailPhase: Phase = .idle
    private(set) var detailParaIndex = 0
    private(set) var detailParaData = ""
    private(set) var detailCount = 0
    private(set) var detailPage = 1
    private(set) var detailChapterTitle = ""

    // MARK: - 回复（单条评论）

    private(set) var replies: [ReviewRuleParser.DetailItem] = []
    private(set) var repliesPhase: Phase = .idle
    private(set) var repliesForId: String?
    private(set) var repliesForName: String?
    private(set) var repliesHasStandalone = false

    // MARK: - 互动

    private(set) var actionMessage: String?
    private(set) var actionBusy = false
    private(set) var voted: [String: ReviewEngine.VoteDirection] = [:]
    private(set) var likeDelta: [String: Int] = [:]

    @ObservationIgnored private var webBook: WebBook?
    @ObservationIgnored private var source: BookSource?
    @ObservationIgnored private var book: Book?
    @ObservationIgnored private var chapter: BookChapter?
    @ObservationIgnored private var chapterKey = ""
    @ObservationIgnored private var summaryTask: Task<Void, Never>?
    @ObservationIgnored private var detailTask: Task<Void, Never>?
    @ObservationIgnored private var repliesTask: Task<Void, Never>?
    @ObservationIgnored private var actionTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    // MARK: - Wiring

    func configure(webBook: WebBook) {
        self.webBook = webBook
    }

    /// 章节切换时调用：重置统计/详情，并按能力自动拉取段评统计。
    func bind(source: BookSource?, book: Book, chapter: BookChapter?) {
        let key = "\(book.bookUrl)#\(chapter?.index ?? -1)#\(chapter?.url ?? "")"
        let sourceChanged = self.source?.bookSourceUrl != source?.bookSourceUrl || self.source?.mainJs != source?.mainJs
        self.source = source
        self.book = book
        self.chapter = chapter
        if key != chapterKey || sourceChanged {
            chapterKey = key
            resetChapterState()
            loadSummary()
        } else if case .failed = summaryPhase, isConfigured {
            loadSummary()
        }
    }

    /// 是否正处于某段落的详情视图。
    var hasActiveDetail: Bool { detailParaIndex > 0 && detailPhase != .idle }

    /// 从段落详情返回本章概览（保留统计与互动缓存）。
    func closeDetail() {
        detailTask?.cancel()
        detailItems = []
        detailNextPageUrl = nil
        detailPhase = .idle
        detailParaIndex = 0
        detailParaData = ""
        detailCount = 0
        detailPage = 1
        detailChapterTitle = ""
        closeReplies()
        actionMessage = nil
    }

    /// 书源/规则热更新后重新拉取。
    func reload() {
        resetChapterState()
        loadSummary()
    }

    var isConfigured: Bool {
        guard let source else { return false }
        return ReviewEngine.isSummaryConfigured(source: source)
    }

    var hasSummary: Bool { summaryPhase == .loaded && !summary.isEmpty }

    /// 供性能压测在本地书（无书源段评规则）中注入章节段评摘要。
    func injectSummaryForTesting(_ result: ReviewRuleParser.SummaryResult) {
        summaryTask?.cancel()
        summary = result
        summaryPhase = result.isEmpty ? .idle : .loaded
    }

    var canVote: Bool {
        guard let source else { return false }
        if source.isJsSource {
            let js = source.mainJs ?? ""
            return js.contains("voteUp") || js.contains("voteDown")
        }
        return ReviewEngine.isVoteConfigured(source: source)
    }

    var canPost: Bool {
        guard let source else { return false }
        return ReviewEngine.isPostConfigured(source: source)
    }

    var canDelete: Bool {
        guard let source else { return false }
        if source.isJsSource { return (source.mainJs ?? "").contains("deleteReview") }
        return !((source.ruleReview?.deleteUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var supportsStandaloneReplies: Bool {
        guard let source else { return false }
        return ReviewEngine.supportsStandaloneReplies(source: source)
    }

    /// 统计中某段落的评论数（0 表示无图标）。
    func count(forParagraph paragraph: Int) -> Int {
        summary.counts[paragraph] ?? 0
    }

    func paraData(forParagraph paragraph: Int) -> String {
        summary.keys[paragraph] ?? "\(paragraph)"
    }

    /// 某条评论的展示点赞数（原始 + 本地操作增量）。
    func likeCount(for item: ReviewRuleParser.DetailItem) -> Int {
        let base = item.likeCount ?? 0
        return max(0, base + (likeDelta[item.displayID] ?? 0))
    }

    func myVote(for item: ReviewRuleParser.DetailItem) -> ReviewEngine.VoteDirection? {
        voted[item.displayID]
    }

    // MARK: - Summary

    private func resetChapterState() {
        generation += 1
        summaryTask?.cancel()
        detailTask?.cancel()
        repliesTask?.cancel()
        actionTask?.cancel()
        summary = ReviewRuleParser.SummaryResult()
        summaryPhase = .idle
        detailItems = []
        detailNextPageUrl = nil
        detailPhase = .idle
        detailPage = 1
        replies = []
        repliesPhase = .idle
        repliesForId = nil
        repliesForName = nil
        actionMessage = nil
        actionBusy = false
        voted = [:]
        likeDelta = [:]
    }

    func loadSummary() {
        summaryTask?.cancel()
        guard let webBook, let source, let book, let chapter, isConfigured else {
            summary = ReviewRuleParser.SummaryResult()
            summaryPhase = .idle
            return
        }
        let gen = generation
        summaryPhase = .loading
        summaryTask = Task { [weak self] in
            do {
                let result = try await webBook.reviewEngine().summary(source: source, book: book, chapter: chapter)
                guard let self, !Task.isCancelled, self.generation == gen else { return }
                self.summary = result ?? ReviewRuleParser.SummaryResult()
                self.summaryPhase = .loaded
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == gen else { return }
                self.summary = ReviewRuleParser.SummaryResult()
                self.summaryPhase = .failed(Self.message(error))
            }
        }
    }

    // MARK: - Detail

    func openDetail(paraIndex: Int, paraData: String, count: Int) {
        detailTask?.cancel()
        detailItems = []
        detailNextPageUrl = nil
        detailPhase = .idle
        detailParaIndex = paraIndex
        detailParaData = paraData
        detailCount = count
        detailPage = 1
        detailChapterTitle = chapter?.title ?? ""
        actionMessage = nil
        loadDetail(page: 1, append: false)
    }

    private func loadDetail(page: Int, append: Bool) {
        guard let webBook, let source, let book, let chapter else { return }
        let gen = generation
        let paraIndex = detailParaIndex
        let paraData = detailParaData
        detailPhase = .loading
        detailTask = Task { [weak self] in
            do {
                let result = try await webBook.reviewEngine().detail(
                    source: source, book: book, chapter: chapter,
                    paraIndex: paraIndex, paraData: paraData, page: page
                )
                guard let self, !Task.isCancelled, self.generation == gen,
                      self.detailParaIndex == paraIndex, self.detailParaData == paraData else { return }
                let incoming = result?.items ?? []
                self.detailItems = append ? self.detailItems + incoming : incoming
                self.detailNextPageUrl = result?.nextPageUrl
                self.detailPage = page
                self.detailPhase = .loaded
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == gen else { return }
                self.detailPhase = .failed(Self.message(error))
            }
        }
    }

    /// 加载下一页详情（追加）。
    func loadMoreDetail() {
        guard detailPhase != .loading, let next = detailNextPageUrl, !next.isEmpty else { return }
        guard let webBook, let source, let book, let chapter else { return }
        let gen = generation
        let paraIndex = detailParaIndex
        let paraData = detailParaData
        let nextPage = detailPage + 1
        detailPhase = .loading
        detailTask = Task { [weak self] in
            do {
                let result = try await webBook.reviewEngine().detailNextPage(
                    source: source, book: book, chapter: chapter, nextPageUrl: next,
                    paraIndex: paraIndex, paraData: paraData, page: nextPage
                )
                guard let self, !Task.isCancelled, self.generation == gen else { return }
                self.detailItems += result?.items ?? []
                self.detailNextPageUrl = result?.nextPageUrl
                self.detailPage = nextPage
                self.detailPhase = .loaded
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == gen else { return }
                self.detailPhase = .failed(Self.message(error))
            }
        }
    }

    /// 重新加载详情第一页（发评/删除后刷新）。
    func refreshDetail() {
        guard detailPhase != .idle else { return }
        loadDetail(page: 1, append: false)
    }

    // MARK: - Replies

    /// 加载某条评论的回复：独立回复页走网络；嵌套回复直接使用条目自带数据。
    func loadReplies(for item: ReviewRuleParser.DetailItem) {
        repliesTask?.cancel()
        let itemId = item.id ?? ""
        repliesForId = item.id ?? item.displayID
        repliesForName = item.name
        if supportsStandaloneReplies, !itemId.isEmpty, let webBook, let source, let book, let chapter {
            repliesHasStandalone = true
            replies = []
            let gen = generation
            let paraIndex = detailParaIndex
            let paraData = detailParaData
            repliesPhase = .loading
            repliesTask = Task { [weak self] in
                do {
                    let result = try await webBook.reviewEngine().replies(
                        source: source, book: book, chapter: chapter,
                        paraIndex: paraIndex, paraData: paraData, reviewId: itemId, page: 1
                    )
                    guard let self, !Task.isCancelled, self.generation == gen, self.repliesForId == (item.id ?? item.displayID) else { return }
                    self.replies = result ?? []
                    self.repliesPhase = .loaded
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, self.generation == gen else { return }
                    self.repliesPhase = .failed(Self.message(error))
                }
            }
        } else {
            repliesHasStandalone = false
            replies = item.replies
            repliesPhase = .loaded
        }
    }

    func closeReplies() {
        repliesTask?.cancel()
        replies = []
        repliesPhase = .idle
        repliesForId = nil
        repliesForName = nil
    }

    // MARK: - Interactions

    func vote(_ item: ReviewRuleParser.DetailItem, direction: ReviewEngine.VoteDirection) {
        guard let webBook, let source, let book, let chapter else { return }
        guard let reviewId = item.id, !reviewId.isEmpty else {
            actionMessage = "该评论缺少 ID，无法操作"
            return
        }
        guard !actionBusy else { return }
        actionBusy = true
        actionMessage = nil
        let key = item.displayID
        let paraIndex = detailParaIndex
        let paraData = detailParaData
        actionTask?.cancel()
        actionTask = Task { [weak self] in
            defer { self?.actionBusy = false }
            do {
                _ = try await webBook.reviewEngine().vote(
                    source: source, book: book, chapter: chapter,
                    paraIndex: paraIndex, paraData: paraData, reviewId: reviewId, direction: direction
                )
                guard let self else { return }
                let previous = self.voted[key]
                if previous == direction {
                    // 再次点击取消
                    self.voted[key] = nil
                    self.likeDelta[key] = (self.likeDelta[key] ?? 0) - (direction == .up ? 1 : 0)
                    self.actionMessage = direction == .up ? "已取消点赞" : "已取消点踩"
                } else {
                    let delta = (direction == .up ? 1 : 0) - (previous == .up ? 1 : 0)
                    self.voted[key] = direction
                    self.likeDelta[key] = (self.likeDelta[key] ?? 0) + delta
                    self.actionMessage = direction == .up ? "已点赞" : "已点踩"
                }
            } catch {
                self?.actionMessage = Self.message(error)
            }
        }
    }

    /// 发评 / 回复；成功返回 true（界面据此清空输入框）。
    func postReview(content: String, replyToId: String? = nil) async -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            actionMessage = "段评内容不能为空"
            return false
        }
        guard let webBook, let source, let book, let chapter else { return false }
        actionBusy = true
        actionMessage = nil
        defer { actionBusy = false }
        do {
            _ = try await webBook.reviewEngine().postReview(
                source: source, book: book, chapter: chapter,
                paraIndex: detailParaIndex, paraData: detailParaData,
                content: trimmed, replyToId: replyToId
            )
            actionMessage = (replyToId?.isEmpty ?? true) ? "段评已发表" : "回复已发表"
            refreshAfterMutation()
            return true
        } catch {
            actionMessage = Self.message(error)
            return false
        }
    }

    @discardableResult
    func deleteReview(_ item: ReviewRuleParser.DetailItem) async -> Bool {
        guard let reviewId = item.id, !reviewId.isEmpty else {
            actionMessage = "该评论缺少 ID，无法删除"
            return false
        }
        guard let webBook, let source, let book, let chapter else { return false }
        actionBusy = true
        actionMessage = nil
        defer { actionBusy = false }
        do {
            _ = try await webBook.reviewEngine().deleteReview(
                source: source, book: book, chapter: chapter,
                paraIndex: detailParaIndex, paraData: detailParaData, reviewId: reviewId
            )
            actionMessage = "已删除"
            refreshAfterMutation()
            return true
        } catch {
            actionMessage = Self.message(error)
            return false
        }
    }

    private func refreshAfterMutation() {
        loadDetail(page: 1, append: false)
        loadSummary()
    }

    func clearActionMessage() {
        actionMessage = nil
    }

    func cancelAll() {
        summaryTask?.cancel()
        detailTask?.cancel()
        repliesTask?.cancel()
        actionTask?.cancel()
    }

    private static func message(_ error: Error) -> String {
        (error as? LegadoError)?.userMessage ?? error.localizedDescription
    }
}
