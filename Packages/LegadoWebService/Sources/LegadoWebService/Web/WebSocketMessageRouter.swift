import Foundation
import LegadoCore
import LegadoRuleEngine

/// WebSocket 文本消息路由（端口 = Web 端口 + 1）。
/// 由于 `NWProtocolWebSocket` 监听器不暴露握手路径，路由按消息内容区分：
/// - `{"type":"ping"}` → `{"type":"pong"}`
/// - `{"key":"关键词"}` 或 `{"type":"searchBook","key":...}` → 搜索全部启用书源
/// - `{"tag":"bookSourceUrl","key":...}` 或 `{"type":"bookSourceDebug",...}` → 书源调试日志
/// - `{"rssTag":"sourceUrl","key":...}` 或 `{"type":"rssSourceDebug",...}` → RSS 调试日志（App 注入 hook）
public struct WebSocketMessageRouter: Sendable {
    let service: LegadoWebService

    public init(service: LegadoWebService) {
        self.service = service
    }

    public func handle(_ text: String) async -> String? {
        guard let json = JSONValue.parse(text), case .object(let object) = json else {
            return Self.error("消息必须为 JSON 对象")
        }
        // 访问令牌防护：`NWProtocolWebSocket` 监听器不暴露握手头，改为每条消息携带 `token` 字段校验。
        let configuredToken = service.currentConfiguration.token
        if !configuredToken.isEmpty {
            let provided = Self.token(in: object) ?? ""
            guard WebSecurityPolicy.secureEquals(provided, configuredToken) else {
                return Self.error("访问令牌无效或缺失（WebSocket 消息需携带 token 字段）")
            }
        }
        let type = object["type"]?.stringValue?.lowercased()
        if type == "ping" {
            return JSONValue.object([
                "type": .string("pong"),
                "time": .int(Int64(Date().timeIntervalSince1970 * 1000))
            ]).encodedString()
        }
        if type == "rsssourcedebug" || object["rssTag"] != nil {
            return await handleRSSDebug(object)
        }
        if type == "booksourcedebug" || object["tag"] != nil {
            return await handleSourceDebug(object)
        }
        if type == "searchbook" || type == nil || type == "search" {
            return await handleSearch(object)
        }
        return Self.error("未知消息类型：\(type ?? "")")
    }

    private static func token(in object: [String: JSONValue]) -> String? {
        if let value = object["token"]?.stringValue, !value.isEmpty { return value }
        if let value = object["auth"]?.stringValue, !value.isEmpty { return value }
        return nil
    }

    // MARK: - Search

    private func handleSearch(_ object: [String: JSONValue]) async -> String {
        guard let key = object["key"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            return Self.error("参数 key 不能为空")
        }
        let sources: [BookSource]
        do {
            sources = try await service.store.bookSources().filter {
                $0.enabled && !($0.searchUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            }
        } catch {
            return Self.error(WebDecoding.errorMessage(error))
        }
        if sources.isEmpty {
            return JSONValue.object([
                "type": .string("searchResult"), "key": .string(key),
                "books": .array([]), "sources": .int(0), "errors": .array([])
            ]).encodedString()
        }

        let webBook = service.webBook
        var books: [SearchBook] = []
        var errors: [JSONValue] = []
        // 分批并发（每批最多 8 个书源），避免同时打开过多连接。
        let batchSize = 8
        var start = 0
        while start < sources.count {
            let batch = Array(sources[start..<min(start + batchSize, sources.count)])
            let batchResults = await withTaskGroup(of: (Int, Result<[SearchBook], Error>).self) { group in
                for (offset, source) in batch.enumerated() {
                    group.addTask {
                        do {
                            let found = try await webBook.search(source: source, key: key)
                            return (offset, .success(found))
                        } catch {
                            return (offset, .failure(error))
                        }
                    }
                }
                var collected: [(Int, Result<[SearchBook], Error>)] = []
                for await item in group { collected.append(item) }
                return collected.sorted { $0.0 < $1.0 }
            }
            for (offset, result) in batchResults {
                switch result {
                case .success(let found):
                    books.append(contentsOf: found)
                case .failure(let error):
                    errors.append(.object([
                        "source": .string(batch[offset].bookSourceName),
                        "url": .string(batch[offset].bookSourceUrl),
                        "message": .string(WebBookSourceChecker.describe(error))
                    ]))
                }
            }
            start += batchSize
        }

        let encodedBooks: [JSONValue] = books.compactMap { book in
            guard let data = try? JSONEncoder().encode(book) else { return nil }
            return JSONValue.parse(data)
        }
        return JSONValue.object([
            "type": .string("searchResult"),
            "key": .string(key),
            "sources": .int(Int64(sources.count)),
            "books": .array(encodedBooks),
            "errors": .array(errors)
        ]).encodedString()
    }

    // MARK: - Debug

    private func handleSourceDebug(_ object: [String: JSONValue]) async -> String {
        guard let tag = object["tag"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty else {
            return Self.error("参数 tag 不能为空")
        }
        guard let key = object["key"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            return Self.error("参数 key 不能为空")
        }
        let source: BookSource?
        do {
            source = try await service.store.bookSources().first(where: { $0.bookSourceUrl == tag })
        } catch {
            return Self.error(WebDecoding.errorMessage(error))
        }
        guard let source else {
            return Self.error("书源不存在")
        }
        guard await service.debugGate.acquire() else {
            return Self.error("调试通道占用中，请稍后重试")
        }
        let timeout = Double(min(max(object["timeoutSec"]?.intValue ?? 120, 10), 600))
        let run = await SourceDebugRunner.run(webBook: service.webBook, source: source, key: key, timeout: timeout)
        await service.debugGate.release()
        return JSONValue.object([
            "type": .string("debugLog"),
            "tag": .string(tag),
            "key": .string(key),
            "timedOut": .bool(run.timedOut),
            "lines": .array(run.lines.map { .string($0) })
        ]).encodedString()
    }

    private func handleRSSDebug(_ object: [String: JSONValue]) async -> String {
        let tag = object["rssTag"]?.stringValue ?? object["tag"]?.stringValue ?? ""
        let key = object["key"]?.stringValue ?? ""
        guard !tag.trimmingCharacters(in: .whitespaces).isEmpty else { return Self.error("参数 tag 不能为空") }
        guard !key.trimmingCharacters(in: .whitespaces).isEmpty else { return Self.error("参数 key 不能为空") }
        guard let hook = service.hooks.rssSourceDebug else {
            return Self.error("RSS 调试接口尚未接入（需 App 注入 rssSourceDebug）")
        }
        let lines = await hook(tag, key)
        return JSONValue.object([
            "type": .string("debugLog"),
            "tag": .string(tag),
            "key": .string(key),
            "timedOut": .bool(false),
            "lines": .array(lines.map { .string($0) })
        ]).encodedString()
    }

    static func error(_ message: String) -> String {
        JSONValue.object(["type": .string("error"), "message": .string(message)]).encodedString()
    }
}
