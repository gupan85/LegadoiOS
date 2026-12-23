import Foundation
import LegadoCore
import LegadoNetwork

/// 一条订阅规则内单个条目的变更状态。
public enum RuleSubChangeStatus: String, Sendable, Hashable {
    case added
    case updated
    case unchanged
}

/// 规则订阅计划中的单个条目（供 UI 列表展示与单测断言）。
public struct RuleSubItem: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var status: RuleSubChangeStatus

    public init(id: String, name: String, status: RuleSubChangeStatus) {
        self.id = id
        self.name = name
        self.status = status
    }
}

/// 一次规则订阅检查（抓取 + 与本地比对）的结果；只包含需要写入的新增/更新条目。
public struct RuleSubPlan: Sendable {
    public var subID: Int64
    public var name: String
    public var url: String
    public var type: Int
    public var items: [RuleSubItem]
    /// type 0：新增或更新的书源（已带 `bookSourceUrl`）。
    public var bookSources: [BookSource]
    /// type 1：新增或更新的订阅源（已带 `sourceUrl`）。
    public var rssSources: [RssSource]
    /// type 2：新增或更新的替换规则（命中的已有规则沿用其 id；新增规则 id 为 0，由写入方分配）。
    public var replaceRules: [ReplaceRule]
    public var fetchedBytes: Int

    public init(
        subID: Int64 = 0, name: String = "", url: String = "", type: Int = 0, items: [RuleSubItem] = [],
        bookSources: [BookSource] = [], rssSources: [RssSource] = [], replaceRules: [ReplaceRule] = [],
        fetchedBytes: Int = 0
    ) {
        self.subID = subID
        self.name = name
        self.url = url
        self.type = type
        self.items = items
        self.bookSources = bookSources
        self.rssSources = rssSources
        self.replaceRules = replaceRules
        self.fetchedBytes = fetchedBytes
    }

    public var addedCount: Int { items.filter { $0.status == .added }.count }
    public var updatedCount: Int { items.filter { $0.status == .updated }.count }
    public var unchangedCount: Int { items.filter { $0.status == .unchanged }.count }
    public var changeCount: Int { addedCount + updatedCount }
    public var hasChanges: Bool { changeCount > 0 }

    public var typeLabel: String {
        switch type {
        case 0: "书源"
        case 1: "订阅源"
        case 2: "替换规则"
        default: "未知类型 \(type)"
        }
    }

    public var changeSummary: String {
        "新增 \(addedCount) · 更新 \(updatedCount) · 未变 \(unchangedCount)"
    }

    public var message: String {
        hasChanges
            ? "发现 \(changeCount) 项更新（\(changeSummary)）"
            : "已是最新（共 \(items.count) 项，\(changeSummary)）"
    }
}

/// 规则订阅执行器（对应 Android `RuleSub`：0 书源 / 1 订阅源 / 2 替换规则）。
/// - `url` 返回目标类型的 JSON 数组（也兼容单个对象）；
/// - `js` 在访问链接前执行：结果为 URL 时改写请求地址，结果为 JSON 时直接作为响应内容；
/// - 自动/静默策略由 `RuleSub.isDue` 与 `silentUpdate` 决定，写入动作由调用方完成（便于确认弹窗）。
public struct RuleSubEngine: Sendable {
    public let context: RuleEngineContext

    public init(context: RuleEngineContext) {
        self.context = context
    }

    // MARK: - Fetch

