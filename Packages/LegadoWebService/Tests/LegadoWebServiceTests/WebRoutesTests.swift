import Foundation
import Testing
@testable import LegadoWebService
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine
import LegadoStorage

@Suite("Web HTTP 路由")
struct WebRoutesTests {
    // MARK: - 静态资源与鉴权

    @Test("内置 Web 书架静态资源与 api.md 公开访问")
    func staticAssets() async throws {
        let env = try await makeTestEnvironment()
        let index = await env.service.handleWebRequest(makeRequest("GET", "/", token: nil))
        #expect(index.status == 200)
        #expect(String(decoding: index.body, as: UTF8.self).contains("Web 书架"))
        #expect(index.headers["Content-Type"] == "text/html; charset=utf-8")
        #expect(index.headers["Content-Security-Policy"]?.contains("default-src 'self'") == true)

        let js = await env.service.handleWebRequest(makeRequest("GET", "/assets/app.js", token: nil))
        #expect(js.status == 200)
        #expect(js.headers["Content-Type"] == "application/javascript; charset=utf-8")
        #expect(String(decoding: js.body, as: UTF8.self).contains("getBookshelf"))

        let css = await env.service.handleWebRequest(makeRequest("GET", "/assets/style.css", token: nil))
        #expect(css.status == 200)

        let doc = await env.service.handleWebRequest(makeRequest("GET", "/api.md", token: nil))
        #expect(doc.status == 200)
        #expect(doc.headers["Content-Type"] == "text/markdown; charset=utf-8")
        let docText = String(decoding: doc.body, as: UTF8.self)
        #expect(docText.contains("/getBookshelf"))
        #expect(docText.contains("legado://help/"))
        #expect(docText.contains("eval_js"))

        let favicon = await env.service.handleWebRequest(makeRequest("GET", "/favicon.ico", token: nil))
        #expect(favicon.status == 204)
    }

    @Test("受保护接口缺少或错误令牌返回 401，Host/Origin 非法返回 403")
    func authAndHost() async throws {
        let env = try await makeTestEnvironment()
        let missing = await env.service.handleWebRequest(makeRequest("GET", "/getBookshelf", token: nil))
        #expect(missing.status == 401)
        #expect(isSuccess(missing) == false)

        let wrong = await env.service.handleWebRequest(makeRequest("GET", "/getBookshelf", token: "bad"))
        #expect(wrong.status == 401)

        let badHost = await env.service.handleWebRequest(makeRequest("GET", "/getBookshelf", host: "evil.example"))
        #expect(badHost.status == 403)

        let badOrigin = await env.service.handleWebRequest(makeRequest("POST", "/saveBook", headers: ["origin": "http://evil.example"]))
        #expect(badOrigin.status == 403)

        let ok = await env.service.handleWebRequest(makeRequest("GET", "/getBookshelf"))
        #expect(ok.status == 200)
        #expect(isSuccess(ok))
    }

    @Test("未知路径 404，方法不支持 405")
    func routingErrors() async throws {
        let env = try await makeTestEnvironment()
        let notFound = await env.service.handleWebRequest(makeRequest("GET", "/nope"))
        #expect(notFound.status == 404)
        let wrongMethod = await env.service.handleWebRequest(makeRequest("POST", "/getBookshelf"))
        #expect(wrongMethod.status == 405)
        #expect(wrongMethod.headers["Allow"] == "GET")
        let options = await env.service.handleWebRequest(makeRequest("OPTIONS", "/getBookshelf", token: nil))
        #expect(options.status == 204)
    }

    // MARK: - 书籍

