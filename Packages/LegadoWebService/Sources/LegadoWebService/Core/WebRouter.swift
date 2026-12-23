import Foundation
import LegadoCore
import LegadoNetwork

extension LegadoWebService {
    /// Web 请求分发：静态 Web 书架资源 + 7 类 Controller 接口（对齐 Android `HttpServer` 路由）。
    func dispatchWeb(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        let path = request.path
        let method = request.method

        if method == "OPTIONS" {
            return HTTPServerResponse(status: 204, headers: [
                "Allow": "GET, POST, OPTIONS",
                "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
                "Access-Control-Allow-Headers": "content-type, x-legado-token"
            ])
        }

        // 内置 Web 书架静态资源（公开访问，页面内再输入访问令牌）。
        switch path {
        case "/", "/index.html":
            guard method == "GET" else { return WebRouter.methodNotAllowed("GET") }
            return WebAssets.serve("index.html")
        case "/assets/app.js":
            guard method == "GET" else { return WebRouter.methodNotAllowed("GET") }
            return WebAssets.serve("app.js", contentType: "application/javascript; charset=utf-8")
        case "/assets/style.css":
            guard method == "GET" else { return WebRouter.methodNotAllowed("GET") }
            return WebAssets.serve("style.css", contentType: "text/css; charset=utf-8")
        case "/api.md":
            guard method == "GET" else { return WebRouter.methodNotAllowed("GET") }
            return WebAssets.apiMarkdown()
        case "/favicon.ico":
            return .empty(status: 204)
        default:
            break
        }

        switch (method, path) {
        // BookController
        case ("GET", "/getBookshelf"): return await webBookshelf(request)
        case ("GET", "/getChapterList"): return await webChapterList(request)
        case ("GET", "/refreshToc"): return await webRefreshToc(request)
        case ("GET", "/getBookContent"): return await webBookContent(request)
        case ("POST", "/saveBook"): return await webSaveBook(request)
        case ("POST", "/deleteBook"): return await webDeleteBook(request)
        case ("POST", "/saveBookProgress"): return await webSaveBookProgress(request)
        case ("POST", "/addLocalBook"): return await webAddLocalBook(request)
        case ("POST", "/upload"): return await webUploadFiles(request)
        case ("GET", "/getReadConfig"): return await webGetReadConfig()
        case ("POST", "/saveReadConfig"): return await webSaveReadConfig(request)
        case ("GET", "/cover"): return await webCover(request)
        case ("GET", "/image"): return await webImage(request)

        // BookSourceController
        case ("GET", "/getBookSources"): return await webBookSources()
        case ("GET", "/getBookSource"): return await webBookSource(request)
        case ("POST", "/saveBookSource"): return await webSaveBookSource(request)
        case ("POST", "/saveBookSources"): return await webSaveBookSources(request)
        case ("POST", "/saveJsSource"): return await webSaveJsSource(request)
        case ("POST", "/deleteBookSources"): return await webDeleteBookSources(request)
        case ("GET", "/getJsSourceApiTokenRequired"): return APIEnvelope.ok(!currentConfiguration.token.isEmpty)

        // BookSourceCheckController
        case ("GET", "/getBookSourcesForManagement"): return await webSourcesForManagement(request)
        case ("GET", "/getBookSourceCheckStates"): return await webCheckStates()
        case ("POST", "/startBookSourceCheck"): return await webStartBookSourceCheck(request)
        case ("POST", "/stopBookSourceCheck"): return await webStopBookSourceCheck(request)

        // HttpLogController
        case ("GET", "/getHttpLogs"): return await webHTTPLogs(request)
        case ("GET", "/getHttpLog"): return await webHTTPLog(request)

        // ReplaceRuleController
        case ("GET", "/getReplaceRules"): return await webReplaceRules()
        case ("POST", "/saveReplaceRule"): return await webSaveReplaceRule(request)
        case ("POST", "/deleteReplaceRule"): return await webDeleteReplaceRule(request)
        case ("POST", "/testReplaceRule"): return await webTestReplaceRule(request)

        // ReviewController（段评，Phase 9 由 App 注入）
        case ("GET", "/getReviewSummary"): return await webReview(action: "summary", request: request)
        case ("GET", "/getReviewDetail"): return await webReview(action: "detail", request: request)
        case ("GET", "/getReviewReplies"): return await webReview(action: "replies", request: request)
        case ("POST", "/openLegacyReview"): return await webReview(action: "openLegacy", request: request)
        case ("POST", "/runLegacyReview"): return await webReview(action: "runLegacy", request: request)

        // RssSourceController
        case ("GET", "/getRssSources"): return await webRssSources()
        case ("GET", "/getRssSource"): return await webRssSource(request)
        case ("POST", "/saveRssSource"): return await webSaveRssSource(request)
        case ("POST", "/saveRssSources"): return await webSaveRssSources(request)
        case ("POST", "/deleteRssSources"): return await webDeleteRssSources(request)
        case ("GET", "/getRssArticles"): return await webRssArticles(request)
        case ("GET", "/getRssArticleContent"): return await webRssArticleContent(request)

        // 便捷接口：帮助文档（Web 书架「帮助」页使用）
        case ("GET", "/getHelpDocs"): return webHelpDocs()
        case ("GET", "/getHelpDoc"): return webHelpDoc(request)

        default:
            if WebRouter.isKnownPath(path) {
                return WebRouter.methodNotAllowed(WebRouter.allowedMethods(for: path))
            }
            return APIEnvelope.failure("接口不存在：\(path)", status: 404)
        }
    }
}