    /// 抓取订阅规则内容（原始文本）与最终请求地址。
    public func fetchText(sub: RuleSub) async throws -> (text: String, requestURL: String, statusCode: Int) {
        var rawURL = sub.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawURL.isEmpty else { throw LegadoError.rule("订阅规则「\(sub.name)」未配置 URL") }
        let initialURL = rawURL

        var overrideBody: String?
        if let js = sub.js?.trimmingCharacters(in: .whitespacesAndNewlines), !js.isEmpty {
            let runtime = JSRuntime(http: context.http, logs: context.logs, baseUrlProvider: { initialURL })
            let analyze = AnalyzeRule(baseUrl: rawURL, jsRuntime: runtime, variables: runtime.variables)
            analyze.setLocal("url", rawURL)
            analyze.setLocal("sourceUrl", sub.sourceUrl ?? "")
            analyze.webJsExecutor = context.webJsExecutor
            let output = AnalyzeRule.stringify(analyze.evalJS(js)).trimmingCharacters(in: .whitespacesAndNewlines)
            if output.lowercased().hasPrefix("http://") || output.lowercased().hasPrefix("https://") {
                rawURL = output
            } else if output.hasPrefix("[") || output.hasPrefix("{") {
                overrideBody = output
            }
        }

        var requestURL = rawURL
        var headers: [String: String] = [:]
        if overrideBody == nil {
            let targetURL = rawURL
            let runtime = JSRuntime(http: context.http, logs: context.logs, baseUrlProvider: { targetURL })
            let analyze = AnalyzeRule(baseUrl: targetURL, jsRuntime: runtime, variables: runtime.variables)
            analyze.webJsExecutor = context.webJsExecutor
            let jsEval: (String) -> String = { AnalyzeRule.stringify(analyze.evalJS($0)) }
            let built = try AnalyzeUrl.build(raw: rawURL, baseUrl: nil, page: nil, jsEval: jsEval)
            requestURL = built.url.absoluteString
            headers = built.headers
            let request = HTTPRequest(
                url: built.url, method: built.method, headers: headers, body: built.body,
                timeout: built.timeout, followRedirects: built.followRedirects
            )
            let response: HTTPResponse
            do {
                response = try await context.http.send(request)
            } catch is CancellationError {
                throw LegadoError.cancelled
            }
            guard (200..<400).contains(response.statusCode) else {
                throw LegadoError.network("HTTP \(response.statusCode)：\(requestURL)")
            }
            let text = WebBook.decode(response: response, charset: built.charset)
            return (text, requestURL, response.statusCode)
        }
        return (overrideBody ?? "", requestURL, 200)
    }

    // MARK: - Plan

    /// 抓取并与本地数据比对，生成更新计划（不写入）。
    public func buildPlan(
        sub: RuleSub, existingBookSources: [BookSource], existingRssSources: [RssSource],
        existingReplaceRules: [ReplaceRule]
    ) async throws -> RuleSubPlan {
        let fetched = try await fetchText(sub: sub)
        let data = Data(fetched.text.utf8)
        guard !data.isEmpty else { throw LegadoError.parse("订阅规则「\(sub.name)」返回内容为空") }

        switch sub.type {
        case 0:
            let incoming = try Self.decodeList(BookSource.self, from: data, label: "书源")
            return Self.bookSourcePlan(sub: sub, incoming: incoming, existing: existingBookSources, bytes: data.count)
        case 1:
            let incoming = try Self.decodeList(RssSource.self, from: data, label: "订阅源")
            return Self.rssSourcePlan(sub: sub, incoming: incoming, existing: existingRssSources, bytes: data.count)
        case 2:
            let incoming = try Self.decodeList(ReplaceRule.self, from: data, label: "替换规则")
            return Self.replaceRulePlan(sub: sub, incoming: incoming, existing: existingReplaceRules, bytes: data.count)
        default:
            throw LegadoError.rule("未知的规则订阅类型：\(sub.type)（仅支持 0 书源 / 1 订阅源 / 2 替换规则）")
        }
    }

    /// 纯比对：书源按 `bookSourceUrl` 去重与匹配。
    public static func bookSourcePlan(sub: RuleSub, incoming: [BookSource], existing: [BookSource], bytes: Int) -> RuleSubPlan {
        var existingMap: [String: BookSource] = [:]
        for source in existing where !source.bookSourceUrl.isEmpty { existingMap[source.bookSourceUrl] = source }
        var seen = Set<String>()
        var items: [RuleSubItem] = []
        var changed: [BookSource] = []
        for source in incoming where !source.bookSourceUrl.isEmpty {
            let key = source.bookSourceUrl
            guard seen.insert(key).inserted else {
                if let index = changed.firstIndex(where: { $0.bookSourceUrl == key }) { changed[index] = source }
                continue
            }
            if let old = existingMap[key] {
                let status: RuleSubChangeStatus = old == source ? .unchanged : .updated
                items.append(RuleSubItem(id: key, name: source.bookSourceName, status: status))
                if status == .updated { changed.append(source) }
            } else {
                items.append(RuleSubItem(id: key, name: source.bookSourceName, status: .added))
                changed.append(source)
            }
        }
        return RuleSubPlan(
            subID: sub.id, name: sub.name, url: sub.url, type: 0, items: items,
            bookSources: changed, rssSources: [], replaceRules: [], fetchedBytes: bytes
        )
    }

