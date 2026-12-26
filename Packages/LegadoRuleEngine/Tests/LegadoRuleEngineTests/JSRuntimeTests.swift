import Testing
import Foundation
import ZIPFoundation
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

@Suite("JS 运行时与 java.* 桥")
struct JSRuntimeTests {
    private func makeRuntime() async -> (JSRuntime, MockHTTPClient) {
        let client = MockHTTPClient()
        await client.add(urlPrefix: "https://api.test/hello", body: "hello-world")
        await client.add(urlPrefix: "https://api.test/echo?x=1", body: "one")
        await client.add(urlPrefix: "https://api.test/echo?x=2", body: "two")
        await client.add(urlPrefix: "https://api.test/echo", headers: ["Content-Type": "application/json"], body: "{\"code\":200,\"data\":\"ok\"}")
        return (JSRuntime(http: client), client)
    }

    @Test("基础求值与类型转换")
    func basicEvaluate() async {
        let (rt, _) = await makeRuntime()
        #expect(rt.evaluateSync("1 + 2") as? Double == 3)
        #expect(rt.evaluateSync("'a' + 'b'") as? String == "ab")
        #expect(rt.evaluateSync("[1,2,3]") as? [Any] != nil)
        let dict = rt.evaluateSync("({a: 1, b: 'x'})") as? [String: Any]
        #expect(dict?["a"] as? Double == 1)
        #expect(dict?["b"] as? String == "x")
        #expect(rt.evaluateSync("null") == nil)
    }

    @Test("java.ajax 同步调用与 ajaxAll")
    func ajax() async {
        let (rt, client) = await makeRuntime()
        #expect(rt.evaluateSync("java.ajax('https://api.test/hello')") as? String == "hello-world")
        let all = rt.evaluateSync("java.ajaxAll(['https://api.test/echo?x=1', 'https://api.test/echo?x=2'])") as? [Any]
        #expect(all?.compactMap { $0 as? String } == ["one", "two"])
        // 同步等待：断言请求已真实发出
        let count = await client.recordedRequests().count
        #expect(count >= 3)
        // 空地址返回空串
        #expect(rt.evaluateSync("java.ajax('')") as? String == "")
    }

    @Test("java.ajax 请求会带上书源 header 并解析选项")
    func ajaxWithSourceOptions() async {
        let client = MockHTTPClient()
        await client.add(urlPrefix: "https://api.test/post", body: "posted")
        let source = BookSource(bookSourceUrl: "https://api.test", header: "{\"X-From\":\"source\"}")
        let rt = JSRuntime(http: client, source: source, baseUrlProvider: { "https://api.test" })
        let result = rt.evaluateSync("java.ajax('https://api.test/post,{\"method\":\"POST\",\"body\":{\"k\":\"v\"}}')") as? String
        #expect(result == "posted")
        let request = await client.recordedRequests().last
        #expect(request?.httpMethod == "POST")
        #expect(request?.value(forHTTPHeaderField: "X-From") == "source")
        #expect(request?.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(String(data: request?.httpBody ?? Data(), encoding: .utf8) == "k=v")
    }

    @Test("同步 HTTP 桥执行优先级与 userInitiated 的 JS 队列对齐，避免优先级倒置")
    func httpBridgeRunsAtUserInitiatedPriority() async throws {
        let client = PriorityRecordingHTTPClient()
        let rt = JSRuntime(http: client)
        let result = try await Task.detached(priority: .high) {
            try rt.evaluateNormalized("java.ajax('https://api.test/priority')")
        }.value
        #expect(result == "ok")
        #expect(await client.priorities == [TaskPriority.high.rawValue])
    }

    @Test("java.connect 返回带 body/url/code/headers 的对象")
    func connect() async {
        let (rt, _) = await makeRuntime()
        let body = rt.evaluateSync("var r = java.connect('https://api.test/echo'); r.code() + ':' + JSON.parse(r.body()).data") as? String
        #expect(body == "200:ok")
    }