    @Test("书架、保存/删除书籍与保存进度")
    func booksLifecycle() async throws {
        let env = try await makeTestEnvironment()
        let empty = await env.service.handleWebRequest(makeRequest("GET", "/getBookshelf"))
        #expect(isSuccess(empty))
        #expect(dataValue(empty)?.arrayValue?.isEmpty == true)

        let book = Fixtures.sampleBook()
        let saved = await env.service.handleWebRequest(makeRequest("POST", "/saveBook", body: try JSONEncoder().encode(book)))
        #expect(isSuccess(saved))
        let list = await env.service.handleWebRequest(makeRequest("GET", "/getBookshelf"))
        #expect(dataValue(list)?.arrayValue?.count == 1)
        #expect(dataValue(list)?.arrayValue?.first?["name"]?.stringValue == "测试书")

        let progress = BookProgress(name: "测试书", author: "作者甲", durChapterIndex: 1, durChapterPos: 42, durChapterTitle: "第二章", durChapterTime: 1700000000000)
        let progressResponse = await env.service.handleWebRequest(makeRequest("POST", "/saveBookProgress", body: try JSONEncoder().encode(progress)))
        #expect(isSuccess(progressResponse))
        let stored = try await env.store.book(bookUrl: book.bookUrl)
        #expect(stored?.durChapterIndex == 1)
        #expect(stored?.durChapterPos == 42)
        #expect(stored?.durChapterTitle == "第二章")
        #expect(stored?.durChapterTime == 1700000000000)

        let deleted = await env.service.handleWebRequest(makeRequest("POST", "/deleteBook", body: Data(#"{"bookUrl":"\#(book.bookUrl)"}"#.utf8)))
        #expect(isSuccess(deleted))
        let after = try await env.store.books()
        #expect(after.isEmpty)

        let invalid = await env.service.handleWebRequest(makeRequest("POST", "/saveBook", body: Data("not json".utf8)))
        #expect(isSuccess(invalid) == false)
    }

    @Test("本地书章节列表与正文")
    func localBookContent() async throws {
        let env = try await makeTestEnvironment()
        var book = Book(bookUrl: "loc_book://abc", tocUrl: "", origin: Book.localOrigin, originName: "本地", name: "本地样书")
        book.type = 0
        try await env.store.saveBook(book)
        let chapters = [
            BookChapter(bookUrl: book.bookUrl, index: 0, title: "第一章", url: ""),
            BookChapter(bookUrl: book.bookUrl, index: 1, title: "第二章", url: "")
        ]
        try await env.store.saveChapters(bookUrl: book.bookUrl, chapters)
        try await env.store.saveLocalContents(bookUrl: book.bookUrl, contents: ["本地正文一", "本地正文二"])

        let list = await env.service.handleWebRequest(makeRequest("GET", "/getChapterList?url=\(book.bookUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        #expect(isSuccess(list))
        #expect(dataValue(list)?.arrayValue?.count == 2)

        let toc = await env.service.handleWebRequest(makeRequest("GET", "/refreshToc?url=\(book.bookUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        #expect(isSuccess(toc))
        #expect(dataValue(toc)?.arrayValue?.first?["title"]?.stringValue == "第一章")

        let content = await env.service.handleWebRequest(makeRequest("GET", "/getBookContent?url=\(book.bookUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)&index=1"))
        #expect(isSuccess(content))
        #expect(dataValue(content)?.stringValue == "本地正文二")

        let missing = await env.service.handleWebRequest(makeRequest("GET", "/getBookContent?url=nope&index=0"))
        #expect(isSuccess(missing) == false)
        let missingIndex = await env.service.handleWebRequest(makeRequest("GET", "/getBookContent?url=\(book.bookUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        #expect(errorMessage(missingIndex)?.contains("index") == true)
    }

    @Test("在线书：刷新目录、拉取正文并缓存")
    func onlineBookFlow() async throws {
        let env = try await makeTestEnvironment(routes: Fixtures.mockRoutes)
        try await env.store.saveBookSource(Fixtures.mockSource())
        let book = Fixtures.sampleBook()
        try await env.store.saveBook(book)

        let toc = await env.service.handleWebRequest(makeRequest("GET", "/refreshToc?url=\(book.bookUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        #expect(isSuccess(toc), "refreshToc 失败：\(errorMessage(toc) ?? "")")
        let chapters = dataValue(toc)?.arrayValue ?? []
        #expect(chapters.count == 2)
        #expect(chapters[0]["title"]?.stringValue == "第一章 起始")

        let chapterList = await env.service.handleWebRequest(makeRequest("GET", "/getChapterList?url=\(book.bookUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        #expect(dataValue(chapterList)?.arrayValue?.count == 2)

        let content = await env.service.handleWebRequest(makeRequest("GET", "/getBookContent?url=\(book.bookUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)&index=0"))
        #expect(isSuccess(content), "正文失败：\(errorMessage(content) ?? "")")
        let text = dataValue(content)?.stringValue ?? ""
        #expect(text.contains("正文第一段"))
        #expect(text.contains("正文第二段"))

        let requestsAfterFirst = await env.http.recordedRequests().count
        let cached = await env.service.handleWebRequest(makeRequest("GET", "/getBookContent?url=\(book.bookUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)&index=0"))
        #expect(dataValue(cached)?.stringValue == text)
        let requestsAfterSecond = await env.http.recordedRequests().count
        #expect(requestsAfterSecond == requestsAfterFirst, "第二次读取应命中章节缓存")
    }

    // MARK: - 上传

    @Test("WiFi 传书：单文件上传落盘、导入回调与重名去重")
    func uploadSingleAndDuplicate() async throws {
        let captured = CapturedURLs()
        let env = try await makeTestEnvironment { hooks in
            hooks.onFileUploaded = { url in
                await captured.append(url)
                return true
            }
        }
        let boundary = "----BoundaryA"
        let body = multipartBody(boundary: boundary, parts: [
            (name: "fileData", filename: "样书.txt", contentType: "text/plain", data: Data("第一章 开始\n内容".utf8))
        ])
        let target = "/addLocalBook?fileName=\(("样书.txt").addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"
        let response = await env.service.handleWebRequest(makeRequest("POST", target, headers: ["content-type": "multipart/form-data; boundary=\(boundary)"], body: body))
        #expect(isSuccess(response), "上传失败：\(errorMessage(response) ?? "")")
        let result = dataValue(response)
        #expect(result?["fileName"]?.stringValue == "样书.txt")
        #expect(result?["imported"]?.boolValue == true)
        let saved = env.importDirectory.appendingPathComponent("样书.txt")
        #expect(FileManager.default.fileExists(atPath: saved.path))
        #expect(String(decoding: try Data(contentsOf: saved), as: UTF8.self) == "第一章 开始\n内容")
        let urls = await captured.values()
        #expect(urls.count == 1)
        #expect(urls.first?.lastPathComponent == "样书.txt")

        // 同名再次上传：自动追加 -1。
        let again = await env.service.handleWebRequest(makeRequest("POST", target, headers: ["content-type": "multipart/form-data; boundary=\(boundary)"], body: body))
        #expect(dataValue(again)?["fileName"]?.stringValue == "样书-1.txt")
        #expect(FileManager.default.fileExists(atPath: env.importDirectory.appendingPathComponent("样书-1.txt").path))
    }

    @Test("WiFi 传书：多文件上传与路径穿越文件名清洗")
    func uploadMultipleAndSanitize() async throws {
        let env = try await makeTestEnvironment()
        let boundary = "----BoundaryB"
        let body = multipartBody(boundary: boundary, parts: [
            (name: "files", filename: "../../evil.txt", contentType: "text/plain", data: Data("a".utf8)),
            (name: "files", filename: "b.epub", contentType: "application/epub+zip", data: Data("b".utf8))
        ])
        let response = await env.service.handleWebRequest(makeRequest("POST", "/upload", headers: ["content-type": "multipart/form-data; boundary=\(boundary)"], body: body))
        #expect(isSuccess(response), "多文件上传失败：\(errorMessage(response) ?? "")")
        let items = dataValue(response)?.arrayValue ?? []
        #expect(items.count == 2)
        #expect(items[0]["fileName"]?.stringValue == "evil.txt")
        #expect(items[1]["fileName"]?.stringValue == "b.epub")
        #expect(!FileManager.default.fileExists(atPath: env.importDirectory.deletingLastPathComponent().appendingPathComponent("evil.txt").path))
        #expect(FileManager.default.fileExists(atPath: env.importDirectory.appendingPathComponent("evil.txt").path))

        // 非法文件名（仅 . / ..）被拒绝。
        let bad = multipartBody(boundary: boundary, parts: [
            (name: "fileData", filename: "..", contentType: "text/plain", data: Data("x".utf8))
        ])
        let badResponse = await env.service.handleWebRequest(makeRequest("POST", "/addLocalBook", headers: ["content-type": "multipart/form-data; boundary=\(boundary)"], body: bad))
        #expect(isSuccess(badResponse) == false)

        // 非 multipart 被拒绝。
        let plain = await env.service.handleWebRequest(makeRequest("POST", "/addLocalBook", headers: ["content-type": "application/json"], body: Data("{}".utf8)))
        #expect(isSuccess(plain) == false)
    }

    @Test("上传超过上限返回 413")
    func uploadTooLarge() async throws {
        let env = try await makeTestEnvironment()
        let boundary = "----BoundaryC"
        let body = multipartBody(boundary: boundary, parts: [
            (name: "fileData", filename: "big.txt", contentType: "text/plain", data: Data(repeating: 65, count: 2048))
        ])
        env.service.updateImportDirectory(env.importDirectory)
        let config = WebServiceConfiguration(token: env.token, allowedHosts: ["localhost"], importDirectory: env.importDirectory, maxUploadBytes: 512)
        let store = env.store
        let small = LegadoWebService(store: store, webBook: env.service.webBook, httpLogs: env.logStore, configuration: config)
        let response = await small.handleWebRequest(makeRequest("POST", "/addLocalBook", headers: ["content-type": "multipart/form-data; boundary=\(boundary)"], body: body))
        #expect(response.status == 413)
    }

    // MARK: - 书源

    @Test("书源增删查、批量保存与 JS 单文件书源")
    func bookSourceRoutes() async throws {
        let imported = CapturedBox<BookSource>()
        let env = try await makeTestEnvironment { hooks in
            hooks.jsSourceImporter = { script in
                #expect(script.contains("bookSourceUrl"))
                let source = BookSource(bookSourceUrl: "https://js.example/s", bookSourceName: "JS 源", mainJs: "var x = 1")
                await imported.set(source)
                return source
            }
        }
        let source = Fixtures.mockSource()
        let saved = await env.service.handleWebRequest(makeRequest("POST", "/saveBookSource", body: try JSONEncoder().encode(source)))
        #expect(isSuccess(saved))

        let all = await env.service.handleWebRequest(makeRequest("GET", "/getBookSources"))
        #expect(dataValue(all)?.arrayValue?.count == 1)
        let fetched = await env.service.handleWebRequest(makeRequest("GET", "/getBookSource?url=\(source.bookSourceUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        #expect(dataValue(fetched)?["bookSourceName"]?.stringValue == "Mock 源")
        let missing = await env.service.handleWebRequest(makeRequest("GET", "/getBookSource?url=none"))
        #expect(errorMessage(missing)?.contains("未找到源") == true)

        let invalid = await env.service.handleWebRequest(makeRequest("POST", "/saveBookSource", body: Data(#"{"bookSourceUrl":"https://x","bookSourceName":""}"#.utf8)))
        #expect(errorMessage(invalid) == "源名称和URL不能为空")

        let second = Fixtures.mockSource(name: "第二个", url: "https://mock.test/source2")
        let batch = await env.service.handleWebRequest(makeRequest("POST", "/saveBookSources", body: try JSONEncoder().encode([second, BookSource(bookSourceUrl: "x", bookSourceName: "")])))
        #expect(dataValue(batch)?.arrayValue?.count == 1)
        #expect(try await env.store.bookSources().count == 2)

        let js = await env.service.handleWebRequest(makeRequest("POST", "/saveJsSource?openedSourceUrl=\(source.bookSourceUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)", headers: ["content-type": "text/plain; charset=utf-8"], body: Data("  // js source\nbookSourceUrl = 'x'  ".utf8)))
        #expect(isSuccess(js), "saveJsSource 失败：\(errorMessage(js) ?? "")")
        #expect(dataValue(js)?["bookSourceName"]?.stringValue == "JS 源")
        let stored = try await env.store.bookSources()
        #expect(stored.map(\.bookSourceUrl).contains("https://js.example/s"))
        #expect(!stored.map(\.bookSourceUrl).contains(source.bookSourceUrl), "openedSourceUrl 改名后应删除旧书源")

        let wrongType = await env.service.handleWebRequest(makeRequest("POST", "/saveJsSource", headers: ["content-type": "application/json"], body: Data("var a=1".utf8)))
        #expect(errorMessage(wrongType)?.contains("text/plain") == true)

        let deleted = await env.service.handleWebRequest(makeRequest("POST", "/deleteBookSources", body: Data(#"["https://mock.test/source2"]"#.utf8)))
        #expect(isSuccess(deleted))
        #expect(try await env.store.bookSources().count == 1)
    }

    @Test("未注入 JS 导入器时 saveJsSource 返回明确说明")
    func jsSourceWithoutHook() async throws {
        let env = try await makeTestEnvironment()
        let response = await env.service.handleWebRequest(makeRequest("POST", "/saveJsSource", headers: ["content-type": "text/plain; charset=utf-8"], body: Data("var a = 1".utf8)))
        #expect(isSuccess(response) == false)
        #expect(errorMessage(response)?.contains("尚未接入") == true)
        let empty = await env.service.handleWebRequest(makeRequest("POST", "/saveJsSource", headers: ["content-type": "text/plain; charset=utf-8"], body: Data("   ".utf8)))
        #expect(errorMessage(empty) == "数据不能为空")
    }

    // MARK: - 替换规则

    @Test("替换规则：保存自动分配 id、列表、测试与删除")
    func replaceRuleRoutes() async throws {
        let env = try await makeTestEnvironment()
        let rule = ReplaceRule(id: 0, name: "去广告", pattern: "广告\\d+", replacement: "", isRegex: true)
        let saved = await env.service.handleWebRequest(makeRequest("POST", "/saveReplaceRule", body: try JSONEncoder().encode(rule)))
        #expect(isSuccess(saved))
        let savedRule = dataValue(saved)?.arrayValue?.first
        #expect(savedRule?["id"]?.intValue == 1)

        let list = await env.service.handleWebRequest(makeRequest("GET", "/getReplaceRules"))
        #expect(dataValue(list)?.arrayValue?.count == 1)

        let testBody = try JSONSerialization.data(withJSONObject: [
            "rule": ["pattern": "广告\\d+", "replacement": "", "isRegex": true, "name": "t"],
            "text": "正文广告123结束"
        ])
        let tested = await env.service.handleWebRequest(makeRequest("POST", "/testReplaceRule", body: testBody))
        #expect(dataValue(tested)?.stringValue == "正文结束")

        let literalBody = try JSONSerialization.data(withJSONObject: [
            "rule": ["pattern": "a.b", "replacement": "X", "isRegex": false],
            "text": "a.b axb"
        ])
        let literal = await env.service.handleWebRequest(makeRequest("POST", "/testReplaceRule", body: literalBody))
        #expect(dataValue(literal)?.stringValue == "X axb")

        let badRegex = try JSONSerialization.data(withJSONObject: [
            "rule": ["pattern": "([", "replacement": "", "isRegex": true],
            "text": "x"
        ])
        let bad = await env.service.handleWebRequest(makeRequest("POST", "/testReplaceRule", body: badRegex))
        #expect(isSuccess(bad) == false)
        #expect(errorMessage(bad)?.contains("正则") == true)

        let deleted = await env.service.handleWebRequest(makeRequest("POST", "/deleteReplaceRule", body: Data(#"{"id":1}"#.utf8)))
        #expect(isSuccess(deleted))
        #expect(try await env.store.replaceRules().isEmpty)
    }

    // MARK: - RSS

    @Test("RSS 订阅源增删查与文章读取")
    func rssRoutes() async throws {
        let env = try await makeTestEnvironment { hooks in
            hooks.rssArticleContent = { id in id == "a1" ? "<p>正文</p>" : nil }
        }
        let source = RssSource(sourceUrl: "https://rss.example/feed", sourceName: "示例订阅", ruleArticles: ".item")
        let saved = await env.service.handleWebRequest(makeRequest("POST", "/saveRssSource", body: try JSONEncoder().encode(source)))
        #expect(isSuccess(saved))
        let list = await env.service.handleWebRequest(makeRequest("GET", "/getRssSources"))
        #expect(dataValue(list)?.arrayValue?.first?["sourceName"]?.stringValue == "示例订阅")
        let fetched = await env.service.handleWebRequest(makeRequest("GET", "/getRssSource?url=\(source.sourceUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        #expect(dataValue(fetched)?["sourceUrl"]?.stringValue == source.sourceUrl)

        let invalid = await env.service.handleWebRequest(makeRequest("POST", "/saveRssSource", body: Data(#"{"sourceUrl":"x","sourceName":""}"#.utf8)))
        #expect(errorMessage(invalid) == "源名称和URL不能为空")

        // 写入一条文章记录（rssArticles 表字段透传）。
        try await env.store.execute("INSERT INTO rssArticles (id, data) VALUES (?, ?);", [.text("a1"), .text(#"{"id":"a1","title":"文章一","origin":"https://rss.example/feed"}"#)])

        let articles = await env.service.handleWebRequest(makeRequest("GET", "/getRssArticles?sourceUrl=\(source.sourceUrl.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"))
        #expect(dataValue(articles)?.arrayValue?.count == 1)
        #expect(dataValue(articles)?.arrayValue?.first?["title"]?.stringValue == "文章一")

        let content = await env.service.handleWebRequest(makeRequest("GET", "/getRssArticleContent?id=a1"))
        #expect(dataValue(content)?.stringValue == "<p>正文</p>")
        let noContent = await env.service.handleWebRequest(makeRequest("GET", "/getRssArticleContent?id=missing"))
        #expect(isSuccess(noContent) == false)

        let deleted = await env.service.handleWebRequest(makeRequest("POST", "/deleteRssSources", body: Data(#"["https://rss.example/feed"]"#.utf8)))
        #expect(isSuccess(deleted))
        #expect(try await env.store.loadJSON(RssSource.self, table: "rssSources").isEmpty)
    }

    // MARK: - 段评

    @Test("段评接口：未注入返回说明，注入后透传状态码与正文")
    func reviewRoutes() async throws {
        let env = try await makeTestEnvironment()
        let notReady = await env.service.handleWebRequest(makeRequest("GET", "/getReviewSummary?bookUrl=x&chapterIndex=0"))
        #expect(isSuccess(notReady) == false)
        #expect(errorMessage(notReady)?.contains("尚未接入") == true)

        let env2 = try await makeTestEnvironment { hooks in
            hooks.reviewHandler = { action, params in
                #expect(action == "summary")
                #expect(params["bookUrl"] == "https://mock.test/book/1")
                return (200, Data(#"{"isSuccess":true,"errorMsg":"","data":{"count":3}}"#.utf8))
            }
        }
        let ready = await env2.service.handleWebRequest(makeRequest("GET", "/getReviewSummary?bookUrl=https%3A%2F%2Fmock.test%2Fbook%2F1&chapterIndex=0"))
        #expect(ready.status == 200)
        #expect(isSuccess(ready))
        #expect(dataValue(ready)?["count"]?.intValue == 3)
    }

    // MARK: - 书源校验

    @Test("批量书源校验：搜索→详情→目录→正文 通过并持久化状态")
    func sourceCheckFlow() async throws {
        let env = try await makeTestEnvironment(routes: Fixtures.mockRoutes)
        let source = Fixtures.mockSource()
        try await env.store.saveBookSource(source)

        let payload = WebCheckStartRequest(sources: [source], keyword: "测试")
        let started = await env.service.handleWebRequest(makeRequest("POST", "/startBookSourceCheck", body: try JSONEncoder().encode(payload)))
        #expect(isSuccess(started), "启动校验失败：\(errorMessage(started) ?? "")")
        let token = dataValue(started)?["sessionToken"]?.stringValue
        #expect(token?.contains(":") == true)
        #expect(dataValue(started)?["sourceRevisions"]?[source.bookSourceUrl] != nil)

        // 校验进行期间调试通道互斥。
        var waited = 0
        while await env.service.sourceCheckCenter.isRunning && waited < 200 {
            try await Task.sleep(for: .milliseconds(50))
            waited += 1
        }
        #expect(await env.service.sourceCheckCenter.isRunning == false)

        let states = await env.service.handleWebRequest(makeRequest("GET", "/getBookSourceCheckStates"))
        let state = dataValue(states)?["states"]?.arrayValue?.first
        #expect(state?["status"]?.stringValue == "passed", "校验详情：\(state?["detail"]?.stringValue ?? "无")")
        #expect(state?["detail"]?.stringValue?.contains("搜索命中 2 本") == true)
        #expect(state?["detail"]?.stringValue?.contains("目录 2 章") == true)
        #expect(dataValue(states)?["sessionToken"]?.isNull == true)

        let updated = try await env.store.bookSources().first
        #expect((updated?.respondTime ?? 0) >= 0)
        #expect(updated?.bookSourceGroup == "测试", "校验不应修改分组")

        let management = await env.service.handleWebRequest(makeRequest("GET", "/getBookSourcesForManagement"))
        #expect(dataValue(management)?["sources"]?.arrayValue?.count == 1)
        #expect(dataValue(management)?["states"]?.arrayValue?.count == 1)

        // 旧版本（已修改但未保存）书源被拒绝。
        var stale = source
        stale.bookSourceName = "改名未保存"
        let rejected = await env.service.handleWebRequest(makeRequest("POST", "/startBookSourceCheck", body: try JSONEncoder().encode(WebCheckStartRequest(sources: [stale], keyword: nil))))
        #expect(isSuccess(rejected) == false)
        #expect(errorMessage(rejected)?.contains("尚未保存") == true)
    }

    @Test("校验失败书源记录 failed 与错误说明；停止会话返回提示")
    func sourceCheckFailure() async throws {
        let env = try await makeTestEnvironment()
        let source = Fixtures.mockSource(url: "https://mock.test/broken")
        try await env.store.saveBookSource(source)
        // 未配置任何 Mock 路由 → 搜索请求失败。
        let started = await env.service.handleWebRequest(makeRequest("POST", "/startBookSourceCheck", body: try JSONEncoder().encode(WebCheckStartRequest(sources: [source], keyword: nil))))
        #expect(isSuccess(started))
        var waited = 0
        while await env.service.sourceCheckCenter.isRunning && waited < 200 {
            try await Task.sleep(for: .milliseconds(50))
            waited += 1
        }
        let states = try await WebStore.checkStates(store: env.store)
        #expect(states.first?.status == .failed)
        #expect(states.first?.detail.contains("Mock 未配置路由") == true)

        let stopMissing = await env.service.handleWebRequest(makeRequest("POST", "/stopBookSourceCheck", body: Data(#"{"sessionToken":"none"}"#.utf8)))
        #expect(isSuccess(stopMissing) == false)
        #expect(errorMessage(stopMissing)?.contains("检验会话") == true)
    }

    // MARK: - HTTP 日志

    @Test("HTTP 日志：数字编号、最新在前、limit 限制、详情脱敏")
    func httpLogRoutes() async throws {
        let env = try await makeTestEnvironment()
        for index in 0..<3 {
            await env.logStore.record(HTTPLogEntry(
                date: Date(timeIntervalSince1970: Double(1_700_000_000 + index)), method: "GET", url: "https://e.com/\(index)",
                statusCode: 200 + index, durationMilliseconds: 10 + index,
                requestHeaders: ["Authorization": "Bearer secret", "Accept": "application/json"],
                requestBody: #"{"password":"pw","name":"n"}"#,
                responseHeaders: ["Content-Type": "text/html"],
                responseBody: String(repeating: "a", count: 9000)
            ))
        }
        let logs = await env.service.handleWebRequest(makeRequest("GET", "/getHttpLogs?limit=2"))
        #expect(isSuccess(logs))
        let payload = dataValue(logs)
        #expect(payload?["recording"]?.boolValue == false)
        let items = payload?["logs"]?.arrayValue ?? []
        #expect(items.count == 2)
        #expect(items[0]["url"]?.stringValue == "https://e.com/2", "最新记录应排在最前")
        #expect(items[1]["url"]?.stringValue == "https://e.com/1")
        let newestID = items[0]["id"]?.intValue
        #expect(newestID != nil)

        let detail = await env.service.handleWebRequest(makeRequest("GET", "/getHttpLog?id=\(newestID!)"))
        #expect(isSuccess(detail))
        let record = dataValue(detail)
        #expect(record?["requestHeaders"]?["Authorization"]?.stringValue == "••••••")
        #expect(record?["requestHeaders"]?["Accept"]?.stringValue == "application/json")
        #expect(record?["requestBody"]?.stringValue?.contains("pw") == false)
        #expect(record?["requestBody"]?.stringValue?.contains("••••••") == true)
        #expect(record?["responseBody"]?.stringValue?.contains("截断") == true)
        #expect((record?["responseBody"]?.stringValue?.count ?? 0) < 9000)

        let missing = await env.service.handleWebRequest(makeRequest("GET", "/getHttpLog?id=999"))
        #expect(errorMessage(missing)?.contains("未找到 HTTP 记录") == true)
        let noID = await env.service.handleWebRequest(makeRequest("GET", "/getHttpLog"))
        #expect(errorMessage(noID) == "参数id不能为空")
    }

    // MARK: - 帮助与阅读配置

    @Test("帮助文档接口返回 18 篇，单篇可读")
    func helpRoutes() async throws {
        let env = try await makeTestEnvironment()
        let docs = await env.service.handleWebRequest(makeRequest("GET", "/getHelpDocs"))
        #expect(isSuccess(docs))
        let list = dataValue(docs)?.arrayValue ?? []
        #expect(list.count == 18)
        #expect(list.first?["name"]?.stringValue == "appHelp")
        #expect(list.allSatisfy { ($0["title"]?.stringValue ?? "").isEmpty == false })

        let doc = await env.service.handleWebRequest(makeRequest("GET", "/getHelpDoc?name=jsHelp"))
        #expect(isSuccess(doc))
        #expect(dataValue(doc)?["markdown"]?.stringValue?.isEmpty == false)
        #expect(dataValue(doc)?["uri"]?.stringValue == "legado://help/jsHelp.md")

        let missing = await env.service.handleWebRequest(makeRequest("GET", "/getHelpDoc?name=nope"))
        #expect(isSuccess(missing) == false)
        let traversal = await env.service.handleWebRequest(makeRequest("GET", "/getHelpDoc?name=../Info.plist"))
        #expect(isSuccess(traversal) == false)
    }

    @Test("Web 阅读配置读写")
    func readConfigRoutes() async throws {
        let env = try await makeTestEnvironment()
        let initial = await env.service.handleWebRequest(makeRequest("GET", "/getReadConfig"))
        #expect(isSuccess(initial) == false)
        let saved = await env.service.handleWebRequest(makeRequest("POST", "/saveReadConfig", body: Data(#"{"fontSize":20,"theme":"dark"}"#.utf8)))
        #expect(isSuccess(saved))
        let fetched = await env.service.handleWebRequest(makeRequest("GET", "/getReadConfig"))
        #expect(dataValue(fetched)?["fontSize"]?.intValue == 20)
        let cleared = await env.service.handleWebRequest(makeRequest("POST", "/saveReadConfig", body: Data()))
        #expect(isSuccess(cleared))
        let after = await env.service.handleWebRequest(makeRequest("GET", "/getReadConfig"))
        #expect(isSuccess(after) == false)
    }
}

// MARK: - Helpers

actor CapturedURLs {
    private var storage: [URL] = []
    func append(_ url: URL) { storage.append(url) }
    func values() -> [URL] { storage }
}

actor CapturedBox<Value: Sendable> {
    private var value: Value?
    func set(_ newValue: Value) { value = newValue }
    func get() -> Value? { value }
}
