import Foundation
import LegadoCore
import LegadoReader

/// AppEnvironment 的替换净化扩展：全局规则 CRUD、本书手动替换规则、本书开关。
extension AppEnvironment {
    /// 仅属于某本书的手动替换规则 id（不出现在全局规则列表）。
    var manualReplaceRuleIDs: Set<Int64> {
        var ids: Set<Int64> = []
        for book in books {
            for id in book.readConfig?.manualReplaceRuleIds ?? [] { ids.insert(id) }
        }
        return ids
    }

    /// 全局替换规则（不含各书的手动规则）。
    var globalReplaceRules: [ReplaceRule] {
        let manual = manualReplaceRuleIDs
        return replaceRules.filter { !manual.contains($0.id) }
    }

    func refreshReplaceRules() async {
        guard let store else { return }
        replaceRules = (try? await store.replaceRules()) ?? []
    }

    @discardableResult
    func saveReplaceRule(_ rule: ReplaceRule) async throws -> ReplaceRule {
        let store = try requireStore()
        var target = rule
        if target.id == 0 {
            target.id = (replaceRules.map(\.id).max() ?? 0) + 1
        }
        try await store.saveReplaceRule(target)
        await refreshReplaceRules()
        return target
    }

    func deleteReplaceRule(id: Int64) async throws {
        let store = try requireStore()
        try await store.deleteReplaceRule(id: id)
        await refreshReplaceRules()
    }

    /// 规则超时后自动禁用并持久化（调用方负责提示）。
    func autoDisableReplaceRules(ids: [Int64]) async {
        guard let store, !ids.isEmpty else { return }
        let targets = replaceRules.filter { ids.contains($0.id) && $0.isEnabled }
        guard !targets.isEmpty else { return }
        for var rule in targets {
            rule.isEnabled = false
            try? await store.saveReplaceRule(rule)
        }
        await refreshReplaceRules()
    }

    /// 本书可用的全部替换规则：全局规则 + 本书手动规则。是否启用/作用域由引擎判断。
    func replaceRules(for book: Book) -> [ReplaceRule] {
        let latest = books.first(where: { $0.bookUrl == book.bookUrl }) ?? book
        let own = Set(latest.readConfig?.manualReplaceRuleIds ?? [])
        let allManual = manualReplaceRuleIDs
        let global = replaceRules.filter { !allManual.contains($0.id) }
        let manual = replaceRules.filter { own.contains($0.id) }
        return global + manual
    }

    /// 本书是否启用替换净化（默认开启，对齐 Android `replaceEnableDefault = true`）。
    func bookUsesReplaceRule(_ book: Book) -> Bool {
        let latest = books.first(where: { $0.bookUrl == book.bookUrl }) ?? book
        return latest.readConfig?.useReplaceRule ?? true
    }

    @discardableResult
    func setBookUseReplaceRule(bookUrl: String, enabled: Bool) async throws -> Book? {
        let store = try requireStore()
        guard var book = try await store.book(bookUrl: bookUrl) else { return nil }
        var config = book.readConfig ?? BookReadConfig()
        config.useReplaceRule = enabled
        book.readConfig = config
        try await store.saveBook(book)
        await refreshBooks()
        return book
    }

    /// 为某本书新增手动替换规则（排在全局规则之后执行），并记入该书的 manualReplaceRuleIds。
    @discardableResult
    func saveManualReplaceRule(_ rule: ReplaceRule, bookUrl: String) async throws -> ReplaceRule {
        let store = try requireStore()
        guard var book = try await store.book(bookUrl: bookUrl) else {
            throw LegadoError.storage("书籍不存在")
        }
        var saved = rule
        if saved.id == 0 {
            saved.id = (replaceRules.map(\.id).max() ?? 0) + 1
        }
        var config = book.readConfig ?? BookReadConfig()
        saved.order = 10000 + config.manualReplaceRuleIds.count
        try await store.saveReplaceRule(saved)
        if !config.manualReplaceRuleIds.contains(saved.id) {
            config.manualReplaceRuleIds.append(saved.id)
        }
        book.readConfig = config
        try await store.saveBook(book)
        await refreshReplaceRules()
        await refreshBooks()
        return saved
    }

    /// 删除某本书的手动替换规则，并从该书配置中移除关联。
    func deleteManualReplaceRule(id: Int64, bookUrl: String) async throws {
        let store = try requireStore()
        if var book = try await store.book(bookUrl: bookUrl), var config = book.readConfig,
           config.manualReplaceRuleIds.contains(id) {
            config.manualReplaceRuleIds.removeAll { $0 == id }
            book.readConfig = config
            try await store.saveBook(book)
        }
        try await store.deleteReplaceRule(id: id)
        await refreshReplaceRules()
        await refreshBooks()
    }
}
