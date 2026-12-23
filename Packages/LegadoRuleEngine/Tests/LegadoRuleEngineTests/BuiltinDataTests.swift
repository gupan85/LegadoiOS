import Testing
import Foundation
@testable import LegadoRuleEngine
import LegadoCore

@Suite("内置数据与模型兼容")
struct BuiltinDataTests {
    @Test("defaultData/bookSources.json 可解析且字段不丢")
    func builtinBookSources() throws {
        let data = try Data(contentsOf: Fixtures.url("defaultData/bookSources.json"))
        let sources = try JSONDecoder().decode([BookSource].self, from: data)
        #expect(sources.count == 1)
        let source = sources[0]
        #expect(source.bookSourceName == "消消乐听书")
        #expect(source.bookSourceUrl == "https://www.kaixin7days.com")
        #expect(source.bookSourceType == .audio)
        #expect(source.bookSourceGroup == "听书")
        #expect(source.groups == ["听书"])
        #expect(source.enabled == true)
        #expect(source.enabledExplore == true)
        #expect(source.exploreUrl?.hasPrefix("@js:") == true)
        #expect(source.searchUrl?.contains("findBookName") == true)
        #expect(source.ruleSearch?.bookList != nil)
        #expect(source.ruleBookInfo != nil)
        #expect(source.ruleToc != nil)
        #expect(source.ruleContent != nil)
        #expect(source.isJsSource == false)
    }

    @Test("夹具书源 JSON 全字段解析")
    func fixtureSource() throws {
        let source = try Fixtures.source("sources/fixture_source.json")
        #expect(source.bookSourceUrl == "https://fixture.test")
        #expect(source.bookSourceName == "夹具书源")
        #expect(source.groups == ["测试", "夹具"])
        #expect(source.customOrder == 7)
        #expect(source.concurrentRate == "20/1")
        #expect(source.bookUrlPattern == "https://fixture\\.test/book/\\d+")
        #expect(source.header?.contains("FixtureUA/1.0") == true)
        #expect(source.hasExplore)
        #expect(source.ruleExplore?.bookList == "class.book-item")
        #expect(source.ruleSearch?.coverUrl == "tag.img@data-src||tag.img@src")
        #expect(source.ruleBookInfo?.wordCount == "class.count@text##字数：##")
        #expect(source.ruleToc?.nextTocUrl == "class.next@href")
        #expect(source.ruleContent?.replaceRegex == "##广告：.*?。##")
        #expect(source.ruleContent?.nextContentUrl == "class.next-page@href")
    }

    @Test("BookSource 编解码 round-trip 保持关键字段")
    func roundTrip() throws {
        let original = try Fixtures.source("sources/fixture_source.json")
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(BookSource.self, from: data)
        #expect(decoded.bookSourceUrl == original.bookSourceUrl)
        #expect(decoded.ruleSearch == original.ruleSearch)
        #expect(decoded.ruleBookInfo == original.ruleBookInfo)
        #expect(decoded.ruleToc == original.ruleToc)
        #expect(decoded.ruleContent == original.ruleContent)
        #expect(decoded.ruleExplore == original.ruleExplore)
        #expect(decoded.exploreUrl == original.exploreUrl)
        #expect(decoded.header == original.header)
    }

    @Test("BookInfoRule 的 init 键与 Android JSON 对齐")
    func initKey() throws {
        let json = "{\"init\":\"class.item.0\",\"name\":\"tag.h3@text\",\"canReName\":\"true\"}"
        let rule = try JSONDecoder().decode(BookInfoRule.self, from: Data(json.utf8))
        #expect(rule.initRule == "class.item.0")
        #expect(rule.name == "tag.h3@text")
        #expect(rule.canReName == "true")
        let encoded = try JSONEncoder().encode(rule)
        let dict = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        #expect(dict?["init"] as? String == "class.item.0")
    }

    @Test("宽容解码：缺失字段、字符串型枚举、异常类型")
    func lenientDecode() throws {
        let json = """
        {"bookSourceUrl":"https://lenient.test","bookSourceName":"宽容源","bookSourceType":"2","ruleSearch":{"bookList":"li","name":"a@text"}}
        """
        let source = try JSONDecoder().decode(BookSource.self, from: Data(json.utf8))
        #expect(source.bookSourceType == .manga)
        #expect(source.enabled == true)
        #expect(source.enabledExplore == true)
        #expect(source.customOrder == 0)
        #expect(source.ruleSearch?.bookList == "li")
        #expect(source.ruleToc == nil)
        #expect(source.hasExplore == false)
    }
}
