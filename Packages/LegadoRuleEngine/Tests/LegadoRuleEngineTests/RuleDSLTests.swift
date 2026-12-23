import Testing
import Foundation
import SwiftSoup
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

@Suite("规则 DSL")
struct RuleDSLTests {
    private let html = """
    <html><body>
      <div id="list">
        <div class="item" data-id="1"><a href="/b/1"><h3>斗破苍穹</h3></a><span class="author">作者：天蚕土豆</span><span class="kind">玄幻</span><span class="words">5300000</span><p class="intro">这里是属于斗气的世界</p></div>
        <div class="item" data-id="2"><a href="/b/2"><h3>武动乾坤</h3></a><span class="author">天蚕土豆 著</span><span class="kind">玄幻</span><span class="words">30000</span><p class="intro">大炎王朝</p></div>
      </div>
      <div id="content"><p>第一段</p><p>第二段&nbsp;含实体 &amp; 符号</p><img data-src="/img/a.jpg"></div>
      <a class="next" href="/page/2">下一页</a>
    </body></html>
    """

    private func rule(_ content: String = "") -> AnalyzeRule {
        let r = AnalyzeRule()
        if !content.isEmpty { r.setContent(content) }
        return r
    }

    // MARK: CSS / JSoup

    @Test("CSS：tag.li.0 链式选择器")
    func cssChain() {
        let r = rule(html)
        #expect(r.getString("class.item.0@tag.h3@text") == "斗破苍穹")
        #expect(r.getString("class.item.1@tag.h3@text") == "武动乾坤")
        #expect(r.getString("class.item.-1@tag.h3@text") == "武动乾坤")
        #expect(r.getString("id.list@class.item.0@tag.a@href") == "/b/1")
    }

    @Test("CSS：@CSS: 与 @@ 前缀等价")
    func cssPrefix() {
        let r = rule(html)
        #expect(r.getString("@CSS:class.item.0@tag.h3@text") == "斗破苍穹")
        #expect(r.getString("@@class.item.0@tag.h3@text") == "斗破苍穹")
    }

    @Test("CSS：原生选择器、属性与索引")
    func cssNative() {
        let r = rule(html)
        #expect(r.getString("#list > .item:nth-child(2) h3") == "武动乾坤")
        #expect(r.getString("div.item[data-id=\"1\"] h3") == "斗破苍穹")
        #expect(r.getString("class.item.0@data-id") == "1")
        #expect(r.getString("class.item.0@tag.a@href") == "/b/1")
    }

    @Test("CSS：@text/@ownText/@html/@all 等取值器")
    func cssAccessors() {
        let r = rule(html)
        #expect(r.getString("id.content@text").contains("第一段"))
        #expect(r.getString("id.content@html").contains("<p>第一段</p>"))
        #expect(r.getString("id.content@all").contains("<div id=\"content\">"))
        #expect(r.getString("id.content@tag.p.0@ownText") == "第一段")
        #expect(r.getString("id.content@tag.img@data-src") == "/img/a.jpg")
        #expect(r.getStringList("class.item@tag.h3@text") == ["斗破苍穹", "武动乾坤"])
    }

    @Test("CSS：|| 回退与 && 合并")
    func cssOrAnd() {
        let r = rule(html)
        #expect(r.getString("class.not-exist@text||class.item.0@tag.h3@text") == "斗破苍穹")
        #expect(r.getStringList("class.item.0@tag.h3@text&&class.item.0@class.kind@text") == ["斗破苍穹", "玄幻"])
        #expect(r.getStringList("class.not-exist@text&&class.also-not@text") == [])
    }

    @Test("CSS：children 与 text. 选择器")
    func cssChildrenAndText() {
        let r = rule("<div id=\"p\"><span>甲</span><span>乙</span><b>丙</b></div>")
        #expect(r.getStringList("id.p@children@text") == ["甲", "乙", "丙"])
        #expect(r.getStringList("id.p@tag.span@text") == ["甲", "乙"])
        #expect(r.getString("text.丙@text") == "丙")
    }

