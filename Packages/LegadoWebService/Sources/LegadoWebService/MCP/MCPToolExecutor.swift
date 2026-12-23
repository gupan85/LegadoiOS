import Foundation
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

/// 单个 MCP 工具的调用结果（`content: [{type: text}]` + `isError`）。
public struct MCPToolResult: Sendable, Equatable {
    public let text: String
    public let isError: Bool

    public static func ok(_ text: String) -> MCPToolResult { MCPToolResult(text: text, isError: false) }
    public static func error(_ text: String) -> MCPToolResult { MCPToolResult(text: text, isError: true) }

    public var jsonValue: JSONValue {
        [
            "content": [["type": "text", "text": .string(text)]],
            "isError": .bool(isError)
        ]
    }
}

/// 13 个 MCP 工具的执行器（对齐 Android `McpToolServer` 语义）。
struct MCPToolExecutor: Sendable {
    let service: LegadoWebService
    static let maxSourceBytes = 1024 * 1024

    func call(name: String, arguments: JSONValue?) async -> MCPToolResult {
        guard MCPToolCatalog.tool(named: name) != nil else {
            return .error("未知工具：\(name)")
        }
        let args = arguments?.objectValue
        do {
            switch name {
            case "save_source": return try await saveSource(args)
            case "debug_source": return try await debugSource(args)
            case "list_sources": return try await listSources(args)
            case "get_source": return try await getSource(args)
            case "delete_sources": return try await deleteSources(args)
            case "get_http_logs": return try await getHTTPLogs(args)
            case "get_http_log": return try await getHTTPLog(args)
            case "set_http_log_recording": return try await setHTTPLogRecording(args)
            case "get_cookies": return try await getCookies(args)
            case "set_cookie": return try await setCookie(args)
            case "clear_cookies": return try await clearCookies(args)
            case "eval_js": return try await evalJS(args)
            case "check_source": return try await checkSource(args)
            default: return .error("未知工具：\(name)")
            }
        } catch {
            return .error(WebDecoding.errorMessage(error))
        }
    }

    // MARK: - save_source

    private func saveSource(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        guard let raw = args?["source"]?.stringValue else {
            return .error("参数 source 不能为空")
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .error("参数 source 不能为空") }
        let format = args?["format"]?.stringValue?.lowercased() ?? MCPFormat.detectFormat(text)
        switch format {
        case "js":
            guard let importer = service.hooks.jsSourceImporter else {
                return .error("JS 单文件书源导入尚未接入（需 App 注入 jsSourceImporter）")
            }
            let saved = try await importer(text)
            try await service.store.saveBookSource(saved)
            service.ruleContext.invalidateRuntime(for: saved)
            await service.notifyChange(.bookSources)
            return .ok("已保存：\(saved.bookSourceName)\nbookSourceUrl: \(saved.bookSourceUrl)")
        case "json":
            let saved = try await saveDeclarative(text)
            return .ok("已保存：\(saved.bookSourceName)\nbookSourceUrl: \(saved.bookSourceUrl)")
        default:
            return .error("参数 format 必须为 js 或 json")
        }
    }