    /// 纯比对：订阅源按 `sourceUrl` 去重与匹配。
    public static func rssSourcePlan(sub: RuleSub, incoming: [RssSource], existing: [RssSource], bytes: Int) -> RuleSubPlan {
        var existingMap: [String: RssSource] = [:]
        for source in existing where !source.sourceUrl.isEmpty { existingMap[source.sourceUrl] = source }
        var seen = Set<String>()
        var items: [RuleSubItem] = []
        var changed: [RssSource] = []
        for source in incoming where !source.sourceUrl.isEmpty {
            let key = source.sourceUrl
            guard seen.insert(key).inserted else {
                if let index = changed.firstIndex(where: { $0.sourceUrl == key }) { changed[index] = source }
                continue
            }
            if let old = existingMap[key] {
                let status: RuleSubChangeStatus = old == source ? .unchanged : .updated
                items.append(RuleSubItem(id: key, name: source.sourceName, status: status))
                if status == .updated { changed.append(source) }
            } else {
                items.append(RuleSubItem(id: key, name: source.sourceName, status: .added))
                changed.append(source)
            }
        }
        return RuleSubPlan(
            subID: sub.id, name: sub.name, url: sub.url, type: 1, items: items,
            bookSources: [], rssSources: changed, replaceRules: [], fetchedBytes: bytes
        )
    }

    /// 替换规则复用 id；id 为 0 或本地不存在时按（名称 + 匹配内容）匹配。
    public static func matchReplaceRuleID(for incoming: ReplaceRule, in existing: [ReplaceRule]) -> Int64? {
        if incoming.id != 0, let hit = existing.first(where: { $0.id == incoming.id }) { return hit.id }
        return existing.first(where: { $0.name == incoming.name && $0.pattern == incoming.pattern })?.id
    }

    public static func replaceRulePlan(sub: RuleSub, incoming: [ReplaceRule], existing: [ReplaceRule], bytes: Int) -> RuleSubPlan {
        var items: [RuleSubItem] = []
        var changed: [ReplaceRule] = []
        var seenIDs = Set<Int64>()
        var seenNew = Set<String>()
        for raw in incoming {
            var rule = raw
            let matchedID = matchReplaceRuleID(for: raw, in: existing)
            if let id = matchedID {
                rule.id = id
                guard seenIDs.insert(id).inserted else {
                    // 同一 id 重复出现：以后者为准
                    if let index = changed.firstIndex(where: { $0.id == id }) { changed[index] = rule }
                    continue
                }
                let old = existing.first { $0.id == id }
                let status: RuleSubChangeStatus = old == rule ? .unchanged : .updated
                items.append(RuleSubItem(id: "id:\(id)", name: rule.name, status: status))
                if status == .updated { changed.append(rule) }
            } else {
                let key = "\(rule.name)|\(rule.pattern)"
                guard seenNew.insert(key).inserted else {
                    if let index = changed.firstIndex(where: { $0.id == 0 && $0.name == rule.name && $0.pattern == rule.pattern }) { changed[index] = rule }
                    continue
                }
                items.append(RuleSubItem(id: "new:\(key)", name: rule.name, status: .added))
                changed.append(rule)
            }
        }
        return RuleSubPlan(
            subID: sub.id, name: sub.name, url: sub.url, type: 2, items: items,
            bookSources: [], rssSources: [], replaceRules: changed, fetchedBytes: bytes
        )
    }

    // MARK: - Decode

    /// 解码 JSON 数组（兼容单个对象）；失败抛出中文解析错误，包含目标类型与底层原因。
    public static func decodeList<T: Decodable>(_ type: T.Type, from data: Data, label: String) throws -> [T] {
        let decoder = JSONDecoder()
        do {
            return try decoder.decode([T].self, from: data)
        } catch {
            if let single = try? decoder.decode(T.self, from: data) { return [single] }
            throw LegadoError.parse("订阅规则返回内容不是有效的\(label) JSON（\(error.localizedDescription)）")
        }
    }
}