    @Test("编码与哈希：md5/base64/hex")
    func encoding() async {
        let (rt, _) = await makeRuntime()
        #expect(rt.evaluateSync("java.md5Encode('abc')") as? String == "900150983cd24fb0d6963f7d28e17f72")
        #expect(rt.evaluateSync("java.md5Encode16('abc')") as? String == "3cd24fb0d6963f7d")
        #expect(rt.evaluateSync("java.base64Encode('中文abc')") as? String == "5Lit5paHYWJj")
        #expect(rt.evaluateSync("java.base64Decode('5Lit5paHYWJj')") as? String == "中文abc")
        #expect(rt.evaluateSync("java.hexEncodeToString('abc')") as? String == "616263")
        #expect(rt.evaluateSync("java.hexDecodeToString('616263')") as? String == "abc")
    }

    @Test("AES 加解密往返")
    func aes() async {
        let (rt, _) = await makeRuntime()
        let encrypted = rt.evaluateSync("java.aesBase64Encrypt('hello legado', '0123456789abcdef', '0123456789abcdef')") as? String
        #expect(encrypted != nil && encrypted != "hello legado")
        let decrypted = rt.evaluateSync("java.aesBase64Decrypt('\(encrypted ?? "")', '0123456789abcdef', '0123456789abcdef')") as? String
        #expect(decrypted == "hello legado")
    }

    @Test("CryptoJS 4.2.0 已注入并可用")
    func cryptoJS() async {
        let (rt, _) = await makeRuntime()
        #expect(rt.evaluateSync("CryptoJS.MD5('abc').toString()") as? String == "900150983cd24fb0d6963f7d28e17f72")
        let digest = rt.evaluateSync("CryptoJS.SHA256('abc').toString()") as? String
        #expect(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let enc = rt.evaluateSync("CryptoJS.AES.encrypt('secret', '0123456789abcdef').toString()") as? String
        let dec = rt.evaluateSync("CryptoJS.AES.decrypt('\(enc ?? "")', '0123456789abcdef').toString(CryptoJS.enc.Utf8)") as? String
        #expect(dec == "secret")
    }

    @Test("变量：java.put/get 与 JSVariableStore 共享")
    func variables() async {
        let (rt, _) = await makeRuntime()
        rt.evaluateSync("java.put('token', 'abc123')")
        #expect(rt.variables.get("token") == "abc123")
        #expect(rt.evaluateSync("java.get('token')") as? String == "abc123")
        // 与规则求值器共享同一 store
        let rule = AnalyzeRule(jsRuntime: rt, variables: rt.variables)
        #expect(rule.get("token") == "abc123")
        rule.put("fromRule", "xyz")
        #expect(rt.evaluateSync("java.get('fromRule')") as? String == "xyz")
    }

    @Test("缓存：cache.put/get/delete 与 TTL")
    func cache() async throws {
        let (rt, _) = await makeRuntime()
        rt.evaluateSync("cache.put('k', 'v', 60)")
        #expect(rt.evaluateSync("cache.get('k')") as? String == "v")
        rt.evaluateSync("cache.put('short', 'v', 0.05)")
        try? await Task.sleep(for: .milliseconds(120))
        #expect(rt.evaluateSync("cache.get('short')") as? String == "")
        rt.evaluateSync("cache.delete('k')")
        #expect(rt.evaluateSync("cache.get('k')") as? String == "")
    }

    @Test("工具函数：timeFormat/randomUUID/htmlFormat/encodeURI/s2t/t2s/log")
    func helpers() async {
        let (rt, _) = await makeRuntime()
        #expect(rt.evaluateSync("java.timeFormat(0)") as? String != nil)
        let uuid = rt.evaluateSync("java.randomUUID()") as? String ?? ""
        #expect(uuid.count == 36)
        #expect(rt.evaluateSync("java.htmlFormat('<p>a</p><p>b</p>')") as? String == "a\n\nb")
        #expect(rt.evaluateSync("java.encodeURI('a b&c')") as? String == "a%20b%26c")
        #expect(rt.evaluateSync("java.s2t('汉字')") as? String == "漢字")
        #expect(rt.evaluateSync("java.t2s('漢字')") as? String == "汉字")
        rt.evaluateSync("java.log('hello log')")
        #expect(rt.logs.snapshot().contains("hello log"))
    }

