import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoReader

@Suite("Phase 4 替换净化", .serialized)
@MainActor
struct Phase4ReplaceTests {

    private func makeEnvironment() async throws -> (app: AppEnvironment, path: String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-phase4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("test.db").path
        let store = try LegadoStore(path: path)
        let app = AppEnvironment(store: store)
        await app.refreshBooks()
        await app.refreshReplaceRules()
        return (app, path)
    }

    private func sampleBook(in app: AppEnvironment) async throws -> Book {
        try await app.importLocalBook(data: Data(LocalBookImporter.uiTestSampleText().utf8), fileName: "测试样书.txt")
    }

    @Test("全局规则新增/持久化/停用/自动禁用/删除")
    func globalRuleCRUD() async throws {
        let (app, path) = try await makeEnvironment()
        var saved = try await app.saveReplaceRule(ReplaceRule(
            id: 0, name: "去广告", pattern: "广告", replacement: "",
            isRegex: false, scopeTitle: false, scopeContent: true,
            group: "通用", timeoutMillisecond: 2000, order: 2
        ))
        #expect(saved.id == 1)
        #expect(app.replaceRules.count == 1)
        #expect(app.globalReplaceRules.map(\.id) == [saved.id])

        // 重新打开数据库后仍存在
        let reopened = AppEnvironment(store: try LegadoStore(path: path))
        await reopened.refreshReplaceRules()
        #expect(reopened.globalReplaceRules.count == 1)
        #expect(reopened.globalReplaceRules.first?.name == "去广告")
        #expect(reopened.globalReplaceRules.first?.group == "通用")
        #expect(reopened.globalReplaceRules.first?.isRegex == false)
        #expect(reopened.globalReplaceRules.first?.timeoutMillisecond == 2000)
        #expect(reopened.globalReplaceRules.first?.order == 2)

        // 更新内容并停用
        saved.isEnabled = false
        saved.pattern = "广告|推广"
        saved.isRegex = true
        saved.order = 5
        _ = try await app.saveReplaceRule(saved)
        #expect(app.replaceRules.first?.isEnabled == false)
        #expect(app.replaceRules.first?.pattern == "广告|推广")
        #expect(app.replaceRules.first?.order == 5)

        // 超时自动禁用并持久化
        saved.isEnabled = true
        _ = try await app.saveReplaceRule(saved)
        #expect(app.replaceRules.first?.isEnabled == true)
        await app.autoDisableReplaceRules(ids: [saved.id])
        #expect(app.replaceRules.first?.isEnabled == false)
        let reopenedAfterDisable = AppEnvironment(store: try LegadoStore(path: path))
        await reopenedAfterDisable.refreshReplaceRules()
        #expect(reopenedAfterDisable.replaceRules.first?.isEnabled == false)

        // 删除
        try await app.deleteReplaceRule(id: saved.id)
        #expect(app.replaceRules.isEmpty)
        #expect(app.globalReplaceRules.isEmpty)
    }

