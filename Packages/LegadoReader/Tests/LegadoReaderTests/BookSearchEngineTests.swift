import Testing
import Foundation
@testable import LegadoReader
import LegadoCore

@Suite("书内搜索内核")
struct BookSearchEngineTests {

    @Test("字面量匹配：UTF-16 偏移、非重叠、区分大小写、空关键词")
    func literalMatches() {
        let text = "清晨的薄雾还没有散去，薄雾很轻。"
        let ranges = BookSearchEngine.findMatches(in: text, query: "薄雾", isRegex: false)
        #expect(ranges.map { [$0.location, $0.length] } == [[3, 2], [11, 2]])

        // 非重叠前进
        let repeated = BookSearchEngine.findMatches(in: "aaaa", query: "aa", isRegex: false)
        #expect(repeated.map { $0.location } == [0, 2])

        // 字面量区分大小写且按字面解释元字符
        let caseText = "Abc abc (a+b)"
        #expect(BookSearchEngine.findMatches(in: caseText, query: "abc", isRegex: false).map { $0.location } == [4])
        #expect(BookSearchEngine.findMatches(in: caseText, query: "(", isRegex: false).map { $0.location } == [8])

        // 空关键词/空文本不匹配
        #expect(BookSearchEngine.findMatches(in: text, query: "", isRegex: false).isEmpty)
        #expect(BookSearchEngine.findMatches(in: "", query: "薄雾", isRegex: false).isEmpty)

        // 单章搜索生成条目
        let matches = BookSearchEngine.search(
            text: text, chapterIndex: 2, chapterTitle: "第三章 青石巷",
            query: "薄雾", isRegex: false
        )
        #expect(matches.count == 2)
        #expect(matches[0].position == 3 && matches[0].length == 2)
        #expect(matches[0].matchedText == "薄雾")
        #expect(matches[0].chapterIndex == 2 && matches[0].chapterTitle == "第三章 青石巷")
        #expect(matches[0].query == "薄雾" && !matches[0].isRegex)
        #expect(matches[0].id != matches[1].id)
        #expect(matches[0].snippetMatchOffset == 3 && matches[0].snippetMatchLength == 2)
    }

    @Test("正则匹配、零宽跳过与非法正则")
    func regexMatches() throws {
        let text = "第1章 2026年12月23日 第2章 2027年"
        let years = BookSearchEngine.findMatches(in: text, query: "20\\d{2}", isRegex: true)
        #expect(years.count == 2)
        #expect(years.map { $0.length } == [4, 4])

        // 正则非贪婪：命中从「薄雾」到「脚步」
        let phraseText = "清晨的薄雾还没有散去，脚步声由远及近。"
        let phrase = BookSearchEngine.findMatches(in: phraseText, query: "薄雾.*?脚步", isRegex: true)
        #expect(phrase.count == 1)
        let phraseString = (phraseText as NSString).substring(with: try #require(phrase.first))
        #expect(phraseString == "薄雾还没有散去，脚步")

        // 零宽匹配跳过，避免无限推进
        #expect(BookSearchEngine.findMatches(in: "bbb", query: "a*", isRegex: true).isEmpty)

        // 非法正则返回空且校验报错
        #expect(BookSearchEngine.findMatches(in: text, query: "(", isRegex: true).isEmpty)
        let error = BookSearchEngine.validationError(pattern: "(", isRegex: true)
        #expect(error?.contains("正则表达式无效") == true)
    }

    @Test("输入校验：空关键词/空白/合法正则与字面量")
    func validation() {
        #expect(BookSearchEngine.validationError(pattern: "", isRegex: false) == "请输入搜索内容")
        #expect(BookSearchEngine.validationError(pattern: "   \n", isRegex: false) == "请输入搜索内容")
        #expect(BookSearchEngine.validationError(pattern: "薄雾", isRegex: false) == nil)
        #expect(BookSearchEngine.validationError(pattern: "(", isRegex: false) == nil)
        #expect(BookSearchEngine.validationError(pattern: "薄雾|晨雾", isRegex: true) == nil)
        #expect(BookSearchEngine.validationError(pattern: "[a-", isRegex: true) != nil)
    }

    @Test("上下文片段：±20 UTF-16、长文本截断、组合字符边界不劈开代理对")
    func snippetBoundaries() throws {
        let sentence = "清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声，挑着担子的货郎沿街叫卖，声音在巷子深处回荡。"
        let ns = sentence as NSString
        let matches = BookSearchEngine.findMatches(in: sentence, query: "薄雾", isRegex: false)
        let first = try #require(matches.first)
        let piece = try #require(BookSearchEngine.snippet(in: sentence, match: first))
        #expect(piece.matchOffset == first.location)
        #expect(piece.matchLength == first.length)
        // 3 个前置字符 + 2 个命中字符 + 20 个后置字符
        #expect((piece.text as NSString).length == 25)
        #expect((piece.text as NSString).substring(
            with: NSRange(location: piece.matchOffset, length: piece.matchLength)
        ) == "薄雾")
        #expect(ns.length > 25)

