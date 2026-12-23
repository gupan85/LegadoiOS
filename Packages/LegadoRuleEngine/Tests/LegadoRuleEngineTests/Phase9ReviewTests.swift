import Testing
import Foundation
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

@Suite("Phase 9 段评：解析器与 ReviewEngine")
struct Phase9ReviewTests {

    private func makeRuntime(_ client: HTTPClient) -> JSRuntime {
        JSRuntime(http: client, source: nil, variables: JSVariableStore(), cacheStore: JSVariableStore(), logs: JSLogCollector(limit: 20))
    }

    private func makeBook() -> Book {
        Book(bookUrl: "https://review.test/book/1", tocUrl: "https://review.test/toc/1", origin: "https://review.test", originName: "段评源", name: "测试书", author: "作者")
    }

    private func makeChapter() -> BookChapter {
        BookChapter(bookUrl: "https://review.test/book/1", index: 2, title: "第二章", url: "https://review.test/chapter/2")
    }

    // MARK: - 内容协议

    @Test("内容协议：JSON 字段解析、相对资源绝对化、纯文本返回 nil")
    func contentProtocol() {
        let json = #"{"text":"正文内容","replyToName":"甲","img":"/img/1.png","audio":"https://cdn.test/a.mp3","time":"2026-01-01","likeCount":"12","replyCount":3}"#
        let parsed = ReviewRuleParser.parseContentProtocol(json, baseUrl: "https://review.test/chapter/2")
        #expect(parsed?.text == "正文内容")
        #expect(parsed?.replyToName == "甲")
        #expect(parsed?.imageUrl == "https://review.test/img/1.png")
        #expect(parsed?.audioUrl == "https://cdn.test/a.mp3")
        #expect(parsed?.time == "2026-01-01")
        #expect(parsed?.likeCount == 12)
        #expect(parsed?.replyCount == 3)

        // data URL 原样保留
        let dataImg = #"{"text":"图","img":"data:image/png;base64,AAAA"}"#
        #expect(ReviewRuleParser.parseContentProtocol(dataImg, baseUrl: "https://review.test")?.imageUrl == "data:image/png;base64,AAAA")

        // 非 JSON / 空 / 未知字段 → nil
        #expect(ReviewRuleParser.parseContentProtocol("普通文本", baseUrl: "https://review.test") == nil)
        #expect(ReviewRuleParser.parseContentProtocol("", baseUrl: "https://review.test") == nil)
        #expect(ReviewRuleParser.parseContentProtocol(nil, baseUrl: "https://review.test") == nil)
        #expect(ReviewRuleParser.parseContentProtocol(#"{"foo":"bar"}"#, baseUrl: "https://review.test") == nil)
        #expect(ReviewRuleParser.parseContentProtocol("[1,2,3]", baseUrl: "https://review.test") == nil)
    }

    // MARK: - 徽章拆分

    @Test("徽章拆分：竖线 / 换行 / JSON 数组 / data URL / URL 逗号边界")
    func badgeSplitting() {
        #expect(ReviewRuleParser.splitBadgeValue("楼主|精华|置顶") == ["楼主", "精华", "置顶"])
        #expect(ReviewRuleParser.splitBadgeValue("a\nb") == ["a", "b"])
        #expect(ReviewRuleParser.splitBadgeValue("  ") == [])
        #expect(ReviewRuleParser.splitBadgeValue(nil) == [])
        #expect(ReviewRuleParser.splitBadgeValue("data:image/png;base64,AA,BB") == ["data:image/png;base64,AA,BB"])
        #expect(ReviewRuleParser.splitBadgeValue(#"["x","y"]"#) == ["x", "y"])
        // 单 URL 不按逗号拆
        #expect(ReviewRuleParser.splitBadgeValue("https://a.test/x.png") == ["https://a.test/x.png"])
        // 多个 URL 以 ,http 分隔时拆开
        #expect(ReviewRuleParser.splitBadgeValue("https://a.test/x.png,https://b.test/y.png") == ["https://a.test/x.png", "https://b.test/y.png"])
        // 纯文本逗号拆分
        #expect(ReviewRuleParser.splitBadgeValue("热心,书友") == ["热心", "书友"])
    }

    // MARK: - 声明式规则解析

    private let summaryHTML = """
    <ul class="summary">
      <li data-para="2"><span class="count">3</span><span class="pdata">key-2</span></li>
      <li data-para="5"><span class="count">1</span><span class="pdata">key-5</span></li>
      <li data-para="7"><span class="count">0</span><span class="pdata">key-7</span></li>
    </ul>
    """

