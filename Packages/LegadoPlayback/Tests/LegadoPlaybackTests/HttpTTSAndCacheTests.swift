import Testing
import Foundation
@testable import LegadoPlayback
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

@Suite("HTTP TTS 请求构建与音频缓存")
struct HttpTTSAndCacheTests {

    private func mockHTTP() -> MockHTTPClient { MockHTTPClient() }

    @Test("GET 模板：speakText 双重编码与 speakSpeed 表达式")
    func getTemplateRequest() throws {
        let engine = HttpTTS(
            id: 1, name: "模板", url: "https://tts.example/stream?text={{java.encodeURI(java.encodeURI(speakText))}}&speed={{(speakSpeed + 5) / 10 + 4}}"
        )
        let request = try HttpTTSRequestBuilder.makeRequest(
            engine: engine, speakText: "hi there", speakSpeed: 5, http: mockHTTP()
        )
        #expect(request.method == "GET")
        #expect(request.url.absoluteString == "https://tts.example/stream?text=hi%2520there&speed=5")
        #expect(request.body == nil)
    }

    @Test("POST 与 ,{json} 选项：method/body/headers")
    func postWithOptions() throws {
        let raw = """
        https://tts.example/api,{
          "method": "POST",
          "body": "text={{speakText}}&rate={{speakSpeed}}",
          "headers": {"X-Token": "abc"}
        }
        """
        let engine = HttpTTS(id: 2, name: "post", url: raw)
        let request = try HttpTTSRequestBuilder.makeRequest(
            engine: engine, speakText: "你好", speakSpeed: 5, http: mockHTTP()
        )
        #expect(request.method == "POST")
        #expect(request.headers["X-Token"] == "abc")
        #expect(String(data: try #require(request.body), encoding: .utf8) == "text=你好&rate=5")
    }

    @Test("@js 顶层改写与 jsLib 函数")
    func jsTopLevelAndJsLib() throws {
        let engine = HttpTTS(
            id: 3, name: "js", url: "@js:makeTtsUrl(speakText, speakSpeed);",
            jsLib: "function makeTtsUrl(t, s) { return 'https://tts.example/js?t=' + java.encodeURI(t) + '&s=' + s; }"
        )
        let request = try HttpTTSRequestBuilder.makeRequest(
            engine: engine, speakText: "你好", speakSpeed: 7, http: mockHTTP()
        )
        let string = request.url.absoluteString
        #expect(string.contains("https://tts.example/js"))
        #expect(string.contains("s=7"))
        #expect(string.contains("%E4%BD%A0%E5%A5%BD"))
    }

    @Test("登录信息与登录头参与模板求值与请求头")
    func loginInfoAndHeaders() throws {
        let engine = HttpTTS(
            id: 4, name: "login",
            url: "https://tts.example/login?token={{source.getLoginInfoMap().token}}&style={{source.getLoginInfoMap()['style']}}&h={{source.getHeaderMap()['X-Login']}}",
            header: "{\"A\":\"1\"}",
            headerMap: ["B": "2"],
            loginInfo: "{\"token\":\"tk-1\",\"style\":\"calm\"}",
            loginHeader: "{\"X-Login\":\"lh\",\"X-Extra\":\"1\"}"
        )
        let request = try HttpTTSRequestBuilder.makeRequest(
            engine: engine, speakText: "开", speakSpeed: 5, http: mockHTTP()
        )
        let string = request.url.absoluteString
        #expect(string.contains("token=tk-1"))
        #expect(string.contains("style=calm"))
        #expect(string.contains("h=lh"))
        #expect(request.headers["A"] == "1")
        #expect(request.headers["B"] == "2")
        #expect(request.headers["X-Login"] == "lh")
        #expect(request.headers["X-Extra"] == "1")
    }

    @Test("请求头合并顺序：引擎 header → headerMap → loginHeader → 选项 headers")
    func headerMergeOrder() throws {
        let raw = """
        https://tts.example/h,{
          "headers": {"A": "9", "E": "4"}
        }
        """
        let engine = HttpTTS(
            id: 5, name: "headers", url: raw,
            header: "{\"A\":\"1\",\"B\":\"1\"}",
            headerMap: ["B": "2", "C": "2"],
            loginHeader: "{\"C\":\"3\",\"D\":\"3\"}"
        )
        let request = try HttpTTSRequestBuilder.makeRequest(
            engine: engine, speakText: "x", speakSpeed: 5, http: mockHTTP()
        )
        #expect(request.headers["A"] == "9")
        #expect(request.headers["B"] == "2")
        #expect(request.headers["C"] == "3")
        #expect(request.headers["D"] == "3")
        #expect(request.headers["E"] == "4")
    }