    // MARK: XPath

    @Test("XPath：@XPath: 与 / 自动识别")
    func xpath() {
        let r = rule(html)
        #expect(r.getString("@XPath://div[@class='item'][1]//h3/text()") == "斗破苍穹")
        #expect(r.getString("//div[@class='item'][2]//h3/text()") == "武动乾坤")
        #expect(r.getString("//a[@class='next']/@href") == "/page/2")
        #expect(r.getStringList("@XPath://div[@class='item']//h3/text()") == ["斗破苍穹", "武动乾坤"])
    }

    @Test("XPath：|| 回退")
    func xpathOr() {
        let r = rule(html)
        #expect(r.getString("@XPath://div[@class='none']/text()||//div[@class='item'][1]//h3/text()") == "斗破苍穹")
    }

    // MARK: JSONPath

    @Test("JSON：$ 与 @Json: 前缀")
    func jsonPath() {
        let json = """
        {"code":0,"data":{"list":[{"title":"诡秘之主","author":"爱潜水的乌贼","tags":["奇幻","蒸汽"]},{"title":"凡人修仙传","author":"忘语","tags":["仙侠"]}]}}
        """
        let r = rule(json)
        #expect(r.getString("$.data.list[0].title") == "诡秘之主")
        #expect(r.getString("$.data.list[-1].author") == "忘语")
        #expect(r.getString("@Json:$.data.list[1].title") == "凡人修仙传")
        #expect(r.getStringList("$.data.list[*].title") == ["诡秘之主", "凡人修仙传"])
        #expect(r.getStringList("$.data.list[0].tags[*]") == ["奇幻", "蒸汽"])
        #expect(r.getStringList("$..author") == ["爱潜水的乌贼", "忘语"])
    }

    @Test("JSON：过滤表达式与切片")
    func jsonFilter() {
        let json = """
        {"items":[{"name":"a","hot":1},{"name":"b","hot":5},{"name":"c","hot":9}]}
        """
        let r = rule(json)
        #expect(r.getStringList("$.items[?(@.hot > 3)].name") == ["b", "c"])
        #expect(r.getString("$.items[?(@.name == 'a')].hot") == "1")
        #expect(r.getStringList("$.items[0:2].name") == ["a", "b"])
        #expect(r.getStringList("$.items[2,0].name") == ["c", "a"])
    }

    @Test("JSON：嵌套对象/数组内容作为上下文")
    func jsonObjectContent() {
        let dict: [String: Any] = ["title": "书", "meta": ["score": 9, "tags": ["x", "y"]]]
        let r = AnalyzeRule()
        r.setContent(dict)
        #expect(r.getString("title") == "书")
        #expect(r.getString("$.meta.score") == "9")
        #expect(r.getStringList("$.meta.tags[*]") == ["x", "y"])
    }

    // MARK: Regex

    @Test("替换：##regex##replacement## 全局替换")
    func regexReplace() {
        let r = rule(html)
        #expect(r.getString("class.item.0@class.author@text##作者：##") == "天蚕土豆")
        #expect(r.getString("class.item.1@class.author@text##\\s+著$##") == "天蚕土豆")
        #expect(r.getStringList("class.item@class.author@text##作者：##") == ["天蚕土豆", "天蚕土豆 著"])
    }

    @Test("替换：### 仅首匹配（提取 + $1 反向引用）")
    func regexFirstMatch() {
        let r = rule(html)
        #expect(r.getString("class.item.0@class.author@text##作者：([^\\s]+)##$1###") == "天蚕土豆")
        #expect(r.getString("class.item.0@class.words@text##\\d{2}##N###") == "N")
        #expect(r.getString("class.item.0@class.words@text##\\d{9}##X###") == "")
        #expect(r.getString("class.item.0@class.intro@text##(斗气)##[$1]###") == "[斗气]")
    }

    @Test("替换：空选择器直接对内容做正则净化")
    func regexOnContent() {
        let r = AnalyzeRule()
        r.setContent("第一行\n广告正文第二行\n第三行")
        #expect(r.getString("##广告.*##") == "第一行\n\n第三行")
        #expect(r.getString("##正文(.*)##$1###") == "第二行")
    }

