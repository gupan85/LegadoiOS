import Testing
import Foundation
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

@Suite("Phase 9 JS 单文件书源：配置提取 / 引擎 / 编排 / 编解码")
struct Phase9JsSourceTests {

    // MARK: - 配置提取

    @Test("配置提取：config 元数据、exploreUrl/loginUi 归一化、规则字段剥离、批量大小")
    func extractValidConfig() throws {
        let script = #"""
        const config = {
          bookSourceUrl: "https://js.test",
          bookSourceName: "JS测试源",
          bookSourceGroup: "JS",
          bookSourceType: 0,
          exploreUrl: [ { title: "玄幻", url: "/explore/xh?page={{page}}" }, { title: "都市", url: "/explore/ds" } ],
          loginUi: [ { name: "账号", type: "text" }, { name: "密码", type: "password" } ],
          maxBatchSize: 20,
          ruleSearch: { bookList: "should-be-stripped" },
          ruleToc: { chapterList: "x" },
          mainJs: "should-be-stripped"
        };
        function search(key, page) { return []; }
        function explore(url, page) { return []; }
        function getBookInfo(book) { return {}; }
        function getChapters(book) { return []; }
        function getContent(chapter, book) { return "x"; }
        function getContentBatch(chapters, book) { return ""; }
        function login() { return "ok"; }
        """#
        let source = try JsSourceConfig.extract(script)
        #expect(source.bookSourceUrl == "https://js.test")
        #expect(source.bookSourceName == "JS测试源")
        #expect(source.bookSourceGroup == "JS")
        #expect(source.mainJs == script)
        #expect(source.ruleSearch == nil)
        #expect(source.ruleToc == nil)
        #expect(source.ruleExplore == nil)
        #expect(source.ruleContent?.maxBatchSize == 20)

        let explore = try #require(source.exploreUrl.flatMap { $0.data(using: .utf8) })
        let exploreArray = try #require(try JSONSerialization.jsonObject(with: explore) as? [[String: Any]])
        #expect(exploreArray.count == 2)
        #expect(exploreArray[0]["title"] as? String == "玄幻")
        #expect(exploreArray[1]["url"] as? String == "/explore/ds")

        let loginUi = try #require(source.loginUi.flatMap { $0.data(using: .utf8) })
        let loginArray = try #require(try JSONSerialization.jsonObject(with: loginUi) as? [[String: Any]])
        #expect(loginArray.count == 2)
        #expect(loginArray[0]["name"] as? String == "账号")
    }

    @Test("配置提取：空 exploreUrl/loginUi 归一化时移除；批量上限夹紧 256")
    func extractNormalization() throws {
        let script = #"""
        const config = {
          bookSourceUrl: "https://js.test",
          bookSourceName: "归一化",
          exploreUrl: [],
          loginUi: "[]",
          maxBatchSize: 999
        };
        function search(key, page) { return []; }
        function getChapters(book) { return []; }
        function getContent(chapter, book) { return "x"; }
        function getContentBatch(chapters, book) { return ""; }
        """#
        let source = try JsSourceConfig.extract(script)
        #expect(source.exploreUrl == nil)
        #expect(source.loginUi == nil)
        #expect(source.ruleContent?.maxBatchSize == 256)
    }

    @Test("配置提取：兼容旧版 source 对象；config 不完整时回退 source")
    func extractLegacySource() throws {
        let legacy = #"""
        var source = { bookSourceUrl: "https://legacy.test", bookSourceName: "旧版源" };
        function search(key, page) { return []; }
        function getChapters(book) { return []; }
        function getContent(chapter, book) { return "x"; }
        """#
        let source = try JsSourceConfig.extract(legacy)
        #expect(source.bookSourceUrl == "https://legacy.test")
        #expect(source.bookSourceName == "旧版源")

        // config 缺 bookSourceUrl → 回退完整的 source
        let fallback = #"""
        const config = { bookSourceName: "不完整" };
        var source = { bookSourceUrl: "https://fallback.test", bookSourceName: "回退源" };
        function search(key, page) { return []; }
        function getChapters(book) { return []; }
        function getContent(chapter, book) { return "x"; }
        """#
        let picked = try JsSourceConfig.extract(fallback)
        #expect(picked.bookSourceUrl == "https://fallback.test")
        #expect(picked.bookSourceName == "回退源")
    }

    @Test("配置提取：必备函数 / explore / 登录 / 段评 / 批量配对校验")
    func extractValidationErrors() {
        let baseFns = """
        function search(key, page) { return []; }
        function getChapters(book) { return []; }
        function getContent(chapter, book) { return "x"; }
        """
        func expectError(_ script: String, contains text: String) {
            do {
                _ = try JsSourceConfig.extract(script)
                Issue.record("应抛出错误：\(text)")
            } catch let error as LegadoError {
                #expect(error.userMessage.contains(text), "实际错误：\(error.userMessage)")
            } catch {
                Issue.record("错误类型不符：\(error)")
            }
        }

        expectError("   ", contains: "JS 源脚本为空")
        expectError("function search(){}", contains: "缺少顶层 config")
        expectError("const config = { bookSourceUrl: 'https://x.test', bookSourceName: 'x' }; function search( {", contains: "JS源脚本执行失败")
        expectError("const config = { bookSourceName: 'x' }; " + baseFns, contains: "bookSourceUrl 不能为空")
        expectError("const config = { bookSourceUrl: 'https://x.test' }; " + baseFns, contains: "bookSourceName 不能为空")

        // 必备函数缺失
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x" };
        function search(key, page) { return []; }
        function getChapters(book) { return []; }
        """, contains: "缺少必备函数 getContent")

