import Testing
import Foundation
@testable import LegadoCore

@Suite("模型宽容解码")
struct ModelDecodingTests {
    @Test("书源缺失字段使用默认值")
    func bookSourceDefaults() throws {
        let json = #"{"bookSourceUrl":"https://example.com","bookSourceName":"示例"}"#
        let source = try JSONDecoder().decode(BookSource.self, from: Data(json.utf8))
        #expect(source.bookSourceUrl == "https://example.com")
        #expect(source.bookSourceName == "示例")
        #expect(source.enabled == true)
        #expect(source.enabledExplore == true)
        #expect(source.bookSourceType == .text)
        #expect(source.respondTime == 180_000)
    }

    @Test("ReadConfig 缺失字段使用 Android 默认值")
    func readConfigDefaults() throws {
        let config = try JSONDecoder().decode(ReadConfig.self, from: Data(#"{"textSize":26}"#.utf8))
        #expect(config.textSize == 26)
        #expect(config.lineSpacingExtra == 12)
        #expect(config.textFullJustify == true)
        #expect(config.textBottomJustify == false)
        #expect(config.pageAnimEInk == 4)
    }

    @Test("BookSource 往返编码保持字段")
    func bookSourceRoundTrip() throws {
        var source = BookSource(bookSourceUrl: "https://example.com", bookSourceName: "示例")
        source.ruleSearch = SearchRule(bookList: ".list > li", name: ".name@text")
        let data = try JSONEncoder().encode(source)
        let decoded = try JSONDecoder().decode(BookSource.self, from: data)
        #expect(decoded.ruleSearch?.bookList == ".list > li")
        #expect(decoded.ruleSearch?.name == ".name@text")
    }
}
