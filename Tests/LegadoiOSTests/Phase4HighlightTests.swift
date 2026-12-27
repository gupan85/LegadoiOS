import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoReader

@Suite("Phase 4 高亮规则与手动标注", .serialized)
@MainActor
struct Phase4HighlightTests {

    private func makeEnvironment() async throws -> (app: AppEnvironment, path: String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-phase4hl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("test.db").path
        let store = try LegadoStore(path: path)
        let app = AppEnvironment(store: store)
        await app.refreshBooks()
        await app.refreshHighlightRules()
        return (app, path)
    }

    private func sampleBook(in app: AppEnvironment) async throws -> Book {
        try await app.importLocalBook(data: Data(LocalBookImporter.uiTestSampleText().utf8), fileName: "测试样书.txt")
    }

    @Test("全局高亮规则新增/持久化/停用/超时自动禁用/删除")
    func globalRuleCRUD() async throws {
        let (app, path) = try await makeEnvironment()
        let style = HighlightStyle.manualPresets[0].style
        var saved = try await app.saveHighlightRule(HighlightRule(
            id: 0, name: "高亮薄雾", pattern: "薄雾", isRegex: false, scope: "测试样书",
            isEnabled: true, style: style.jsonString(), order: 3, timeoutMillisecond: 2000,
            group: "通用", applyToTitle: false, applyToBody: true
        ))
        #expect(saved.id == 1)
        #expect(app.highlightRules.count == 1)
        #expect(app.globalHighlightRules.map(\.id) == [saved.id])
        #expect(HighlightStyle.decode(app.highlightRules.first?.style ?? "") == style)

        // 重新打开数据库后仍存在
        let reopened = AppEnvironment(store: try LegadoStore(path: path))
        await reopened.refreshHighlightRules()
        let restored = try #require(reopened.highlightRules.first)
        #expect(restored.name == "高亮薄雾")
        #expect(restored.pattern == "薄雾")
        #expect(restored.scope == "测试样书")
        #expect(restored.group == "通用")
        #expect(restored.order == 3)
        #expect(restored.timeoutMillisecond == 2000)
        #expect(restored.isRegex == false)
        #expect(restored.applyToTitle == false)
        #expect(restored.applyToBody == true)

        // 更新并停用
        saved.isEnabled = false
        saved.order = 0
        saved.pattern = "薄雾|清晨"
        saved.isRegex = true
        saved.applyToTitle = true
        _ = try await app.saveHighlightRule(saved)
        #expect(app.highlightRules.first?.isEnabled == false)
        #expect(app.highlightRules.first?.order == 0)
        #expect(app.highlightRules.first?.pattern == "薄雾|清晨")
        #expect(app.highlightRules.first?.isRegex == true)
        #expect(app.highlightRules.first?.applyToTitle == true)

        // 匹配超时自动禁用并持久化
        saved.isEnabled = true
        _ = try await app.saveHighlightRule(saved)
        #expect(app.highlightRules.first?.isEnabled == true)
        await app.autoDisableHighlightRules(ids: [saved.id])
        #expect(app.highlightRules.first?.isEnabled == false)
        let reopenedAfterDisable = AppEnvironment(store: try LegadoStore(path: path))
        await reopenedAfterDisable.refreshHighlightRules()
        #expect(reopenedAfterDisable.highlightRules.first?.isEnabled == false)

        // 删除
        try await app.deleteHighlightRule(id: saved.id)
        #expect(app.highlightRules.isEmpty)
        #expect(app.globalHighlightRules.isEmpty)
    }

