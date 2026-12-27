import Testing
import Foundation
import UIKit
@testable import LegadoiOS
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine
import LegadoReader

/// Phase 9 App 层：段评全链路状态机、段评图标布局（不挤压正文）、SVG 模板渲染、iPad 快捷键映射。
@Suite("Phase 9 段评 App 链路与图标")
@MainActor
struct Phase9ReviewAppTests {

    // MARK: - Fixtures

    private static let summaryHTML = """
    <ul class="summary">
      <li data-para="2"><span class="count">3</span><span class="pdata">key-2</span></li>
      <li data-para="5"><span class="count">1</span><span class="pdata">key-5</span></li>
      <li data-para="7"><span class="count">0</span><span class="pdata">key-7</span></li>
    </ul>
    """

    private static let detailHTML = """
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

    private static let repliesHTML = """
    <div class="reply" data-id="q9"><span class="qid">q9</span><span class="rname">戊</span><div class="rcontent">独立回复页</div></div>
    """

    static func declarativeSource() -> BookSource {
        var rule = ReviewRule()
        rule.enabled = true
        rule.reviewSummaryUrl = "https://review.test/api/summary"
        rule.summaryListRule = "class.summary@tag.li"
        rule.summaryParagraphIndexRule = "tag.li@data-para"
        rule.summaryParagraphDataRule = "class.pdata@text"
        rule.summaryCountRule = "class.count@text"
        rule.reviewDetailUrl = "https://review.test/api/detail?paraIndex={{paraIndex}}&paraData={{paraData}}&page={{page}}"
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
        rule.reviewQuoteUrl = "https://review.test/api/replies?reviewId={{reviewId}}&page={{page}}"
        rule.voteUpUrl = "https://review.test/api/vote/up?reviewId={{reviewId}}&type={{type}}"
        rule.voteDownUrl = "https://review.test/api/vote/down?reviewId={{reviewId}}&type={{type}}"
        rule.postReviewUrl = "https://review.test/api/post?paraIndex={{paraIndex}}&content={{content}}"
        rule.postQuoteUrl = "https://review.test/api/quote?replyToId={{replyToId}}&content={{content}}"
        rule.deleteUrl = "https://review.test/api/delete?reviewId={{reviewId}}"
        return BookSource(bookSourceUrl: "https://review.test", bookSourceName: "段评源", ruleReview: rule)
    }

    static func mockClient() async -> MockHTTPClient {
        let client = MockHTTPClient()
        await client.add(urlPrefix: "https://review.test/api/summary", body: summaryHTML)
        await client.add(urlPrefix: "https://review.test/api/detail", body: detailHTML)
        await client.add(urlPrefix: "https://review.test/detail", body: detailHTML)
        await client.add(urlPrefix: "https://review.test/api/replies", body: repliesHTML)
        await client.add(urlPrefix: "https://review.test/api/vote/up", body: "ok")
        await client.add(urlPrefix: "https://review.test/api/vote/down", body: "ok")
        await client.add(urlPrefix: "https://review.test/api/post", body: "ok")
        await client.add(urlPrefix: "https://review.test/api/quote", body: "ok")
        await client.add(urlPrefix: "https://review.test/api/delete", body: "ok")
        return client
    }

    static func book() -> Book {
        Book(bookUrl: "https://review.test/book/1", tocUrl: "https://review.test/toc/1", origin: "https://review.test", originName: "段评源", name: "测试书", author: "作者")
    }

    static func chapter(index: Int = 2) -> BookChapter {
        BookChapter(bookUrl: "https://review.test/book/1", index: index, title: "第\(index + 1)章", url: "https://review.test/chapter/\(index)")
    }

    private func waitUntil(timeout: TimeInterval = 8, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                Issue.record("等待条件超时")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - 声明式段评全链路

    @Test("段评夹具全链路：统计 → 图标数据 → 详情（分页）→ 回复 → 点赞/点踩 → 发评/回复 → 删除")
    func declarativeReviewChain() async throws {
        let client = await Self.mockClient()
        let web = WebBook(context: RuleEngineContext(http: client))
        let source = Self.declarativeSource()
        let book = Self.book()
        let chapter = Self.chapter()

        let model = ReaderReviewModel()
        model.configure(webBook: web)
        #expect(!model.isConfigured)
        model.bind(source: source, book: book, chapter: chapter)
        #expect(model.isConfigured)
        #expect(model.canVote)
        #expect(model.canPost)
        #expect(model.canDelete)
        #expect(model.supportsStandaloneReplies)
        try await waitUntil { model.summaryPhase == .loaded }

        // 统计 → 图标数据（0 评论段落不出现）
        #expect(model.summary.counts == [2: 3, 5: 1])
        #expect(model.summary.keys == [2: "key-2", 5: "key-5"])
        #expect(model.hasSummary)
        #expect(model.count(forParagraph: 2) == 3)
        #expect(model.count(forParagraph: 3) == 0)
        #expect(model.paraData(forParagraph: 5) == "key-5")

        // 详情第一页
        model.openDetail(paraIndex: 2, paraData: "key-2", count: 3)
        #expect(model.hasActiveDetail)
        try await waitUntil { model.detailPhase == .loaded && model.detailItems.count == 2 }
        #expect(model.detailItems.first?.id == "r1")
        #expect(model.detailItems.first?.content == "第一条评论")
        #expect(model.detailItems.first?.badges == ["楼主", "精华"])
        #expect(model.detailItems.first?.likeCount == 5)
        #expect(model.detailNextPageUrl == "https://review.test/detail?page=2")
        let first = try #require(model.detailItems.first)

        // 加载更多（第二页追加）
        model.loadMoreDetail()
        try await waitUntil { model.detailItems.count == 4 && model.detailPhase == .loaded }
        #expect(model.detailPage == 2)

        // 独立回复页
        model.loadReplies(for: first)
        #expect(model.repliesHasStandalone)
        try await waitUntil { model.repliesPhase == .loaded && model.replies.count == 1 }
        #expect(model.replies.first?.content == "独立回复页")
        #expect(model.repliesForId == "r1")
        model.closeReplies()
        #expect(model.replies.isEmpty && model.repliesPhase == .idle)

        // 点赞 → 取消 → 点踩 → 改为点赞
        model.vote(first, direction: .up)
        try await waitUntil { model.myVote(for: first) == .up && !model.actionBusy }
        #expect(model.likeCount(for: first) == 6)
        #expect(model.actionMessage == "已点赞")
        model.vote(first, direction: .up)
        try await waitUntil { model.myVote(for: first) == nil && !model.actionBusy }
        #expect(model.likeCount(for: first) == 5)
        #expect(model.actionMessage == "已取消点赞")
        model.vote(first, direction: .down)
        try await waitUntil { model.myVote(for: first) == .down && !model.actionBusy }
        #expect(model.likeCount(for: first) == 5)
        #expect(model.actionMessage == "已点踩")
        model.vote(first, direction: .up)
        try await waitUntil { model.myVote(for: first) == .up && !model.actionBusy }
        #expect(model.likeCount(for: first) == 6)
        #expect(model.actionMessage == "已点赞")

        // 发评：空内容拦截；正常发评后刷新详情与统计
        #expect(await model.postReview(content: "   ") == false)
        #expect(model.actionMessage == "段评内容不能为空")
        #expect(await model.postReview(content: "新评论") == true)
        #expect(model.actionMessage == "段评已发表")
        try await waitUntil { model.detailPhase == .loaded && model.detailItems.count == 2 }
        // 回复某条评论（postQuoteUrl）
        #expect(await model.postReview(content: "回复内容", replyToId: "r1") == true)
        #expect(model.actionMessage == "回复已发表")
        // 删除
        let ok = await model.deleteReview(first)
        #expect(ok)
        #expect(model.actionMessage == "已删除")
        // 缺少 ID 的评论拒绝操作
        let anonymous = ReviewRuleParser.DetailItem(id: nil, content: "无 ID")
        #expect(await model.deleteReview(anonymous) == false)
        #expect(model.actionMessage == "该评论缺少 ID，无法删除")

        // 校验请求 URL 参数绑定
        let urls = await client.recordedRequests().compactMap { $0.url?.absoluteString }
        #expect(urls.contains { $0.contains("/api/summary") })
        #expect(urls.contains { $0.contains("/api/detail") && $0.contains("paraIndex=2") && $0.contains("paraData=key-2") && $0.contains("page=1") })
        #expect(urls.contains { $0.contains("/detail?page=2") })
        #expect(urls.contains { $0.contains("/api/replies") && $0.contains("reviewId=r1") })
        #expect(urls.contains { $0.contains("/api/vote/up") && $0.contains("type=up") && $0.contains("reviewId=r1") })
        #expect(urls.contains { $0.contains("/api/vote/down") && $0.contains("type=down") })
        #expect(urls.contains { $0.contains("/api/post") && $0.contains("paraIndex=2") })
        #expect(urls.contains { $0.contains("/api/quote") && $0.contains("replyToId=r1") })
        #expect(urls.contains { $0.contains("/api/delete") && $0.contains("reviewId=r1") })

        // 返回本章概览
        model.closeDetail()
        #expect(!model.hasActiveDetail)
        #expect(model.detailItems.isEmpty)
        // 删除评论会触发统计刷新（异步），返回概览时等待刷新完成。
        try await waitUntil { model.hasSummary }
        #expect(model.hasSummary)
    }

    @Test("未配置段评的书源保持 idle 且不发请求；章节切换重置状态并重新拉取")
    func unconfiguredAndChapterSwitch() async throws {
        let client = await Self.mockClient()
        let web = WebBook(context: RuleEngineContext(http: client))
        let model = ReaderReviewModel()
        model.configure(webBook: web)

        let plain = BookSource(bookSourceUrl: "https://plain.test", bookSourceName: "普通源")
        model.bind(source: plain, book: Self.book(), chapter: Self.chapter())
        #expect(!model.isConfigured)
        try await Task.sleep(for: .milliseconds(80))
        #expect(model.summaryPhase == .idle)
        #expect(model.summary.isEmpty)
        let plainRequests = await client.recordedRequests().filter { $0.url?.absoluteString.contains("review.test") == true }
        #expect(plainRequests.isEmpty)

        // 切到段评源 → 拉取统计；切章节 → 重置并重拉
        let source = Self.declarativeSource()
        model.bind(source: source, book: Self.book(), chapter: Self.chapter(index: 2))
        try await waitUntil { model.summaryPhase == .loaded }
        model.openDetail(paraIndex: 2, paraData: "key-2", count: 3)
        try await waitUntil { model.detailPhase == .loaded }
        model.bind(source: source, book: Self.book(), chapter: Self.chapter(index: 3))
        #expect(!model.hasActiveDetail)
        #expect(model.detailItems.isEmpty)
        try await waitUntil { model.summaryPhase == .loaded }
        let summaries = await client.recordedRequests().filter { $0.url?.absoluteString.contains("/api/summary") == true }
        #expect(summaries.count >= 2)
    }

    // MARK: - JS 单文件书源段评

    private static let jsReviewScript = #"""
    const config = {
      bookSourceUrl: "https://js.review.test",
      bookSourceName: "JS段评源",
      bookSourceType: 0
    };
    function search(key, page) { return []; }
    function getChapters(book) { return []; }
    function getContent(book, chapter) { return ""; }
    function getReviewSummary(chapter, book) {
      return [{paraIndex: 2, count: 3, paraData: "js-p2"}, {paraIndex: 5, count: 1, paraData: "js-p5"}];
    }
    function getReviewDetail(chapter, book, paraIndex, paraData, page) {
      if (page > 1) return {items: [{id: "j2", name: "丙", content: "第二页"}], nextPageUrl: ""};
      return {
        items: [
          {id: "j1", name: "甲", badge: "楼主", content: JSON.stringify({text: "JS评论", time: "刚刚", likeCount: 2, replyCount: 1})}
        ],
        nextPageUrl: "https://js.review.test/detail?page=2"
      };
    }
    function getReviewReplies(chapter, book, paraIndex, paraData, reviewId, page) {
      return {items: [{id: "jr1", name: "乙", content: "JS回复"}]};
    }
    """#

    @Test("JS 单文件书源段评：getReviewSummary → getReviewDetail（分页）→ getReviewReplies")
    func jsReviewChain() async throws {
        let client = MockHTTPClient()
        let web = WebBook(context: RuleEngineContext(http: client))
        let source = try JsSourceConfig.extract(Self.jsReviewScript)
        #expect(source.isJsSource)

        let model = ReaderReviewModel()
        model.configure(webBook: web)
        model.bind(source: source, book: Self.book(), chapter: Self.chapter())
        #expect(model.isConfigured)
        #expect(model.supportsStandaloneReplies)
        #expect(!model.canVote)
        #expect(!model.canPost)
        #expect(!model.canDelete)
        try await waitUntil { model.summaryPhase == .loaded }
        #expect(model.summary.counts == [2: 3, 5: 1])
        #expect(model.paraData(forParagraph: 5) == "js-p5")

        model.openDetail(paraIndex: 2, paraData: "js-p2", count: 3)
        try await waitUntil { model.detailPhase == .loaded && model.detailItems.count == 1 }
        let first = try #require(model.detailItems.first)
        #expect(first.id == "j1")
        #expect(first.name == "甲")
        #expect(first.content == "JS评论")
        #expect(first.likeCount == 2)
        #expect(first.time == "刚刚")
        #expect(first.badges == ["楼主"])
        #expect(model.detailNextPageUrl == "https://js.review.test/detail?page=2")

        model.loadMoreDetail()
        try await waitUntil { model.detailItems.count == 2 }
        #expect(model.detailItems.last?.content == "第二页")

        model.loadReplies(for: first)
        try await waitUntil { model.repliesPhase == .loaded && model.replies.count == 1 }
        #expect(model.replies.first?.content == "JS回复")

        // 未声明互动函数的 JS 源：点踩/发评给出明确错误提示
        model.vote(first, direction: .up)
        try await waitUntil { model.actionMessage != nil && !model.actionBusy }
        #expect(model.actionMessage?.contains("voteUp") == true)
        #expect(await model.postReview(content: "尝试发评") == false)
        #expect(model.actionMessage?.contains("postReview") == true)
    }

    // MARK: - 文本段落与分页夹具

    static func paginatedFixture(doublePage: Bool = false, config base: ReadConfig = ReadConfig()) -> (pages: [TextPage], plan: ReaderLayoutPlan, config: ReadConfig) {
        var config = base
        config.textSize = 20
        config.headerMode = 2
        config.footerMode = 1
        let html = (1...8).map { index in
            "<p>第\(index)段：清晨的薄雾笼罩着山谷，远处传来隐约的钟声。少年背着书箱沿着石阶缓缓而上，心中默念着昨日先生留下的功课，脚下的青苔被露水打湿，一步一滑却仍不肯停下。风吹过竹林发出沙沙的声响，仿佛在为他送行。</p>"
        }.joined() + "<p>尾声：故事才刚刚开始。</p>"
        let processed = ContentProcessor.processDetailed(html: html, title: "第一章 启程", options: ContentProcessor.Options()).content
        let plan = ReaderLayoutPlan.resolve(
            config: config, pageSize: CGSize(width: 393, height: 852),
            insets: ReaderInsets(top: 59, bottom: 34), doublePage: doublePage, scheme: .light
        )
        let pages = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 0, plan: plan, images: [:]).pages.map(\.textPage)
        return (pages, plan, config)
    }

    // MARK: - 段评图标不挤压排版

    @Test("段评图标不挤压排版：分页结果与统计无关；图标锚点落在右侧留白且不覆盖正文行")
    func reviewAnchorsDoNotIntrudeLayout() throws {
        let fixture = Self.paginatedFixture()
        let pages = fixture.pages
        let plan = fixture.plan
        #expect(pages.count >= 2)

        // 分页是纯函数：重复分页（等价于有/无段评统计）得到完全一致的页
        let again = Self.paginatedFixture().pages
        #expect(pages == again)

        // 仅给第 1、3 段挂段评统计（章节共 9 段：8 个长段 + 尾声）
        var summary = ReviewRuleParser.SummaryResult()
        summary.counts = [1: 12, 3: 4, 9: 99]
        summary.keys = [1: "p1", 3: "p3", 9: "p9"]

        let iconSide = ReaderReviewLayout.iconSide(scale: 100)
        #expect(iconSide == 16)

        let geometry = plan.geometry
        let content = geometry.contentRect(column: 0)
        let firstPageAnchors = ReaderReviewLayout.anchors(pages: [pages[0]], plan: plan, summary: summary, iconSide: iconSide)

        // 第 1 段在第一页 → 有图标；第 3 段可能不在第一页；第 9 段在末页
        let firstPageParagraphs = Set(pages[0].lines.compactMap { $0.paragraphNum > 0 ? $0.paragraphNum : nil })
        for anchor in firstPageAnchors {
            #expect(firstPageParagraphs.contains(anchor.paraIndex))
            #expect(summary.counts[anchor.paraIndex] == anchor.count)
            #expect(anchor.paraData == (summary.keys[anchor.paraIndex] ?? "\(anchor.paraIndex)"))
            // 图标中心优先落在内容区右边界外 +1pt；右侧留白不足时夹到页面右边缘（覆盖层，不参与分页）
            let preferred = content.maxX + iconSide / 2 + 1
            let maxX = geometry.pageSize.width - geometry.insets.right - iconSide / 2
            let expectedX = min(max(preferred, content.minX + iconSide / 2), maxX)
            #expect(abs(anchor.position.x - expectedX) < 0.001)
            let rect = CGRect(x: anchor.position.x - iconSide / 2, y: anchor.position.y - iconSide / 2, width: iconSide, height: iconSide)
            #expect(rect.minX >= content.maxX - 0.001)
            #expect(rect.maxX <= geometry.pageSize.width + 0.001)
            #expect(rect.minY >= content.minY - 0.001)
            #expect(rect.maxY <= content.maxY + 0.001)
            // 图标不覆盖该段落末行的任何正文（正文自然宽度右边缘 ≤ 内容右边界）
            let line = try #require(pages[0].lines.last { $0.paragraphNum == anchor.paraIndex && $0.isParagraphEnd })
            let lineRight = content.minX + line.startX + line.lineWidth
            #expect(lineRight <= content.maxX + 0.5)
            #expect(rect.minX >= lineRight - 0.001)
        }
        #expect(firstPageAnchors.contains { $0.paraIndex == 1 && $0.count == 12 })

        // 所有页的锚点并集 == 有统计的段落（每段恰一个图标）
        var annex = [(index: Int, page: Int, anchor: ReviewIconAnchor)]()
        for (index, page) in pages.enumerated() {
            for anchor in ReaderReviewLayout.anchors(pages: [page], plan: plan, summary: summary, iconSide: iconSide) {
                annex.append((index, index, anchor))
            }
        }
        let annotated = Set(annex.map(\.anchor.paraIndex))
        #expect(annotated.contains(1))
        #expect(annotated.contains(3))
        #expect(!annotated.contains(2))
        #expect(Set(annex.map(\.anchor.paraIndex)).count == annex.count, "同一段落不应出现两个图标")
        // 按段落升序返回
        let sortedAnchors = ReaderReviewLayout.anchors(pages: pages, plan: plan, summary: summary, iconSide: iconSide)
        #expect(sortedAnchors.map(\.paraIndex) == sortedAnchors.map(\.paraIndex).sorted())

        // 无统计 → 无锚点
        #expect(ReaderReviewLayout.anchors(pages: pages, plan: plan, summary: ReviewRuleParser.SummaryResult(), iconSide: iconSide).isEmpty)
        // 空页（双页补位）不崩溃
        let blank = TextPage(index: 99, text: "", title: "", chapterIndex: 0, height: 0, leftLineSize: 0, lines: [], doublePage: true, isChapterEnd: true)
        #expect(ReaderReviewLayout.anchors(pages: [blank], plan: plan, summary: summary, iconSide: iconSide).isEmpty)
    }

    @Test("双页模式：左右栏图标分别落在各自右侧留白/中缝，不越界；图标缩放夹紧 50–200")
    func reviewAnchorsDoublePageAndScale() throws {
        let fixture = Self.paginatedFixture(doublePage: true)
        let pages = fixture.pages
        let plan = fixture.plan
        #expect(pages.count >= 2)
        var summary = ReviewRuleParser.SummaryResult()
        let paragraphs = Array(1...9)
        for paragraph in paragraphs { summary.counts[paragraph] = paragraph; summary.keys[paragraph] = "p\(paragraph)" }

        let iconSide = ReaderReviewLayout.iconSide(scale: 200)
        #expect(iconSide == 32)

        let pair = Array(pages.prefix(2))
        let anchors = ReaderReviewLayout.anchors(pages: pair, plan: plan, summary: summary, iconSide: iconSide)
        #expect(!anchors.isEmpty)
        let geometry = plan.geometry
        let leftContent = geometry.contentRect(column: 0)
        let rightContent = geometry.contentRect(column: 1)
        let pageLimit = geometry.pageSize.width - geometry.insets.right
        for anchor in anchors {
            let rect = CGRect(x: anchor.position.x - iconSide / 2, y: anchor.position.y - iconSide / 2, width: iconSide, height: iconSide)
            #expect(rect.minX >= 0)
            #expect(rect.maxX <= pageLimit + 0.001)
            #expect(rect.minY >= leftContent.minY - 0.001)
            #expect(rect.maxY <= leftContent.maxY + 0.001)
            #expect(anchor.position.x > leftContent.maxX)
        }
        let leftParagraphs = Set(pair[0].lines.compactMap { $0.paragraphNum > 0 ? $0.paragraphNum : nil })
        let rightParagraphs = Set(pair[1].lines.compactMap { $0.paragraphNum > 0 ? $0.paragraphNum : nil })
        let anchorParas = Set(anchors.map(\.paraIndex))
        #expect(!anchorParas.intersection(leftParagraphs).isEmpty)
        #expect(!anchorParas.intersection(rightParagraphs).isEmpty)

        // 默认缩放（16pt）时中缝留白足够：左栏图标不压入右栏正文，右栏图标在右栏内容右侧。
        let smallAnchors = ReaderReviewLayout.anchors(pages: pair, plan: plan, summary: summary, iconSide: 16)
        for anchor in smallAnchors {
            let rect = CGRect(x: anchor.position.x - 8, y: anchor.position.y - 8, width: 16, height: 16)
            if anchor.position.x < rightContent.minX {
                #expect(rect.maxX <= rightContent.minX + 0.001, "左栏图标不得压入右栏正文")
            } else {
                #expect(rect.minX >= rightContent.maxX - 0.001, "右栏图标位于右栏内容右侧留白")
            }
        }

        // 缩放夹紧：≤50 → 50（8pt），≥200 → 200（32pt），中间线性
        #expect(ReaderReviewLayout.iconSide(scale: 10) == 8)
        #expect(ReaderReviewLayout.iconSide(scale: 50) == 8)
        #expect(ReaderReviewLayout.iconSide(scale: 150) == 24)
        #expect(ReaderReviewLayout.iconSide(scale: 999) == 32)
    }

    // MARK: - SVG 模板渲染

    private func pixel(in image: UIImage, at point: CGPoint) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        guard let cg = image.cgImage else { return (0, 0, 0, 0) }
        let width = cg.width, height = cg.height
        let px = max(0, min(width - 1, Int(point.x * image.scale)))
        let py = max(0, min(height - 1, Int(point.y * image.scale)))
        var buffer = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &buffer, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // 把源图像素 (px, py)（左上原点）画到 1×1 上下文的 (0,0)
        ctx.draw(cg, in: CGRect(x: -CGFloat(px), y: -CGFloat(height - 1 - py), width: CGFloat(width), height: CGFloat(height)))
        return (CGFloat(buffer[0]) / 255, CGFloat(buffer[1]) / 255, CGFloat(buffer[2]) / 255, CGFloat(buffer[3]) / 255)
    }

    @Test("SVG 模板渲染：currentColor / 文字 {{count}} / 形状 / 描边 / 非法回退 / 缓存")
    func svgTemplateRendering() throws {
        ReviewIconSVGRenderer.clearCache()
        let size = CGSize(width: 32, height: 32)
        let red = UIColor(red: 1, green: 0, blue: 0, alpha: 1)

        #expect(ReviewIconSVGRenderer.expand(template: "{{count}} 条 / {{count}}", count: 7) == "7 条 / 7")

        let bubble = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
          <circle cx="12" cy="12" r="10" fill="currentColor"/>
          <text x="12" y="16" text-anchor="middle" fill="#ffffff" font-size="10">{{count}}</text>
        </svg>
        """
        let image = try #require(ReviewIconSVGRenderer.render(template: bubble, count: 3, color: red, size: size))
        #expect(image.size == size)
        // 圆内左侧（x=3.6/24, y=12/24）应为 currentColor 红色
        let inside = pixel(in: image, at: CGPoint(x: size.width * 3.6 / 24, y: size.height * 0.5))
        #expect(inside.a > 0.9)
        #expect(inside.r > 0.9 && inside.g < 0.15 && inside.b < 0.15)
        // 圆外左上角透明
        let outside = pixel(in: image, at: CGPoint(x: 0.5, y: 0.5))
        #expect(outside.a < 0.05)
        // 不同 count 渲染结果不同（数字文本参与渲染）
        let image7 = try #require(ReviewIconSVGRenderer.render(template: bubble, count: 7, color: red, size: size))
        #expect(image.pngData() != image7.pngData())

