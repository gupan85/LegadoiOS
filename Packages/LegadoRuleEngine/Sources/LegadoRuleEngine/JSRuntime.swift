import Foundation
@preconcurrency import JavaScriptCore
import CommonCrypto
import ZIPFoundation
import SwiftSoup
import LegadoCore
import LegadoNetwork

private final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

private final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?
    func set(_ r: Result<T, Error>) { lock.withLock { result = r } }
    func get() -> Result<T, Error>? { lock.withLock { result } }
}

/// 同步 HTTP 桥：JS 在后台串行队列里阻塞等待，不占用主线程。
private final class SyncHTTP: @unchecked Sendable {
    let client: HTTPClient
    init(client: HTTPClient) { self.client = client }

    func send(_ request: HTTPRequest) -> Result<HTTPResponse, Error> {
        let sem = DispatchSemaphore(value: 0)
        let box = ResultBox<HTTPResponse>()
        let client = self.client
        Task.detached {
            do { box.set(.success(try await client.send(request))) }
            catch { box.set(.failure(error)) }
            sem.signal()
        }
        if sem.wait(timeout: .now() + request.timeout + 2) == .timedOut {
            return .failure(LegadoError.timeout(request.url.absoluteString))
        }
        return box.get() ?? .failure(LegadoError.network("无响应"))
    }
}

/// JavaScriptCore 运行时：每个实例独占串行队列 + JSContext；提供 `java` / `cache` 桥。
public final class JSRuntime: @unchecked Sendable {
    private let http: HTTPClient
    private let syncHTTP: SyncHTTP
    private let source: BookSource?
    private let rssSource: RssSource?
    public let variables: JSVariableStore
    public let cacheStore: JSVariableStore
    public let logs: JSLogCollector
    private let baseUrlProvider: @Sendable () -> String?

    private var queue: DispatchQueue
    private var context: JSContext
    private var generation = 0
    private let stateLock = NSLock()
    private var broken = false
    private var cachedScripts: [String: JSValue] = [:]

    public init(
        http: HTTPClient,
        source: BookSource? = nil,
        rssSource: RssSource? = nil,
        variables: JSVariableStore = JSVariableStore(),
        cacheStore: JSVariableStore = JSVariableStore(),
        logs: JSLogCollector = JSLogCollector(),
        baseUrlProvider: @escaping @Sendable () -> String? = { nil }
    ) {
        self.http = http
        self.syncHTTP = SyncHTTP(client: http)
        self.source = source
        self.rssSource = rssSource
        self.variables = variables
        self.cacheStore = cacheStore
        self.logs = logs
        self.baseUrlProvider = baseUrlProvider
        self.queue = DispatchQueue(label: "app.legado.jsruntime.\(UUID().uuidString)", qos: .userInitiated)
        self.context = JSContext()!
        installBridge(into: self.context)
    }

    deinit {}

    /// 在 JS 串行队列上同步求值，带超时看门狗；超时后重建上下文，旧上下文由旧队列自然回收。
    public func evaluate(_ script: String, bindings: [String: Any] = [:], timeout: TimeInterval = 15) throws -> Any? {
        if broken { rebuild() }
        let ctxBox = UncheckedBox(context)
        let q = queue
        let box = ResultBox<Any?>()
        let sem = DispatchSemaphore(value: 0)
        let bindingsBox = UncheckedBox(bindings)
        q.async { [self] in
            let result = performEvaluate(ctx: ctxBox.value, script: script, bindings: bindingsBox.value)
            box.set(result)
            sem.signal()
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            stateLock.withLock { broken = true }
            throw LegadoError.timeout("JS 执行超过 \(Int(timeout)) 秒")
        }
        switch box.get() {
        case .success(let value): return value
        case .failure(let error): throw error
        case .none: throw LegadoError.js("无求值结果")
        }
    }

    /// 供 AnalyzeRule 同步调用（本身已在非主线程执行）。
    public func evaluateSync(_ script: String, bindings: [String: Any] = [:], timeout: TimeInterval = 15) -> Any? {
        try? evaluate(script, bindings: bindings, timeout: timeout)
    }

    private func performEvaluate(ctx: JSContext, script: String, bindings: [String: Any]) -> Result<Any?, Error> {
        var allBindings = bindings
        if allBindings["source"] == nil {
            if let source {
                allBindings["source"] = AnalyzeRule.sourceDictionary(source)
            } else if let rssSource {
                allBindings["source"] = AnalyzeRule.rssSourceDictionary(rssSource)
            }
        }
        for (key, value) in allBindings {
            ctx.setObject(Self.bridgeValue(value), forKeyedSubscript: key as NSString)
        }
        if allBindings["source"] != nil { ctx.evaluateScript("source = __wrapSource(source);") }
        if allBindings["book"] != nil { ctx.evaluateScript("book = __wrapBook(book);") }
        let jsValue = ctx.evaluateScript(script)
        if let exception = ctx.exception {
            ctx.exception = nil
            let message = exception.toString() ?? "未知 JS 异常"
            logs.append("JS exception: \(message)")
            return .failure(LegadoError.js(message))
        }
        guard let jsValue, !jsValue.isUndefined, !jsValue.isNull else { return .success(nil) }
        return .success(Self.convert(jsValue))
    }