    /// 解析并保存声明式书源：保留旧源的启用、发现开关、排序、权重、响应时间与未声明时的原分组。
    func saveDeclarative(_ text: String) async throws -> BookSource {
        guard text.utf8.count <= Self.maxSourceBytes else {
            throw WebRouteFailure("书源 JSON 不能超过 1 MiB")
        }
        var trimmed = text
        while let first = trimmed.unicodeScalars.first, first.value == 0xFEFF || CharacterSet.whitespacesAndNewlines.contains(first) {
            trimmed.removeFirst()
        }
        guard let source = WebDecoding.decode(BookSource.self, from: trimmed) else {
            throw WebRouteFailure("书源 JSON 解析失败")
        }
        guard !source.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WebRouteFailure("源名称和 URL 不能为空")
        }
        guard source.mainJs?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true else {
            throw WebRouteFailure("带 mainJs 的书源必须使用 format=js 提交脚本原文")
        }
        var incoming = source
        incoming.mainJs = nil
        let old = try await service.store.bookSources().first { $0.bookSourceUrl == incoming.bookSourceUrl }
        if let old {
            incoming.enabled = old.enabled
            incoming.enabledExplore = old.enabledExplore
            incoming.customOrder = old.customOrder
            incoming.weight = old.weight
            incoming.respondTime = old.respondTime
            if (incoming.bookSourceGroup ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                incoming.bookSourceGroup = old.bookSourceGroup
            }
            if Self.contentSignature(incoming) == Self.contentSignature(old) {
                // 内容未变化：保留提交的更新时间，未提供时回退为原记录。
                if incoming.lastUpdateTime == 0 { incoming.lastUpdateTime = old.lastUpdateTime }
            } else {
                incoming.lastUpdateTime = Int64(Date().timeIntervalSince1970 * 1000)
            }
        } else if incoming.lastUpdateTime == 0 {
            incoming.lastUpdateTime = Int64(Date().timeIntervalSince1970 * 1000)
        }
        try await service.store.saveBookSource(incoming)
        service.ruleContext.invalidateRuntime(for: incoming)
        await service.notifyChange(.bookSources)
        return incoming
    }

    static func contentSignature(_ source: BookSource) -> String {
        var copy = source
        copy.lastUpdateTime = 0
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(copy)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    // MARK: - debug_source

    private func debugSource(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        guard let url = args?["url"]?.stringValue, !url.isEmpty else { return .error("参数 url 不能为空") }
        guard let key = args?["key"]?.stringValue, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .error("参数 key 不能为空")
        }
        let timeoutSec = min(max(args?["timeoutSec"]?.intValue ?? 120, 10), 600)
        guard let source = try await service.store.bookSources().first(where: { $0.bookSourceUrl == url }) else {
            return .error("未找到书源，请检查书源地址")
        }
        guard await service.debugGate.acquire() else {
            return .error("调试通道占用中，请稍后重试")
        }
        let run = await SourceDebugRunner.run(
            webBook: service.webBook, source: source, key: key, timeout: TimeInterval(timeoutSec)
        )
        await service.debugGate.release()
        let body = MCPFormat.truncate(run.text.isEmpty ? "（调试无输出）" : run.text)
        if run.timedOut {
            return .ok("\(body)\n\n[调试超时 \(timeoutSec)s，以上为已收到的部分日志]")
        }
        return .ok(body)
    }

    // MARK: - list/get/delete sources

    private func listSources(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        let search = args?["search"]?.stringValue
        let sources = try await service.store.bookSources()
        let summaries = MCPFormat.summarizeSources(sources, search: search)
        return .ok("共 \(summaries.count) 条\n\(MCPFormat.truncate(MCPFormat.prettyJSON(summaries)))")
    }

    private func getSource(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        guard let url = args?["url"]?.stringValue, !url.isEmpty else { return .error("参数 url 不能为空") }
        guard let source = try await service.store.bookSources().first(where: { $0.bookSourceUrl == url }) else {
            return .error("未找到书源，请检查书源地址")
        }
        return .ok(MCPFormat.truncate(MCPFormat.prettyJSON(source), limit: 200_000))
    }

    private func deleteSources(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        let urls = Self.stringList(args?["urls"])
        guard !urls.isEmpty else { return .error("参数 urls 不能为空") }
        let all = try await service.store.bookSources()
        let existing = all.filter { urls.contains($0.bookSourceUrl) }
        guard !existing.isEmpty else { return .ok("未找到可删除的书源") }
        try await service.store.deleteBookSources(existing.map(\.bookSourceUrl))
        for source in existing { service.ruleContext.invalidateRuntime(for: source) }
        await service.notifyChange(.bookSources)
        return .ok("已删除 \(existing.count) 个书源")
    }

    // MARK: - HTTP logs

    private func getHTTPLogs(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        let requested = args?["limit"]?.intValue ?? HTTPLogStore.maxEntries
        let limit = min(max(requested, 1), HTTPLogStore.maxEntries)
        let entries = await service.httpLogs.all()
        let catalog = await service.httpLogCatalog.catalog(entries)
        let latest = Array(catalog.suffix(limit))
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let lines = latest.map { pair -> String in
            let time = formatter.string(from: pair.entry.date)
            return "#\(pair.id) \(time) \(pair.entry.method) \(pair.entry.url) -> \(pair.entry.statusCode) \(pair.entry.durationMilliseconds)ms"
        }
        let recording = service.isHTTPLogRecordingEnabled
        let header = recording ? "最新 \(lines.count) 条：" : "HTTP 日志记录未开启；以下为关闭前保留的记录："
        return .ok("\(header)\n\(lines.isEmpty ? "（空）" : lines.joined(separator: "\n"))")
    }

    private func getHTTPLog(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        guard let id = args?["id"]?.intValue else { return .error("参数 id 不能为空") }
        _ = await service.httpLogCatalog.catalog(await service.httpLogs.all())
        guard let entry = await service.httpLogCatalog.entry(id: Int64(id)) else {
            return .error("未找到 HTTP 记录 #\(id)")
        }
        let detail = LegadoWebService.detail(from: entry, id: Int64(id))
        return .ok(MCPFormat.truncate(detail.text, limit: 200_000))
    }

    private func setHTTPLogRecording(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        guard let enabled = args?["enabled"]?.boolValue else {
            return .error("参数 enabled 必须为布尔值")
        }
        await service.setHTTPLogRecording(enabled)
        return .ok("HTTP 日志记录已\(enabled ? "开启" : "关闭")")
    }

    // MARK: - Cookies

    private func getCookies(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        let url = args?["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !url.isEmpty else { return .error("参数 url 不能为空") }
        let cookie = await service.mergedCookies(for: url)
        return .ok(MCPFormat.truncate(cookie.isEmpty ? "（该域名没有 Cookie）" : cookie))
    }

    private func setCookie(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        let url = args?["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !url.isEmpty else { return .error("参数 url 不能为空") }
        let cookie = args?["cookie"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cookie.isEmpty else { return .error("参数 cookie 不能为空") }
        do {
            try await service.writeCookie(url: url, cookie: cookie)
            return .ok("Cookie 已写入持久层")
        } catch {
            return .error(WebDecoding.errorMessage(error))
        }
    }

    private func clearCookies(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        let url = args?["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !url.isEmpty else { return .error("参数 url 不能为空") }
        await service.removeCookies(for: url)
        return .ok("Cookie 已清除")
    }

    // MARK: - eval_js

    private func evalJS(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        guard let rawJS = args?["js"]?.stringValue else { return .error("参数 js 不能为空") }
        let js = rawJS.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !js.isEmpty else { return .error("参数 js 不能为空") }
        guard js.utf8.count <= Self.maxSourceBytes else { return .error("脚本不能超过 1 MiB") }
        let timeoutSec = min(max(args?["timeoutSec"]?.intValue ?? 60, 5), 600)

        let source: BookSource
        if let url = args?["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            guard let saved = try await service.store.bookSources().first(where: { $0.bookSourceUrl == url }) else {
                return .error("未找到书源，请检查书源地址")
            }
            source = saved
        } else {
            source = BookSource()
        }

        guard await service.debugGate.acquire() else {
            return .error("调试通道占用中，请稍后重试")
        }
        let logs = JSLogCollector()
        // 独立运行时：绑定书源身份但不执行其 mainJs / jsLib。
        let runtime = JSRuntime(
            http: service.ruleContext.http,
            source: source,
            variables: JSVariableStore(),
            cacheStore: service.ruleContext.cacheStore,
            logs: logs,
            baseUrlProvider: { source.bookSourceUrl }
        )
        let started = Date()
        var resultText: String?
        var errorText: String?
        do {
            let value = try runtime.evaluate(js, timeout: TimeInterval(timeoutSec))
            resultText = Self.jsResultText(value)
        } catch {
            let message = WebDecoding.errorMessage(error)
            errorText = message.contains("超时") ? "求值超时 \(timeoutSec)s，脚本已取消" : message
        }
        await service.debugGate.release()
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let logText = logs.snapshot().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let logSuffix = logText.isEmpty ? "" : "\n\n-- 日志 --\n\(logText)"
        if let errorText {
            return .error(MCPFormat.truncate("-- 错误 --\n\(errorText)\(logSuffix)"))
        }
        return .ok(MCPFormat.truncate("-- 结果 --\n\(resultText ?? "null")\n\n耗时 \(elapsed)ms\(logSuffix)"))
    }

    static func jsResultText(_ value: Any?) -> String {
        guard let value else { return "null" }
        if value is NSNull { return "null" }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return String(describing: value)
    }

    // MARK: - check_source

    private func checkSource(_ args: [String: JSONValue]?) async throws -> MCPToolResult {
        let urls = Self.stringList(args?["urls"])
        guard !urls.isEmpty else { return .error("参数 urls 不能为空") }
        guard urls.count <= 50 else { return .error("单批最多校验 50 个书源") }
        let all = try await service.store.bookSources()
        var sources: [BookSource] = []
        for url in urls {
            guard let source = all.first(where: { $0.bookSourceUrl == url }) else {
                return .error("未找到书源：\(url)")
            }
            sources.append(source)
        }
        guard await service.debugGate.acquire() else {
            return .error("调试通道占用中，请稍后重试")
        }
        guard await service.startCheckSession(sources: sources, keyword: nil, releasesGate: true) != nil else {
            await service.debugGate.release()
            return .error("调试通道占用中，请稍后重试")
        }
        while await service.sourceCheckCenter.isRunning {
            try? await Task.sleep(for: .milliseconds(60))
        }
        let snapshot = await service.sourceCheckCenter.snapshot()
        let summary = MCPFormat.renderCheckSummary(
            requestedSources: sources, results: snapshot.results, messages: snapshot.messages
        )
        return .ok(MCPFormat.truncate(summary))
    }

    static func stringList(_ value: JSONValue?) -> [String] {
        guard let array = value?.arrayValue else { return [] }
        var seen: Set<String> = []
        var result: [String] = []
        for item in array {
            guard let text = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            if seen.insert(text).inserted { result.append(text) }
        }
        return result
    }
}