        // path 填充色（绿色方块）
        let square = ##"<svg viewBox="0 0 24 24"><path d="M2 2 H22 V22 H2 Z" fill="#00ff00"/></svg>"##
        let green = try #require(ReviewIconSVGRenderer.render(template: square, count: 1, color: red, size: size))
        let center = pixel(in: green, at: CGPoint(x: 16, y: 16))
        #expect(center.g > 0.9 && center.r < 0.1)
        // 外部（方块外）透明
        let corner = pixel(in: green, at: CGPoint(x: 1, y: 1))
        #expect(corner.a < 0.05)

        // fill=none + stroke=currentColor 圆环：中心透明、环上着色
        let ring = #"<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="10" fill="none" stroke="currentColor" stroke-width="2"/></svg>"#
        let ringImage = try #require(ReviewIconSVGRenderer.render(template: ring, count: 1, color: red, size: size))
        let ringCenter = pixel(in: ringImage, at: CGPoint(x: 16, y: 16))
        #expect(ringCenter.a < 0.05)
        let onRing = pixel(in: ringImage, at: CGPoint(x: size.width * 0.5, y: size.height * 2 / 24))
        #expect(onRing.a > 0.5 && onRing.r > 0.8)

        // rgba / 命名色 / rect 圆角 / transform
        let rectSvg = #"<svg viewBox="0 0 24 24"><g transform="translate(2 2)"><rect x="0" y="0" width="20" height="20" rx="4" fill="rgba(0, 0, 255, 1)"/></g></svg>"#
        let blue = try #require(ReviewIconSVGRenderer.render(template: rectSvg, count: 1, color: red, size: size))
        let blueCenter = pixel(in: blue, at: CGPoint(x: 16, y: 16))
        #expect(blueCenter.b > 0.9 && blueCenter.r < 0.1)