    private func summaryRule() -> ReviewRule {
        var rule = ReviewRule()
        rule.enabled = true
        rule.reviewSummaryUrl = "https://review.test/api/summary"
        rule.summaryListRule = "class.summary@tag.li"
        rule.summaryParagraphIndexRule = "tag.li@data-para"
        rule.summaryParagraphDataRule = "class.pdata@text"
        rule.summaryCountRule = "class.count@text"
        return rule
    }

    @Test("汇总解析：段落序号 → 评论数 / 段落数据键，0 评论过滤")
    func parseSummary() {
        let client = MockHTTPClient()
        let runtime = makeRuntime(client)
        let source = BookSource(bookSourceUrl: "https://review.test", bookSourceName: "段评源", ruleReview: summaryRule())
        let result = ReviewRuleParser.parseSummary(
            body: summaryHTML, rule: summaryRule(), source: source, book: makeBook(), chapter: makeChapter(),
            baseUrl: "https://review.test/api/summary", runtime: runtime, variables: runtime.variables
        )
        #expect(result?.counts == [2: 3, 5: 1])
        #expect(result?.keys == [2: "key-2", 5: "key-5"])
        #expect(result?.isEmpty == false)

        // 空正文 → nil；列表缺失 → 空结果
        let empty = ReviewRuleParser.parseSummary(
            body: "   ", rule: summaryRule(), source: source, book: nil, chapter: nil,
            baseUrl: "https://review.test", runtime: runtime, variables: runtime.variables
        )
        #expect(empty == nil)
        let noItems = ReviewRuleParser.parseSummary(
            body: "<div>无评论</div>", rule: summaryRule(), source: source, book: nil, chapter: nil,
            baseUrl: "https://review.test", runtime: runtime, variables: runtime.variables
        )
        #expect(noItems == ReviewRuleParser.SummaryResult())
    }

    private let detailHTML = """
    <div class="reviews">
      <div class="review" data-id="r1">
        <span class="rid">r1</span>
        <img class="avatar" src="/avatars/1.png">
        <span class="name">甲</span>
        <span class="badge">楼主|精华</span>
        <div class="content">{"text":"第一条评论","time":"2026-01-01","likeCount":5,"replyCount":1}</div>
        <div class="reply" data-id="q1"><span class="qid">q1</span><span class="rname">乙</span><div class="rcontent">{"text":"回复甲","replyToName":"甲","time":"2026-01-02"}</div></div>
      </div>
      <div class="review" data-id="r2">
        <span class="rid">r2</span>
        <span class="name">丙</span>
        <div class="content">普通文本评论</div>
      </div>
      <div class="review" data-id="empty"></div>
    </div>
    <a class="next" href="/detail?page=2">下一页</a>
    """

    private func detailRule(quoteUrl: String? = nil) -> ReviewRule {
        var rule = ReviewRule()
        rule.enabled = true
        rule.reviewDetailUrl = "https://review.test/api/detail"
        rule.reviewDetailNextPageUrl = "class.next@href"
        rule.detailListRule = "class.review"
        rule.detailIdRule = "class.rid@text"
        rule.detailAvatarRule = "class.avatar@src"
        rule.detailNameRule = "class.name@text"
        rule.detailBadgeRule = "class.badge@text"
        rule.detailContentRule = "class.content@text"
        rule.replyListRule = "class.reply"
        rule.replyIdRule = "class.qid@text"
        rule.replyNameRule = "class.rname@text"
        rule.replyContentRule = "class.rcontent@text"
        rule.reviewQuoteUrl = quoteUrl
        return rule
    }

