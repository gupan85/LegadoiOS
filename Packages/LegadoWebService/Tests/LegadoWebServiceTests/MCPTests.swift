import Foundation
import Testing
@testable import LegadoWebService
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

@Suite("MCP 服务（JSON-RPC 2.0 over HTTP）")
struct MCPTests {
    private func rpc(_ env: TestEnvironment, _ method: String, params: JSONValue? = nil, id: JSONValue? = 1, token: String? = "secret-token", host: String = "localhost", extraHeaders: [String: String] = [:]) async -> (response: HTTPServerResponse, json: JSONValue?) {
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { message["params"] = params }
        if let id { message["id"] = id }
        let data = Data(JSONValue.object(message).encodedString().utf8)
        let response = await env.service.handleMCPRequest(makeRequest("POST", "/mcp", token: token, host: host, headers: ["content-type": "application/json"].merging(extraHeaders) { a, _ in a }, body: data))
        return (response, JSONValue.parse(response.body))
    }

    private func callTool(_ env: TestEnvironment, _ name: String, _ arguments: JSONValue = [:]) async -> (text: String, isError: Bool, json: JSONValue?) {
        let result = await rpc(env, "tools/call", params: ["name": .string(name), "arguments": arguments])
        let toolResult = result.json?["result"]
        let text = toolResult?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        let isError = toolResult?["isError"]?.boolValue ?? true
        return (text, isError, result.json)
    }

    // MARK: - 协议

    @Test("initialize 协商协议版本并返回服务能力与会话头")
    func initialize() async throws {
        let env = try await makeTestEnvironment()
        let result = await rpc(env, "initialize", params: [
            "protocolVersion": "2025-03-26",
            "capabilities": [:],
            "clientInfo": ["name": "test-client", "version": "1.0"]
        ])
        #expect(result.response.status == 200)
        #expect(result.json?["jsonrpc"]?.stringValue == "2.0")
        #expect(result.json?["id"]?.intValue == 1)
        let value = result.json?["result"]
        #expect(value?["protocolVersion"]?.stringValue == "2025-03-26")
        #expect(value?["serverInfo"]?["name"]?.stringValue == "legado")
        #expect(value?["serverInfo"]?["version"]?.stringValue == "0.1.0")
        #expect(value?["capabilities"]?["tools"]?["listChanged"]?.boolValue == false)
        #expect(value?["capabilities"]?["resources"] != nil)
        #expect(value?["capabilities"]?["logging"] != nil)
        #expect(result.response.headers["Mcp-Session-Id"]?.isEmpty == false)
        #expect(result.response.headers["MCP-Protocol-Version"] == "2025-03-26")

        let unsupported = await rpc(env, "initialize", params: ["protocolVersion": "1999-01-01"])
        #expect(unsupported.json?["result"]?["protocolVersion"]?.stringValue == "2025-03-26")
        let latest = await rpc(env, "initialize", params: ["protocolVersion": "2025-06-18"])
        #expect(latest.json?["result"]?["protocolVersion"]?.stringValue == "2025-06-18")
    }

    @Test("通知返回 202 空正文；ping 返回空结果")
    func notificationsAndPing() async throws {
        let env = try await makeTestEnvironment()
        let notification = await rpc(env, "notifications/initialized", id: nil)
        #expect(notification.response.status == 202)
        #expect(notification.response.body.isEmpty)

        let ping = await rpc(env, "ping", id: "abc")
        #expect(ping.json?["result"] != nil)
        #expect(ping.json?["id"]?.stringValue == "abc")
    }