        // 非法/空模板回退 nil（由 ReviewIconView 回退内置气泡）
        #expect(ReviewIconSVGRenderer.render(template: "", count: 1, color: red, size: size) == nil)
        #expect(ReviewIconSVGRenderer.render(template: "<svg", count: 1, color: red, size: size) == nil)
        #expect(ReviewIconSVGRenderer.render(template: "<div>不是 svg</div>", count: 1, color: red, size: size) == nil)
        #expect(ReviewIconSVGRenderer.render(template: ring, count: 1, color: red, size: .zero) == nil)

        // 缓存：同参数二次渲染返回同一对象；清空后重新生成
        let cached = ReviewIconSVGRenderer.render(template: bubble, count: 3, color: red, size: size)
        #expect(cached === image)
        ReviewIconSVGRenderer.clearCache()
        let fresh = ReviewIconSVGRenderer.render(template: bubble, count: 3, color: red, size: size)
        #expect(fresh != nil && fresh !== image)
    }

    // MARK: - iPad 硬件键盘快捷键映射

    @Test("阅读器快捷键：动作映射、字号增减、菜单/目录/搜索面板；按键唯一")
    func keyboardShortcutMapping() {
        let keys = ReaderShortcut.allCases.map(\.key.character)
        #expect(Set(keys).count == keys.count)
        #expect(ReaderShortcut.allCases.count == 10)

        let app = AppEnvironment()
        let original = app.readerConfig
        defer { app.updateReaderConfig { $0 = original } }
        let model = ReaderViewModel(app: app, book: Book(bookUrl: "https://kw.test/1", origin: Book.localOrigin, name: "快捷键"))
        let startSize = model.config.textSize

        ReaderKeyboardShortcuts.perform(.increaseFont, on: model)
        #expect(model.config.textSize == min(48, startSize + 2))
        ReaderKeyboardShortcuts.perform(.decreaseFont, on: model)
        #expect(model.config.textSize == startSize)
        // 字号边界夹紧
        for _ in 0..<40 { ReaderKeyboardShortcuts.perform(.decreaseFont, on: model) }
        #expect(model.config.textSize == 12)
        for _ in 0..<40 { ReaderKeyboardShortcuts.perform(.increaseFont, on: model) }
        #expect(model.config.textSize == 48)

        #expect(!model.menuVisible)
        ReaderKeyboardShortcuts.perform(.toggleMenu, on: model)
        #expect(model.menuVisible)
        ReaderKeyboardShortcuts.perform(.toggleMenu, on: model)
        #expect(!model.menuVisible)

        ReaderKeyboardShortcuts.perform(.openToc, on: model)
        #expect(model.activeSheet == .toc)
        ReaderKeyboardShortcuts.perform(.openSearch, on: model)
        #expect(model.activeSheet == .search)

        // 未就绪时不手动翻页/切换书签（不崩溃、不改页码）
        ReaderKeyboardShortcuts.perform(.toggleBookmark, on: model)
        ReaderKeyboardShortcuts.perform(.nextPage, on: model)
        ReaderKeyboardShortcuts.perform(.prevPage, on: model)
        #expect(model.pageIndex == 0)
        #expect(model.bookmarks.isEmpty)
    }
}