    @Test("详情解析：嵌套回复、内容协议、徽章、下一页、空条目过滤")
    func parseDetail() {
        let client = MockHTTPClient()
        let runtime = makeRuntime(client)
        let source = BookSource(bookSourceUrl: "https://review.test", bookSourceName: "段评源", ruleReview: detailRule())
        let page = ReviewRuleParser.parseDetailPage(
            body: detailHTML, rule: detailRule(), nextPageRule: "class.next@href",
            baseUrl: "https://review.test/api/detail", source: source, book: makeBook(), chapter: makeChapter(),
            runtime: runtime, variables: runtime.variables, paraIndex: "2", paraData: "key-2", page: "1"
        )
        #expect(page.items.count == 2)
        #expect(page.nextPageUrl == "https://review.test/detail?page=2")

        let first = page.items[0]
        #expect(first.id == "r1")
        #expect(first.avatar == "https://review.test/avatars/1.png")
        #expect(first.name == "甲")
        #expect(first.badges == ["楼主", "精华"])
        #expect(first.content == "第一条评论")
        #expect(first.time == "2026-01-01")
        #expect(first.likeCount == 5)
        #expect(first.replyCount == 1)
        #expect(first.replies.count == 1)
        #expect(first.replies[0].id == "q1")
        #expect(first.replies[0].name == "乙")
        #expect(first.replies[0].replyToName == "甲")
        #expect(first.replies[0].content == "回复甲")
        #expect(first.replies[0].replyCount == nil)

        let second = page.items[1]
        #expect(second.id == "r2")
        #expect(second.content == "普通文本评论")
        #expect(second.badges.isEmpty)
        #expect(second.replies.isEmpty)
    }

    @Test("详情解析：配置独立回复页时不解析嵌套回复；列表规则为空返回空页")
    func parseDetailWithStandaloneReplies() {
        let client = MockHTTPClient()
        let runtime = makeRuntime(client)
        let rule = detailRule(quoteUrl: "https://review.test/api/replies")
        let source = BookSource(bookSourceUrl: "https://review.test", bookSourceName: "段评源", ruleReview: rule)
        let page = ReviewRuleParser.parseDetailPage(
            body: detailHTML, rule: rule, nextPageRule: "class.next@href",
            baseUrl: "https://review.test/api/detail", source: source, book: nil, chapter: nil,
            runtime: runtime, variables: runtime.variables, paraIndex: "2", paraData: "key-2", page: "1"
        )
        #expect(page.items.count == 2)
        #expect(page.items[0].replies.isEmpty)

        var blank = rule
        blank.detailListRule = ""
        let empty = ReviewRuleParser.parseDetailPage(
            body: detailHTML, rule: blank, nextPageRule: nil,
            baseUrl: "https://review.test/api/detail", source: source, book: nil, chapter: nil,
            runtime: runtime, variables: runtime.variables, paraIndex: "2", paraData: "k", page: "1"
        )
        #expect(empty.items.isEmpty)
        #expect(empty.nextPageUrl == nil)
    }