enum WebRouter {
    static let getPaths: Set<String> = [
        "/getBookshelf", "/getChapterList", "/refreshToc", "/getBookContent", "/getReadConfig", "/cover", "/image",
        "/getBookSources", "/getBookSource", "/getJsSourceApiTokenRequired",
        "/getBookSourcesForManagement", "/getBookSourceCheckStates",
        "/getHttpLogs", "/getHttpLog", "/getReplaceRules",
        "/getReviewSummary", "/getReviewDetail", "/getReviewReplies",
        "/getRssSources", "/getRssSource", "/getRssArticles", "/getRssArticleContent",
        "/getHelpDocs", "/getHelpDoc"
    ]
    static let postPaths: Set<String> = [
        "/saveBook", "/deleteBook", "/saveBookProgress", "/addLocalBook", "/upload", "/saveReadConfig",
        "/saveBookSource", "/saveBookSources", "/saveJsSource", "/deleteBookSources",
        "/startBookSourceCheck", "/stopBookSourceCheck",
        "/saveReplaceRule", "/deleteReplaceRule", "/testReplaceRule",
        "/openLegacyReview", "/runLegacyReview",
        "/saveRssSource", "/saveRssSources", "/deleteRssSources"
    ]

    static func isKnownPath(_ path: String) -> Bool {
        getPaths.contains(path) || postPaths.contains(path)
    }

    static func allowedMethods(for path: String) -> String {
        var methods: [String] = []
        if getPaths.contains(path) { methods.append("GET") }
        if postPaths.contains(path) { methods.append("POST") }
        return methods.joined(separator: ", ")
    }

    static func methodNotAllowed(_ allowed: String) -> HTTPServerResponse {
        APIEnvelope.failure("请求方法不支持，允许：\(allowed)", status: 405)
            .withHeader("Allow", allowed)
    }
}

extension HTTPServerResponse {
    func withHeader(_ name: String, _ value: String) -> HTTPServerResponse {
        var copy = self
        copy.headers[name] = value
        return copy
    }
}

enum WebDecoding {
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }

    static func decode<T: Decodable>(_ type: T.Type, from text: String) -> T? {
        decode(type, from: Data(text.utf8))
    }

    /// 去掉 UTF-8 BOM 与首尾空白。
    static func trimmedText(_ data: Data) -> String {
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func errorMessage(_ error: Error) -> String {
        if let failure = error as? WebRouteFailure { return failure.message }
        if let legado = error as? LegadoError { return legado.userMessage }
        if let web = error as? WebServiceError { return web.errorDescription ?? "服务错误" }
        return error.localizedDescription
    }
}