    /// 把 Swift 侧绑定值转换为 JavaScriptCore 可安全桥接的纯值。
    /// 关键：SwiftSoup 的 Element/Elements 是纯 Swift 类，直接交给 `setObject(_:forKeyedSubscript:)`
    /// 会触发 ObjC 包装并因缺少 `copyWithZone:` 崩溃；这里统一转为 HTML 字符串/字符串数组。
    private static func bridgeValue(_ value: Any) -> Any {
        switch value {
        case let value as NSNull:
            return value
        case let value as String:
            return value
        case let value as Bool:
            return NSNumber(value: value)
        case let value as Int:
            return NSNumber(value: value)
        case let value as Int64:
            return NSNumber(value: value)
        case let value as Double:
            return NSNumber(value: value)
        case let value as Float:
            return NSNumber(value: value)
        case let value as NSNumber:
            return value
        case let value as [Any]:
            return value.map(bridgeValue)
        case let value as [String: Any]:
            var out: [String: Any] = [:]
            for (key, item) in value { out[key] = bridgeValue(item) }
            return out
        case let value as Document:
            return (try? value.outerHtml()) ?? ""
        case let value as Elements:
            return value.array().map { (try? $0.outerHtml()) ?? ((try? $0.text()) ?? "") }
        case let value as Element:
            return (try? value.outerHtml()) ?? ((try? value.text()) ?? "")
        default:
            return String(describing: value)
        }
    }

    private static func convert(_ value: JSValue) -> Any? {
        if value.isUndefined || value.isNull { return nil }
        if value.isString { return value.toString() ?? "" }
        if value.isBoolean { return value.toBool() }
        if value.isNumber { return value.toNumber() }
        if value.isArray {
            let arr = value.toArray() ?? []
            return arr.map { item -> Any in
                if let js = item as? JSValue { return convert(js) ?? NSNull() }
                return item
            }
        }
        if value.isObject, let dict = value.toDictionary() {
            var out: [String: Any] = [:]
            for (k, v) in dict {
                if let js = v as? JSValue { out[String(describing: k)] = convert(js) ?? NSNull() }
                else { out[String(describing: k)] = v }
            }
            return out
        }
        return value.toObject()
    }

    private func rebuild() {
        stateLock.withLock {
            generation += 1
            queue = DispatchQueue(label: "app.legado.jsruntime.\(generation).\(UUID().uuidString)", qos: .userInitiated)
            context = JSContext()!
            broken = false
            cachedScripts.removeAll()
        }
        installBridge(into: context)
    }

    // MARK: - Bridge installation

