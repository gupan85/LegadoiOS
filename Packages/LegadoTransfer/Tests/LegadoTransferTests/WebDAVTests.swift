import Testing
import Foundation
import LegadoCore
import LegadoStorage
import LegadoNetwork
import LegadoTransfer

/// 内存 WebDAV 模拟服务端：支持 MKCOL / PUT / GET / DELETE / PROPFIND，可选 Basic 认证。
actor MockWebDAVServer: HTTPClient {
    private let basePath = "/dav"
    private let username: String?
    private let password: String?
    private var dirs: Set<String> = [""]
    private var files: [String: Data] = [:]
    private var modified: [String: Date] = [:]
    private(set) var requests: [(method: String, path: String)] = []

    init(username: String? = nil, password: String? = nil) {
        self.username = username
        self.password = password
    }

    private func relativePath(_ url: URL) -> String {
        var path = url.path
        if path.hasPrefix(basePath) { path.removeFirst(basePath.count) }
        while path.hasPrefix("/") { path.removeFirst() }
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    private func authorized(_ request: HTTPRequest) -> Bool {
        guard let username else { return true }
        let expected = "Basic " + Data("\(username):\(password ?? "")".utf8).base64EncodedString()
        return request.headers["Authorization"] == expected
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let path = relativePath(request.url)
        requests.append((request.method, path))
        if !authorized(request) {
            return HTTPResponse(url: request.url, statusCode: 401, data: Data("Unauthorized".utf8))
        }
        let method = request.method.uppercased()
        switch method {
        case "MKCOL":
            if dirs.contains(path) { return HTTPResponse(url: request.url, statusCode: 405) }
            guard dirs.contains(parent(of: path)) else { return HTTPResponse(url: request.url, statusCode: 409) }
            dirs.insert(path)
            return HTTPResponse(url: request.url, statusCode: 201)
        case "PUT":
            guard dirs.contains(parent(of: path)) else { return HTTPResponse(url: request.url, statusCode: 409) }
            files[path] = request.body ?? Data()
            modified[path] = Date()
            return HTTPResponse(url: request.url, statusCode: 201)
        case "GET":
            guard let data = files[path] else { return HTTPResponse(url: request.url, statusCode: 404) }
            return HTTPResponse(url: request.url, statusCode: 200, data: data)
        case "DELETE":
            if files.removeValue(forKey: path) != nil || dirs.remove(path) != nil {
                modified.removeValue(forKey: path)
                return HTTPResponse(url: request.url, statusCode: 204)
            }
            return HTTPResponse(url: request.url, statusCode: 404)
        case "PROPFIND":
            let depth = request.headers["Depth"] ?? "1"
            let isDirectory = dirs.contains(path)
            guard isDirectory || files[path] != nil else { return HTTPResponse(url: request.url, statusCode: 404) }
            var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">"
            func fileResponse(_ filePath: String) -> String {
                let name = filePath.split(separator: "/").last.map(String.init) ?? ""
                let size = files[filePath]?.count ?? 0
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(identifier: "GMT")
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                let dateText = formatter.string(from: modified[filePath] ?? Date())
                return "<D:response><D:href>\(basePath)/\(filePath)</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>\(size)</D:getcontentlength><D:getlastmodified>\(dateText)</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
            }
            func dirResponse(_ dirPath: String) -> String {
                let href = dirPath.isEmpty ? "\(basePath)/" : "\(basePath)/\(dirPath)/"
                return "<D:response><D:href>\(href)</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
            }
            if isDirectory {
                xml += dirResponse(path)
                if depth != "0" {
                    for dir in dirs.sorted() where dir != path && parent(of: dir) == path && !dir.isEmpty {
                        xml += dirResponse(dir)
                    }
                    for file in files.keys.sorted() where parent(of: file) == path {
                        xml += fileResponse(file)
                    }
                }
            } else if let data = files[path] {
                let name = path.split(separator: "/").last.map(String.init) ?? ""
                _ = data
                xml += fileResponse(path).replacingOccurrences(of: "<D:resourcetype/>", with: "<D:resourcetype/><D:displayname>\(name)</D:displayname>")
            }
            xml += "</D:multistatus>"
            return HTTPResponse(url: request.url, statusCode: 207, headers: ["Content-Type": "application/xml"], data: Data(xml.utf8))
        default:
            return HTTPResponse(url: request.url, statusCode: 405)
        }
    }

    func allFiles() -> [String] { files.keys.sorted() }
    func allDirectories() -> [String] { dirs.sorted() }
    func fileData(_ path: String) -> Data? { files[path] }
    func recordedMethods() -> [String] { requests.map(\.method) }
}

private func makeClient(_ server: MockWebDAVServer, username: String? = nil, password: String? = nil) -> WebDAVClient {
    WebDAVClient(baseURL: URL(string: "http://dav.local/dav")!, username: username, password: password, http: server)
}

@Suite("Phase 6 WebDAV 客户端、备份上传与同步")
struct WebDAVTests {

    @Test("WebDAV：MKCOL/PUT/GET/PROPFIND/DELETE 全流程与路径编码")
    func webDAVClientOperations() async throws {
        let server = MockWebDAVServer()
        let client = makeClient(server)
        try await client.ensureDirectory("legado/backup")
        #expect(await server.allDirectories().contains("legado"))
        #expect(await server.allDirectories().contains("legado/backup"))

        let payload = Data("backup-bytes-测试".utf8)
        try await client.put(path: "legado/backup/legado-backup-20260101-000000.zip", data: payload)
        let downloaded = try await client.get(path: "legado/backup/legado-backup-20260101-000000.zip")
        #expect(downloaded == payload)
        #expect(try await client.get(path: "legado/backup/missing.zip", optional: true) == nil)
        await #expect(throws: WebDAVError.notFound(path: "legado/backup/missing.zip")) {
            _ = try await client.get(path: "legado/backup/missing.zip")
        }

        let resources = try await client.list(path: "legado/backup")
        #expect(resources.count == 1)
        #expect(resources.first?.name == "legado-backup-20260101-000000.zip")
        #expect(resources.first?.isDirectory == false)
        #expect(resources.first?.size == Int64(payload.count))
        #expect(resources.first?.modifiedAt != nil)
        #expect(try await client.exists(path: "legado/backup"))
        #expect(try await client.exists(path: "legado/nope") == false)
        #expect(try await client.list(path: "legado/nope").isEmpty)

        // 含空格/中文的文件名逐段编码
        try await client.put(path: "legado/backup/中文 名.zip", data: Data("x".utf8))
        #expect(await server.fileData("legado/backup/中文 名.zip") == Data("x".utf8))
        #expect(try await client.get(path: "legado/backup/中文 名.zip") == Data("x".utf8))

        try await client.delete(path: "legado/backup/legado-backup-20260101-000000.zip")
        #expect(try await client.get(path: "legado/backup/legado-backup-20260101-000000.zip", optional: true) == nil)
        // 删除不存在文件不报错
        try await client.delete(path: "legado/backup/not-there.zip")

        // MKCOL 已存在（405）不报错
        try await client.makeCollection(path: "legado/backup")

        let methods = await server.recordedMethods()
        for expected in ["MKCOL", "PUT", "GET", "PROPFIND", "DELETE"] {
            #expect(methods.contains(expected), "应使用 \(expected)")
        }
    }

    @Test("WebDAV 认证失败与非法地址")
    func webDAVAuthAndURL() async throws {
        let server = MockWebDAVServer(username: "reader", password: "secret")
        let wrong = makeClient(server, username: "reader", password: "bad")
        await #expect(throws: WebDAVError.unauthorized) {
            try await wrong.ensureDirectory("legado")
        }
        let right = makeClient(server, username: "reader", password: "secret")
        try await right.put(path: "legado/a.txt", data: Data("ok".utf8))
        #expect(try await right.get(path: "legado/a.txt") == Data("ok".utf8))

        #expect(WebDAVClient(urlString: "ftp://dav.local", http: server) == nil)
        #expect(WebDAVClient(urlString: "", http: server) == nil)
        #expect(WebDAVClient(urlString: "https://dav.example.com/dav/", http: server) != nil)
    }

    @Test("WebDAV 备份服务：上传/列表/下载/远程保留策略、进度同步、远程书籍")
    func webDAVBackupService() async throws {
        let server = MockWebDAVServer()
        let client = makeClient(server)
        let service = WebDAVBackupService(client: client, directory: "/legado-sync/")
        #expect(service.directory == "legado-sync")
        #expect(service.backupDirectory == "legado-sync/backup")

        let first = Data("backup-one".utf8)
        let second = Data("backup-two".utf8)
        let path1 = try await service.uploadBackup(first, fileName: "legado-backup-20260101-000000.zip")
        let path2 = try await service.uploadBackup(second, fileName: "legado-backup-20260102-000000.zip")
        #expect(path1 == "legado-sync/backup/legado-backup-20260101-000000.zip")
        #expect(path2 == "legado-sync/backup/legado-backup-20260102-000000.zip")

        let backups = try await service.listBackups()
        #expect(backups.map(\.name) == ["legado-backup-20260102-000000.zip", "legado-backup-20260101-000000.zip"])
        #expect(try await service.downloadBackup(named: "legado-backup-20260101-000000.zip") == first)

        let deleted = try await service.pruneRemoteBackups(maxKeepCount: 1, maxKeepDays: 0)
        #expect(deleted == ["legado-backup-20260101-000000.zip"])
        #expect(try await service.listBackups().map(\.name) == ["legado-backup-20260102-000000.zip"])

        // 进度同步：不存在 → nil；上传后可下载
        #expect(try await service.downloadProgress() == nil)
        var doc = ProgressSync.document(from: [], deviceId: "dev-1")
        doc.records = [ProgressSyncRecord(name: "书甲", author: "作者甲", durChapterIndex: 2, durChapterPos: 30, durChapterTime: 1234, bookUrl: "u1")]
        try await service.uploadProgress(doc)
        let loaded = try await service.downloadProgress()
        #expect(loaded == doc)
        #expect(await server.allFiles().contains("legado-sync/sync/progress.json"))
        doc.enhanced = true
        doc.records[0].plus = BookProgressPlus(bookUrl: "u1", totalChapterNum: 50)
        try await service.uploadProgress(doc)
        let loadedPlus = try await service.downloadProgress(enhanced: true)
        #expect(loadedPlus == doc)
        #expect(await server.allFiles().contains("legado-sync/sync/progress_plus.json"))

        // 远程书籍快照
        let snapshot = Data("{\"chapters\":3}".utf8)
        let bookPath = try await service.uploadBookSnapshot(bookUrl: "https://example.com/b1", data: snapshot)
        #expect(bookPath.hasPrefix("legado-sync/books/"))
        #expect(bookPath.hasSuffix(".json"))
        #expect(try await service.downloadBookSnapshot(bookUrl: "https://example.com/b1") == snapshot)
        #expect(try await service.downloadBookSnapshot(bookUrl: "https://example.com/other") == nil)
        // 同名书籍文件名稳定
        #expect(WebDAVBackupService.bookFileName(bookUrl: "https://example.com/b1") == WebDAVBackupService.bookFileName(bookUrl: "https://example.com/b1"))
        #expect(WebDAVBackupService.bookFileName(bookUrl: "https://example.com/b1") != WebDAVBackupService.bookFileName(bookUrl: "https://example.com/b2"))
    }

    @Test("端到端：本地备份 → 上传 WebDAV → 下载 → 清空 → 恢复，数据库快照一致")
    func endToEndBackupViaWebDAV() async throws {
        let store = try LegadoStore.inMemory()
        let book = Book(bookUrl: "https://example.com/e2e", origin: "s1", name: "端到端之书", author: "作者乙")
        try await store.saveBook(book)
        try await store.saveCookie(CookieRecord(url: "https://example.com", cookie: "token=abc"))
        try await store.setSourceVariable(SourceVariable(key: "sourceVariable_s1", value: "v"))
        var settings = AppSettings()
        settings.syncBookProgress = true
        let backupService = BackupService()
        let archive = try await backupService.createBackup(store: store, appSettings: settings, readConfig: ReadConfig())

        let server = MockWebDAVServer()
        let service = WebDAVBackupService(client: makeClient(server), directory: "legado")
        try await service.uploadBackup(archive, fileName: "legado-backup-20260105-120000.zip")
        let remoteList = try await service.listBackups()
        #expect(remoteList.count == 1)
        let downloaded = try await service.downloadBackup(named: remoteList[0].name)

        let tables = BackupContentKey.allCases.flatMap(\.tables)
        let before = try await store.dumpTables(tables)
        try await store.clearAllData()
        let result = try await backupService.restore(downloaded, into: store)
        #expect(result.settings?.appSettings == settings)
        let after = try await store.dumpTables(tables)
        #expect(after == before)
        #expect(try await store.books().first?.name == "端到端之书")
    }
}
