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
        #expect(config.paddingLeft == 20)
        #expect(config.paddingRight == 20)
        #expect(ReadConfig().paddingLeft == 20)
        #expect(ReadConfig().paddingRight == 20)
    }

    @Test("ReadConfig 夜间页眉页脚配色缺失时回退夜间默认值并可往返")
    func readConfigNightTipDefaults() throws {
        let legacy = try JSONDecoder().decode(
            ReadConfig.self,
            from: Data(##"{"tipColor":"#5C5C5C","tipDividerColor":"#BDBDBD"}"##.utf8)
        )
        #expect(legacy.tipColor == "#5C5C5C")
        #expect(legacy.tipDividerColor == "#BDBDBD")
        #expect(legacy.tipColorNight == "#8A8A8A")
        #expect(legacy.tipDividerColorNight == "#3A3A3A")

        var custom = ReadConfig()
        custom.tipColorNight = "#8C97A4"
        custom.tipDividerColorNight = "#3A4654"
        let roundTrip = try JSONDecoder().decode(ReadConfig.self, from: JSONEncoder().encode(custom))
        #expect(roundTrip.tipColorNight == "#8C97A4")
        #expect(roundTrip.tipDividerColorNight == "#3A4654")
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