    private func installBridge(into ctx: JSContext) {
        let ajax: @convention(block) (String, NSNumber?) -> String = { [weak self] url, timeout in
            guard let self else { return "" }
            return self.handleAjax(url: url, timeout: timeout?.doubleValue)
        }
        set(ctx, "ajax", ajax)

        let ajaxAll: @convention(block) ([String]) -> [String] = { [weak self] urls in
            guard let self else { return [] }
            return urls.map { self.handleAjax(url: $0, timeout: nil) }
        }
        set(ctx, "ajaxAll", ajaxAll)

        let connect: @convention(block) (String, String?, NSNumber?) -> String = { [weak self] url, header, timeout in
            guard let self else { return "{}" }
            return self.handleConnect(url: url, header: header, timeout: timeout?.doubleValue)
        }
        set(ctx, "connect", connect)

        let one: @convention(block) (String) -> String = { $0 }
        set(ctx, "identity", one)

        let b64e: @convention(block) (String) -> String = { Data($0.utf8).base64EncodedString() }
        set(ctx, "base64Encode", b64e)
        let b64d: @convention(block) (String) -> String = { str in
            guard let data = Data(base64Encoded: str, options: .ignoreUnknownCharacters) else { return "" }
            return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        }
        set(ctx, "base64Decode", b64d)
        let md5: @convention(block) (String) -> String = { CryptoUtils.md5($0) }
        set(ctx, "md5Encode", md5)
        let md5_16: @convention(block) (String) -> String = { CryptoUtils.md5_16($0) }
        set(ctx, "md5Encode16", md5_16)
        let hex: @convention(block) (String) -> String = { CryptoUtils.hexEncode($0) }
        set(ctx, "hexEncodeToString", hex)
        let hexDecode: @convention(block) (String) -> String = { str in
            guard let data = CryptoUtils.hexDecode(str) else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
        set(ctx, "hexDecodeToString", hexDecode)

        let aesEnc: @convention(block) (String, String, String?, String?) -> String = { text, key, iv, _ in
            guard let data = text.data(using: .utf8), let out = CryptoUtils.aesCBC(CCOperation(kCCEncrypt), data: data, key: key, iv: iv) else { return "" }
            return out.base64EncodedString()
        }
        set(ctx, "aesBase64Encrypt", aesEnc)
        let aesDec: @convention(block) (String, String, String?, String?) -> String = { text, key, iv, _ in
            guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters), let out = CryptoUtils.aesCBC(CCOperation(kCCDecrypt), data: data, key: key, iv: iv) else { return "" }
            return String(data: out, encoding: .utf8) ?? ""
        }
        set(ctx, "aesBase64Decrypt", aesDec)

        let put: @convention(block) (String, String) -> String = { [weak self] key, value in
            self?.variables.put(key, value)
            return value
        }
        set(ctx, "put", put)
        let get: @convention(block) (String) -> String = { [weak self] key in self?.variables.get(key) ?? "" }
        set(ctx, "get", get)
        let log: @convention(block) (String) -> String = { [weak self] msg in self?.logs.append(msg); return msg }
        set(ctx, "log", log)

        let cacheGet: @convention(block) (String) -> String = { [weak self] key in self?.cacheStore.get(key) ?? "" }
        set(ctx, "cacheGet", cacheGet)
        let cachePut: @convention(block) (String, String, NSNumber?) -> String = { [weak self] key, value, ttl in
            self?.cacheStore.put(key, value, ttlSeconds: ttl?.doubleValue)
            return value
        }
        set(ctx, "cachePut", cachePut)
        let cacheDelete: @convention(block) (String) -> String = { [weak self] key in self?.cacheStore.remove(key); return "" }
        set(ctx, "cacheDelete", cacheDelete)

        let timeFormat: @convention(block) (NSNumber) -> String = { ms in
            let date = Date(timeIntervalSince1970: ms.doubleValue > 1e12 ? ms.doubleValue / 1000 : ms.doubleValue)
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return f.string(from: date)
        }
        set(ctx, "timeFormat", timeFormat)
        let uuid: @convention(block) () -> String = { UUID().uuidString }
        set(ctx, "randomUUID", uuid)
        let htmlFormat: @convention(block) (String) -> String = { Self.htmlToText($0) }
        set(ctx, "htmlFormat", htmlFormat)
        let encodeURI: @convention(block) (String) -> String = { str in
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "!*'();:@&=+$,/?#[]")
            return str.addingPercentEncoding(withAllowedCharacters: allowed) ?? str
        }
        set(ctx, "encodeURI", encodeURI)
        let s2t: @convention(block) (String) -> String = { $0.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) ?? $0 }
        set(ctx, "s2t", s2t)
        let t2s: @convention(block) (String) -> String = { $0.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? $0 }
        set(ctx, "t2s", t2s)

        // MARK: 扩展桥（Phase 1 补全常用 java.* 方法）

        let request: @convention(block) (String, String, String?, String?, NSNumber?) -> String = { [weak self] method, url, headersJSON, body, timeout in
            guard let self else { return "{}" }
            return self.handleRequest(method: method, url: url, headersJSON: headersJSON, body: body, timeout: timeout?.doubleValue)
        }
        set(ctx, "request", request)

        let strToBytes: @convention(block) (String) -> [NSNumber] = { s in
            Array(s.utf8).map { NSNumber(value: $0) }
        }
        set(ctx, "strToBytes", strToBytes)
        let bytesToStr: @convention(block) ([NSNumber]) -> String = { arr in
            let bytes = arr.map { UInt8(truncatingIfNeeded: $0.intValue) }
            return String(decoding: bytes, as: UTF8.self)
        }
        set(ctx, "bytesToStr", bytesToStr)
        let base64ToBytes: @convention(block) (String) -> [NSNumber] = { str in
            (Data(base64Encoded: str, options: .ignoreUnknownCharacters) ?? Data()).map { NSNumber(value: $0) }
        }
        set(ctx, "base64DecodeToByteArray", base64ToBytes)
        let hexToBytes: @convention(block) (String) -> [NSNumber] = { str in
            (CryptoUtils.hexDecode(str) ?? Data()).map { NSNumber(value: $0) }
        }
        set(ctx, "hexDecodeToByteArray", hexToBytes)
        let androidId: @convention(block) () -> String = {
            let key = "legado.bridge.androidId"
            if let existing = UserDefaults.standard.string(forKey: key) { return existing }
            let value = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            UserDefaults.standard.set(value, forKey: key)
            return value
        }
        set(ctx, "androidId", androidId)
        let getCookie: @convention(block) (String, String?) -> String = { tag, key in
            guard let url = URL(string: tag), let cookies = HTTPCookieStorage.shared.cookies(for: url) else { return "" }
            if let key { return cookies.first(where: { $0.name == key })?.value ?? "" }
            return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
        set(ctx, "getCookie", getCookie)

        let fileExists: @convention(block) (String) -> Bool = { path in
            FileManager.default.fileExists(atPath: Self.resolveFileURL(path).path)
        }
        set(ctx, "fileExists", fileExists)
        let readTxtFile: @convention(block) (String, String?) -> String = { path, charset in
            let url = Self.resolveFileURL(path)
            guard let data = try? Data(contentsOf: url) else { return "" }
            if let charset, let encoding = AnalyzeUrl.charsetEncoding(charset), let text = String(data: data, encoding: encoding) { return text }
            return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        }
        set(ctx, "readTxtFile", readTxtFile)
        let deleteFile: @convention(block) (String) -> Bool = { path in
            let url = Self.resolveFileURL(path)
            return (try? FileManager.default.removeItem(at: url)) != nil
        }
        set(ctx, "deleteFile", deleteFile)
        let listTxtFiles: @convention(block) (String) -> String = { path in
            let url = Self.resolveFileURL(path)
            let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            let names = files.filter { $0.pathExtension.lowercased() == "txt" }.map(\.lastPathComponent)
            guard let data = try? JSONSerialization.data(withJSONObject: names), let s = String(data: data, encoding: .utf8) else { return "[]" }
            return s
        }
        set(ctx, "listTxtFiles", listTxtFiles)
        let txtInFolder: @convention(block) (String) -> String = { path in
            let url = Self.resolveFileURL(path)
            let files = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "txt" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let contents = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            return contents.joined(separator: "\n")
        }
        set(ctx, "txtInFolder", txtInFolder)
        let zipContent: @convention(block) (String, String, String?) -> String = { [weak self] url, path, charset in
            guard let self else { return "" }
            return self.handleZipContent(url: url, path: path, charset: charset)
        }
        set(ctx, "zipStringContent", zipContent)
        let unzip: @convention(block) (String) -> String = { path in
            Self.unzip(path: path)
        }
        set(ctx, "unzipFile", unzip)
        let cacheFile: @convention(block) (String, NSNumber?) -> String = { [weak self] urlStr, saveTime in
            guard let self else { return "" }
            return self.handleDownload(urlStr: urlStr, cacheSeconds: saveTime?.doubleValue)
        }
        set(ctx, "cacheFile", cacheFile)
        let downloadFile: @convention(block) (String, String?) -> String = { [weak self] urlStr, _ in
            guard let self else { return "" }
            return self.handleDownload(urlStr: urlStr, cacheSeconds: nil)
        }
        set(ctx, "downloadFile", downloadFile)

        // JSC 无 WebCrypto：为 CryptoJS 的随机盐/IV 提供最小 getRandomValues 垫片
        ctx.evaluateScript("""
        if (typeof crypto === 'undefined') {
          var crypto = {
            getRandomValues: function(arr) {
              for (var i = 0; i < arr.length; i++) arr[i] = Math.floor(Math.random() * 256);
              return arr;
            }
          };
        }
        """)
        // CryptoJS 4.2.0（来自 APK assets，MIT）
        if let url = Bundle.module.url(forResource: "cryptojs.min", withExtension: "js"),
           let cryptoJS = try? String(contentsOf: url, encoding: .utf8) {
            ctx.evaluateScript(cryptoJS)
        }
        ctx.evaluateScript(Self.prelude)
        if let exception = ctx.exception {
            logs.append("prelude error: \(exception.toString() ?? "")")
            ctx.exception = nil
        }
    }

    private func set(_ ctx: JSContext, _ name: String, _ block: Any) {
        ctx.setObject(unsafeBitCast(block, to: AnyObject.self), forKeyedSubscript: "__legado_\(name)" as NSString)
    }

    // MARK: - Native handlers

    private func buildRequest(url: String, timeout: TimeInterval? = nil, header: String? = nil) -> HTTPRequest? {
        let base = baseUrlProvider()
        let built: AnalyzeUrlResult?
        if let source {
            built = try? AnalyzeUrl.build(raw: url, baseUrl: base, source: source)
        } else if let rssSource {
            built = try? AnalyzeUrl.build(raw: url, baseUrl: base, rssSource: rssSource)
        } else {
            built = try? AnalyzeUrl.build(raw: url, baseUrl: base)
        }
        guard let result = built else { return nil }
        var headers = result.headers
        if let header, let dict = try? JSONSerialization.jsonObject(with: Data(header.utf8)) as? [String: Any] {
            for (k, v) in dict { headers[k] = "\(v)" }
        }
        return HTTPRequest(url: result.url, method: result.method, headers: headers, body: result.body, timeout: timeout ?? result.timeout, followRedirects: result.followRedirects)
    }

    private func decodeBody(_ response: HTTPResponse, charset: String? = nil) -> String {
        if let charset, let encoding = AnalyzeUrl.charsetEncoding(charset), let text = String(data: response.data, encoding: encoding) {
            return text
        }
        // 从 Content-Type 猜测
        if let ct = response.headers.first(where: { $0.key.lowercased() == "content-type" })?.value.lowercased(),
           ct.contains("gbk") || ct.contains("gb2312") || ct.contains("gb18030"),
           let encoding = AnalyzeUrl.charsetEncoding("gb18030"), let text = String(data: response.data, encoding: encoding) {
            return text
        }
        return String(data: response.data, encoding: .utf8) ?? String(decoding: response.data, as: UTF8.self)
    }

    private func handleAjax(url: String, timeout: Double?) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard let request = buildRequest(url: trimmed, timeout: timeout.map { $0 / 1000 }) else {
            logs.append("ajax 无效 URL: \(trimmed)")
            return ""
        }
        let result = syncHTTP.send(request)
        switch result {
        case .success(let response):
            return decodeBody(response)
        case .failure(let error):
            logs.append("ajax(\(trimmed)) error: \(error.localizedDescription)")
            return ""
        }
    }

    private func handleConnect(url: String, header: String?, timeout: Double?) -> String {
        guard let request = buildRequest(url: url, timeout: timeout.map { $0 / 1000 }, header: header) else {
            return "{\"code\":0,\"body\":\"\",\"url\":\"\",\"headers\":{}}"
        }
        let result = syncHTTP.send(request)
        switch result {
        case .success(let response):
            let obj: [String: Any] = [
                "code": response.statusCode,
                "body": decodeBody(response),
                "url": response.finalURL.absoluteString,
                "headers": response.headers
            ]
            if let data = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: data, encoding: .utf8) { return s }
            return "{}"
        case .failure(let error):
            logs.append("connect(\(url)) error: \(error.localizedDescription)")
            return "{\"code\":0,\"body\":\"\",\"url\":\"\",\"headers\":{}}"
        }
    }

    private func handleRequest(method: String, url: String, headersJSON: String?, body: String?, timeout: Double?) -> String {
        let upper = method.uppercased()
        guard ["GET", "POST", "HEAD"].contains(upper) else {
            return "{\"code\":0,\"body\":\"\",\"url\":\"\",\"headers\":{}}"
        }
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var request = buildRequest(url: trimmed, timeout: timeout.map { $0 / 1000 }) else {
            return "{\"code\":0,\"body\":\"\",\"url\":\"\",\"headers\":{}}"
        }
        request.method = upper
        if let headersJSON, let data = headersJSON.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in dict { request.headers[k] = "\(v)" }
        }
        if let body {
            request.body = body.data(using: .utf8)
            if request.headers.keys.first(where: { $0.lowercased() == "content-type" }) == nil {
                request.headers["Content-Type"] = "application/x-www-form-urlencoded"
            }
        }
        let result = syncHTTP.send(request)
        switch result {
        case .success(let response):
            let obj: [String: Any] = [
                "code": response.statusCode,
                "body": decodeBody(response),
                "url": response.finalURL.absoluteString,
                "headers": response.headers
            ]
            if let data = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: data, encoding: .utf8) { return s }
            return "{}"
        case .failure(let error):
            logs.append("request(\(upper) \(trimmed)) error: \(error.localizedDescription)")
            return "{\"code\":0,\"body\":\"\",\"url\":\"\",\"headers\":{}}"
        }
    }

    // MARK: - File / archive helpers

    static func cacheDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("legado-js", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 将 JS 传入的相对路径映射到缓存目录；拒绝越界路径。
    static func resolveFileURL(_ path: String) -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("file://"), let url = URL(string: trimmed) { return url }
        if trimmed.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: trimmed)
            if candidate.path.hasPrefix(cacheDirectory().path) { return candidate }
            return cacheDirectory().appendingPathComponent(candidate.lastPathComponent)
        }
        return cacheDirectory().appendingPathComponent(trimmed)
    }

    private func handleZipContent(url: String, path: String, charset: String?) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !path.isEmpty else { return "" }
        let bytes: Data?
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            guard let request = buildRequest(url: trimmed) else { return "" }
            switch syncHTTP.send(request) {
            case .success(let response): bytes = response.data
            case .failure(let error):
                logs.append("getZipStringContent(\(trimmed)) error: \(error.localizedDescription)")
                bytes = nil
            }
        } else if let data = CryptoUtils.hexDecode(trimmed) {
            bytes = data
        } else {
            bytes = try? Data(contentsOf: Self.resolveFileURL(trimmed))
        }
        guard let bytes, let archive = try? Archive(data: bytes, accessMode: .read, pathEncoding: nil) else { return "" }
        for entry in archive where entry.path == path || entry.path == "/\(path)" {
            var out = Data()
            _ = try? archive.extract(entry, consumer: { out.append($0) })
            if let charset, let encoding = AnalyzeUrl.charsetEncoding(charset), let text = String(data: out, encoding: encoding) {
                return text
            }
            if let text = String(data: out, encoding: .utf8), !text.isEmpty { return text }
            if let encoding = AnalyzeUrl.charsetEncoding("gb18030"), let text = String(data: out, encoding: encoding) { return text }
            return String(decoding: out, as: UTF8.self)
        }
        return ""
    }

    static func unzip(path: String) -> String {
        let source = resolveFileURL(path)
        let dest = cacheDirectory().appendingPathComponent("unzipped-\(CryptoUtils.md5_16(path))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        guard let archive = try? Archive(url: source, accessMode: .read, pathEncoding: nil) else { return "" }
        for entry in archive {
            _ = try? archive.extract(entry, to: dest)
        }
        return dest.path
    }

    private func handleDownload(urlStr: String, cacheSeconds: Double?) -> String {
        let trimmed = urlStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let request = buildRequest(url: trimmed) else { return "" }
        let key = CryptoUtils.md5_16(trimmed)
        let ext = URL(string: trimmed)?.pathExtension ?? "txt"
        let fileURL = Self.cacheDirectory().appendingPathComponent(ext.isEmpty ? key : "\(key).\(ext)")
        if let cacheSeconds, cacheSeconds > 0, let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let modified = attrs[.modificationDate] as? Date, Date().timeIntervalSince(modified) < cacheSeconds {
            return fileURL.path
        }
        switch syncHTTP.send(request) {
        case .success(let response):
            do {
                try response.data.write(to: fileURL, options: .atomic)
                return fileURL.path
            } catch {
                logs.append("downloadFile 写入失败: \(error.localizedDescription)")
                return ""
            }
        case .failure(let error):
            logs.append("downloadFile(\(trimmed)) error: \(error.localizedDescription)")
            return ""
        }
    }

    static func htmlToText(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</p\\s*>", with: "\n\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</div\\s*>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<script[\\s\\S]*?</script>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<style[\\s\\S]*?</style>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "&nbsp;", with: " ")
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        s = s.replacingOccurrences(of: "&lt;", with: "<")
        s = s.replacingOccurrences(of: "&gt;", with: ">")
        s = s.replacingOccurrences(of: "&quot;", with: "\"")
        s = s.replacingOccurrences(of: "&#39;", with: "'")
        s = s.replacingOccurrences(of: "\r\n", with: "\n")
        s = s.replacingOccurrences(of: "[ \\t]+\\n", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let prelude = """
    var java = {
      ajax: function(url, timeout) { return __legado_ajax(String(url), timeout == null ? null : Number(timeout)); },
      ajaxAll: function(urls) {
        var arr = [];
        for (var i = 0; i < urls.length; i++) arr.push(String(urls[i]));
        return __legado_ajaxAll(arr);
      },
      ajaxTestAll: function(urls, timeout) {
        var arr = [];
        for (var i = 0; i < urls.length; i++) arr.push(String(urls[i]));
        return __legado_ajaxAll(arr);
      },
      connect: function(url, header, timeout) {
        var raw = __legado_connect(String(url), header == null ? null : String(header), timeout == null ? null : Number(timeout));
        var d = JSON.parse(raw || '{}');
        var req = {
          url: function() { return d.url || ''; },
          toString: function() { return d.url || ''; }
        };
        var res = {
          body: function() { return d.body || ''; },
          url: function() { return d.url || ''; },
          code: function() { return d.code || 0; },
          headers: function() { return d.headers || {}; },
          request: function() { return req; },
          raw: function() { return res; }
        };
        return res;
      },
      __request: function(method, url, headers, body, timeout) {
        var h = headers == null ? null : (typeof headers === 'string' ? headers : JSON.stringify(headers));
        var raw = __legado_request(String(method), String(url), h, body == null ? null : String(body), timeout == null ? null : Number(timeout));
        var d = JSON.parse(raw || '{}');
        var req = {
          url: function() { return d.url || ''; },
          toString: function() { return d.url || ''; }
        };
        var res = {
          body: function() { return d.body || ''; },
          url: function() { return d.url || ''; },
          code: function() { return d.code || 0; },
          headers: function() { return d.headers || {}; },
          request: function() { return req; },
          raw: function() { return res; }
        };
        return res;
      },
      head: function(url, headers, timeout) { return java.__request('HEAD', url, headers, null, timeout); },
      post: function(url, body, headers, timeout) { return java.__request('POST', url, headers, body == null ? '' : String(body), timeout); },
      base64Encode: function(s) { return __legado_base64Encode(String(s)); },
      base64Decode: function(s) { return __legado_base64Decode(String(s)); },
      md5Encode: function(s) { return __legado_md5Encode(String(s)); },
      md5Encode16: function(s) { return __legado_md5Encode16(String(s)); },
      hexEncodeToString: function(s) { return __legado_hexEncodeToString(String(s)); },
      hexDecodeToString: function(s) { return __legado_hexDecodeToString(String(s)); },
      aesBase64Encrypt: function(text, key, iv, transformation) { return __legado_aesBase64Encrypt(String(text), String(key), iv == null ? null : String(iv), transformation == null ? null : String(transformation)); },
      aesBase64Decrypt: function(text, key, iv, transformation) { return __legado_aesBase64Decrypt(String(text), String(key), iv == null ? null : String(iv), transformation == null ? null : String(transformation)); },
      put: function(key, value) { return __legado_put(String(key), String(value)); },
      get: function(key, headers, timeout) {
        var k = key == null ? '' : String(key);
        if (arguments.length >= 2 || k.indexOf('http://') === 0 || k.indexOf('https://') === 0) {
          return java.__request('GET', k, headers, null, timeout);
        }
        return __legado_get(k);
      },
      log: function(msg) { return __legado_log(msg == null ? 'null' : String(msg)); },
      logType: function(msg) { return __legado_log(String(msg)); },
      toast: function(msg) { return __legado_log('[toast] ' + String(msg)); },
      longToast: function(msg) { return __legado_log('[toast] ' + String(msg)); },
      timeFormat: function(t) { return __legado_timeFormat(Number(t)); },
      timeFormatUTC: function(t) { return __legado_timeFormat(Number(t)); },
      randomUUID: function() { return __legado_randomUUID(); },
      htmlFormat: function(s) { return __legado_htmlFormat(String(s)); },
      encodeURI: function(s) { return __legado_encodeURI(String(s)); },
      s2t: function(s) { return __legado_s2t(String(s)); },
      t2s: function(s) { return __legado_t2s(String(s)); },
      strToBytes: function(s) { return __legado_strToBytes(String(s)); },
      bytesToStr: function(b) { return __legado_bytesToStr(b || []); },
      base64DecodeToByteArray: function(s) { return __legado_base64DecodeToByteArray(String(s)); },
      hexDecodeToByteArray: function(s) { return __legado_hexDecodeToByteArray(String(s)); },
      androidId: function() { return __legado_androidId(); },
      getCookie: function(tag, key) { return __legado_getCookie(String(tag), key == null ? null : String(key)); },
      getWebViewUA: function() { return 'Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 LegadoiOS/1.0'; },
      toURL: function(s) { return String(s); },
      toNumChapter: function(s) {
        if (s == null) return null;
        var str = String(s);
        var m = str.match(/^(.*?)([零一二两三四五六七八九十百千万]+)(.*)$/);
        if (!m) return str;
        var n = __cnToInt(m[2]);
        if (isNaN(n)) return str;
        return m[1] + String(n) + m[3];
      },
      functionThisObj: function(fn, obj) { return typeof fn === 'function' ? fn.bind(obj) : fn; },
      parseJsRequestHeaders: function(h) {
        if (h == null) return {};
        if (typeof h === 'string') { try { return JSON.parse(h); } catch (e) { return {}; } }
        return h;
      },
      getFile: function(path) {
        var p = String(path);
        return {
          exists: function() { return __legado_fileExists(p); },
          delete: function() { return __legado_deleteFile(p); },
          getName: function() { return p.split('/').pop(); },
          getPath: function() { return p; },
          isDirectory: function() { return false; },
          length: function() { return 0; }
        };
      },
      readFile: function(path) { return __legado_readTxtFile(String(path), null); },
      readTxtFile: function(path, charset) { return __legado_readTxtFile(String(path), charset == null ? null : String(charset)); },
      deleteFile: function(path) { return __legado_deleteFile(String(path)); },
      getTxtInFolder: function(path) { return __legado_txtInFolder(String(path)); },
      cacheFile: function(url, saveTime) { return __legado_cacheFile(String(url), saveTime == null ? null : Number(saveTime)); },
      downloadFile: function(url) { return __legado_downloadFile(String(url), null); },
      getZipStringContent: function(url, path, charset) { return __legado_zipStringContent(String(url), String(path), charset == null ? null : String(charset)); },
      getZipByteArrayContent: function(url, path) { return __legado_strToBytes(__legado_zipStringContent(String(url), String(path), null)); },
      unzipFile: function(path) { return __legado_unzipFile(String(path)); },
      unArchiveFile: function(path) { return __legado_unzipFile(String(path)); },
      getRarStringContent: function(url, path) { __legado_log('getRarStringContent 暂不支持'); return ''; },
      getRarByteArrayContent: function(url, path) { __legado_log('getRarByteArrayContent 暂不支持'); return null; },
      get7zStringContent: function(url, path) { __legado_log('get7zStringContent 暂不支持'); return ''; },
      get7zByteArrayContent: function(url, path) { __legado_log('get7zByteArrayContent 暂不支持'); return null; },
      unrarFile: function(path) { __legado_log('unrarFile 暂不支持'); return ''; },
      un7zFile: function(path) { __legado_log('un7zFile 暂不支持'); return ''; },
      getSource: function() { return typeof source !== 'undefined' ? source : null; },
      getTag: function() { return typeof source !== 'undefined' && source ? (source.bookSourceUrl || '') : ''; },
      sourceConcurrencyKey: function() { return java.getTag(); },
      getSourceNavigationContext: function() { return {}; },
      getBatchContext: function() { return null; },
      cacheContent: function(chapter, content) { return false; },
      refreshBookInfo: function() {},
      refreshBookToc: function() {},
      refreshContent: function() {},
      canOpenSourceUi: function() { return false; },
      getThemeMode: function() { return 'light'; },
      getThemeConfig: function() { return '{}'; },
      getThemeConfigMap: function() { return {}; },
      getReadBookConfig: function() { return '{}'; },
      getReadBookConfigMap: function() { return {}; },
      getVerificationCode: function() { __legado_log('getVerificationCode 暂不支持'); return ''; },
      webView: function(html, url, js) { __legado_log('webView 桥暂不支持同步调用'); return ''; },
      webViewGetSource: function() { __legado_log('webViewGetSource 暂不支持同步调用'); return ''; },
      webViewGetOverrideUrl: function() { __legado_log('webViewGetOverrideUrl 暂不支持同步调用'); return ''; },
      startBrowser: function(url, title) { __legado_log('[startBrowser] ' + String(url)); },
      showBrowser: function(url) { __legado_log('[showBrowser] ' + String(url)); },
      openUrl: function(url) { __legado_log('[openUrl] ' + String(url)); },
      startBrowserAwait: function(url, title, refetch, html) { return java.__request('GET', url, null, null, null); },
      openVideoPlayer: function(url, title) { __legado_log('[openVideoPlayer] ' + String(url)); },
      queryTTF: function() { return null; },
      queryBase64TTF: function() { return null; },
      replaceFont: function(text) { return text; },
      importScript: function(script) { try { eval(String(script)); } catch (e) { __legado_log('importScript error: ' + e); } },
      singleFlight: function(name, fn) {
        if (!this.__singleFlight) this.__singleFlight = {};
        if (!(name in this.__singleFlight)) this.__singleFlight[name] = fn();
        return this.__singleFlight[name];
      },
      lock: function(name, fn) { return fn(); },
      tick: function(name) { if (!this.__ticks) this.__ticks = {}; this.__ticks[name] = (this.__ticks[name] || 0) + 1; return this.__ticks[name]; }
    };
    var cache = {
      get: function(key) { return __legado_cacheGet(String(key)); },
      put: function(key, value, saveTime) { return __legado_cachePut(String(key), String(value), saveTime == null ? null : Number(saveTime)); },
      delete: function(key) { return __legado_cacheDelete(String(key)); }
    };
    function __wrapSource(o) {
      if (!o) return o;
      o.getKey = function() { return o.bookSourceUrl || ''; };
      o.getVariable = function() { return __legado_get('source:' + (o.bookSourceUrl || '')); };
      o.getLoginHeader = function() { return __legado_get('loginHeader:' + (o.bookSourceUrl || '')); };
      o.putLoginHeader = function(v) { return __legado_put('loginHeader:' + (o.bookSourceUrl || ''), v == null ? '' : String(v)); };
      o.getLoginInfo = function() { return __legado_get('loginInfo:' + (o.bookSourceUrl || '')); };
      o.putLoginInfo = function(v) { return __legado_put('loginInfo:' + (o.bookSourceUrl || ''), v == null ? '' : String(v)); };
      return o;
    }
    function __wrapBook(o) {
      if (!o) return o;
      o.getVariable = function() { return ''; };
      o.putVariable = function(k, v) { return __legado_put(String(k), String(v)); };
      return o;
    }
    function __cnToInt(s) {
      if (/^[0-9]+$/.test(s)) return parseInt(s, 10);
      var digits = {'零':0,'一':1,'二':2,'两':2,'三':3,'四':4,'五':5,'六':6,'七':7,'八':8,'九':9};
      var units = {'十':10,'百':100,'千':1000};
      var total = 0, section = 0, number = 0;
      for (var i = 0; i < s.length; i++) {
        var ch = s[i];
        if (ch in digits) { number = digits[ch]; }
        else if (ch in units) { section += (number === 0 ? 1 : number) * units[ch]; number = 0; }
        else if (ch === '万') { total += (section + number) * 10000; section = 0; number = 0; }
        else return NaN;
      }
      return total + section + number;
    }
    """
}
