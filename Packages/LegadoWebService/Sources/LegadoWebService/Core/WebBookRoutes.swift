import Foundation
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

struct WebRouteFailure: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct WebUploadResult: Codable, Sendable, Equatable {
    public let fileName: String
    public let imported: Bool
}

extension LegadoWebService {
    // MARK: - Bookshelf

    func webBookshelf(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        do {
            return APIEnvelope.ok(try await store.books())
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webChapterList(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let url = request.queryValue("url") else {
            return APIEnvelope.failure("参数url不能为空，请指定书籍地址")
        }
        do {
            let chapters = try await store.chapters(bookUrl: url)
            if !chapters.isEmpty { return APIEnvelope.ok(chapters) }
            let refreshed = try await refreshTocInternal(bookUrl: url)
            return APIEnvelope.ok(refreshed)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webRefreshToc(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let url = request.queryValue("url") else {
            return APIEnvelope.failure("参数url不能为空，请指定书籍地址")
        }
        do {
            return APIEnvelope.ok(try await refreshTocInternal(bookUrl: url))
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    /// 刷新目录：本地书读取已保存章节；网络书通过 `WebBook.chapterList` 拉取并写库。
    func refreshTocInternal(bookUrl: String) async throws -> [BookChapter] {
        guard var book = try await store.book(bookUrl: bookUrl) else {
            throw WebRouteFailure("未在数据库找到对应书籍，请先添加")
        }
        if book.isLocal {
            let local = try await store.chapters(bookUrl: bookUrl)
            guard !local.isEmpty else { throw WebRouteFailure("本地书籍暂无目录") }
            return local
        }
        guard let source = try await store.bookSources().first(where: { $0.bookSourceUrl == book.origin }) else {
            throw WebRouteFailure("未找到对应书源,请换源")
        }
        if book.tocUrl.isEmpty {
            book = try await webBook.bookInfo(source: source, book: book)
        }
        let chapters = try await webBook.chapterList(source: source, book: book, fromBookInfo: true)
        try await store.saveChapters(bookUrl: book.bookUrl, chapters)
        book.tocUrl = book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl
        book.totalChapterNum = chapters.count
        if let last = chapters.last { book.latestChapterTitle = last.title }
        try await store.saveBook(book)
        await notifyChange(.books)
        return chapters
    }

    // MARK: - Book content

    func webBookContent(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let bookUrl = request.queryValue("url") else {
            return APIEnvelope.failure("参数url不能为空，请指定书籍地址")
        }
        guard let indexText = request.queryValue("index"), let index = Int(indexText) else {
            return APIEnvelope.failure("参数index不能为空, 请指定目录序号")
        }
        do {
            guard let book = try await store.book(bookUrl: bookUrl) else {
                return APIEnvelope.failure("未找到")
            }
            let chapters = try await store.chapters(bookUrl: bookUrl)
            guard let chapter = chapters.first(where: { $0.index == index }) else {
                return APIEnvelope.failure("未找到")
            }
            if book.isLocal {
                let content = try await store.localContent(bookUrl: bookUrl, index: index) ?? ""
                return APIEnvelope.ok(content)
            }
            let cacheKey = "chapterContent:\(bookUrl):\(index)"
            if let cached = try await store.cache(key: cacheKey) {
                return APIEnvelope.ok(cached)
            }
            guard let source = try await store.bookSources().first(where: { $0.bookSourceUrl == book.origin }) else {
                return APIEnvelope.failure("未找到书源")
            }
            let next = chapters.first(where: { $0.index == index + 1 })?.url
            let content = try await webBook.content(source: source, book: book, chapter: chapter, nextChapterUrl: next)
            try? await store.setCache(key: cacheKey, value: content.text)
            return APIEnvelope.ok(content.text)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    // MARK: - Book mutations

    func webSaveBook(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let book = WebDecoding.decode(Book.self, from: request.body) else {
            return APIEnvelope.failure("格式不对")
        }
        guard !book.bookUrl.isEmpty, !book.name.isEmpty else {
            return APIEnvelope.failure("书名和地址不能为空")
        }
        do {
            try await store.saveBook(book)
            await notifyChange(.books)
            return APIEnvelope.ok("")
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webDeleteBook(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        let bookUrl = extractBookURL(from: request)
        guard let bookUrl, !bookUrl.isEmpty else {
            return APIEnvelope.failure("格式不对")
        }
        do {
            try await store.deleteBook(bookUrl: bookUrl)
            await notifyChange(.books)
            return APIEnvelope.ok("")
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    private func extractBookURL(from request: HTTPServerRequest) -> String? {
        if let url = request.queryValue("url") { return url }
        if let book = WebDecoding.decode(Book.self, from: request.body), !book.bookUrl.isEmpty { return book.bookUrl }
        if let json = JSONValue.parse(request.body) {
            if let url = json["bookUrl"]?.stringValue, !url.isEmpty { return url }
            if let url = json["url"]?.stringValue, !url.isEmpty { return url }
        }
        return nil
    }

    func webSaveBookProgress(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let progress = WebDecoding.decode(BookProgress.self, from: request.body) else {
            return APIEnvelope.failure("格式不对")
        }
        do {
            let books = try await store.books()
            guard var book = books.first(where: { $0.name == progress.name && $0.author == progress.author }) else {
                return APIEnvelope.failure("格式不对")
            }
            book.durChapterIndex = progress.durChapterIndex
            book.durChapterPos = progress.durChapterPos
            if let title = progress.durChapterTitle { book.durChapterTitle = title }
            book.durChapterTime = progress.durChapterTime > 0 ? progress.durChapterTime : Int64(Date().timeIntervalSince1970 * 1000)
            try await store.saveBook(book)
            await notifyChange(.books)
            return APIEnvelope.ok("")
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    // MARK: - WiFi 传书（multipart 上传）

    func webAddLocalBook(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let boundary = request.contentType.flatMap(MultipartFormData.boundary(from:)) else {
            return APIEnvelope.failure("Content-Type 必须为 multipart/form-data 且包含 boundary", status: 400)
        }
        let config = currentConfiguration
        if request.body.count > config.maxUploadBytes {
            return APIEnvelope.failure("上传内容超过上限（\(config.maxUploadBytes) 字节）", status: 413)
        }
        let parts = MultipartFormData.parse(body: request.body, boundary: boundary)
        let filePart = parts.first(where: { $0.name == "fileData" })
            ?? parts.first(where: { $0.name == "file" || $0.name == "files" })
            ?? parts.first(where: { $0.filename != nil })
        guard let filePart, !filePart.data.isEmpty else {
            return APIEnvelope.failure("fileData 不能为空")
        }
        let rawName = request.queryValue("fileName") ?? filePart.filename ?? ""
        guard let safeName = UploadFileName.sanitize(rawName) else {
            return APIEnvelope.failure("fileName 格式不正确")
        }
        do {
            let saved = try await persistUpload(data: filePart.data, fileName: safeName)
            let imported = await hooks.onFileUploaded?(saved) ?? false
            return APIEnvelope.ok(WebUploadResult(fileName: saved.lastPathComponent, imported: imported))
        } catch {
            return APIEnvelope.failure("保存书籍错误\n\(WebDecoding.errorMessage(error))")
        }
    }

    /// 多文件上传（WiFi 传书页拖拽/多选）：接收 `files`/`file` 分片，逐个落盘并尝试导入。
    func webUploadFiles(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let boundary = request.contentType.flatMap(MultipartFormData.boundary(from:)) else {
            return APIEnvelope.failure("Content-Type 必须为 multipart/form-data 且包含 boundary", status: 400)
        }
        let config = currentConfiguration
        if request.body.count > config.maxUploadBytes {
            return APIEnvelope.failure("上传内容超过上限（\(config.maxUploadBytes) 字节）", status: 413)
        }
        let parts = MultipartFormData.parse(body: request.body, boundary: boundary)
        let fileParts = parts.filter { $0.filename != nil || $0.name == "file" || $0.name == "files" }
        guard !fileParts.isEmpty else {
            return APIEnvelope.failure("未找到上传文件")
        }
        var results: [WebUploadResult] = []
        for part in fileParts {
            guard let safeName = UploadFileName.sanitize(part.filename ?? part.name) else { continue }
            do {
                let saved = try await persistUpload(data: part.data, fileName: safeName)
                let imported = await hooks.onFileUploaded?(saved) ?? false
                results.append(WebUploadResult(fileName: saved.lastPathComponent, imported: imported))
            } catch {
                return APIEnvelope.failure("保存书籍错误\n\(WebDecoding.errorMessage(error))")
            }
        }
        return APIEnvelope.ok(results)
    }

    /// 将上传数据写入导入目录；同名文件自动追加序号避免覆盖。
    func persistUpload(data: Data, fileName: String) async throws -> URL {
        let directory = currentConfiguration.importDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var target = directory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: target.path) {
            let base = (fileName as NSString).deletingPathExtension
            let ext = (fileName as NSString).pathExtension
            var counter = 1
            while FileManager.default.fileExists(atPath: target.path) {
                let candidate = ext.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(ext)"
                target = directory.appendingPathComponent(candidate)
                counter += 1
            }
        }
        try data.write(to: target, options: .atomic)
        return target
    }

    // MARK: - Web reader config

    func webGetReadConfig() async -> HTTPServerResponse {
        do {
            guard let text = try await store.cache(key: "webReadConfig") else {
                return APIEnvelope.failure("没有配置")
            }
            if let value = JSONValue.parse(text) { return APIEnvelope.ok(value) }
            return APIEnvelope.ok(text)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webSaveReadConfig(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        let text = WebDecoding.trimmedText(request.body)
        do {
            if text.isEmpty {
                try await store.execute("DELETE FROM caches WHERE key = ?;", [.text("webReadConfig")])
            } else {
                try await store.setCache(key: "webReadConfig", value: text)
            }
            return APIEnvelope.ok("")
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    // MARK: - Cover / image

    /// 封面：仅允许读取导入目录同级 `Covers` 目录内的文件（防目录穿越）。
    func webCover(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let path = request.queryValue("path") else {
            return APIEnvelope.failure("参数path不能为空", status: 400)
        }
        let fileName = URL(fileURLWithPath: path).lastPathComponent
        guard !fileName.isEmpty, fileName != ".", fileName != "..", UploadFileName.sanitize(fileName) == fileName else {
            return APIEnvelope.failure("封面不存在", status: 404)
        }
        let root = currentConfiguration.importDirectory.deletingLastPathComponent().appendingPathComponent("Covers", isDirectory: true)
        let fileURL = root.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: fileURL.path), let data = try? Data(contentsOf: fileURL) else {
            return APIEnvelope.failure("封面不存在", status: 404)
        }
        return HTTPServerResponse(status: 200, headers: ["Content-Type": Self.imageContentType(for: fileURL.pathExtension)], body: data)
    }

    /// 正文图片：通过规则上下文 HTTP 客户端拉取并透传字节。
    func webImage(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let bookUrl = request.queryValue("url") else {
            return APIEnvelope.failure("bookUrl为空")
        }
        guard let path = request.queryValue("path") else {
            return APIEnvelope.failure("图片链接为空")
        }
        do {
            guard let book = try await store.book(bookUrl: bookUrl) else {
                return APIEnvelope.failure("bookUrl不对")
            }
            let resolved: String
            if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") || path.lowercased().hasPrefix("data:") {
                resolved = path
            } else if let base = URL(string: book.bookUrl), let url = URL(string: path, relativeTo: base) {
                resolved = url.absoluteString
            } else {
                resolved = path
            }
            guard let url = URL(string: resolved), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                return APIEnvelope.failure("图片链接无效")
            }
            let response = try await ruleContext.http.send(HTTPRequest(url: url, timeout: 20))
            guard (200..<400).contains(response.statusCode), !response.data.isEmpty else {
                return APIEnvelope.failure("图片加载失败：HTTP \(response.statusCode)")
            }
            let contentType = response.headers.first(where: { $0.key.lowercased() == "content-type" })?.value ?? "image/jpeg"
            return HTTPServerResponse(status: 200, headers: ["Content-Type": contentType], body: response.data)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    static func imageContentType(for ext: String) -> String {
        switch ext.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "svg": "image/svg+xml"
        default: "application/octet-stream"
        }
    }
}