    @Test("本书手动替换规则：仅本书生效、排序靠后、持久化与删除")
    func manualRuleLifecycle() async throws {
        let (app, path) = try await makeEnvironment()
        let bookA = try await sampleBook(in: app)
        let bookB = try await app.importLocalBook(
            data: Data(LocalBookImporter.uiTestSampleText(chapterCount: 2).utf8), fileName: "另一本.txt"
        )
        let global = try await app.saveReplaceRule(ReplaceRule(
            id: 0, name: "全局规则", pattern: "推广", replacement: "", isRegex: false, order: 1
        ))
        let manual = try await app.saveManualReplaceRule(ReplaceRule(
            id: 0, name: "手动替换", pattern: "清晨的薄雾", replacement: "黎明的薄雾",
            isRegex: false, scopeTitle: false, scopeContent: true
        ), bookUrl: bookA.bookUrl)

        #expect(global.id == 1)
        #expect(manual.id == 2)
        #expect(manual.order == 10000)
        #expect(app.manualReplaceRuleIDs == [manual.id])
        #expect(app.globalReplaceRules.map(\.id) == [global.id])
        #expect(app.replaceRules(for: bookA).map(\.id) == [global.id, manual.id])
        #expect(app.replaceRules(for: bookB).map(\.id) == [global.id])
        #expect(app.books.first(where: { $0.bookUrl == bookA.bookUrl })?.readConfig?.manualReplaceRuleIds == [manual.id])

        // 重新打开后仍关联本书，且不出现在全局列表
        let reopened = AppEnvironment(store: try LegadoStore(path: path))
        await reopened.refreshBooks()
        await reopened.refreshReplaceRules()
        let restored = try #require(reopened.books.first(where: { $0.bookUrl == bookA.bookUrl }))
        #expect(restored.readConfig?.manualReplaceRuleIds == [manual.id])
        #expect(reopened.globalReplaceRules.map(\.id) == [global.id])
        #expect(reopened.replaceRules(for: restored).map(\.id) == [global.id, manual.id])

        // 第二条手动规则排在后面
        let second = try await app.saveManualReplaceRule(ReplaceRule(
            id: 0, name: "手动替换", pattern: "薄雾", replacement: "雾气",
            isRegex: false, scopeTitle: false
        ), bookUrl: bookA.bookUrl)
        #expect(second.order == 10001)
        #expect(app.replaceRules(for: bookA).map(\.id) == [global.id, manual.id, second.id])

        // 删除手动规则：关联移除、全局规则保留
        try await app.deleteManualReplaceRule(id: manual.id, bookUrl: bookA.bookUrl)
        #expect(app.manualReplaceRuleIDs == [second.id])
        #expect(app.globalReplaceRules.map(\.id) == [global.id])
        #expect(app.books.first(where: { $0.bookUrl == bookA.bookUrl })?.readConfig?.manualReplaceRuleIds == [second.id])
    }

    @Test("本书替换开关：默认开启、关闭持久化、可重新开启")
    func bookUseReplaceRulePersistence() async throws {
        let (app, path) = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        #expect(app.bookUsesReplaceRule(book))

        let updated = try #require(try await app.setBookUseReplaceRule(bookUrl: book.bookUrl, enabled: false))
        #expect(updated.readConfig?.useReplaceRule == false)
        #expect(!app.bookUsesReplaceRule(updated))

        // 重新打开后保持关闭
        let reopened = AppEnvironment(store: try LegadoStore(path: path))
        await reopened.refreshBooks()
        let restored = try #require(reopened.books.first(where: { $0.bookUrl == book.bookUrl }))
        #expect(restored.readConfig?.useReplaceRule == false)
        #expect(reopened.bookUsesReplaceRule(restored) == false)

        let enabled = try #require(try await app.setBookUseReplaceRule(bookUrl: book.bookUrl, enabled: true))
        #expect(app.bookUsesReplaceRule(enabled))
    }