    @Test("协议错误：非法 JSON、非对象、未知方法、未知工具、缺参数")
    func protocolErrors() async throws {
        let env = try await makeTestEnvironment()
        let badJSON = await env.service.handleMCPRequest(makeRequest("POST", "/mcp", headers: ["content-type": "application/json"], body: Data("{oops".utf8)))
        #expect(badJSON.status == 400)
        #expect(JSONValue.parse(badJSON.body)?["error"]?["code"]?.intValue == -32700)

        let batch = await env.service.handleMCPRequest(makeRequest("POST", "/mcp", headers: ["content-type": "application/json"], body: Data("[]".utf8)))
        #expect(JSONValue.parse(batch.body)?["error"]?["code"]?.intValue == -32600)

        let noMethod = await rpc(env, "")
        #expect(noMethod.json?["error"]?["code"]?.intValue == -32600)

        let unknown = await rpc(env, "foo/bar", id: 7)
        #expect(unknown.json?["error"]?["code"]?.intValue == -32601)
        #expect(unknown.json?["id"]?.intValue == 7)

        let unknownTool = await rpc(env, "tools/call", params: ["name": "nope", "arguments": [:]])
        #expect(unknownTool.json?["error"]?["code"]?.intValue == -32602)
        #expect(unknownTool.json?["result"] == nil)

        let noToolName = await rpc(env, "tools/call", params: ["arguments": [:]])
        #expect(noToolName.json?["error"]?["code"]?.intValue == -32602)

        let badArgs = await rpc(env, "tools/call", params: ["name": "list_sources", "arguments": "oops"])
        #expect(badArgs.json?["error"]?["code"]?.intValue == -32602)

        let missingResource = await rpc(env, "resources/read", params: ["uri": "legado://help/nope.md"])
        #expect(missingResource.json?["error"]?["code"]?.intValue == -32002)

        let getMethod = await env.service.handleMCPRequest(makeRequest("GET", "/mcp"))
        #expect(getMethod.status == 405)
        let deleteMethod = await env.service.handleMCPRequest(makeRequest("DELETE", "/mcp"))
        #expect(deleteMethod.status == 204)
        let wrongPath = await env.service.handleMCPRequest(makeRequest("POST", "/other", headers: ["content-type": "application/json"], body: Data("{}".utf8)))
        #expect(wrongPath.status == 404)
    }

    @Test("MCP 端点同样受令牌与 Host 防护")
    func mcpSecurity() async throws {
        let env = try await makeTestEnvironment()
        let noToken = await rpc(env, "ping", token: nil)
        #expect(noToken.response.status == 401)
        let wrongToken = await rpc(env, "ping", token: "bad")
        #expect(wrongToken.response.status == 401)
        let badHost = await rpc(env, "ping", host: "evil.example")
        #expect(badHost.response.status == 403)
        let good = await rpc(env, "ping", token: "secret-token", host: "192.168.1.20:1236")
        #expect(good.response.status == 200)
    }

    // MARK: - 工具目录与资源

