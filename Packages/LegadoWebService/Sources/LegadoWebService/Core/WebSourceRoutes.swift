import Foundation
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

struct WebCheckStartResult: Codable, Sendable, Equatable {
    let sessionToken: String
    let sourceRevisions: [String: String]
}

struct WebCheckStartRequest: Codable, Sendable {
    var sources: [BookSource]?
    var keyword: String?
}

struct WebCheckStopRequest: Codable, Sendable {
    var sessionToken: String?
}

struct WebCheckStatesPayload: Codable, Sendable {
    let states: [SourceCheckResult]
    let sessionToken: String?

    private enum CodingKeys: String, CodingKey { case states, sessionToken }

    /// `sessionToken` 为空时显式输出 `null`（默认编码会省略 nil 字段，Web 前端据此判断是否有会话运行）。
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(states, forKey: .states)
        try container.encode(sessionToken, forKey: .sessionToken)
    }
}

struct WebSourcesForManagementPayload: Codable, Sendable {
    let sources: [BookSource]
    let states: [SourceCheckResult]
}

extension LegadoWebService {
    // MARK: - Book sources

    func webBookSources() async -> HTTPServerResponse {
        do {
            return APIEnvelope.ok(try await store.bookSources())
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webBookSource(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let url = request.queryValue("url") else {
            return APIEnvelope.failure("参数url不能为空，请指定源地址")
        }
        do {
            guard let source = try await store.bookSources().first(where: { $0.bookSourceUrl == url }) else {
                return APIEnvelope.failure("未找到源，请检查书源地址")
            }
            return APIEnvelope.ok(source)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webSaveBookSource(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let source = WebDecoding.decode(BookSource.self, from: request.body) else {
            return APIEnvelope.failure("转换源失败")
        }
        guard !source.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return APIEnvelope.failure("源名称和URL不能为空")
        }
        do {
            try await store.saveBookSource(source)
            ruleContext.invalidateRuntime(for: source)
            await notifyChange(.bookSources)
            return APIEnvelope.ok("")
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webSaveBookSources(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let sources = WebDecoding.decode([BookSource].self, from: request.body), !sources.isEmpty else {
            return APIEnvelope.failure("转换源失败")
        }
        let valid = sources.filter {
            !$0.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !valid.isEmpty else { return APIEnvelope.failure("转换源失败") }
        do {
            try await store.saveBookSources(valid)
            for source in valid { ruleContext.invalidateRuntime(for: source) }
            await notifyChange(.bookSources)
            return APIEnvelope.ok(valid)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    /// 纯 JavaScript 单文件书源写入：脚本由 App 层 `hooks.jsSourceImporter` 解析为 `BookSource`。
    func webSaveJsSource(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        let text = WebDecoding.trimmedText(request.body)
        guard !text.isEmpty else { return APIEnvelope.failure("数据不能为空") }
        guard text.utf8.count <= 1024 * 1024 else { return APIEnvelope.failure("JS源脚本不能超过 1 MiB", status: 413) }
        if let contentType = request.contentType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased(),
           contentType != "text/plain" {
            return APIEnvelope.failure("JS源请求 Content-Type 必须为 text/plain")
        }
        guard let importer = hooks.jsSourceImporter else {
            return APIEnvelope.failure("JS 单文件书源导入尚未接入（需 App 注入 jsSourceImporter）")
        }
        do {
            let saved = try await importer(text)
            let existing = try await store.bookSources().first(where: { $0.bookSourceUrl == saved.bookSourceUrl })
            try await store.saveBookSource(saved)
            if let opened = request.queryValue("openedSourceUrl"), opened != saved.bookSourceUrl {
                try await store.deleteBookSources([opened])
            }
            ruleContext.invalidateRuntime(for: saved)
            await notifyChange(.bookSources)
            _ = existing
            return APIEnvelope.ok(saved)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webDeleteBookSources(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let urls = Self.extractURLList(from: request.body), !urls.isEmpty else {
            return APIEnvelope.failure("数据格式错误")
        }
        do {
            let existing = try await store.bookSources().filter { urls.contains($0.bookSourceUrl) }
            guard !existing.isEmpty else { return APIEnvelope.ok("已执行") }
            try await store.deleteBookSources(existing.map(\.bookSourceUrl))
            for source in existing { ruleContext.invalidateRuntime(for: source) }
            await notifyChange(.bookSources)
            return APIEnvelope.ok("已执行")
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    /// 解析 `["url", ...]` 或 `[{bookSourceUrl|sourceUrl|url|bookUrl}, ...]` 形式的 URL 列表。
    static func extractURLList(from body: Data) -> [String]? {
        guard let value = JSONValue.parse(body), let array = value.arrayValue else { return nil }
        var urls: [String] = []
        for item in array {
            switch item {
            case .string(let url):
                if !url.isEmpty { urls.append(url) }
            case .object(let object):
                if let url = object["bookSourceUrl"]?.stringValue ?? object["sourceUrl"]?.stringValue
                    ?? object["url"]?.stringValue ?? object["bookUrl"]?.stringValue, !url.isEmpty {
                    urls.append(url)
                }
            default:
                break
            }
        }
        return urls
    }

    // MARK: - Source check

    func webSourcesForManagement(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        do {
            let all = try await store.bookSources()
            var sources = all
            if let raw = request.queryValue("urls") {
                guard let value = JSONValue.parse(raw), let list = value.arrayValue else {
                    return APIEnvelope.failure("书源地址参数无效")
                }
                let urls = Set(list.compactMap(\.stringValue))
                sources = all.filter { urls.contains($0.bookSourceUrl) }
            }
            let states = try await WebStore.checkStates(store: store)
            let wanted = Set(sources.map(\.bookSourceUrl))
            let payload = WebSourcesForManagementPayload(
                sources: sources, states: states.filter { wanted.contains($0.bookSourceUrl) }
            )
            return APIEnvelope.ok(payload)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webCheckStates() async -> HTTPServerResponse {
        do {
            let states = try await WebStore.checkStates(store: store)
            let token = await sourceCheckCenter.runningToken
            return APIEnvelope.ok(WebCheckStatesPayload(states: states, sessionToken: token))
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webStartBookSourceCheck(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let payload = WebDecoding.decode(WebCheckStartRequest.self, from: request.body) else {
            return APIEnvelope.failure("检验参数无效")
        }
        let submitted = payload.sources ?? []
        var unique: [BookSource] = []
        var seen: Set<String> = []
        for source in submitted where seen.insert(source.bookSourceUrl).inserted { unique.append(source) }
        guard !unique.isEmpty else { return APIEnvelope.failure("请选择需要检验的书源") }
        do {
            let current = try await store.bookSources()
            let byURL = Dictionary(uniqueKeysWithValues: current.map { ($0.bookSourceUrl, $0) })
            for source in unique {
                guard let saved = byURL[source.bookSourceUrl],
                      SourceCheckCenter.revision(of: saved) == SourceCheckCenter.revision(of: source) else {
                    return APIEnvelope.failure("书源尚未保存或设备版本已变更，请先保存或重新拉取")
                }
            }
            guard await debugGate.acquire() else {
                return APIEnvelope.failure("书源调试通道占用中，请稍后重试")
            }
            guard let info = await startCheckSession(sources: unique, keyword: payload.keyword, releasesGate: true) else {
                await debugGate.release()
                return APIEnvelope.failure("书源调试通道占用中，请稍后重试")
            }
            return APIEnvelope.ok(WebCheckStartResult(sessionToken: info.sessionToken, sourceRevisions: info.sourceRevisions))
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webStopBookSourceCheck(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let payload = WebDecoding.decode(WebCheckStopRequest.self, from: request.body),
              let token = payload.sessionToken, !token.isEmpty else {
            return APIEnvelope.failure("检验会话已结束或已更换")
        }
        let stopped = await sourceCheckCenter.stop(sessionToken: token)
        return stopped ? APIEnvelope.ok("") : APIEnvelope.failure("检验会话已结束或已更换")
    }

    /// 启动校验会话（调用方需已持有 `debugGate`）。`releasesGate` 为 true 时在会话结束后释放闸门。
    @discardableResult
    func startCheckSession(sources: [BookSource], keyword: String?, releasesGate: Bool) async -> SourceCheckCenter.SessionInfo? {
        let store = self.store
        let webBook = self.webBook
        let customChecker = hooks.sourceChecker
        let normalizedKeyword = keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
        let checker: @Sendable (BookSource) async -> SourceCheckResult = { source in
            if let customChecker { return await customChecker(source) }
            return await WebBookSourceChecker(webBook: webBook).check(source: source, keyword: normalizedKeyword)
        }
        let persist: @Sendable (SourceCheckResult) async -> Void = { result in
            try? await WebStore.saveCheckState(result, store: store)
            if let sources = try? await store.bookSources(),
               var source = sources.first(where: { $0.bookSourceUrl == result.bookSourceUrl }) {
                source.respondTime = result.respondTime
                try? await store.saveBookSource(source)
            }
        }
        let gate = debugGate
        let onFinish: (@Sendable () async -> Void)? = releasesGate ? { @Sendable in await gate.release() } : nil
        return await sourceCheckCenter.start(sources: sources, keyword: normalizedKeyword, checker: checker, persist: persist, onFinish: onFinish)
    }

    // MARK: - Replace rules

    func webReplaceRules() async -> HTTPServerResponse {
        do {
            return APIEnvelope.ok(try await store.replaceRules())
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webSaveReplaceRule(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        let text = WebDecoding.trimmedText(request.body)
        guard !text.isEmpty else { return APIEnvelope.failure("数据不能为空") }
        var rules: [ReplaceRule] = []
        if text.hasPrefix("[") {
            guard let list = WebDecoding.decode([ReplaceRule].self, from: text) else { return APIEnvelope.failure("格式不对") }
            rules = list
        } else {
            guard let rule = WebDecoding.decode(ReplaceRule.self, from: text) else { return APIEnvelope.failure("格式不对") }
            rules = [rule]
        }
        do {
            var nextId = ((try await store.replaceRules()).map(\.id).max() ?? 0) + 1
            var saved: [ReplaceRule] = []
            for var rule in rules {
                if rule.id <= 0 || rule.id == Int64.min {
                    rule.id = nextId
                    nextId += 1
                }
                try await store.saveReplaceRule(rule)
                saved.append(rule)
            }
            await notifyChange(.replaceRules)
            return APIEnvelope.ok(saved)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webDeleteReplaceRule(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        var id: Int64?
        if let raw = request.queryValue("id") { id = Int64(raw) }
        if id == nil, let json = JSONValue.parse(request.body) {
            if let value = json["id"]?.intValue { id = Int64(value) }
            else if let rule = WebDecoding.decode(ReplaceRule.self, from: request.body) { id = rule.id }
        }
        guard let id, id > 0 else { return APIEnvelope.failure("格式不对") }
        do {
            try await store.deleteReplaceRule(id: id)
            await notifyChange(.replaceRules)
            return APIEnvelope.ok("")
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webTestReplaceRule(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let json = JSONValue.parse(request.body) else { return APIEnvelope.failure("格式不对") }
        guard let text = json["text"]?.stringValue else { return APIEnvelope.failure("参数text不能为空") }
        var rule: ReplaceRule?
        if let ruleValue = json["rule"] {
            switch ruleValue {
            case .string(let raw):
                rule = WebDecoding.decode(ReplaceRule.self, from: raw)
            default:
                if let data = try? JSONEncoder().encode(ruleValue) {
                    rule = WebDecoding.decode(ReplaceRule.self, from: data)
                }
            }
        }
        guard let rule else { return APIEnvelope.failure("格式不对") }
        guard !rule.pattern.isEmpty else { return APIEnvelope.failure("替换规则不能为空") }
        do {
            return APIEnvelope.ok(try ReplaceRuleTester.test(rule: rule, text: text))
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    // MARK: - Review (Phase 9 hook)

    func webReview(action: String, request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let handler = hooks.reviewHandler else {
            return APIEnvelope.failure("段评接口尚未接入（需 App 注入 reviewHandler）")
        }
        var params = request.query
        if request.method == "POST" {
            params["body"] = request.bodyText
        }
        let result = await handler(action, params)
        return HTTPServerResponse(
            status: result.status,
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: result.body
        )
    }

    // MARK: - RSS

    func webRssSources() async -> HTTPServerResponse {
        do {
            let sources = try await store.loadJSON(RssSource.self, table: "rssSources")
            let sorted = sources.sorted {
                $0.customOrder != $1.customOrder ? $0.customOrder < $1.customOrder : $0.sourceName < $1.sourceName
            }
            return APIEnvelope.ok(sorted)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webRssSource(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let url = request.queryValue("url") else {
            return APIEnvelope.failure("参数url不能为空，请指定书源地址")
        }
        do {
            guard let source = try await store.loadJSON(RssSource.self, table: "rssSources").first(where: { $0.sourceUrl == url }) else {
                return APIEnvelope.failure("未找到源，请检查源地址")
            }
            return APIEnvelope.ok(source)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webSaveRssSource(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let source = WebDecoding.decode(RssSource.self, from: request.body) else {
            return APIEnvelope.failure("转换源失败")
        }
        guard !source.sourceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !source.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return APIEnvelope.failure("源名称和URL不能为空")
        }
        do {
            try await WebStore.saveRssSource(source, store: store)
            await notifyChange(.rssSources)
            return APIEnvelope.ok("")
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webSaveRssSources(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let sources = WebDecoding.decode([RssSource].self, from: request.body), !sources.isEmpty else {
            return APIEnvelope.failure("转换源失败")
        }
        let valid = sources.filter {
            !$0.sourceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !valid.isEmpty else { return APIEnvelope.failure("转换源失败") }
        do {
            for source in valid { try await WebStore.saveRssSource(source, store: store) }
            await notifyChange(.rssSources)
            return APIEnvelope.ok(valid)
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webDeleteRssSources(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let urls = Self.extractURLList(from: request.body) else {
            return APIEnvelope.failure("格式不对")
        }
        do {
            try await WebStore.deleteRssSources(urls: urls, store: store)
            await notifyChange(.rssSources)
            return APIEnvelope.ok("已执行")
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webRssArticles(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        do {
            let articles = try await WebStore.rssArticles(store: store, sourceUrl: request.queryValue("sourceUrl"))
            return APIEnvelope.ok(JSONValue.array(articles))
        } catch {
            return APIEnvelope.failure(WebDecoding.errorMessage(error))
        }
    }

    func webRssArticleContent(_ request: HTTPServerRequest) async -> HTTPServerResponse {
        guard let id = request.queryValue("id") else {
            return APIEnvelope.failure("参数id不能为空")
        }
        guard let handler = hooks.rssArticleContent else {
            return APIEnvelope.failure("RSS 正文接口尚未接入（需 App 注入 rssArticleContent）")
        }
        if let content = await handler(id) {
            return APIEnvelope.ok(content)
        }
        return APIEnvelope.failure("未找到文章正文")
    }
}