        // exploreUrl 声明但缺少 explore 函数
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x", exploreUrl: [{ title: "分类", url: "/x" }] };
        """ + baseFns, contains: "缺少配对的 explore 函数")

        // exploreUrl 项缺 title
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x", exploreUrl: [{ title: "分类", url: "/x" }, { url: "/y" }] };
        function explore(url, page) { return []; }
        """ + baseFns, contains: "exploreUrl 第 2 项缺少 title")

        // loginUi 函数与 config.loginUi 二选一 / 配对
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x", loginUi: [{ name: "账号" }] };
        function loginUi() { return "[]"; }
        function loginAction() {}
        """ + baseFns, contains: "只能二选一")
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x" };
        function loginUi() { return "[]"; }
        """ + baseFns, contains: "缺少配对的 loginAction")
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x", loginUi: [{ name: "账号" }] };
        """ + baseFns, contains: "缺少配对的 login")
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x", loginUi: [{ type: "text" }] };
        function login() {}
        """ + baseFns, contains: "loginUi 第 1 项缺少 name")

        // 段评函数配对
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x" };
        function getReviewSummary() { return []; }
        """ + baseFns, contains: "缺少配对的 getReviewDetail")
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x" };
        function getReviewDetail() { return {}; }
        """ + baseFns, contains: "缺少配对的 getReviewSummary")
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x" };
        function getReviewReplies() { return {}; }
        """ + baseFns, contains: "getReviewReplies")
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x" };
        var getReviewSummary = 1;
        function getReviewDetail() { return {}; }
        """ + baseFns, contains: "getReviewSummary 必须是函数")

        // 批量函数与 maxBatchSize 配对
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x", maxBatchSize: 10 };
        """ + baseFns, contains: "缺少配对的 getContentBatch")
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x" };
        function getContentBatch() { return ""; }
        """ + baseFns, contains: "缺少配对的 config.maxBatchSize")
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x", maxBatchSize: 1 };
        function getContentBatch() { return ""; }
        """ + baseFns, contains: "必须大于1")
        expectError("""
        const config = { bookSourceUrl: "https://x.test", bookSourceName: "x", maxBatchSize: 2.5 };
        function getContentBatch() { return ""; }
        """ + baseFns, contains: "必须是整数")
    }

    @Test("声明式判断段评函数：正则粗判")
    func declaresReviewFunctions() {
        #expect(JsSourceConfig.declaresReviewFunctions("function getReviewSummary(){}\nfunction getReviewDetail(){}"))
        #expect(JsSourceConfig.declaresReviewFunctions("getReviewSummary = function(){}\ngetReviewDetail = function(){}"))
        #expect(!JsSourceConfig.declaresReviewFunctions("function getReviewSummary(){}"))
        #expect(!JsSourceConfig.declaresReviewFunctions(""))
    }

    // MARK: - 编解码

    @Test("书籍 type 位掩码校验")
    func bookTypeValidation() {
        #expect(JsSourceMarshaller.validateBookType(1) == 1)
        #expect(JsSourceMarshaller.validateBookType(0) == nil)
        #expect(JsSourceMarshaller.validateBookType(-1) == nil)
        #expect(JsSourceMarshaller.validateBookType(0x1F) == 0x1F)
        #expect(JsSourceMarshaller.validateBookType(0x20) == nil)
    }

    // MARK: - 业务编排

    private let fullScript = #"""
    const config = { bookSourceUrl: "https://js.test", bookSourceName: "JS测试源", bookSourceType: 0, maxBatchSize: 3 };
    var counter = 0;
    function search(key, page) {
      counter++;
      return [
        { name: "书A" + counter, author: "作者A", bookUrl: "/book/a", kind: "玄幻", intro: "简介A", coverUrl: "/cover/a.jpg", lastChapter: "第十章", updateTime: "2026-01-01", wordCount: "10万" },
        { name: "", author: "空名", bookUrl: "/book/bad" },
        { name: "无链接", author: "x" },
        { name: "书B", author: "作者B", bookUrl: "https://js.test/book/b", type: 99 }
      ];
    }
    function explore(url, page) {
      return [ { name: "发现书", author: "发现作者", bookUrl: "/book/explore?page=" + page, kind: url } ];
    }
    function getBookInfo(book) {
      return {
        name: "新书名", author: "新作者", intro: "新简介", coverUrl: "/cover/new.jpg", kind: "都市",
        wordCount: "20万", latestChapterTitle: "最新章", tocUrl: "/toc/1", type: 1,
        downloadUrls: ["/dl/1", "javascript:void(0)", "https://cdn.test/dl/2", "/dl/1"],
        variable: { a: 1 }
      };
    }
    function getChapters(book) {
      return [
        { title: "第一章", url: "/c/1" },
        { title: "", url: "/c/bad" },
        { title: "无链接", url: "" },
        { title: "第二卷", url: "第二卷", isVolume: true },
        { title: "第二章", url: "https://other.test/c/2", isVip: true, isPay: true, wordCount: "3000" }
      ];
    }
    function getContent(chapter, book) {
      if (chapter.url.indexOf("empty") >= 0) return "";
      return "正文:" + chapter.title + "|" + (typeof nextChapterUrl === "undefined" ? "none" : nextChapterUrl);
    }
    function getContentBatch(chapters, book) {
      var ctx = java.getBatchContext();
      for (var i = 0; i < chapters.length; i++) {
        var c = chapters[i];
        if (c.url.indexOf("skip") >= 0) continue;
        java.cacheContent(c, "批量:" + c.title + "#" + i + "#" + ctx.chapters.length + "#" + c.isVolume);
      }
      var after = java.getBatchContext();
      return "saved=" + after.savedCount;
    }
    """#

    private func makeWeb() -> (WebBook, BookSource) {
        let context = RuleEngineContext(http: MockHTTPClient())
        let source = BookSource(
            bookSourceUrl: "https://js.test", bookSourceName: "JS测试源", bookSourceType: .text, mainJs: fullScript
        )
        return (WebBook(context: context), source)
    }

    private func makeBook() -> Book {
        Book(bookUrl: "https://js.test/book/a", tocUrl: "https://js.test/toc/1", origin: "https://js.test", originName: "JS测试源", name: "书A", author: "作者A")
    }

    @Test("搜索 / 发现：字段解析、过滤、每次调用新 scope")
    func searchAndExplore() async throws {
        let (web, source) = makeWeb()
        let results = try await web.search(source: source, key: "书", page: 1)
        #expect(results.count == 2)
        #expect(results[0].name == "书A1")
        #expect(results[0].author == "作者A")
        #expect(results[0].bookUrl == "/book/a")
        #expect(results[0].kind == "玄幻")
        #expect(results[0].intro == "简介A")
        #expect(results[0].coverUrl == "/cover/a.jpg")
        #expect(results[0].lastChapter == "第十章")
        #expect(results[0].updateTime == "2026-01-01")
        #expect(results[0].wordCount == "10万")
        #expect(results[0].origin == "https://js.test")
        #expect(results[0].originName == "JS测试源")
        #expect(results[1].name == "书B")
        #expect(results[1].bookUrl == "https://js.test/book/b")

        // 第二次搜索：每次调用新建 scope，counter 重置 → 名称仍为 书A1
        let again = try await web.search(source: source, key: "书", page: 2)
        #expect(again.first?.name == "书A1")

        // filter / shouldBreak
        let filtered = try await web.search(source: source, key: "书", page: 1, filter: { name, _, _ in name == "书B" })
        #expect(filtered.map(\.name) == ["书B"])
        let broken = try await web.search(source: source, key: "书", page: 1, shouldBreak: { _ in true })
        #expect(broken.count == 1)

        // 发现
        let explored = try await web.explore(source: source, url: "/explore/xh", page: 3)
        #expect(explored.count == 1)
        #expect(explored[0].name == "发现书")
        #expect(explored[0].bookUrl == "/book/explore?page=3")
        #expect(explored[0].kind == "/explore/xh")
        let exploreFiltered = try await web.explore(source: source, url: "/explore/xh", page: 1, filter: { _, author, _ in author == "无人" })
        #expect(exploreFiltered.isEmpty)
    }

    @Test("搜索：返回非数组抛明确错误；返回 null 视为空")
    func searchInvalidReturn() async throws {
        let context = RuleEngineContext(http: MockHTTPClient())
        let bad = BookSource(
            bookSourceUrl: "https://js.test", bookSourceName: "坏源",
            mainJs: "function search(){ return 'not-array'; } function getChapters(){ return []; } function getContent(){ return 'x'; }"
        )
        let web = WebBook(context: context)
        await #expect(throws: LegadoError.self) {
            _ = try await web.search(source: bad, key: "k", page: 1)
        }
        let empty = BookSource(
            bookSourceUrl: "https://js.test", bookSourceName: "空源",
            mainJs: "function search(){ return null; } function getChapters(){ return []; } function getContent(){ return 'x'; }"
        )
        #expect(try await web.search(source: empty, key: "k", page: 1).isEmpty)
    }

    @Test("详情：getBookInfo 字段合并、下载地址去重绝对化、canReName 控制")
    func bookInfo() async throws {
        let (web, source) = makeWeb()
        var book = makeBook()
        book.name = "原书名"
        let updated = try await web.bookInfo(source: source, book: book, canReName: true)
        #expect(updated.name == "新书名")
        #expect(updated.author == "新作者")
        #expect(updated.intro == "新简介")
        #expect(updated.coverUrl == "/cover/new.jpg")
        #expect(updated.kind == "都市")
        #expect(updated.wordCount == "20万")
        #expect(updated.latestChapterTitle == "最新章")
        #expect(updated.tocUrl == "/toc/1")
        #expect(updated.type == 1)
        #expect(updated.downloadUrls == ["https://js.test/dl/1", "https://cdn.test/dl/2"])
        #expect(updated.variable?.contains("\"a\"") == true)

        let kept = try await web.bookInfo(source: source, book: book, canReName: false)
        #expect(kept.name == "原书名")
        #expect(kept.author == "作者A")
    }

    @Test("目录：过滤缺字段条目、相对地址绝对化、index 连续、卷/ VIP 标记")
    func chapterList() async throws {
        let (web, source) = makeWeb()
        let chapters = try await web.chapterList(source: source, book: makeBook())
        #expect(chapters.count == 3)
        #expect(chapters[0].index == 0)
        #expect(chapters[0].title == "第一章")
        #expect(chapters[0].url == "https://js.test/c/1")
        #expect(chapters[0].baseUrl == "https://js.test/toc/1")
        #expect(chapters[1].index == 1)
        #expect(chapters[1].title == "第二卷")
        #expect(chapters[1].url == "第二卷")
        #expect(chapters[1].isVolume == true)
        #expect(chapters[2].index == 2)
        #expect(chapters[2].title == "第二章")
        #expect(chapters[2].url == "https://other.test/c/2")
        #expect(chapters[2].isVip == true)
        #expect(chapters[2].isPay == true)
        #expect(chapters[2].wordCount == 3000)
    }

    @Test("目录：空目录抛解析错误")
    func emptyChapterList() async throws {
        let context = RuleEngineContext(http: MockHTTPClient())
        let source = BookSource(
            bookSourceUrl: "https://js.test", bookSourceName: "空目录",
            mainJs: "function search(){ return []; } function getChapters(){ return []; } function getContent(){ return 'x'; }"
        )
        let web = WebBook(context: context)
        await #expect(throws: LegadoError.self) {
            _ = try await web.chapterList(source: source, book: makeBook())
        }
    }

    @Test("正文：getContent 参数与 nextChapterUrl；空正文抛错；卷标题章节返回空")
    func content() async throws {
        let (web, source) = makeWeb()
        let book = makeBook()
        let chapter = BookChapter(bookUrl: book.bookUrl, index: 0, title: "第一章", url: "https://js.test/c/1")
        let result = try await web.content(source: source, book: book, chapter: chapter)
        #expect(result.text == "正文:第一章|none")
        #expect(result.title == "第一章")

        let withNext = try await web.content(source: source, book: book, chapter: chapter, nextChapterUrl: "https://js.test/c/2")
        #expect(withNext.text == "正文:第一章|https://js.test/c/2")

        let emptyChapter = BookChapter(bookUrl: book.bookUrl, index: 1, title: "空章", url: "https://js.test/empty")
        await #expect(throws: LegadoError.self) {
            _ = try await web.content(source: source, book: book, chapter: emptyChapter)
        }

        let volume = BookChapter(bookUrl: book.bookUrl, index: 2, title: "第二卷", url: "第二卷", isVolume: true)
        let volumeResult = try await web.content(source: source, book: book, chapter: volume)
        #expect(volumeResult.text == "")
        #expect(volumeResult.title == "第二卷")
    }

    @Test("批量正文：getContentBatch 回存、getBatchContext、缺失章节与关闭")
    func contentBatch() async throws {
        let (web, source) = makeWeb()
        let book = makeBook()
        let chapters = [
            BookChapter(bookUrl: book.bookUrl, index: 0, title: "第一章", url: "https://js.test/c/1"),
            BookChapter(bookUrl: book.bookUrl, index: 1, title: "跳过章", url: "https://js.test/skip"),
            BookChapter(bookUrl: book.bookUrl, index: 2, title: "第三卷", url: "第三卷", isVolume: true)
        ]
        let batch = try #require(try await web.contentBatch(source: source, book: book, chapters: chapters))
        #expect(batch.savedCount == 2)
        #expect(batch.savedContent(forIndex: 0) == "批量:第一章#0#3#false")
        #expect(batch.savedContent(forIndex: 1) == nil)
        #expect(batch.savedContent(forIndex: 2) == "批量:第三卷#2#3#true")
        #expect(batch.missingChapters().map(\.index) == [1])

        // 已关闭的批量上下文不再接受回存
        batch.close()
        #expect(batch.save(identifier: "{\"index\":1}", content: "迟到正文") == false)
        #expect(batch.savedContent(forIndex: 1) == nil)

        // jsonString 含 book / chapters / savedCount
        let json = batch.jsonString()
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect((object["chapters"] as? [Any])?.count == 3)
        #expect(object["savedCount"] as? Int == 2)

        // 批量上下文仅在调用期间挂载：调用结束后 java.cacheContent 返回 false
        let runtime = JSRuntime(http: MockHTTPClient(), source: source)
        #expect(runtime.evaluateSync("java.cacheContent('x', 'y')") as? Bool == false)
        let outside = runtime.evaluateSync("java.getBatchContext()")
        #expect(outside == nil || outside is NSNull)

        // 非 JS 源 / 无 getContentBatch 的 JS 源返回 nil
        let plain = BookSource(bookSourceUrl: "https://plain.test", bookSourceName: "普通源", searchUrl: "https://plain.test/s?q={{key}}")
        #expect(try await web.contentBatch(source: plain, book: book, chapters: chapters) == nil)
        let noBatch = BookSource(
            bookSourceUrl: "https://js.test", bookSourceName: "无批量",
            mainJs: "function search(){ return []; } function getChapters(){ return []; } function getContent(){ return 'x'; }"
        )
        #expect(try await web.contentBatch(source: noBatch, book: book, chapters: chapters) == nil)
        #expect(try await web.contentBatch(source: source, book: book, chapters: []) == nil)
    }

    @Test("批量回存：按章节对象 / url 字符串识别，纯数字与重复 url 不识别")
    func batchIdentifierResolution() throws {
        let source = BookSource(bookSourceUrl: "https://js.test", bookSourceName: "JS测试源")
        let book = makeBook()
        let chapters = [
            BookChapter(bookUrl: book.bookUrl, index: 0, title: "第一章", url: "/c/1"),
            BookChapter(bookUrl: book.bookUrl, index: 1, title: "重复一", url: "https://js.test/dup"),
            BookChapter(bookUrl: book.bookUrl, index: 2, title: "重复二", url: "https://js.test/dup"),
            BookChapter(bookUrl: book.bookUrl, index: 3, title: "第三章", url: "https://js.test/c/3")
        ]
        let batch = BatchContentContext(source: source, book: book, chapters: chapters)
        // 对象 JSON（index）
        #expect(batch.save(identifier: "{\"index\":3}", content: "三"))
        #expect(batch.savedContent(forIndex: 3) == "三")
        // 对象 JSON（url）
        #expect(batch.save(identifier: "{\"url\":\"/c/1\"}", content: "一"))
        #expect(batch.savedContent(forIndex: 0) == "一")
        // 唯一命中的绝对 url 字符串
        #expect(batch.save(identifier: "https://js.test/c/1", content: "一改"))
        #expect(batch.savedContent(forIndex: 0) == "一改")
        // 重复 url 无法唯一确定章节
        #expect(batch.save(identifier: "https://js.test/dup", content: "重复") == false)
        // 纯数字不做识别
        #expect(batch.save(identifier: "3", content: "数字") == false)
        #expect(batch.save(identifier: "", content: "空") == false)
        #expect(batch.save(identifier: "{\"index\":99}", content: "越界") == false)
        #expect(batch.savedCount == 2)
        #expect(batch.missingChapters().map(\.index) == [1, 2])
    }

    @Test("批量回存：套用书源 replaceRegex 替换净化")
    func batchAppliesReplaceRegex() throws {
        let source = BookSource(
            bookSourceUrl: "https://js.test", bookSourceName: "替换源",
            ruleContent: ContentRule(replaceRegex: "##广告：.*?。##")
        )
        let book = makeBook()
        let chapters = [BookChapter(bookUrl: book.bookUrl, index: 0, title: "第一章", url: "https://js.test/c/1")]
        let batch = BatchContentContext(source: source, book: book, chapters: chapters)
        #expect(batch.save(identifier: "{\"index\":0}", content: "第一行广告：买买买。\n  第二行  "))
        let saved = batch.savedContent(forIndex: 0) ?? ""
        #expect(saved.contains("第一行"))
        #expect(!saved.contains("广告"))
        #expect(saved.contains("第二行"))
    }

    @Test("缺失函数抛明确错误；JS 异常透传")
    func missingFunctionAndException() throws {
        let context = RuleEngineContext(http: MockHTTPClient())
        let source = BookSource(
            bookSourceUrl: "https://js.test", bookSourceName: "JS测试源",
            mainJs: "function search(){ return []; } function boom(){ throw new Error('炸了'); }"
        )
        let engine = JsSourceEngine(source: source, context: context)
        #expect(throws: LegadoError.self) {
            _ = try engine.callFunction("notExists")
        }
        do {
            _ = try engine.callFunction("boom")
            Issue.record("应抛出 JS 异常")
        } catch let error as LegadoError {
            #expect(error.userMessage.contains("炸了"))
        }
        // 空 mainJs
        let emptyEngine = JsSourceEngine(source: BookSource(bookSourceUrl: "https://x.test", bookSourceName: "空"), context: context)
        #expect(throws: LegadoError.self) {
            _ = try emptyEngine.callFunction("search")
        }
        // 可选函数缺失不抛错
        let optional = try engine.callOptionalFunction("notExists")
        #expect(optional.exists == false)
        #expect(optional.value == nil)
    }
}
