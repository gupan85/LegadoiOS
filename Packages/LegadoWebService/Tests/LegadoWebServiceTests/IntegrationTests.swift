import Foundation
import Testing
@testable import LegadoWebService
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

/// 本机回环集成测试：真实 `NWListener` HTTP / WebSocket 服务与 URLSession 客户端通信。
/// 仅访问 127.0.0.1 临时端口，不触达外网。
@Suite("回环集成：真实 HTTP 与 WebSocket 服务")
struct IntegrationTests {
    private func makeClient() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config)
    }

    private func request(
        _ url: URL, method: String = "GET", token: String? = "secret-token",
        headers: [String: String] = [:], body: Data? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let token { request.setValue(token, forHTTPHeaderField: "X-Legado-Token") }
        return request
    }

    @Test("真实 HTTP：Web 书架资源、令牌鉴权、上传传书与 MCP 全链路")
    func realHTTP() async throws {
        let uploaded = CapturedBox<String>()
        let env = try await makeTestEnvironment { hooks in
            hooks.onFileUploaded = { url in
                await uploaded.set(url.lastPathComponent)
                return true
            }
        }
        let status = try await env.service.startWeb(port: 0)
        defer { env.service.stopAll() }
        #expect(status.webRunning)
        #expect(status.webPort > 0)
        #expect(status.webSocketRunning)
        #expect(status.webSocketPort > 0)
        // MCP 使用独立端口（默认 1236），测试用临时端口。
        let mcpStatus = try await env.service.startMCP(port: 0)
        #expect(mcpStatus.mcpRunning)
        #expect(mcpStatus.mcpPort > 0)
        let base = "http://127.0.0.1:\(status.webPort)"
        let session = makeClient()
        defer { session.invalidateAndCancel() }

        // 1. 浏览器打开 Web 书架（公开静态资源）
        let (indexData, indexResponse) = try await session.data(for: request(URL(string: base + "/")!, token: nil))
        #expect((indexResponse as? HTTPURLResponse)?.statusCode == 200)
        let html = String(decoding: indexData, as: UTF8.self)
        #expect(html.contains("Web 书架"))
        #expect(html.contains("/assets/app.js"))

        let (jsData, _) = try await session.data(for: request(URL(string: base + "/assets/app.js")!, token: nil))
        #expect(String(decoding: jsData, as: UTF8.self).contains("getBookshelf"))

        // 2. 未带令牌的接口被拒绝；带令牌返回书架
        let (unauthorized, unauthorizedResponse) = try await session.data(for: request(URL(string: base + "/getBookshelf")!, token: nil))
        #expect((unauthorizedResponse as? HTTPURLResponse)?.statusCode == 401)
        #expect(JSONValue.parse(unauthorized)?["isSuccess"]?.boolValue == false)

        let (shelfData, shelfResponse) = try await session.data(for: request(URL(string: base + "/getBookshelf")!))
        #expect((shelfResponse as? HTTPURLResponse)?.statusCode == 200)
        #expect(JSONValue.parse(shelfData)?["isSuccess"]?.boolValue == true)

        // 3. WiFi 传书：multipart 上传 TXT 落盘并触发导入回调
        let boundary = "----LegadoIntegration"
        let uploadBody = multipartBody(boundary: boundary, parts: [
            (name: "fileData", filename: "回环样书.txt", contentType: "text/plain", data: Data("第一章 回环\n正文".utf8))
        ])
        let uploadURL = URL(string: base + "/addLocalBook?fileName=" + ("回环样书.txt".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!))!
        let (uploadData, uploadResponse) = try await session.data(for: request(
            uploadURL, method: "POST", headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"], body: uploadBody
        ))
        #expect((uploadResponse as? HTTPURLResponse)?.statusCode == 200)
        let uploadJSON = JSONValue.parse(uploadData)
        #expect(uploadJSON?["isSuccess"]?.boolValue == true, "\(String(decoding: uploadData, as: UTF8.self))")
        #expect(uploadJSON?["data"]?["fileName"]?.stringValue == "回环样书.txt")
        #expect(uploadJSON?["data"]?["imported"]?.boolValue == true)
        #expect(FileManager.default.fileExists(atPath: env.importDirectory.appendingPathComponent("回环样书.txt").path))
        #expect(await uploaded.get() == "回环样书.txt")

        // 4. MCP：真实 HTTP 上 initialize → tools/list（13 个）→ tools/call → resources/read
        let mcpURL = URL(string: "http://127.0.0.1:\(mcpStatus.mcpPort)/mcp")!
        func mcp(_ payload: [String: JSONValue], token: String? = "secret-token") async throws -> (status: Int, json: JSONValue?) {
            let data = Data(JSONValue.object(payload).encodedString().utf8)
            let (body, response) = try await session.data(for: request(
                mcpURL, method: "POST", token: token, headers: ["Content-Type": "application/json"], body: data
            ))
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, JSONValue.parse(body))
        }

        let noToken = try await mcp(["jsonrpc": "2.0", "id": 1, "method": "ping"], token: nil)
        #expect(noToken.status == 401)

        let initResult = try await mcp([
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-03-26", "capabilities": [:], "clientInfo": ["name": "loopback", "version": "1.0"]]
        ])
        #expect(initResult.status == 200)
        #expect(initResult.json?["result"]?["serverInfo"]?["name"]?.stringValue == "legado")

        let listed = try await mcp(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let tools = listed.json?["result"]?["tools"]?.arrayValue ?? []
        #expect(tools.count == 13)
        #expect(Set(tools.compactMap { $0["name"]?.stringValue }) == Set(MCPToolCatalog.toolNames))

        let listedSources = try await mcp([
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "list_sources", "arguments": [:]]
        ])
        let callResult = listedSources.json?["result"]
        #expect(callResult?["isError"]?.boolValue == false)
        #expect(callResult?["content"]?.arrayValue?.first?["text"]?.stringValue?.hasPrefix("共 0 条") == true)

        let helpRead = try await mcp([
            "jsonrpc": "2.0", "id": 4, "method": "resources/read",
            "params": ["uri": "legado://help/jsHelp.md"]
        ])
        let contents = helpRead.json?["result"]?["contents"]?.arrayValue ?? []
        #expect(contents.count == 1)
        #expect(contents.first?["mimeType"]?.stringValue == "text/markdown")
        #expect((contents.first?["text"]?.stringValue ?? "").isEmpty == false)

        // 5. 停服后端口不再可用
        env.service.stopAll()
        #expect(env.service.status.webRunning == false)
        #expect(env.service.status.mcpRunning == false)
    }

    @Test("真实 WebSocket：连接、消息令牌校验、ping/pong 与 searchBook")
    func realWebSocket() async throws {
        let env = try await makeTestEnvironment(routes: Fixtures.mockRoutes)
        try await env.store.saveBookSource(Fixtures.mockSource())
        let status = try await env.service.startWeb(port: 0)
        defer { env.service.stopAll() }
        let url = URL(string: "ws://127.0.0.1:\(status.webSocketPort)/")!
        // 注意：URLSessionWebSocketTask 使用自定义 connectionProxyDictionary 会立即报 “Socket is not connected”，故用 shared。
        let task = URLSession.shared.webSocketTask(with: url)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }

        func roundTrip(_ text: String) async throws -> JSONValue? {
            try await task.send(.string(text))
            let message = try await task.receive()
            switch message {
            case .string(let reply): return JSONValue.parse(reply)
            case .data(let data): return JSONValue.parse(data)
            @unknown default: return nil
            }
        }

        // 未携带令牌 → 错误；携带令牌 → pong
        let denied = try await roundTrip(#"{"type":"ping"}"#)
        #expect(denied?["type"]?.stringValue == "error")
        #expect(denied?["message"]?.stringValue?.contains("访问令牌") == true)

        let pong = try await roundTrip(#"{"type":"ping","token":"secret-token"}"#)
        #expect(pong?["type"]?.stringValue == "pong")
        #expect((pong?["time"]?.intValue ?? 0) > 0)

        // searchBook 走真实书源 + MockHTTPClient
        let search = try await roundTrip(#"{"type":"searchBook","key":"测试","token":"secret-token"}"#)
        #expect(search?["type"]?.stringValue == "searchResult")
        #expect(search?["sources"]?.intValue == 1)
        #expect(search?["books"]?.arrayValue?.count == 2)
        #expect(search?["books"]?.arrayValue?.first?["name"]?.stringValue == "测试书")

        // 非法消息与未知类型
        let bad = try await roundTrip("not json")
        #expect(bad?["type"]?.stringValue == "error")
        let unknown = try await roundTrip(#"{"type":"nope","token":"secret-token"}"#)
        #expect(unknown?["message"]?.stringValue?.contains("未知消息类型") == true)
    }

    @Test("WebSocket 消息路由：空令牌放行、书源调试、RSS 调试 hook 与错误说明")
    func webSocketRouter() async throws {
        let open = try await makeTestEnvironment(token: "", routes: Fixtures.mockRoutes)
        try await open.store.saveBookSource(Fixtures.mockSource())
        let pong = await open.service.handleWebSocketMessage(#"{"type":"ping"}"#)
        #expect(JSONValue.parse(pong ?? "")?["type"]?.stringValue == "pong")

        let debug = await open.service.handleWebSocketMessage(#"{"tag":"https://mock.test/source","key":"测试"}"#)
        let debugJSON = JSONValue.parse(debug ?? "")
        #expect(debugJSON?["type"]?.stringValue == "debugLog")
        #expect(debugJSON?["timedOut"]?.boolValue == false)
        let lines = debugJSON?["lines"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(lines.contains { $0.contains("[搜索] 命中 2 本") })
        #expect(lines.contains { $0.contains("[完成]") })

        let missingTag = await open.service.handleWebSocketMessage(#"{"tag":"","key":"x"}"#)
        #expect(JSONValue.parse(missingTag ?? "")?["message"]?.stringValue == "参数 tag 不能为空")
        let unknownSource = await open.service.handleWebSocketMessage(#"{"tag":"none","key":"x"}"#)
        #expect(JSONValue.parse(unknownSource ?? "")?["message"]?.stringValue == "书源不存在")

        let noRSSHook = await open.service.handleWebSocketMessage(#"{"rssTag":"https://rss.example/feed","key":"x"}"#)
        #expect(JSONValue.parse(noRSSHook ?? "")?["message"]?.stringValue?.contains("尚未接入") == true)

        let hooked = try await makeTestEnvironment(token: "") { hooks in
            hooks.rssSourceDebug = { sourceUrl, key in ["[RSS] \(sourceUrl) \(key)", "[完成]"] }
        }
        let rss = await hooked.service.handleWebSocketMessage(#"{"rssTag":"https://rss.example/feed","key":"热词"}"#)
        let rssJSON = JSONValue.parse(rss ?? "")
        #expect(rssJSON?["type"]?.stringValue == "debugLog")
        #expect(rssJSON?["lines"]?.arrayValue?.first?.stringValue == "[RSS] https://rss.example/feed 热词")
    }

    @Test("真实 MCP 独立服务：端口与 /mcp 路径")
    func realMCPOnly() async throws {
        let env = try await makeTestEnvironment(token: "mcp-only")
        let status = try await env.service.startMCP(port: 0)
        defer { env.service.stopAll() }
        #expect(status.mcpRunning)
        #expect(status.mcpPort > 0)
        #expect(status.webRunning == false)

        let session = makeClient()
        defer { session.invalidateAndCancel() }
        let url = URL(string: "http://127.0.0.1:\(status.mcpPort)/mcp")!
        let pingBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        let (_, ok) = try await session.data(for: request(url, method: "POST", token: "mcp-only", headers: ["Content-Type": "application/json"], body: pingBody))
        #expect((ok as? HTTPURLResponse)?.statusCode == 200)

        let (_, wrong) = try await session.data(for: request(url, method: "POST", token: "bad", headers: ["Content-Type": "application/json"], body: pingBody))
        #expect((wrong as? HTTPURLResponse)?.statusCode == 401)

        let other = URL(string: "http://127.0.0.1:\(status.mcpPort)/other")!
        let (_, notFound) = try await session.data(for: request(other, method: "POST", token: "mcp-only", headers: ["Content-Type": "application/json"], body: pingBody))
        #expect((notFound as? HTTPURLResponse)?.statusCode == 404)
    }
}
