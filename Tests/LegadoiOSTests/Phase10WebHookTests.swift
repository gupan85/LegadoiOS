import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoWebService

/// Phase 10 App 接线：LegadoWebService 的 hooks 必须覆盖 Phase 7 / 9 已实现的能力。
@Suite("Phase 10 App Web hooks 接线")
@MainActor
struct Phase10WebHookTests {

    private static let jsScript = #"""
    const config = {
      bookSourceUrl: "https://hook.test",
      bookSourceName: "Hook 测试源",
      bookSourceType: 0
    };
    function search(key, page) { return []; }
    function getChapters(book) { return []; }
    function getContent(book, chapter) { return ""; }
    """#

    @Test("JS 单文件书源 hook：通过 SourceImportExport 解析并返回 BookSource")
    func jsSourceImporterHook() async throws {
        let app = AppEnvironment()
        var hooks = WebServiceHooks()
        app.webHub.installPhaseHooks(into: &hooks)
        let importer = try #require(hooks.jsSourceImporter)
        let source = try await importer(Self.jsScript)
        #expect(source.bookSourceUrl == "https://hook.test")
        #expect(source.bookSourceName == "Hook 测试源")
        #expect(source.isJsSource)
    }

    @Test("段评 hook：缺少 bookUrl 时返回 200 + isSuccess=false 的 JSON，不抛错")
    func reviewHandlerMissingContext() async throws {
        let app = AppEnvironment()
        var hooks = WebServiceHooks()
        app.webHub.installPhaseHooks(into: &hooks)
        let handler = try #require(hooks.reviewHandler)

        let (status, body) = await handler("summary", [:])
        #expect(status == 200)
        let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        #expect(object?["isSuccess"] as? Bool == false)
        #expect((object?["errorMsg"] as? String ?? "").contains("未找到"))
    }

    @Test("段评 hook：旧版网页操作明确返回不支持")
    func reviewHandlerLegacyUnsupported() async throws {
        let app = AppEnvironment()
        var hooks = WebServiceHooks()
        app.webHub.installPhaseHooks(into: &hooks)
        let handler = try #require(hooks.reviewHandler)

        let (status, body) = await handler("openLegacy", [:])
        #expect(status == 200)
        let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        #expect(object?["isSuccess"] as? Bool == false)
        #expect((object?["errorMsg"] as? String ?? "").contains("旧版段评"))
    }
}