    @Test("高亮规则作用域/排序与阅读器手动标注全流程")
    func readerHighlightRulesAndManualHighlight() async throws {
        let (app, path) = try await makeEnvironment()
        let fill = HighlightStyle.manualPresets[0].style
        let scopedOut = try await app.saveHighlightRule(HighlightRule(
            id: 0, name: "别的书高亮", pattern: "清晨", isRegex: false, scope: "别的书",
            style: fill.jsonString(), order: 0, applyToTitle: true, applyToBody: false
        ))
        let body = try await app.saveHighlightRule(HighlightRule(
            id: 0, name: "高亮薄雾", pattern: "薄雾", isRegex: false,
            style: fill.jsonString(), order: 2, applyToTitle: false, applyToBody: true
        ))
        let book = try await sampleBook(in: app)

        // 本书生效规则按 order/id 排序，作用域不匹配的排除
        #expect(app.highlightRules(for: book).map(\.id) == [body.id])
        #expect(!app.highlightRules(for: book).contains(where: { $0.id == scopedOut.id }))

        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        #expect(model.ruleHighlightMatchCount >= 1)
        #expect(model.currentHighlightCount == 0)
        #expect(model.highlights.isEmpty)

        // 任意字符区间标注（原生长按选字后的高亮动作）
        let geometry = model.plan.geometry
        let line = try #require(model.pages.first?.lines.first(where: { !$0.isTitle && !$0.isImage }))
        let range = NSRange(location: line.chapterPosition, length: max(1, line.charLength))
        _ = geometry
        await model.applyNativeHighlight(range: range, style: HighlightStyle.manualPresets[1].style, text: "")
        #expect(model.currentHighlightCount == 1)
        let stored = try await app.highlights(for: book.bookUrl)
        #expect(stored.count == 1)
        #expect(stored.first?.chapterPos == range.location)
        #expect(stored.first?.chapterPosEnd == range.location + range.length)
        #expect(stored.first?.bookText.isEmpty == false)
        #expect(stored.first?.style == HighlightStyle.manualPresets[1].style.jsonString())

        // 改色
        let target = try #require(stored.first)
        await model.recolorNativeHighlight(target, style: HighlightStyle.manualPresets[2].style)
        #expect(model.highlights.first?.style == HighlightStyle.manualPresets[2].style.jsonString())

        // 删除选区覆盖的标注
        await model.deleteNativeHighlights(intersecting: range)
        #expect(model.currentHighlightCount == 0)
        #expect(try await app.highlights(for: book.bookUrl).isEmpty)

        // 再写一条标注并重新打开数据库验证持久化
        await model.applyNativeHighlight(range: range, style: HighlightStyle.manualPresets[1].style, text: "")
        #expect(model.currentHighlightCount == 1)
        let reopenedStore = try LegadoStore(path: path)
        let cached = try await reopenedStore.highlights(bookUrl: book.bookUrl)
        #expect(cached.count == 1)
        #expect(cached.first?.bookText.isEmpty == false)

        // 部分删除：区间相减，左侧保留（笔记归左），右侧拆分
        let bodyLines = model.pages.first?.lines.filter { !$0.isTitle && !$0.isImage } ?? []
        if bodyLines.count >= 2 {
            let start = bodyLines[0].chapterPosition
            let end = bodyLines[1].chapterPosition + max(1, bodyLines[1].charLength)
            let whole = NSRange(location: start, length: max(2, end - start))
            await model.applyNativeHighlight(range: whole, style: HighlightStyle.manualPresets[0].style, text: "")
            if let h = model.highlights.first(where: { $0.chapterPos == whole.location }) {
                model.startNoteEditing(h)
                model.noteDraft = "原笔记"
                model.saveNoteEditing()
                for _ in 0..<50 where !model.highlights.contains(where: { $0.note == "原笔记" }) {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
            }
            let cut = NSRange(location: whole.location + 1, length: 1)
            await model.deleteNativeHighlights(intersecting: cut)
            let remaining = model.highlights.filter { $0.chapterPosEnd > whole.location && $0.chapterPos < whole.location + whole.length }
            #expect(remaining.count == 2)
            #expect(remaining.first(where: { $0.chapterPos == whole.location })?.note == "原笔记")
        }
    }
}