    @Test("阅读器替换净化：命中统计、预览临时跳过、开关回退、手动规则增删")
    func readerReplacePreviewAndManualRules() async throws {
        let (app, _) = try await makeEnvironment()
        let rule = try await app.saveReplaceRule(ReplaceRule(
            id: 0, name: "清晨", pattern: "清晨的薄雾", replacement: "黎明的薄雾",
            isRegex: false, scopeTitle: false, scopeContent: true
        ))
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        #expect(model.replaceHitRuleCount == 1)
        #expect(model.replaceMatchCount >= 1)

        // 默认预览：规则命中并给出净化后文本
        let preview = try #require(await model.previewReplace())
        #expect(preview.useReplaceRule)
        #expect(preview.rules.map(\.id) == [rule.id])
        #expect(preview.appliedRuleIDs == [rule.id])
        #expect(preview.replacedText.contains("黎明的薄雾"))
        #expect(!preview.replacedText.contains("清晨的薄雾"))
        #expect(preview.originalText.contains("清晨的薄雾"))
        #expect((preview.matches[rule.id] ?? 0) >= 1)

        // 预览临时跳过规则：只影响本次预览，不改规则本身
        let excluded = try #require(await model.previewReplace(excluding: [rule.id]))
        #expect(excluded.rules.map(\.id) == [rule.id])
        #expect(excluded.appliedRuleIDs.isEmpty)
        #expect(excluded.replacedText == preview.originalText)
        #expect(excluded.excludedRuleIDs == [rule.id])
        #expect(app.replaceRules.first?.isEnabled == true)

        // 非法手动规则被拒绝
        let invalid = await model.addManualReplaceRule(pattern: "(", replacement: "", isRegex: true)
        #expect(invalid != nil)

        // 关闭本书替换净化：重新加载后回退原文，预览也不再生效
        await model.setUseReplaceRule(false)
        #expect(!model.useReplaceRuleEnabled)
        #expect(model.replaceHitRuleCount == 0)
        let disabledPreview = try #require(await model.previewReplace())
        #expect(!disabledPreview.useReplaceRule)
        #expect(disabledPreview.replacedText.contains("清晨的薄雾"))
        #expect(!disabledPreview.replacedText.contains("黎明的薄雾"))

        // 添加本书手动替换规则（标题与正文）
        let error = await model.addManualReplaceRule(
            pattern: "山雨", replacement: "山风雨", isRegex: false,
            scopeTitle: true, scopeContent: true
        )
        #expect(error == nil)
        let manualID = try #require(model.book.readConfig?.manualReplaceRuleIds.first)
        #expect(app.globalReplaceRules.map(\.id) == [rule.id])
        #expect(app.manualReplaceRuleIDs == [manualID])
        // 开关仍关闭时手动规则不生效
        #expect(model.replaceHitRuleCount == 0)

        // 重新开启：全局规则与手动规则同时命中（手动规则命中标题「山雨欲来」）
        await model.setUseReplaceRule(true)
        #expect(model.useReplaceRuleEnabled)
        #expect(model.replaceHitRuleCount == 2)
        #expect(model.replaceMatchCount >= 2)
        let manualPreview = try #require(await model.previewReplace())
        #expect(manualPreview.rules.map(\.id) == [rule.id, manualID])
        #expect(manualPreview.title.contains("山风雨"))
        #expect(!manualPreview.title.contains("山雨欲来") || manualPreview.title.contains("山风雨"))
        #expect(manualPreview.title == "第一章 山风雨欲来")

        // 删除手动规则：重新净化后只剩全局规则命中
        await model.deleteManualReplaceRule(id: manualID)
        #expect(model.book.readConfig?.manualReplaceRuleIds.isEmpty == true)
        #expect(model.replaceHitRuleCount == 1)
        #expect(app.manualReplaceRuleIDs.isEmpty)
        #expect(app.globalReplaceRules.map(\.id) == [rule.id])
    }

    @Test("替换预览中超时的规则会真正自动禁用并持久化")
    func previewTimeoutDisablesRule() async throws {
        let (app, path) = try await makeEnvironment()
        let book = try await app.importLocalBook(
            data: Data((String(repeating: "a", count: 24) + "!").utf8),
            fileName: "超时正则.txt"
        )
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)

        let slow = try await app.saveReplaceRule(ReplaceRule(
            id: 0, name: "慢正则", pattern: "(a+)+$", replacement: "!",
            isRegex: true, scopeTitle: false, scopeContent: true, timeoutMillisecond: 10
        ))
        let preview = try #require(await model.previewReplace())
        #expect(preview.timedOutRuleIDs.contains(slow.id))
        #expect(app.replaceRules.first(where: { $0.id == slow.id })?.isEnabled == false)

        let reopened = AppEnvironment(store: try LegadoStore(path: path))
        await reopened.refreshReplaceRules()
        #expect(reopened.replaceRules.first(where: { $0.id == slow.id })?.isEnabled == false)
    }

    @Test("替换预览对比区文本截断：仅展示前 N 字并标记截断")
    func comparisonSnippetTruncation() {
        let limit = ReaderReplaceSheet.comparisonPreviewCharacterLimit
        let short = String(repeating: "字", count: limit)
        let exact = ReaderReplaceSheet.comparisonSnippet(short)
        #expect(exact.text == short)
        #expect(!exact.truncated)

        let long = String(repeating: "字", count: limit + 5)
        let truncated = ReaderReplaceSheet.comparisonSnippet(long)
        #expect(truncated.truncated)
        #expect(truncated.text.count == limit)
        #expect(long.hasPrefix(truncated.text))
    }
}