    @Test("tools/list 返回 13 个工具与输入 Schema")
    func toolsList() async throws {
        let env = try await makeTestEnvironment()
        let result = await rpc(env, "tools/list")
        let tools = result.json?["result"]?["tools"]?.arrayValue ?? []
        #expect(tools.count == 13)
        let names = tools.compactMap { $0["name"]?.stringValue }
        #expect(names == MCPToolCatalog.toolNames)
        #expect(Set(names) == [
            "save_source", "debug_source", "list_sources", "get_source", "delete_sources",
            "get_http_logs", "get_http_log", "set_http_log_recording",
            "get_cookies", "set_cookie", "clear_cookies", "eval_js", "check_source"
        ])
        for tool in tools {
            #expect(tool["description"]?.stringValue?.isEmpty == false)
            #expect(tool["inputSchema"]?["type"]?.stringValue == "object")
            #expect(tool["inputSchema"]?["properties"] != nil)
            #expect(tool["annotations"]?["readOnlyHint"]?.boolValue != nil)
        }
        let evalJS = tools.first { $0["name"]?.stringValue == "eval_js" }
        #expect(evalJS?["inputSchema"]?["required"]?.arrayValue?.first?.stringValue == "js")
        let readOnly = tools.first { $0["name"]?.stringValue == "list_sources" }
        #expect(readOnly?["annotations"]?["readOnlyHint"]?.boolValue == true)
        #expect(readOnly?["annotations"]?["openWorldHint"]?.boolValue == false)
        let check = tools.first { $0["name"]?.stringValue == "check_source" }
        #expect(check?["annotations"]?["openWorldHint"]?.boolValue == true)
    }

    @Test("resources/list 返回 18 篇帮助，resources/read 支持带/不带 .md 后缀")
    func resources() async throws {
        let env = try await makeTestEnvironment()
        let list = await rpc(env, "resources/list")
        let resources = list.json?["result"]?["resources"]?.arrayValue ?? []
        #expect(resources.count == 18)
        #expect(resources.first?["uri"]?.stringValue == "legado://help/appHelp.md")
        #expect(resources.first?["mimeType"]?.stringValue == "text/markdown")
        #expect(resources.allSatisfy { ($0["uri"]?.stringValue ?? "").hasPrefix("legado://help/") })
        #expect(Set(resources.compactMap { $0["name"]?.stringValue }) == Set(WebHelpResources.orderedNames))

        let read = await rpc(env, "resources/read", params: ["uri": "legado://help/jsHelp.md"])
        let contents = read.json?["result"]?["contents"]?.arrayValue ?? []
        #expect(contents.count == 1)
        #expect(contents.first?["uri"]?.stringValue == "legado://help/jsHelp.md")
        #expect(contents.first?["mimeType"]?.stringValue == "text/markdown")
        #expect((contents.first?["text"]?.stringValue ?? "").isEmpty == false)

        let bare = await rpc(env, "resources/read", params: ["uri": "legado://help/ruleHelp"])
        #expect(bare.json?["result"]?["contents"]?.arrayValue?.first?["uri"]?.stringValue == "legado://help/ruleHelp.md")

        let templates = await rpc(env, "resources/templates/list")
        #expect(templates.json?["result"]?["resourceTemplates"]?.arrayValue?.isEmpty == true)

        let setLevel = await rpc(env, "logging/setLevel", params: ["level": "info"])
        #expect(setLevel.json?["result"] != nil)
    }

    // MARK: - 书源工具

    @Test("save_source / list_sources / get_source / delete_sources")
    func sourceTools() async throws {
        let env = try await makeTestEnvironment()
        let source = Fixtures.mockSource()
        let json = String(decoding: try JSONEncoder().encode(source), as: UTF8.self)

        let saved = await callTool(env, "save_source", ["source": .string(json)])
        #expect(!saved.isError, "\(saved.text)")
        #expect(saved.text.contains("已保存：Mock 源"))
        #expect(saved.text.contains("bookSourceUrl: https://mock.test/source"))

        let listed = await callTool(env, "list_sources", [:])
        #expect(!listed.isError)
        #expect(listed.text.hasPrefix("共 1 条"))
        #expect(listed.text.contains("\"isJsSource\" : false"))
        #expect(listed.text.contains("Mock 源"))

        let filtered = await callTool(env, "list_sources", ["search": "不存在"])
        #expect(filtered.text.hasPrefix("共 0 条"))

        let got = await callTool(env, "get_source", ["url": "https://mock.test/source"])
        #expect(!got.isError)
        #expect(got.text.contains("\"bookSourceName\" : \"Mock 源\""))
        let missing = await callTool(env, "get_source", ["url": "none"])
        #expect(missing.isError)
        #expect(missing.text == "未找到书源，请检查书源地址")

        // 修改后重复保存：保留启用、排序、权重、响应时间、分组；内容变化更新时间。
        let old = try await env.store.bookSources().first!
        try await env.store.saveBookSource({
            var copy = old
            copy.enabled = false
            copy.customOrder = 9
            copy.weight = 11
            copy.respondTime = 999
            return copy
        }())
        var changed = source
        changed.enabled = true
        changed.customOrder = 0
        changed.weight = 0
        changed.respondTime = 1
        changed.bookSourceGroup = ""
        changed.bookSourceName = "改名后的源"
        changed.lastUpdateTime = 0
        let changedJSON = String(decoding: try JSONEncoder().encode(changed), as: UTF8.self)
        let resaved = await callTool(env, "save_source", ["source": .string(changedJSON)])
        #expect(!resaved.isError, "\(resaved.text)")
        let merged = try await env.store.bookSources().first!
        #expect(merged.enabled == false)
        #expect(merged.customOrder == 9)
        #expect(merged.weight == 11)
        #expect(merged.respondTime == 999)
        #expect(merged.bookSourceGroup == "测试")
        #expect(merged.bookSourceName == "改名后的源")
        #expect(merged.lastUpdateTime > 0)

        // 内容未变化时保留原更新时间。
        var unchanged = merged
        unchanged.lastUpdateTime = 123456789
        let unchangedJSON = String(decoding: try JSONEncoder().encode(unchanged), as: UTF8.self)
        _ = await callTool(env, "save_source", ["source": .string(unchangedJSON)])
        #expect(try await env.store.bookSources().first?.lastUpdateTime == 123456789)

        // 带 mainJs 的 JSON 必须走 format=js。
        let jsJSON = #"{"bookSourceName":"JS","bookSourceUrl":"https://js.example","mainJs":"function f(){}"}"#
        let rejected = await callTool(env, "save_source", ["source": .string(jsJSON)])
        #expect(rejected.isError)
        #expect(rejected.text.contains("format=js") == true)

        let invalidFormat = await callTool(env, "save_source", ["source": .string(json), "format": "yaml"])
        #expect(invalidFormat.isError)
        #expect(invalidFormat.text == "参数 format 必须为 js 或 json")

        let empty = await callTool(env, "save_source", [:])
        #expect(empty.isError)
        #expect(empty.text == "参数 source 不能为空")

        let deleted = await callTool(env, "delete_sources", ["urls": ["https://mock.test/source", "https://mock.test/source", "none"]])
        #expect(!deleted.isError)
        #expect(deleted.text == "已删除 1 个书源")
        let deletedAgain = await callTool(env, "delete_sources", ["urls": ["https://mock.test/source"]])
        #expect(deletedAgain.text == "未找到可删除的书源")
        let noURLs = await callTool(env, "delete_sources", ["urls": []])
        #expect(noURLs.isError)
        #expect(noURLs.text == "参数 urls 不能为空")
    }

    @Test("save_source format=js 通过注入的导入器保存")
    func saveSourceJS() async throws {
        let env = try await makeTestEnvironment { hooks in
            hooks.jsSourceImporter = { script in
                #expect(script.contains("bookSourceUrl"))
                return BookSource(bookSourceUrl: "https://js.example/s", bookSourceName: "JS 单文件", mainJs: "var a = 1")
            }
        }
        let saved = await callTool(env, "save_source", ["source": "// script\nbookSourceUrl = 'x'", "format": "js"])
        #expect(!saved.isError, "\(saved.text)")
        #expect(saved.text.contains("已保存：JS 单文件"))
        #expect(try await env.store.bookSources().first?.isJsSource == true)

        let noHook = try await makeTestEnvironment()
        let failed = await callTool(noHook, "save_source", ["source": "var a = 1"])
        #expect(failed.isError)
        #expect(failed.text.contains("尚未接入") == true)
    }

    @Test("debug_source 返回逐步日志；缺少书源与空参数返回错误")
    func debugTool() async throws {
        let env = try await makeTestEnvironment(routes: Fixtures.mockRoutes)
        try await env.store.saveBookSource(Fixtures.mockSource())

        let run = await callTool(env, "debug_source", ["url": "https://mock.test/source", "key": "测试"])
        #expect(!run.isError, "\(run.text)")
        #expect(run.text.contains("[搜索] 关键词：测试"))
        #expect(run.text.contains("命中 2 本"))
        #expect(run.text.contains("[详情] 书名：测试书"))
        #expect(run.text.contains("[目录] 共 2 章"))
        #expect(run.text.contains("[正文] 共"))
        #expect(run.text.contains("[完成]"))

        let direct = await callTool(env, "debug_source", ["url": "https://mock.test/source", "key": "::https://mock.test/book/1"])
        #expect(!direct.isError, "\(direct.text)")
        #expect(direct.text.contains("直接解析 URL"))

        let missing = await callTool(env, "debug_source", ["url": "none", "key": "x"])
        #expect(missing.isError)
        #expect(missing.text == "未找到书源，请检查书源地址")
        let emptyKey = await callTool(env, "debug_source", ["url": "https://mock.test/source"])
        #expect(emptyKey.isError)
        #expect(emptyKey.text == "参数 key 不能为空")
    }

    @Test("check_source 批量校验返回汇总并持久化状态")
    func checkTool() async throws {
        let env = try await makeTestEnvironment(routes: Fixtures.mockRoutes)
        let source = Fixtures.mockSource()
        try await env.store.saveBookSource(source)
        let result = await callTool(env, "check_source", ["urls": ["https://mock.test/source"]])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.contains("通过 1/1:"))
        #expect(result.text.contains("[通过] Mock 源(https://mock.test/source)"))
        #expect(result.text.contains("失败 0/1:"))
        #expect(result.text.contains("未完成 0/1:"))
        let states = try await WebStore.checkStates(store: env.store)
        #expect(states.count == 1)
        #expect(states.first?.status == .passed)

        let unknown = await callTool(env, "check_source", ["urls": ["https://unknown"]])
        #expect(unknown.isError)
        #expect(unknown.text == "未找到书源：https://unknown")

        let empty = await callTool(env, "check_source", ["urls": []])
        #expect(empty.isError)
        #expect(empty.text == "参数 urls 不能为空")

        let tooMany = (0..<51).map { JSONValue.string("https://s\($0)") }
        let over = await callTool(env, "check_source", ["urls": .array(tooMany)])
        #expect(over.isError)
        #expect(over.text == "单批最多校验 50 个书源")
    }

    // MARK: - eval_js

    @Test("eval_js 返回求值结果、日志与书源绑定")
    func evalJSTool() async throws {
        let env = try await makeTestEnvironment()
        let simple = await callTool(env, "eval_js", ["js": "1 + 2"])
        #expect(!simple.isError, "\(simple.text)")
        #expect(simple.text.contains("-- 结果 --\n3"))
        #expect(simple.text.contains("耗时"))

        let withLog = await callTool(env, "eval_js", ["js": "java.log('hello-log'); 'ok'"])
        #expect(!withLog.isError, "\(withLog.text)")
        #expect(withLog.text.contains("-- 结果 --\nok"))
        #expect(withLog.text.contains("-- 日志 --"))
        #expect(withLog.text.contains("hello-log"))

        let nullResult = await callTool(env, "eval_js", ["js": "null"])
        #expect(nullResult.text.contains("-- 结果 --\nnull"))

        let error = await callTool(env, "eval_js", ["js": "throw new Error('boom')"])
        #expect(error.isError)
        #expect(error.text.contains("-- 错误 --"))
        #expect(error.text.contains("boom"))

        let empty = await callTool(env, "eval_js", ["js": "   "])
        #expect(empty.isError)
        #expect(empty.text == "参数 js 不能为空")

        try await env.store.saveBookSource(Fixtures.mockSource())
        let bound = await callTool(env, "eval_js", ["js": "String(source.bookSourceUrl)", "url": "https://mock.test/source"])
        #expect(!bound.isError, "\(bound.text)")
        #expect(bound.text.contains("https://mock.test/source"))

        let missing = await callTool(env, "eval_js", ["js": "1", "url": "none"])
        #expect(missing.isError)
        #expect(missing.text == "未找到书源，请检查书源地址")
    }

    // MARK: - HTTP 日志工具

    @Test("get_http_logs / get_http_log / set_http_log_recording")
    func httpLogTools() async throws {
        let recorded = CapturedBox<Bool>()
        let env = try await makeTestEnvironment { hooks in
            hooks.setHTTPLogRecording = { enabled in await recorded.set(enabled) }
        }
        for index in 0..<2 {
            await env.logStore.record(HTTPLogEntry(
                date: Date(timeIntervalSince1970: Double(1_700_000_000 + index)), method: "POST", url: "https://e.com/\(index)",
                statusCode: 201, durationMilliseconds: 5,
                requestHeaders: ["Cookie": "sid=1"], requestBody: #"{"token":"secret"}"#,
                responseHeaders: ["Content-Type": "application/json"], responseBody: #"{"ok":true}"#
            ))
        }
        let logs = await callTool(env, "get_http_logs", [:])
        #expect(!logs.isError, "\(logs.text)")
        #expect(logs.text.contains("HTTP 日志记录未开启；以下为关闭前保留的记录："))
        #expect(logs.text.contains("#1 "))
        #expect(logs.text.contains("#2 "))
        #expect(logs.text.contains("POST https://e.com/0 -> 201 5ms"))

        let detail = await callTool(env, "get_http_log", ["id": 2])
        #expect(!detail.isError, "\(detail.text)")
        #expect(detail.text.contains("-- 请求头 --"))
        #expect(detail.text.contains("Cookie: ••••••"))
        #expect(!detail.text.contains("secret"))
        #expect(detail.text.contains("••••••"))
        #expect(detail.text.contains("-- 响应正文 --"))
        #expect(detail.text.contains(#"{"ok":true}"#))

        let missingLog = await callTool(env, "get_http_log", ["id": 99])
        #expect(missingLog.isError)
        #expect(missingLog.text == "未找到 HTTP 记录 #99")
        let noID = await callTool(env, "get_http_log", [:])
        #expect(noID.isError)
        #expect(noID.text == "参数 id 不能为空")

        let on = await callTool(env, "set_http_log_recording", ["enabled": true])
        #expect(!on.isError)
        #expect(on.text == "HTTP 日志记录已开启")
        #expect(await recorded.get() == true)
        #expect(env.service.isHTTPLogRecordingEnabled)
        let logsOn = await callTool(env, "get_http_logs", ["limit": 1])
        #expect(logsOn.text.hasPrefix("最新 1 条："))
        #expect(logsOn.text.contains("#2 "))

        let off = await callTool(env, "set_http_log_recording", ["enabled": false])
        #expect(off.text == "HTTP 日志记录已关闭")
        #expect(await recorded.get() == false)

        let bad = await callTool(env, "set_http_log_recording", [:])
        #expect(bad.isError)
        #expect(bad.text == "参数 enabled 必须为布尔值")
    }

    // MARK: - Cookie 工具

    @Test("set_cookie / get_cookies / clear_cookies 合并与清理")
    func cookieTools() async throws {
        let env = try await makeTestEnvironment()
        let empty = await callTool(env, "get_cookies", ["url": "https://www.example.com/book"])
        #expect(!empty.isError)
        #expect(empty.text == "（该域名没有 Cookie）")

        let set1 = await callTool(env, "set_cookie", ["url": "https://www.example.com/a", "cookie": "a=1; b=2"])
        #expect(!set1.isError, "\(set1.text)")
        #expect(set1.text == "Cookie 已写入持久层")
        let set2 = await callTool(env, "set_cookie", ["url": "https://m.example.com/b", "cookie": "b=3; c=4"])
        #expect(!set2.isError, "\(set2.text)")

        let got = await callTool(env, "get_cookies", ["url": "https://other.example.com/x"])
        #expect(!got.isError)
        #expect(got.text == "a=1; b=3; c=4")

        let invalid = await callTool(env, "set_cookie", ["url": "https://www.example.com", "cookie": "broken"])
        #expect(invalid.isError)
        #expect(invalid.text.contains("name=value") == true)
        let emptyCookie = await callTool(env, "set_cookie", ["url": "https://www.example.com"])
        #expect(emptyCookie.isError)
        #expect(emptyCookie.text == "参数 cookie 不能为空")
        let noURL = await callTool(env, "get_cookies", [:])
        #expect(noURL.isError)
        #expect(noURL.text == "参数 url 不能为空")

        let cleared = await callTool(env, "clear_cookies", ["url": "example.com"])
        #expect(!cleared.isError)
        #expect(cleared.text == "Cookie 已清除")
        let after = await callTool(env, "get_cookies", ["url": "https://www.example.com"])
        #expect(after.text == "（该域名没有 Cookie）")
        let records = try await WebStore.cookies(store: env.store)
        #expect(records.isEmpty)
    }
}