    @Test("回复页解析：独立回复页条目解析；空正文/解析为空抛错")
    func parseReplyPage() throws {
        let client = MockHTTPClient()
        let runtime = makeRuntime(client)
        var rule = ReviewRule()
        rule.replyListRule = "class.reply"
        rule.replyIdRule = "class.qid@text"
        rule.replyNameRule = "class.rname@text"
        rule.replyContentRule = "class.rcontent@text"
        let html = """
        <div class="reply" data-id="q1"><span class="qid">q1</span><span class="rname">乙</span><div class="rcontent">{"text":"回复内容","time":"昨天"}</div></div>
        <div class="reply" data-id="q2"><span class="qid">q2</span><span class="rname">丁</span><div class="rcontent">直接文本</div></div>
        """
        let source = BookSource(bookSourceUrl: "https://review.test", bookSourceName: "段评源")
        let replies = try ReviewRuleParser.parseReplyPage(
            body: html, rule: rule, baseUrl: "https://review.test/api/replies", source: source, book: nil, chapter: nil,
            runtime: runtime, variables: runtime.variables, paraIndex: "2", paraData: "k", page: "1"
        )
        #expect(replies.count == 2)
        #expect(replies[0].id == "q1")
        #expect(replies[0].content == "回复内容")
        #expect(replies[1].content == "直接文本")

        #expect(throws: LegadoError.self) {
            try ReviewRuleParser.parseReplyPage(
                body: "  ", rule: rule, baseUrl: "https://review.test", source: source, book: nil, chapter: nil,
                runtime: runtime, variables: runtime.variables, paraIndex: "2", paraData: "k", page: "1"
            )
        }
        #expect(throws: LegadoError.self) {
            try ReviewRuleParser.parseReplyPage(
                body: "<div class=\"reply\"><span class=\"other\">x</span></div>", rule: rule,
                baseUrl: "https://review.test", source: source, book: nil, chapter: nil,
                runtime: runtime, variables: runtime.variables, paraIndex: "2", paraData: "k", page: "1"
            )
        }
    }

    // MARK: - ReviewEngine 声明式全链路

    private func declarativeSource() -> BookSource {
        var rule = summaryRule()
        let detail = detailRule()
        rule.reviewDetailUrl = "https://review.test/api/detail?paraIndex={{paraIndex}}&paraData={{paraData}}&page={{page}}"
        rule.reviewDetailNextPageUrl = detail.reviewDetailNextPageUrl
        rule.detailListRule = detail.detailListRule
        rule.detailIdRule = detail.detailIdRule
        rule.detailAvatarRule = detail.detailAvatarRule
        rule.detailNameRule = detail.detailNameRule
        rule.detailBadgeRule = detail.detailBadgeRule
        rule.detailContentRule = detail.detailContentRule
        rule.replyListRule = detail.replyListRule
        rule.replyIdRule = detail.replyIdRule
        rule.replyNameRule = detail.replyNameRule
        rule.replyContentRule = detail.replyContentRule
        rule.reviewQuoteUrl = "https://review.test/api/replies?reviewId={{reviewId}}&page={{page}}"
        rule.voteUpUrl = "https://review.test/api/vote/up?reviewId={{reviewId}}&type={{type}}"
        rule.voteDownUrl = "https://review.test/api/vote/down?reviewId={{reviewId}}&type={{type}}"
        rule.postReviewUrl = "https://review.test/api/post?paraIndex={{paraIndex}}&content={{content}}"
        rule.postQuoteUrl = "https://review.test/api/quote?replyToId={{replyToId}}&content={{content}}"
        rule.deleteUrl = "https://review.test/api/delete?reviewId={{reviewId}}"
        return BookSource(
            bookSourceUrl: "https://review.test", bookSourceName: "段评源",
            ruleReview: rule
        )
    }

    @Test("ReviewEngine 声明式：能力判定")
    func declarativeCapabilities() {
        let source = declarativeSource()
        #expect(ReviewEngine.isSummaryConfigured(source: source))
        #expect(ReviewEngine.supportsStandaloneReplies(source: source))
        #expect(ReviewEngine.isVoteConfigured(source: source))
        #expect(ReviewEngine.isPostConfigured(source: source))

        var incomplete = source
        incomplete.ruleReview?.summaryCountRule = ""
        #expect(!ReviewEngine.isSummaryConfigured(source: incomplete))
        incomplete = source
        incomplete.ruleReview?.enabled = false
        #expect(!ReviewEngine.isSummaryConfigured(source: incomplete))
        incomplete = source
        incomplete.ruleReview?.voteUpUrl = nil
        incomplete.ruleReview?.voteDownUrl = nil
        #expect(!ReviewEngine.isVoteConfigured(source: incomplete))
    }

    @Test("ReviewEngine 声明式：统计 → 详情 → 回复 → 点赞/点踩 → 发评/回复 → 删除")
    func declarativeFullFlow() async throws {
        let client = MockHTTPClient()
        await client.add(urlPrefix: "https://review.test/api/summary", body: summaryHTML)
        await client.add(urlPrefix: "https://review.test/api/detail", body: detailHTML)
        await client.add(urlPrefix: "https://review.test/detail", body: detailHTML)
        await client.add(urlPrefix: "https://review.test/api/replies", body: """
        <div class="reply" data-id="q9"><span class="qid">q9</span><span class="rname">戊</span><div class="rcontent">独立回复页</div></div>
        """)
        await client.add(urlPrefix: "https://review.test/api/vote/up", body: "ok")
        await client.add(urlPrefix: "https://review.test/api/vote/down", body: "ok")
        await client.add(urlPrefix: "https://review.test/api/post", body: "ok")
        await client.add(urlPrefix: "https://review.test/api/quote", body: "ok")
        await client.add(urlPrefix: "https://review.test/api/delete", body: "ok")

        let context = RuleEngineContext(http: client)
        let web = WebBook(context: context)
        let source = declarativeSource()
        let book = makeBook()
        let chapter = makeChapter()
        let engine = ReviewEngine(webBook: web)

        let summary = try await engine.summary(source: source, book: book, chapter: chapter)
        #expect(summary?.counts == [2: 3, 5: 1])

        let detail = try await engine.detail(source: source, book: book, chapter: chapter, paraIndex: 2, paraData: "key-2", page: 1)
        #expect(detail?.items.count == 2)
        #expect(detail?.nextPageUrl == "https://review.test/detail?page=2")

        let nextPage = try await engine.detailNextPage(
            source: source, book: book, chapter: chapter, nextPageUrl: try #require(detail?.nextPageUrl),
            paraIndex: 2, paraData: "key-2", page: 2
        )
        #expect(nextPage?.items.count == 2)

        let replies = try await engine.replies(
            source: source, book: book, chapter: chapter, paraIndex: 2, paraData: "key-2", reviewId: "r1", page: 1
        )
        #expect(replies?.count == 1)
        #expect(replies?.first?.content == "独立回复页")

        #expect(try await engine.vote(source: source, book: book, chapter: chapter, paraIndex: 2, paraData: "key-2", reviewId: "r1", direction: .up))
        #expect(try await engine.vote(source: source, book: book, chapter: chapter, paraIndex: 2, paraData: "key-2", reviewId: "r1", direction: .down))
        #expect(try await engine.postReview(source: source, book: book, chapter: chapter, paraIndex: 2, paraData: "key-2", content: "新评论"))
        #expect(try await engine.postReview(source: source, book: book, chapter: chapter, paraIndex: 2, paraData: "key-2", content: "回复", replyToId: "r1"))
        #expect(try await engine.deleteReview(source: source, book: book, chapter: chapter, paraIndex: 2, paraData: "key-2", reviewId: "r1"))

        // 空内容发评被拒绝
        await #expect(throws: LegadoError.self) {
            _ = try await engine.postReview(source: source, book: book, chapter: chapter, paraIndex: 2, paraData: "k", content: "   ")
        }

        let urls = await client.recordedRequests().compactMap { $0.url?.absoluteString }
        #expect(urls.contains { $0.contains("/api/summary") })
        #expect(urls.contains { $0.contains("/api/detail") && $0.contains("paraIndex=2") && $0.contains("paraData=key-2") && $0.contains("page=1") })
        #expect(urls.contains { $0.contains("/api/replies") && $0.contains("reviewId=r1") })
        #expect(urls.contains { $0.contains("/api/vote/up") && $0.contains("type=up") && $0.contains("reviewId=r1") })
        #expect(urls.contains { $0.contains("/api/vote/down") && $0.contains("type=down") })
        #expect(urls.contains { $0.contains("/api/post") && $0.contains("paraIndex=2") })
        #expect(urls.contains { $0.contains("/api/quote") && $0.contains("replyToId=r1") })
        #expect(urls.contains { $0.contains("/api/delete") && $0.contains("reviewId=r1") })
    }

    @Test("ReviewEngine 声明式：未配置时返回 nil / 抛明确错误")
    func declarativeUnconfigured() async throws {
        let client = MockHTTPClient()
        let context = RuleEngineContext(http: client)
        let web = WebBook(context: context)
        let source = BookSource(bookSourceUrl: "https://review.test", bookSourceName: "无段评")
        let engine = ReviewEngine(webBook: web)
        let book = makeBook()
        let chapter = makeChapter()

        #expect(!ReviewEngine.isSummaryConfigured(source: source))
        #expect(!ReviewEngine.supportsStandaloneReplies(source: source))
        #expect(!ReviewEngine.isVoteConfigured(source: source))
        #expect(!ReviewEngine.isPostConfigured(source: source))
        #expect(try await engine.summary(source: source, book: book, chapter: chapter) == nil)
        #expect(try await engine.detail(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "k", page: 1) == nil)
        #expect(try await engine.replies(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "k", reviewId: "r", page: 1) == nil)
        await #expect(throws: LegadoError.self) {
            _ = try await engine.vote(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "k", reviewId: "r", direction: .up)
        }
        await #expect(throws: LegadoError.self) {
            _ = try await engine.postReview(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "k", content: "内容")
        }
        await #expect(throws: LegadoError.self) {
            _ = try await engine.deleteReview(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "k", reviewId: "r")
        }
    }

    // MARK: - ReviewEngine JS 单文件源

    private let jsReviewSource = #"""
    const config = {
      bookSourceUrl: "https://js.review.test",
      bookSourceName: "JS段评源",
      bookSourceType: 0
    };
    function search(key, page) { return []; }
    function getChapters(book) { return []; }
    function getContent(chapter, book) { return "正文"; }
    function getReviewSummary(chapter, book) {
      return [
        { paraIndex: 1, count: 4, paraData: "p1" },
        { paraIndex: 2, count: 0, paraData: "p2" },
        { paraIndex: -1, count: 2, paraData: "tail" }
      ];
    }
    function getReviewDetail(chapter, book, paraIndex, paraData, page) {
      return {
        items: [
          { id: "d1", name: "甲", avatar: "/a.png", badge: "楼主|精华",
            content: { text: "JS正文", time: "2026-01-01", likeCount: 7 },
            replies: [
              { id: "r1", name: "乙", content: { text: "JS回复", replyToName: "甲" },
                replies: [ { id: "r2", name: "丙", content: "嵌套回复" } ] }
            ] },
          { id: "d2", name: "丁", content: "纯文本" }
        ],
        nextPageUrl: page < 2 ? "/detail?page=" + (page + 1) : ""
      };
    }
    function getReviewReplies(chapter, book, paraIndex, paraData, reviewId, page) {
      return { items: [ { id: "x1", name: "戊", content: "独立回复", replies: [ { id: "x2", name: "己", content: "二级" } ] } ] };
    }
    function postReview(chapter, book, paraIndex, paraData, content, replyToId) { return content; }
    function voteUp(chapter, book, paraIndex, paraData, reviewId) { return true; }
    """#

    @Test("JS 源段评：能力判定与统计/详情/回复/发评/点赞/点踩")
    func jsSourceReviewFlow() async throws {
        let client = MockHTTPClient()
        let context = RuleEngineContext(http: client)
        let web = WebBook(context: context)
        let source = BookSource(
            bookSourceUrl: "https://js.review.test", bookSourceName: "JS段评源", mainJs: jsReviewSource
        )
        let book = makeBook()
        let chapter = makeChapter()
        let engine = ReviewEngine(webBook: web)

        #expect(source.isJsSource)
        #expect(ReviewEngine.isSummaryConfigured(source: source))
        #expect(ReviewEngine.supportsStandaloneReplies(source: source))
        #expect(ReviewEngine.isPostConfigured(source: source))
        #expect(!ReviewEngine.isVoteConfigured(source: source))

        let summary = try await engine.summary(source: source, book: book, chapter: chapter)
        #expect(summary?.counts == [1: 4, -1: 2])
        #expect(summary?.keys[1] == "p1")
        #expect(summary?.keys[-1] == "tail")

        let detail = try await engine.detail(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "p1", page: 1)
        #expect(detail?.items.count == 2)
        #expect(detail?.nextPageUrl == "/detail?page=2")
        let first = detail?.items.first
        #expect(first?.id == "d1")
        #expect(first?.avatar == "https://review.test/a.png")
        #expect(first?.badges == ["楼主", "精华"])
        #expect(first?.content == "JS正文")
        #expect(first?.time == "2026-01-01")
        #expect(first?.likeCount == 7)
        #expect(first?.replies.count == 2)
        #expect(first?.replies[0].id == "r1")
        #expect(first?.replies[0].replyToName == "甲")
        #expect(first?.replies[1].id == "r2")
        #expect(first?.replies[1].content == "嵌套回复")
        #expect(detail?.items[1].content == "纯文本")

        // 第二页 nextPageUrl 为空串 → nil
        let secondPage = try await engine.detail(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "p1", page: 2)
        #expect(secondPage?.nextPageUrl == nil)

        let replies = try await engine.replies(
            source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "p1", reviewId: "d1", page: 1
        )
        #expect(replies?.count == 2)
        #expect(replies?[0].id == "x1")
        #expect(replies?[1].id == "x2")

        #expect(try await engine.vote(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "p1", reviewId: "d1", direction: .up))
        // 未声明 voteDown → 明确报错
        await #expect(throws: LegadoError.self) {
            _ = try await engine.vote(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "p1", reviewId: "d1", direction: .down)
        }
        #expect(try await engine.postReview(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "p1", content: "发评"))
        // 未声明 deleteReview → 明确报错
        await #expect(throws: LegadoError.self) {
            _ = try await engine.deleteReview(source: source, book: book, chapter: chapter, paraIndex: 1, paraData: "p1", reviewId: "d1")
        }
        // 未声明 getReviewDetail 的 JS 源：detail 抛缺失函数错误
        let noDetail = BookSource(
            bookSourceUrl: "https://js.review.test", bookSourceName: "无详情",
            mainJs: "function getReviewSummary(){ return []; }"
        )
        await #expect(throws: LegadoError.self) {
            _ = try await engine.detail(source: noDetail, book: book, chapter: chapter, paraIndex: 1, paraData: "p1", page: 1)
        }
    }
}