    // MARK: Interpolation / @put @get

    @Test("模板：{{ }} 支持本地绑定与 JS 表达式")
    func template() {
        let runtime = JSRuntime(http: MockHTTPClient())
        let r = AnalyzeRule(jsRuntime: runtime)
        r.setLocal("k", "斗破")
        #expect(r.getString("https://x.test/s?q={{k}}&n={{1+2}}") == "https://x.test/s?q=斗破&n=3")
    }

    @Test("模板：{{ }} 中嵌套规则选择器")
    func templateNestedRule() {
        let r = rule(html)
        #expect(r.getString("book:{{@css:class.item.0@tag.h3@text}}") == "book:斗破苍穹")
        #expect(r.getString("id:{{$.id}}", content: ["id": 42]) == "id:42")
    }

    @Test("变量：@put 写入、@get 读取、跨规则共享")
    func putGet() {
        let store = JSVariableStore()
        let r = AnalyzeRule(jsRuntime: JSRuntime(http: MockHTTPClient()), variables: store)
        r.setContent(html)
        let kind = r.getString("@put:{k:'class.item.0@class.kind@text'}class.item.0@class.kind@text")
        #expect(kind == "玄幻")
        #expect(store.get("k") == "玄幻")
        #expect(r.getString("@get:{k}") == "玄幻")
        #expect(r.getString("@get:{k}@js:result+'!'") == "玄幻!")
    }

    @Test("变量：@put 使用规范 JSON 与非规范写法")
    func putJSON() {
        let a = AnalyzeRule.parsePutJSON("{\"x\":\"a\",\"y\":\"b\"}")
        #expect(a.map { $0.0 }.sorted() == ["x", "y"])
        let b = AnalyzeRule.parsePutJSON("{x:'class.item.0@tag.h3@text', y:\"b\"}")
        #expect(b.map { $0.0 } == ["x", "y"])
        #expect(b.first?.1 == "class.item.0@tag.h3@text")
    }

    // MARK: JS segments

    @Test("JS：@js: 与 <js> 链式分段")
    func jsSegments() {
        let runtime = JSRuntime(http: MockHTTPClient())
        let r = AnalyzeRule(jsRuntime: runtime)
        r.setContent(html)
        #expect(r.getString("class.item.0@tag.h3@text@js:result + '!'") == "斗破苍穹!")
        #expect(r.getString("class.item.0@tag.h3@text<js>result + '?'</js>") == "斗破苍穹?")
        #expect(r.getString("@js:'a' + 'b'") == "ab")
        #expect(r.getString("<js>'x' + 'y'</js>") == "xy")
        #expect(r.getStringList("class.item.0@tag.h3@text@js:result.split('')") == ["斗", "破", "苍", "穹"])
    }

    @Test("JS：规则内可访问 source/book/chapter/baseUrl")
    func jsBindings() {
        let runtime = JSRuntime(http: MockHTTPClient())
        let source = BookSource(bookSourceUrl: "https://s.test", bookSourceName: "测试源")
        let book = Book(bookUrl: "https://s.test/b/1", name: "斗破苍穹", author: "天蚕土豆")
        let chapter = BookChapter(bookUrl: book.bookUrl, index: 2, title: "第三章", url: "/c/3")
        let r = AnalyzeRule(source: source, book: book, chapter: chapter, baseUrl: "https://s.test/b/1", jsRuntime: runtime)
        r.setContent(html)
        #expect(r.getString("@js:source.bookSourceName") == "测试源")
        #expect(r.getString("@js:book.name + '/' + book.author") == "斗破苍穹/天蚕土豆")
        #expect(r.getString("@js:chapter.title + ':' + chapter.index") == "第三章:2")
        #expect(r.getString("@js:baseUrl") == "https://s.test/b/1")
        #expect(r.getString("@js:source.getKey()") == "https://s.test")
    }

