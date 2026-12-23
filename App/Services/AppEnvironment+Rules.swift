import Foundation
import LegadoCore
import LegadoReader
import LegadoRuleEngine

/// TXT 目录规则验证结果（规则管理页「分章验证」展示）。
struct TxtRuleVerification: Sendable {
    struct Chapter: Sendable, Hashable, Identifiable {
        var id: Int { index }
        var index: Int
        var title: String
        var length: Int
    }

    var headings: [String]
    var chapters: [Chapter]
    var enabledRuleCount: Int
    var usingBundledDefaults: Bool
}

/// AppEnvironment 的字典规则、TXT 目录规则与 WebView Cookie 持久化扩展。
@MainActor
extension AppEnvironment {

    // MARK: - 字典规则（DictRule）

    @discardableResult
    func saveDictRule(_ rule: DictRule) async throws -> DictRule {
        let store = try requireStore()
        var target = rule
        target.name = target.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.name.isEmpty else { throw LegadoError.rule("请填写词典名称") }
        guard !target.urlRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LegadoError.rule("请填写查词 URL 规则")
        }
        if target.id == 0 {
            target.id = (dictRules.map(\.id).max() ?? 0) + 1
        }
        try await store.saveDictRule(target)
        await refreshDictRules()
        return target
    }

    func deleteDictRule(id: Int64) async throws {
        let store = try requireStore()
        try await store.deleteDictRule(id: id)
        await refreshDictRules()
    }

    func refreshDictRules() async {
        guard let store else { return }
        dictRules = (try? await store.dictRules()) ?? []
    }

    /// 导入 App 内置默认词典（`defaultData/dictRules.json`）；同名已有词典覆盖、缺失 id 自动分配。
    @discardableResult
    func importBundledDictRules() async throws -> Int {
        guard let url = Bundle.main.url(forResource: "dictRules", withExtension: "json") else {
            throw LegadoError.parse("缺少内置词典数据")
        }
        let incoming = try JSONDecoder().decode([DictRule].self, from: Data(contentsOf: url))
        let store = try requireStore()
        var nextID = (dictRules.map(\.id).max() ?? 0) + 1
        var count = 0
        for var rule in incoming {
            if rule.id == 0 {
                if let existing = dictRules.first(where: { $0.name == rule.name }) {
                    rule.id = existing.id
                } else {
                    rule.id = nextID
                    nextID += 1
                }
            }
            try await store.saveDictRule(rule)
            count += 1
        }
        await refreshDictRules()
        return count
    }

    func exportDictRulesText(_ rules: [DictRule]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(rules), as: UTF8.self)
    }

    /// 选词查词：按指定词典规则执行 URL 规则 + showRule（失败抛出中文错误）。
    @discardableResult
    func lookupDict(rule: DictRule, key: String) async throws -> DictLookupResult {
        try await DictLookupEngine.lookup(rule: rule, key: key, context: ruleContext)
    }

    // MARK: - TXT 目录规则（TxtTocRule）

    @discardableResult
    func saveTxtTocRule(_ rule: TxtTocRule) async throws -> TxtTocRule {
        let store = try requireStore()
        var target = rule
        target.name = target.name.trimmingCharacters(in: .whitespacesAndNewlines)
        target.rule = target.rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.name.isEmpty else { throw LegadoError.rule("请填写规则名称") }
        if let error = TxtBookParser.validateRulePattern(target.rule) {
            throw LegadoError.rule(error)
        }
        if target.id == 0 {
            target.id = (txtTocRules.map(\.id).filter { $0 > 0 }.max() ?? 0) + 1
        }
        if target.serialNumber < 0 {
            target.serialNumber = (txtTocRules.map(\.serialNumber).max() ?? -1) + 1
        }
        try await store.saveTxtTocRule(target)
        await refreshTxtTocRules()
        return target
    }

    func deleteTxtTocRule(id: Int64) async throws {
        let store = try requireStore()
        try await store.deleteTxtTocRule(id: id)
        await refreshTxtTocRules()
    }

    func refreshTxtTocRules() async {
        guard let store else { return }
        txtTocRules = (try? await store.txtTocRules()) ?? []
    }

    /// 载入 App 内置 TXT 目录规则（`defaultData/txtTocRule.json`，保留原始负数 id 覆盖写入）。
    @discardableResult
    func importBundledTxtTocRules() async throws -> Int {
        let bundled = LocalBookImporter.loadBundledTxtRules()
        guard !bundled.isEmpty else { throw LegadoError.parse("缺少内置 TXT 目录规则数据") }
        let store = try requireStore()
        for rule in bundled { try await store.saveTxtTocRule(rule) }
        await refreshTxtTocRules()
        return bundled.count
    }

    /// 当前生效的 TXT 目录规则：数据库中有规则则用数据库（含停用项），否则回退到内置默认规则。
    func effectiveTxtTocRules() async -> (rules: [TxtTocRule], usingBundledDefaults: Bool) {
        let stored = (try? await requireStore().txtTocRules()) ?? []
        if stored.isEmpty {
            return (LocalBookImporter.loadBundledTxtRules(), true)
        }
        return (stored, false)
    }

    /// 校验单条规则的示例（规则管理编辑页「测试示例」）。
    nonisolated static func txtRuleMatchesExample(_ rule: TxtTocRule, example: String) -> Bool {
        let line = example.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? example
        return TxtBookParser.ruleMatchesLine(rule, line: line)
    }

    /// 对样本文本按当前生效规则分章验证：返回识别到的标题行与各章预览。
    func verifyTxtTocRules(sampleText: String) async -> TxtRuleVerification {
        let effective = await effectiveTxtTocRules()
        let headings = TxtBookParser.matchedHeadingLines(in: sampleText, rules: effective.rules)
        let previews = TxtBookParser.previewChapters(text: sampleText, rules: effective.rules)
        let chapters = previews.enumerated().map { index, item in
            TxtRuleVerification.Chapter(index: index, title: item.title, length: item.length)
        }
        return TxtRuleVerification(
            headings: headings, chapters: chapters, enabledRuleCount: effective.rules.filter(\.enable).count,
            usingBundledDefaults: effective.usingBundledDefaults
        )
    }

    // MARK: - WebView 登录 Cookie 持久化（`cookies` 表）

    /// 把同步后的 Cookie 写入 `cookies` 表（按 域+路径+名称 覆盖），返回写入条数。
    @discardableResult
    func persistSyncedCookies(_ cookies: [HTTPCookie]) async -> Int {
        guard let store, !cookies.isEmpty else { return 0 }
        var count = 0
        for cookie in cookies {
            let pair = "\(cookie.name)=\(cookie.value)"
            let key = "\(cookie.domain)\(cookie.path)|\(cookie.name)"
            let record = CookieRecord(url: "https://\(cookie.domain)\(cookie.path)", cookie: pair)
            guard let data = try? JSONEncoder().encode(record), let json = String(data: data, encoding: .utf8) else { continue }
            do {
                try await store.execute(
                    "INSERT INTO cookies (url, cookie, data) VALUES (?, ?, ?) ON CONFLICT(url) DO UPDATE SET cookie=excluded.cookie, data=excluded.data;",
                    [.text(key), .text(pair), .text(json)]
                )
                count += 1
            } catch {
                continue
            }
        }
        return count
    }

    func syncedCookieCount() async -> Int {
        guard let store else { return 0 }
        return (try? await store.count(in: "cookies")) ?? 0
    }

    func clearSyncedCookies() async throws {
        let store = try requireStore()
        try await store.execute("DELETE FROM cookies;")
    }
}