    @Test("空地址与解析辅助")
    func validationAndParsing() {
        #expect(throws: HttpTTSRequestError.emptyURL) {
            _ = try HttpTTSRequestBuilder.makeRequest(
                engine: HttpTTS(id: 6, name: "empty", url: "  "),
                speakText: "x", speakSpeed: 5, http: mockHTTP()
            )
        }
        let headers = HttpTTSRequestBuilder.parseHeaderJSON("{\"N\": 1, \"S\": \"v\"}")
        #expect(headers["N"] == "1")
        #expect(headers["S"] == "v")
        #expect(HttpTTSRequestBuilder.parseHeaderJSON("not json").isEmpty)
        #expect(HTTPTTSEngine.speakSpeed(for: 1.0) == 5)
        #expect(HTTPTTSEngine.speakSpeed(for: 0.5) == 0)
        #expect(HTTPTTSEngine.speakSpeed(for: 1.5) == 10)
        #expect(HTTPTTSEngine.speakSpeed(for: 2.0) == 15)
        #expect(HTTPTTSEngine.playbackRate(forSpeakSpeed: 5) == 1.0)
        #expect(HTTPTTSEngine.playbackRate(forSpeakSpeed: 10) == 1.5)
        #expect(HTTPTTSEngine.playbackRate(forSpeakSpeed: 15) == 2.0)
    }

    // MARK: Audio cache

    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-playback-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func wavData(size: Int = 512) -> Data {
        var data = Data("RIFF".utf8)
        data.append(Data(repeating: 0x20, count: max(0, size - 4)))
        return data
    }

    private func httpResponse(data: Data, contentType: String) -> HTTPResponse {
        HTTPResponse(
            url: URL(string: "https://tts.example/audio")!, statusCode: 200,
            headers: ["Content-Type": contentType], data: data
        )
    }

    @Test("音频校验：魔数、错误页与空数据")
    func audioValidation() async throws {
        let dir = try makeDirectory()
        let cache = AudioCacheService(directory: dir) { _ in throw LegadoError.network("no network") }
        let wav = wavData()
        #expect(await cache.validate(data: wav, expectedContentType: "audio/wav", responseContentType: "audio/wav"))
        #expect(await cache.validate(data: Data("ID3\u{04}".utf8) + Data(count: 32), expectedContentType: "audio/mpeg", responseContentType: nil))
        #expect(!(await cache.validate(data: Data("<html>error</html>".utf8), expectedContentType: "audio/mpeg", responseContentType: "text/html")))
        #expect(!(await cache.validate(data: Data("{\"code\":500}".utf8), expectedContentType: "audio/mpeg", responseContentType: "application/json")))
        #expect(!(await cache.validate(data: Data(), expectedContentType: "audio/mpeg", responseContentType: "audio/mpeg")))
        #expect(!(await cache.validate(data: wav, expectedContentType: nil, responseContentType: "text/html")))
        #expect(AudioCacheService.fileName(engineID: 1, text: "你好", contentType: "audio/mpeg").hasSuffix(".mp3"))
        #expect(AudioCacheService.fileName(engineID: 1, text: "你好", contentType: "audio/wav").hasSuffix(".wav"))
        #expect(AudioCacheService.fileName(engineID: 1, text: "你好", contentType: nil).hasSuffix(".audio"))
        #expect(AudioCacheService.fileName(engineID: 1, text: "你好", contentType: nil)
            != AudioCacheService.fileName(engineID: 1, text: "你好。", contentType: nil))
    }

    @Test("下载缓存命中、断网仍可回放")
    func cacheHitAndOfflineReplay() async throws {
        let dir = try makeDirectory()
        let wav = wavData()
        let mock = MockHTTPClient()
        await mock.add(handler: { request in
            HTTPResponse(url: request.url ?? URL(string: "https://tts.example/audio")!, statusCode: 200, headers: ["Content-Type": "audio/wav"], data: wav)
        })
        let request = HTTPRequest(url: URL(string: "https://tts.example/audio")!)
        let cache = AudioCacheService(directory: dir) { request in try await mock.send(request) }
        let first = try await cache.loadOrFetch(engineID: 1, text: "第一句。", request: request, contentType: "audio/wav")
        #expect(!first.fromCache)
        #expect(first.data == wav)
        #expect(first.fileURL != nil)
        #expect(await mock.recordedRequests().count == 1)

        let second = try await cache.loadOrFetch(engineID: 1, text: "第一句。", request: request, contentType: "audio/wav")
        #expect(second.fromCache)
        #expect(second.data == wav)
        #expect(await mock.recordedRequests().count == 1)
        #expect(await cache.totalBytes() == Int64(wav.count))

        // 断网：换一个总是失败的 loader，缓存仍可回放
        let offline = AudioCacheService(directory: dir) { _ in throw LegadoError.network("offline") }
        let replay = try await offline.loadOrFetch(engineID: 1, text: "第一句。", request: request, contentType: "audio/wav")
        #expect(replay.fromCache)
        #expect(replay.data == wav)

        await offline.clear()
        #expect(await offline.cachedFileCount() == 0)
        #expect(await offline.totalBytes() == 0)
    }

    @Test("缓存损坏自动清除并回源")
    func corruptedCacheRefetches() async throws {
        let dir = try makeDirectory()
        let wav = wavData()
        let mock = MockHTTPClient()
        await mock.add(handler: { request in
            HTTPResponse(url: request.url ?? URL(string: "https://tts.example/audio")!, statusCode: 200, headers: ["Content-Type": "audio/wav"], data: wav)
        })
        let request = HTTPRequest(url: URL(string: "https://tts.example/audio")!)
        let cache = AudioCacheService(directory: dir) { request in try await mock.send(request) }
        let url = cache.fileURL(engineID: 2, text: "损坏", contentType: "audio/wav")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("<html>bad</html>".utf8).write(to: url)
        #expect(!(await cache.isCacheValid(engineID: 2, text: "损坏", contentType: "audio/wav")))

        // 重新写入损坏缓存后走 loadOrFetch 自动回源
        try Data("<html>bad</html>".utf8).write(to: url)
        let result = try await cache.loadOrFetch(engineID: 2, text: "损坏", request: request, contentType: "audio/wav")
        #expect(!result.fromCache)
        #expect(result.data == wav)
        #expect(await mock.recordedRequests().count == 1)
        #expect(await cache.isCacheValid(engineID: 2, text: "损坏", contentType: "audio/wav"))
    }

    @Test("流式模式不落缓存每次回源；无效音频抛错合并并发请求")
    func streamModeAndInvalidResponse() async throws {
        let dir = try makeDirectory()
        let wav = wavData()
        let mock = MockHTTPClient()
        await mock.add(handler: { request in
            try await Task.sleep(for: .milliseconds(40))
            return HTTPResponse(url: request.url ?? URL(string: "https://tts.example/audio")!, statusCode: 200, headers: ["Content-Type": "audio/wav"], data: wav)
        })
        let request = HTTPRequest(url: URL(string: "https://tts.example/audio")!)
        let cache = AudioCacheService(directory: dir) { request in try await mock.send(request) }
        let stream1 = try await cache.loadOrFetch(engineID: 3, text: "流式", request: request, contentType: "audio/wav", useCache: false)
        let stream2 = try await cache.loadOrFetch(engineID: 3, text: "流式", request: request, contentType: "audio/wav", useCache: false)
        #expect(!stream1.fromCache && !stream2.fromCache)
        #expect(stream1.fileURL == nil)
        #expect(await mock.recordedRequests().count == 2)
        #expect(!FileManager.default.fileExists(atPath: cache.fileURL(engineID: 3, text: "流式", contentType: "audio/wav").path))

        // 并发下载合并为一次请求
        async let a = cache.loadOrFetch(engineID: 4, text: "并发", request: request, contentType: "audio/wav")
        async let b = cache.loadOrFetch(engineID: 4, text: "并发", request: request, contentType: "audio/wav")
        let results = try await [a, b]
        #expect(results.count == 2)
        #expect(await mock.recordedRequests().count == 3)

        // 返回 HTML 错误页 → 无效音频
        let badMock = MockHTTPClient()
        await badMock.add(handler: { request in
            HTTPResponse(url: request.url ?? URL(string: "https://tts.example/audio")!, statusCode: 200, headers: ["Content-Type": "text/html"], data: Data("<html>err</html>".utf8))
        })
        let badCache = AudioCacheService(directory: dir) { request in try await badMock.send(request) }
        var threw = false
        do {
            _ = try await badCache.loadOrFetch(engineID: 5, text: "错误", request: request, contentType: "audio/mpeg")
        } catch let error as AudioCacheError {
            threw = true
            #expect(error == .invalidAudio("响应头 text/html"))
        }
        #expect(threw)
    }
}