    @Test("JS：result 为数组时返回数组")
    func jsArrayResult() {
        let runtime = JSRuntime(http: MockHTTPClient())
        let r = AnalyzeRule(jsRuntime: runtime)
        r.setContent(["a", "b", "c"])
        #expect(r.getStringList("@js:result.map(function(x){return x.toUpperCase()})") == ["A", "B", "C"])
    }

    // MARK: getStringList / getElements / getRuleElements

    @Test("getStringList：isUrl 绝对化、去重与空值过滤")
    func stringListURL() {
        let r = AnalyzeRule()
        r.baseUrl = "https://x.test/toc/index.html"
        r.setContent("<a href='/c/1'>1</a><a href='https://x.test/c/1'>1</a><a href='c/2'>2</a><a>无链接</a>")
        let urls = r.getStringList("tag.a@href", isUrl: true)
        #expect(urls == ["https://x.test/c/1", "https://x.test/toc/c/2"])
    }

    @Test("getString：isUrl 为空时回退 baseUrl")
    func stringURLFallback() {
        let r = AnalyzeRule()
        r.baseUrl = "https://x.test/book/1"
        r.setContent("<div></div>")
        #expect(r.getString("class.none@href", isUrl: true) == "https://x.test/book/1")
        #expect(r.getString("class.none@href", isUrl: false) == "")
    }

    @Test("getRuleElements：HTML 返回元素，JSON 返回对象列表")
    func ruleElements() {
        let r = rule(html)
        let elements = r.getRuleElements("class.item")
        #expect(elements.count == 2)
        #expect(r.getRuleElements("id.list@tag.a").count == 2)

        let json = "{\"list\":[{\"id\":1},{\"id\":2}]}"
        let jr = rule(json)
        let items = jr.getRuleElements("$.list[*]")
        #expect(items.count == 2)
        #expect((items[0] as? [String: Any])?["id"] as? Int == 1)
        // 列表规则为 HTML 时走 CSS
        #expect(jr.getRuleElements("class.item", content: html).count == 2)
    }

    @Test("getElement：init 规则可取元素或 JS 结果")
    func getElement() {
        let runtime = JSRuntime(http: MockHTTPClient())
        let r = AnalyzeRule(jsRuntime: runtime)
        r.setContent(html)
        let element = r.getElement("class.item.0")
        #expect(element is Element)
        #expect(r.getElement("@js:1+1") as? Double == 2)
    }

    @Test("HTML 实体解码与字符串化")
    func entitiesAndStringify() {
        let r = rule(html)
        #expect(r.getString("id.content@html").contains("<p>第二段"))
        #expect(r.getString("id.content@tag.p.1@text") == "第二段 含实体 & 符号")
        #expect(AnalyzeRule.stringify(["a", 1, 2.5]) == "a\n1\n2.5")
        #expect(AnalyzeRule.stringify(NSNumber(value: true)) == "true")
    }

    @Test("HTML 格式化：formatIntro 与 formatKeepImg")
    func formatter() {
        #expect(HtmlFormatter.formatIntro("<p>第一段</p><p>第二段</p>") == "第一段\n第二段")
        #expect(HtmlFormatter.formatIntro("&nbsp;&nbsp;开头有空格") == "开头有空格")
        let content = HtmlFormatter.formatKeepImg("<p>正文</p><img data-src=\"/img/1.jpg\"><script>bad()</script>", baseUrl: "https://x.test/c/1")
        #expect(content == "　　正文\n　　<img src=\"https://x.test/img/1.jpg\">")
        #expect(HtmlFormatter.wordCountFormat("5300000") == "530万字")
        #expect(HtmlFormatter.wordCountFormat("30000") == "3万字")
        #expect(HtmlFormatter.wordCountFormat("530万字") == "530万字")
        #expect(HtmlFormatter.formatBookName("斗破苍穹 作者：天蚕土豆") == "斗破苍穹")
        #expect(HtmlFormatter.formatBookAuthor("天蚕土豆 著") == "天蚕土豆")
    }
}
