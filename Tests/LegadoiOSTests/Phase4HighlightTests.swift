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

        // 选区只碰到标注的一部分也整条删除（笔记随之删除，不再拆分左右片段）
        let bodyLines = model.pages.first?.lines.filter { !$0.isTitle && !$0.isImage } ?? []
        if bodyLines.count >= 2 {
            let start = bodyLines[0].chapterPosition
            let end = bodyLines[1].chapterPosition + max(1, bodyLines[1].charLength)
            let whole = NSRange(location: start, length: max(4, end - start))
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
            #expect(remaining.isEmpty)
            let dbRemaining = try await app.highlights(for: book.bookUrl).filter { $0.chapterPosEnd > whole.location && $0.chapterPos < whole.location + whole.length }
            #expect(dbRemaining.isEmpty)
        }
    }

    @Test("部分选区整条删除、跨多条一起删、边界相接不删且只作用于手动标注")
    func manualHighlightWholeDeleteSemantics() async throws {
        let (app, _) = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)

        let bodyLines = model.pages.first?.lines.filter { !$0.isTitle && !$0.isImage } ?? []
        let base = (bodyLines.first?.chapterPosition ?? 0) + 2
        let style = HighlightStyle.manualPresets[0].style
        // 4 段互不重叠的手动高亮：A(12) B(10) C(10) D(10)
        let a = NSRange(location: base, length: 12)
        let b = NSRange(location: base + 20, length: 10)
        let c = NSRange(location: base + 40, length: 10)
        let d = NSRange(location: base + 60, length: 10)
        for r in [a, b, c, d] {
            await model.applyNativeHighlight(range: r, style: style, text: "")
        }
        #expect(model.highlights.count == 4)

        // A 挂笔记，只选 A 中间 2 字 → A 与笔记整条删除，其余保留
        let hA = try #require(model.highlights.first(where: { $0.chapterPos == a.location }))
        model.startNoteEditing(hA)
        model.noteDraft = "A的笔记"
        model.saveNoteEditing()
        try await waitUntil { model.highlights.contains(where: { $0.note == "A的笔记" }) }
        await model.deleteNativeHighlights(intersecting: NSRange(location: a.location + 4, length: 2))
        #expect(model.highlights.count == 3)
        #expect(!model.highlights.contains { $0.chapterPos == a.location })
        #expect(try await app.highlights(for: book.bookUrl).count == 3)

        // 选区横跨 C 尾部与 D 头部（C 止于 base+50，D 起于 base+60）→ C、D 一起删，B 保留
        await model.deleteNativeHighlights(intersecting: NSRange(location: c.location + 6, length: 16))
        #expect(Set(model.highlights.map(\.chapterPos)) == Set([b.location]))

        // 选区紧贴 B 左右边界（交集为空）→ B 不删
        await model.deleteNativeHighlights(intersecting: NSRange(location: b.location - 2, length: 2))
        await model.deleteNativeHighlights(intersecting: NSRange(location: b.location + b.length, length: 2))
        #expect(model.highlights.count == 1)
        #expect(model.highlights.first?.chapterPos == b.location)
    }

    @Test("删笔记也删底色：清空保存或显式删除笔记均移除底色；删底色连带删笔记")
    func noteAndHighlightDeleteLinkage() async throws {
        let (app, _) = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        let bodyLines = model.pages.first?.lines.filter { !$0.isTitle && !$0.isImage } ?? []
        let base = (bodyLines.first?.chapterPosition ?? 0) + 4
        let style = HighlightStyle.manualPresets[1].style

        // 1. 清空已有笔记保存 → 底色一起消失
        await model.applyNativeHighlight(range: NSRange(location: base, length: 8), style: style, text: "")
        var h = try #require(model.highlights.first)
        model.startNoteEditing(h)
        model.noteDraft = "笔记一"
        model.saveNoteEditing()
        try await waitUntil { model.highlights.contains(where: { $0.note == "笔记一" }) }

        h = try #require(model.highlights.first)
        model.startNoteEditing(h)
        model.noteDraft = "   "
        model.saveNoteEditing()
        try await waitUntil { model.highlights.isEmpty }
        #expect(try await app.highlights(for: book.bookUrl).isEmpty)

        // 2. 弹窗显式「删除笔记」→ 底色一起消失
        await model.applyNativeHighlight(range: NSRange(location: base + 20, length: 8), style: style, text: "")
        h = try #require(model.highlights.first)
        model.startNoteEditing(h)
        model.noteDraft = "笔记二"
        model.saveNoteEditing()
        try await waitUntil { model.highlights.contains(where: { $0.note == "笔记二" }) }
        model.startNoteEditing(try #require(model.highlights.first))
        model.deleteNoteEditing()
        try await waitUntil { model.highlights.isEmpty }
        #expect(try await app.highlights(for: book.bookUrl).isEmpty)

        // 3. 原本无笔记的标注把空草稿保存 → 不误删底色；随后删底色 → 笔记一起消失
        await model.applyNativeHighlight(range: NSRange(location: base + 40, length: 8), style: style, text: "")
        h = try #require(model.highlights.first)
        model.startNoteEditing(h)
        model.noteDraft = ""
        model.saveNoteEditing()
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.highlights.count == 1)

        model.startNoteEditing(try #require(model.highlights.first))
        model.noteDraft = "随底色删"
        model.saveNoteEditing()
        try await waitUntil { model.highlights.contains(where: { $0.note == "随底色删" }) }
        await model.deleteHighlight(try #require(model.highlights.first))
        #expect(model.highlights.isEmpty)
        #expect(try await app.highlights(for: book.bookUrl).isEmpty)
    }

    @Test("高亮叠加刷新只推进显示 token，不改变分页版本与页面字符映射")
    func highlightOverlayRefreshDoesNotRepaginate() async throws {
        let (app, _) = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)

        let bodyLine = try #require(model.pages.first?.lines.first(where: { !$0.isTitle && !$0.isImage }))
        let unit = model.currentUnit
        let baseline = try #require(model.pageDisplayContents(forUnit: unit, scheme: .light).first)
        let revBefore = model.pagesRevision
        let tokenBefore = model.renderToken(scheme: .light)

        model.benchmarkRebuildHighlightOverlays()
        #expect(model.renderToken(scheme: .light) != tokenBefore)
        #expect(model.pagesRevision == revBefore)

        let localRange = NSRange(location: 2, length: 2)
        let chapterRange = try #require(baseline.chapterRange(forLocal: localRange))
        await model.applyNativeHighlight(range: chapterRange, style: HighlightStyle.manualPresets[1].style, text: "")
        let afterApply = try #require(model.pageDisplayContents(forUnit: unit, scheme: .light).first)
        #expect(model.pagesRevision == revBefore)
        #expect(afterApply.chapterOffsets == baseline.chapterOffsets)
        #expect(afterApply.visibleLength == baseline.visibleLength)
        #expect(afterApply.manualHighlights.contains { NSIntersectionRange($0.range, chapterRange).length > 0 })
        #expect(afterApply.bodyAttributed != baseline.bodyAttributed)
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                Issue.record("等待条件超时")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

