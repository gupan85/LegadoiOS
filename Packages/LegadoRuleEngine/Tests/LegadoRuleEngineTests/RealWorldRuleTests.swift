import Testing
import Foundation
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

/// 真实书源中常见规则写法的离线回归（取自 shareBookSource.json 里的实际书源）。
@Suite("真实书源规则（离线）")
struct RealWorldRuleTests {

    @Test("访问器：无 @ 时整条规则作为访问器；列表规则里的 tag 名不被误判为访问器")
    func accessorSemantics() {
        let html = """
        <div id="list">
          <a href="/b/1">书一</a>
          <a href="/b/2">书二</a>
        </div>
        """
        let r = AnalyzeRule()
        r.setContent(html)
        let items = r.getRuleElements("#list@a")
        #expect(items.count == 2)
        r.setContent(items[0])
        #expect(r.getString("text") == "书一")
        #expect(r.getString("href") == "/b/1")

        r.setContent(html)
        #expect(r.getStringList("#list@a@href") == ["/b/1", "/b/2"])
        #expect(r.getStringList(".not-exist@a@href||#list@a@href") == ["/b/1", "/b/2"])
    }

    @Test("列表规则：&& 并集、! 排除索引、区间索引 [start:end]")
    func listIndexSyntax() {
        let html = """
        <div class="showInfo"><a href="0">零</a></div>
        <div class="showInfo"><a href="1">一</a><a href="2">二</a><a href="3">三</a></div>
        <table class="grid"><tr><td>表头</td></tr><tr><td><a href="/b/1">书一</a></td></tr><tr><td><a href="/b/2">书二</a></td></tr></table>
        """
        let r = AnalyzeRule()
        r.setContent(html)
        #expect(r.getStringList(".showInfo.1@a@href") == ["1", "2", "3"])
        #expect(r.getStringList("class.grid@tag.tr!0@tag.a@href") == ["/b/1", "/b/2"])
        #expect(r.getStringList(".showInfo.1@a[1:-1]@href") == ["2", "3"])
        #expect(r.getStringList(".showInfo.1@a[0,2]@href") == ["1", "3"])
        #expect(r.getStringList(".showInfo.1@a!0@href") == ["2", "3"])

        let rows = r.getRuleElements("class.grid@tag.tr!0")
        #expect(rows.count == 2)
        r.setContent(rows[0])
        #expect(r.getString("tag.a@href") == "/b/1")
    }

    @Test("正则模式：`:` 前缀列表 + $n 分组引用 + ## 净化（快眼小说目录规则）")
    func regexGroups() {
        let html = """
        <dl class="chapter">
          正文卷
          <dd><a href ="/book/19/19424/1.html">第一章 陨落的天才</a></dd>
          <dd><a href ="/book/19/19424/2.html">第二章 斗气大陆</a></dd>
        </dl>
        """
        let r = AnalyzeRule()
        r.setContent(html)
        let items = r.getRuleElements(":正文卷[\\s\\S]*?/dl&&href =\"([^\"]+)\">([^<]+)")
        #expect(items.count == 2)
        r.setContent(items[0])
        #expect(r.getString("$2") == "第一章 陨落的天才")
        #expect(r.getString("$1") == "/book/19/19424/1.html")
                #expect(r.getString("$2##第.章\\s*") == "陨落的天才")
        #expect(r.getString("$1##/book/(\\d+)/(\\d+)/.*##/files/$1/$2/$2s.jpg") == "/files/19/19424/19424s.jpg")
    }

    @Test("JSON：字符串响应自动识别、字段访问、{{$.x}} 与 {$.x} 插值（纵横中文网规则）")
    func jsonRules() {
        let json = """
        {"code":0,"data":{"datas":{"pageSize":20,"list":[
          {"bookId":1032580,"name":"测试书","coverUrl":"/cover/1.jpg","serialStatus":"1","cateFineName":"玄幻"},
          {"bookId":1032581,"name":"第二本","coverUrl":"/cover/2.jpg","serialStatus":"0","cateFineName":"仙侠"}
        ]}}}
        """
        let r = AnalyzeRule()
        r.setContent(json)
        let items = r.getRuleElements("data.datas.list")
        #expect(items.count == 2)
        r.setContent(items[0])
        #expect(r.getString("name") == "测试书")
        #expect(r.getString("https://static.example.com/upload{{$.coverUrl}}") == "https://static.example.com/upload/cover/1.jpg")
        #expect(r.getString("https://read.example.com/chapter/{$.bookId}/1.html") == "https://read.example.com/chapter/1032580/1.html")
        #expect(r.getString("https://api.example.com/get,{\"method\":\"POST\",\"body\":\"bookId={$.bookId}\"}") == "https://api.example.com/get,{\"method\":\"POST\",\"body\":\"bookId=1032580\"}")
        #expect(r.getString("{{$.cateFineName&&$.missing}}") == "玄幻")
        #expect(r.getString("{{$.missing||$.cateFineName}}") == "玄幻")
        #expect(r.getString("连载{{$.serialStatus}}完结##连载1完结##完结") == "完结")

        // JSON 字符串里的列表路径（result.resultList||result.bookList）
        let r2 = AnalyzeRule()
        r2.setContent(#"{"result":{"bookList":[{"name":"甲"},{"name":"乙"}]}}"#)
        #expect(r2.getRuleElements("result.resultList||result.bookList").count == 2)
    }

    @Test("JS：多元素 CSS 结果进入 JS 前合并为字符串；@js: 后的 ## 作为结果替换")
    func jsSegmentsRealWorld() {
        let runtime = JSRuntime(http: MockHTTPClient())
        let r = AnalyzeRule(jsRuntime: runtime)
        r.setContent("<div><a href='/1'>A</a><a href='/2'>B</a></div>")
        #expect(r.getString("a@href<js>result.match(/1/) ? 'ok' : 'no'</js>") == "ok")

        r.setContent("<a href='/c/1.html'>第12章 测试章节</a>")
        let items = r.getRuleElements("a")
        r.setContent(items[0])
        #expect(r.getString("text@js:result.replace('12','34')##第34章##标题") == "标题 测试章节")
    }

    @Test("正则净化：替换规则里的 {{chapter.title}} 先插值，再作用于正文")
    func replaceRegexWithTemplate() {
        let runtime = JSRuntime(http: MockHTTPClient())
        let chapter = BookChapter(bookUrl: "https://s.test/b/1", index: 0, title: "第一章 开始", url: "/c/1.html")
        let book = Book(bookUrl: "https://s.test/b/1", name: "测试书")
        let r = AnalyzeRule(book: book, chapter: chapter, jsRuntime: runtime)
        r.setContent("第一章 开始\n这是正文第一段。\n这是正文第二段。")
        let out = r.getString("##第一章 开始|测试书")
        #expect(out.contains("这是正文第一段"))
        #expect(!out.contains("第一章 开始"))
    }
}