    @Test("异常：JS 抛错返回失败而不崩溃")
    func exception() async throws {
        let (rt, _) = await makeRuntime()
        #expect(throws: LegadoError.self) {
            try rt.evaluate("throw new Error('boom')")
        }
        // 抛错后仍可继续求值
        #expect(rt.evaluateSync("1 + 1") as? Double == 2)
    }

    @Test("超时：看门狗中止并重建上下文")
    func timeout() async throws {
        let (rt, _) = await makeRuntime()
        #expect(throws: LegadoError.self) {
            try rt.evaluate("var t = Date.now(); while (Date.now() - t < 500) {}", timeout: 0.1)
        }
        // 旧上下文被标记损坏，后续调用自动重建
        let value = try rt.evaluate("'recovered'", timeout: 2)
        #expect(value as? String == "recovered")
    }

    @Test("jsLib 在上下文初始化时注入并全局可用")
    func jsLib() async {
        let client = MockHTTPClient()
        let source = BookSource(bookSourceUrl: "https://lib.test", jsLib: "function greet(n) { return 'hi ' + n; }")
        let ctx = RuleEngineContext(http: client)
        let rt = ctx.runtime(for: source)
        #expect(rt.evaluateSync("greet('legado')") as? String == "hi legado")
    }

    @Test("RuleEngineContext：同一书源共享运行时与变量，不同书源隔离")
    func contextIsolation() async {
        let ctx = RuleEngineContext(http: MockHTTPClient())
        let a = BookSource(bookSourceUrl: "https://a.test", bookSourceName: "A")
        let b = BookSource(bookSourceUrl: "https://b.test", bookSourceName: "B")
        let rtA1 = ctx.runtime(for: a)
        let rtA2 = ctx.runtime(for: a)
        let rtB = ctx.runtime(for: b)
        #expect(rtA1 === rtA2)
        #expect(rtA1 !== rtB)
        rtA1.evaluateSync("java.put('shared', 'fromA')")
        #expect(rtA2.variables.get("shared") == "fromA")
        #expect(rtB.variables.get("shared") == "")
        ctx.invalidateRuntime(for: a)
        #expect(ctx.runtime(for: a) !== rtA1)
    }

    @Test("RuleEngineContext：运行时缓存有上限并按 LRU 淘汰最久未用项")
    func contextRuntimeCacheIsBounded() {
        let ctx = RuleEngineContext(http: MockHTTPClient())
        let capacity = RuleEngineContext.runtimeCacheCapacity
        var first: JSRuntime?
        for index in 0...capacity {
            let source = BookSource(bookSourceUrl: "https://lru\(index).test", bookSourceName: "S\(index)")
            let runtime = ctx.runtime(for: source)
            if index == 0 { first = runtime }
        }
        #expect(ctx.cachedRuntimeCount == capacity)
        // 最早创建的运行时已被淘汰，重新请求会得到新实例。
        let firstSource = BookSource(bookSourceUrl: "https://lru0.test", bookSourceName: "S0")
        #expect(ctx.runtime(for: firstSource) !== first)
        #expect(ctx.cachedRuntimeCount == capacity)
    }

    @Test("扩展桥：字节数组、GET/POST/HEAD、getCookie、toNumChapter、androidId")
    func extendedBridge() async {
        let client = MockHTTPClient()
        await client.add(urlPrefix: "https://api.test/echo", body: "echo-ok")
        let rt = JSRuntime(http: client, source: BookSource(bookSourceUrl: "https://api.test", bookSourceName: "测试源"))
        // 字节数组往返
        #expect(rt.evaluateSync("java.bytesToStr(java.strToBytes('中文ab'))") as? String == "中文ab")
        #expect(rt.evaluateSync("java.strToBytes('A').join(',')") as? String == "65")
        #expect(rt.evaluateSync("java.hexDecodeToByteArray('4142').join(',')") as? String == "65,66")
        #expect(rt.evaluateSync("java.base64DecodeToByteArray('QUI=').join(',')") as? String == "65,66")
        // get/post/head
        let get = rt.evaluateSync("var r = java.get('https://api.test/echo', {'X-Test':'1'}); r.code() + ':' + r.body()") as? String
        #expect(get == "200:echo-ok")
        let post = rt.evaluateSync("java.post('https://api.test/echo', 'a=1', {'Content-Type':'application/x-www-form-urlencoded'}).body()") as? String
        #expect(post == "echo-ok")
        let requests = await client.recordedRequests()
        #expect(requests.last?.httpMethod == "POST")
        #expect(requests.last?.value(forHTTPHeaderField: "X-Test") == "1" || requests.contains { $0.value(forHTTPHeaderField: "X-Test") == "1" })
        // 其他工具
        #expect(rt.evaluateSync("java.toNumChapter('第十二章 归来')") as? String == "第12章 归来")
        #expect(rt.evaluateSync("java.getTag()") as? String == "https://api.test")
        #expect(rt.evaluateSync("java.getSource().bookSourceName") as? String == "测试源")
        #expect(rt.evaluateSync("java.androidId().length") as? Double == 32)
        #expect(rt.evaluateSync("typeof java.getFile('a.txt').exists === 'function'") as? Bool == true)
        #expect(rt.evaluateSync("typeof java.webView === 'function' && typeof java.startBrowser === 'function'") as? Bool == true)
        #expect(rt.evaluateSync("java.getThemeMode()") as? String == "light")
    }

    @Test("扩展桥：本地文件读写、缓存文件与 zip 内容读取")
    func fileAndZipBridge() async throws {
        let client = MockHTTPClient()
        let rt = JSRuntime(http: client)
        let name = "bridge-\(UUID().uuidString).txt"
        let path = JSRuntime.cacheDirectory().appendingPathComponent(name)
        try "第一行\n第二行".write(to: path, atomically: true, encoding: .utf8)
        #expect(rt.evaluateSync("java.getFile('\(name)').exists()") as? Bool == true)
        #expect(rt.evaluateSync("java.readTxtFile('\(name)')") as? String == "第一行\n第二行")
        #expect(rt.evaluateSync("java.getFile('\(name)').delete()") as? Bool == true)
        #expect(rt.evaluateSync("java.getFile('\(name)').exists()") as? Bool == false)

        // 用 ZIPFoundation 构造一个 zip，验证 getZipStringContent
        let zipURL = JSRuntime.cacheDirectory().appendingPathComponent("bridge-\(UUID().uuidString).zip")
        let archive = try Archive(url: zipURL, accessMode: .create)
        var data = Data("zip-hello".utf8)
        try archive.addEntry(with: "dir/a.txt", type: .file, uncompressedSize: Int64(data.count), provider: { position, size in
            data.subdata(in: Int(position)..<Int(position) + size)
        })
        let zipName = zipURL.lastPathComponent
        #expect(rt.evaluateSync("java.getZipStringContent('\(zipName)', 'dir/a.txt')") as? String == "zip-hello")
        let unzipped = rt.evaluateSync("java.unzipFile('\(zipName)')") as? String
        #expect(unzipped?.contains("unzipped-") == true)
        try? FileManager.default.removeItem(at: zipURL)
    }
}

private actor PriorityRecordingHTTPClient: HTTPClient {
    private(set) var priorities: [UInt8] = []

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        priorities.append(Task.currentPriority.rawValue)
        return HTTPResponse(url: request.url, statusCode: 200, data: Data("ok".utf8))
    }
}