        // 起始位置在代理对之间时回退到组合字符起点，结束位置向前补全整个字符
        let emoji = "A😀B薄雾C😀D"
        let emojiNS = emoji as NSString
        let emojiRange = emojiNS.range(of: "薄雾")
        let emojiPiece = try #require(BookSearchEngine.snippet(in: emoji, match: emojiRange, context: 2))
        #expect(emojiPiece.text == "😀B薄雾C😀")
        #expect(emojiPiece.matchOffset == 3)
        #expect(emojiPiece.matchLength == 2)

        // 上下文为 0 时只含命中本身
        let tight = try #require(BookSearchEngine.snippet(in: sentence, match: first, context: 0))
        #expect(tight.text == "薄雾" && tight.matchOffset == 0)

        // 越界范围不生成片段
        #expect(BookSearchEngine.snippet(in: sentence, match: NSRange(location: ns.length, length: 1)) == nil)
    }

    @Test("搜索范围：全书/向后/向前过滤与倒序")
    func scopeSelection() {
        func chapter(_ index: Int, _ text: String) -> [BookSearchMatch] {
            BookSearchEngine.search(
                text: text, chapterIndex: index, chapterTitle: "第\(index + 1)章",
                query: "薄雾", isRegex: false
            )
        }
        let all = chapter(0, "薄雾薄雾") + chapter(1, "薄雾薄雾") + chapter(2, "薄雾薄雾薄雾")
        #expect(all.count == 7)
        #expect(BookSearchEngine.select(all, options: BookSearchOptions(scope: .all)).count == 7)

        // 锚点在第 2 章（index 1）偏移 1：向后从该位置起，向前从该位置止并整体倒序
        let anchor = BookSearchAnchor(chapterIndex: 1, position: 1)
        let down = BookSearchEngine.select(all, options: BookSearchOptions(scope: .down, anchor: anchor))
        #expect(down.map { [$0.chapterIndex, $0.position] } == [[1, 2], [2, 0], [2, 2], [2, 4]])
        let up = BookSearchEngine.select(all, options: BookSearchOptions(scope: .up, anchor: anchor))
        #expect(up.map { [$0.chapterIndex, $0.position] } == [[1, 0], [0, 2], [0, 0]])

        // 锚点缺失时按全书处理，结果不被过滤或倒序
        #expect(BookSearchEngine.select(all, options: BookSearchOptions(scope: .down)).count == 7)
        #expect(BookSearchEngine.select(all, options: BookSearchOptions(scope: .up)).map { $0.chapterIndex } == all.map { $0.chapterIndex })
    }

    @Test("100 万字（缓存文本）字面量/正则/完整搜索均在 1s 内")
    func millionCharacterSearchUnderOneSecond() {
        let sentence = "清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声。"
        let unitLength = (sentence as NSString).length
        let repeatCount = 1_000_000 / unitLength + 1
        let text = String(repeating: sentence, count: repeatCount)
        #expect((text as NSString).length >= 1_000_000)

        // 字面量全量匹配
        var started = CFAbsoluteTimeGetCurrent()
        let literal = BookSearchEngine.findMatches(in: text, query: "薄雾", isRegex: false, maxMatches: 100_000)
        let literalElapsed = CFAbsoluteTimeGetCurrent() - started
        #expect(literal.count == repeatCount)
        #expect(literalElapsed < 1.0, "字面量搜索 100 万字耗时 \(literalElapsed)s")

        // 正则全量匹配
        started = CFAbsoluteTimeGetCurrent()
        let regex = BookSearchEngine.findMatches(in: text, query: "薄雾.*?脚步", isRegex: true, maxMatches: 100_000)
        let regexElapsed = CFAbsoluteTimeGetCurrent() - started
        #expect(regex.count == repeatCount)
        #expect(regexElapsed < 1.0, "正则搜索 100 万字耗时 \(regexElapsed)s")

        // 完整搜索（含 ±20 上下文片段，单章上限 10000）
        started = CFAbsoluteTimeGetCurrent()
        let results = BookSearchEngine.search(
            text: text, chapterIndex: 0, chapterTitle: "第一章",
            query: "薄雾", isRegex: false
        )
        let searchElapsed = CFAbsoluteTimeGetCurrent() - started
        #expect(results.count == BookSearchEngine.maxMatchesPerChapter)
        #expect(searchElapsed < 1.0, "完整搜索 100 万字耗时 \(searchElapsed)s")
        let first = results[0]
        #expect((first.snippet as NSString).substring(
            with: NSRange(location: first.snippetMatchOffset, length: first.snippetMatchLength)
        ) == "薄雾")
    }
}
