import Foundation
import LegadoCore
import LegadoReader

/// AppEnvironment 的高亮扩展：全局自动高亮规则 CRUD、本书生效规则、手动标注持久化。
extension AppEnvironment {
    func refreshHighlightRules() async {
        guard let store else { return }
        highlightRules = (try? await store.highlightRules()) ?? []
    }

    /// 全部高亮规则（`order` 升序，同序按 id）。
    var globalHighlightRules: [HighlightRule] {
        HighlightRuleEngine.ordered(highlightRules)
    }

    @discardableResult
    func saveHighlightRule(_ rule: HighlightRule) async throws -> HighlightRule {
        let store = try requireStore()
        var target = rule
        if target.id == 0 {
            target.id = (highlightRules.map(\.id).max() ?? 0) + 1
        }
        if target.uuid.isEmpty { target.uuid = UUID().uuidString }
        try await store.saveHighlightRule(target)
        await refreshHighlightRules()
        return target
    }

    func deleteHighlightRule(id: Int64) async throws {
        let store = try requireStore()
        try await store.deleteHighlightRule(id: id)
        await refreshHighlightRules()
    }

    /// 规则匹配超时后自动禁用并持久化（调用方负责提示）。
    func autoDisableHighlightRules(ids: [Int64]) async {
        guard let store, !ids.isEmpty else { return }
        let targets = highlightRules.filter { ids.contains($0.id) && $0.isEnabled }
        guard !targets.isEmpty else { return }
        for var rule in targets {
            rule.isEnabled = false
            try? await store.saveHighlightRule(rule)
        }
        await refreshHighlightRules()
    }

    /// 本书生效的高亮规则：启用、作用域匹配书名或作者，按 execution order 排序。
    func highlightRules(for book: Book) -> [HighlightRule] {
        HighlightRuleEngine.ordered(highlightRules).filter {
            HighlightRuleEngine.isApplicable($0, bookName: book.name, bookAuthor: book.author)
        }
    }

    /// 读取本书全部手动标注，按章节与字符位置排序。
    func highlights(for bookUrl: String) async -> [BookHighlight] {
        guard let store else { return [] }
        let list = (try? await store.highlights(bookUrl: bookUrl)) ?? []
        return list.sorted {
            ($0.chapterIndex, $0.chapterPos, $0.time) < ($1.chapterIndex, $1.chapterPos, $1.time)
        }
    }

    func saveHighlight(_ highlight: BookHighlight) async throws {
        let store = try requireStore()
        try await store.saveHighlight(highlight)
    }

    func deleteHighlight(id: String) async throws {
        let store = try requireStore()
        try await store.deleteHighlight(id: id)
    }
}
