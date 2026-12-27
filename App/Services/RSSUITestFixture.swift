import Foundation
import LegadoCore
import LegadoNetwork
import LegadoReader

#if DEBUG
/// UI 自动化离线夹具（仅 Debug 构建、且启动参数含 `--uitest-rss-fixture` 时启用）：
/// 提供固定 RSS / 词典 / 规则订阅响应与演示数据，不访问任何真实网络或真实内容。
enum RSSUITestFixture {
    struct Route: Sendable {
        let prefix: String
        let statusCode: Int
        let headers: [String: String]
        let body: String
    }

    struct Seed: Sendable {
        let sources: [RssSource]
        let dictRules: [DictRule]
        let txtRules: [TxtTocRule]
        let ruleSubs: [RuleSub]
        let highlightRules: [HighlightRule]
        let replaceRules: [ReplaceRule]
    }

    static let feedURL = "https://rss.fixture.test/feed"
    static let ruleSubURL = "https://rule-sub.fixture.test/rss.json"
    static let sourceFixtureJSON = #"[{"bookSourceUrl":"https://fixture.network.test","bookSourceName":"夹具网络源"}]"#

    static let feedXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
      <channel>
        <title>测试订阅源</title>
        <link>https://rss.fixture.test/</link>
        <description>UI 自动化夹具订阅源</description>
        <item>
          <title>夹具文章一：晨间随笔</title>
          <link>https://rss.fixture.test/post/1</link>
          <pubDate>Tue, 23 Dec 2026 08:30:00 +0800</pubDate>
          <description><![CDATA[<p>第一篇夹具摘要，用于列表展示。</p>]]></description>
          <content:encoded><![CDATA[<div class="entry"><p>这是第一篇夹具正文，用来验证原生阅读与网页阅读。</p><p>第二段内容，包含 <b>加粗文本</b> 与普通段落。</p></div>]]></content:encoded>
        </item>
        <item>
          <title>夹具文章二：夜读札记</title>
          <link>https://rss.fixture.test/post/2</link>
          <pubDate>Tue, 22 Dec 2026 21:00:00 +0800</pubDate>
          <description><![CDATA[<p>第二篇夹具摘要。</p>]]></description>
          <content:encoded><![CDATA[<div class="entry"><p>第二篇夹具正文，灯火次第亮起的时候，长街才真正热闹起来。</p></div>]]></content:encoded>
        </item>
        <item>
          <title>夹具文章三：开源速览</title>
          <link>https://rss.fixture.test/post/3</link>
          <pubDate>Mon, 21 Dec 2026 09:00:00 +0800</pubDate>
          <description><![CDATA[<p>第三篇夹具摘要。</p>]]></description>
          <content:encoded><![CDATA[<div class="entry"><p>第三篇夹具正文，周末整理了几条笔记。</p><p class="ad">夹具广告位，应被黑名单过滤。</p></div>]]></content:encoded>
        </item>
      </channel>
    </rss>
    """

    static let dictHTML = """
    <!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><title>测试词条</title></head><body>
    <div class="site-header">词典首页</div>
    <div class="entry" data-word="测试"><h2 class="word">测试</h2><p class="pinyin">cè shì</p>
    <p>夹具释义：考查、测验某物的性能或效果。</p></div>
    <div class="ad">广告位</div>
    </body></html>
    """

    static let ruleSubJSON = """
    [
      {"sourceUrl": "https://rss.fixture.test/feed", "sourceName": "测试订阅源（规则订阅已更新）", "sourceGroup": "测试", "enabled": true,
       "ruleArticles": "tag.item", "ruleTitle": "tag.title@text", "ruleLink": "tag.link@text", "rulePubDate": "tag.pubDate@text",
       "ruleDescription": "tag.description@text", "ruleContent": "tag.content:encoded@text", "sourceComment": "由规则订阅更新"},
      {"sourceUrl": "https://rss.fixture.test/extra", "sourceName": "规则订阅新增源", "sourceGroup": "测试", "enabled": true,
       "ruleArticles": "tag.item", "ruleTitle": "tag.title@text", "ruleLink": "tag.link@text", "rulePubDate": "tag.pubDate@text",
       "ruleDescription": "tag.description@text"}
    ]
    """

    static let routes: [Route] = [
        Route(prefix: feedURL, statusCode: 200, headers: ["Content-Type": "application/rss+xml; charset=utf-8"], body: feedXML),
        Route(prefix: "https://dict.fixture.test/lookup", statusCode: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: dictHTML),
        Route(prefix: ruleSubURL, statusCode: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: ruleSubJSON),
        Route(prefix: "https://source.fixture.test/books.json", statusCode: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: sourceFixtureJSON),
        Route(prefix: "https://rss.fixture.test/post/", statusCode: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: "<html><body><div class=\"entry\"><p>夹具文章页面正文。</p></div></body></html>")
    ]

    static func transport() -> HTTPClient {
        FixtureHTTPClient(routes: routes)
    }

    static func seed() -> Seed {
        var source = RssSource(
            sourceUrl: feedURL, sourceName: "测试订阅源", sourceGroup: "测试", enabled: true,
            ruleArticles: "tag.item", ruleTitle: "tag.title@text", ruleLink: "tag.link@text",
            ruleContent: "tag.content:encoded@text", ruleImage: nil, ruleDescription: "tag.description@text",
            rulePubDate: "tag.pubDate@text", ruleNextPage: nil
        )
        source.sourceComment = "UI 自动化夹具订阅源"
        source.enableReadRecord = true
        source.customOrder = 0

        // 多条不同分组 / 标签 / 启停状态的夹具数据，便于目视核对分组条与卡片列表布局。
        var tech = RssSource(
            sourceUrl: "https://rss.fixture.test/tech", sourceName: "科技早报", sourceGroup: "资讯",
            enabled: true, ruleArticles: "tag.item", ruleTitle: "tag.title@text", ruleLink: "tag.link@text"
        )
        tech.loginUrl = "https://rss.fixture.test/login"
        tech.enableJs = false
        tech.customOrder = 1

        var night = RssSource(
            sourceUrl: "https://rss.fixture.test/night", sourceName: "夜读周刊", sourceGroup: "资讯",
            enabled: false, ruleArticles: "tag.item", ruleTitle: "tag.title@text", ruleLink: "tag.link@text"
        )
        night.enableJs = true
        night.enableReadRecord = false
        night.customOrder = 2

        var design = RssSource(
            sourceUrl: "https://rss.fixture.test/design", sourceName: "设计之窗", sourceGroup: "设计",
            enabled: true, ruleArticles: "tag.item", ruleTitle: "tag.title@text", ruleLink: "tag.link@text"
        )
        design.enableJs = false
        design.customOrder = 3

        let dict = DictRule(
            id: 1, name: "测试词典", urlRule: "https://dict.fixture.test/lookup?wd={{key}}",
            showRule: "class.entry@text", enabled: true, sortNumber: 0
        )
        let dict2 = DictRule(
            id: 2, name: "英文词典", urlRule: "https://dict.fixture.test/en?wd={{key}}",
            showRule: "class.definition@text", enabled: true, sortNumber: 1
        )
        let dict3 = DictRule(
            id: 3, name: "备用词典", urlRule: "https://dict.fixture.test/backup?wd={{key}}",
            showRule: "class.entry@text", enabled: false, sortNumber: 2
        )
        let txt = TxtTocRule(
            id: 1, name: "夹具章节规则", rule: "^第[一二三四五六七八九十]+章\\s+.*$", example: "第一章 晨间随笔",
            enable: true, serialNumber: 0
        )
        let txt2 = TxtTocRule(
            id: 2, name: "卷章规则", rule: "^第\\d+卷\\s+.*$", example: "第1卷 初入江湖",
            enable: true, serialNumber: 1
        )
        let txt3 = TxtTocRule(
            id: 3, name: "备用分章规则", rule: "^Chapter\\s+\\d+.*$", example: "Chapter 1",
            enable: false, serialNumber: 2
        )
        let sub = RuleSub(
            id: 1, name: "测试规则订阅", url: ruleSubURL, type: 1, autoUpdate: false, enabled: true,
            customOrder: 1, update: 0, updateInterval: 1, silentUpdate: false
        )
        let sub2 = RuleSub(
            id: 2, name: "每日书源清单", url: "https://rule-sub.fixture.test/daily.json", type: 2,
            autoUpdate: true, enabled: true, customOrder: 2, update: 0, updateInterval: 24, silentUpdate: true
        )
        let sub3 = RuleSub(
            id: 3, name: "备用订阅", url: "https://rule-sub.fixture.test/backup.json", type: 1,
            autoUpdate: false, enabled: false, customOrder: 3, update: 0, updateInterval: 1, silentUpdate: false
        )
        // 高亮规则：覆盖多分组 / 未分组、启停、字面量与正则、填充与下划线样式。
        let hr1 = HighlightRule(
            id: 1, name: "重点名词高亮", pattern: "主角|少年", isRegex: true,
            isEnabled: true, style: HighlightStyle.rulePresets[0].style.jsonString(),
            order: 0, group: "阅读", applyToTitle: true, applyToBody: true
        )
        let hr2 = HighlightRule(
            id: 2, name: "对话标记", pattern: "「[^」]+」", isRegex: true,
            isEnabled: true, style: HighlightStyle.rulePresets[5].style.jsonString(),
            order: 1, group: "阅读", applyToBody: true
        )
        let hr3 = HighlightRule(
            id: 3, name: "推广词下划线", pattern: "广告|推广", isRegex: false,
            isEnabled: false, style: HighlightStyle.rulePresets[6].style.jsonString(),
            order: 2, group: "过滤", applyToBody: true
        )
        let hr4 = HighlightRule(
            id: 4, name: "章节标题标记", pattern: "第.+章", isRegex: true,
            isEnabled: true, style: HighlightStyle.rulePresets[2].style.jsonString(),
            order: 3, group: nil, applyToTitle: true
        )
        // 替换净化规则：覆盖分组 / 启停 / 正则与字面量。
        let rr1 = ReplaceRule(
            id: 1, name: "去除广告段落", pattern: "<div class=\"ad\">.*?</div>", replacement: "",
            isRegex: true, group: "净化", isEnabled: true, order: 0
        )
        let rr2 = ReplaceRule(
            id: 2, name: "ebook→电子书", pattern: "ebook", replacement: "电子书",
            isRegex: false, group: "净化", isEnabled: true, order: 1
        )
        let rr3 = ReplaceRule(
            id: 3, name: "备用空白行清理", pattern: "\\n{3,}", replacement: "\\n\\n",
            isRegex: true, group: nil, isEnabled: false, order: 2
        )
        return Seed(
            sources: [source, tech, night, design],
            dictRules: [dict, dict2, dict3],
            txtRules: [txt, txt2, txt3],
            ruleSubs: [sub, sub2, sub3],
            highlightRules: [hr1, hr2, hr3, hr4],
            replaceRules: [rr1, rr2, rr3]
        )
    }
}

/// 同步前缀匹配的本地夹具传输层（不联网）。
struct FixtureHTTPClient: HTTPClient {
    let routes: [RSSUITestFixture.Route]

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let url = request.url.absoluteString
        for route in routes where url.hasPrefix(route.prefix) {
            return HTTPResponse(
                url: request.url, statusCode: route.statusCode, headers: route.headers,
                data: Data(route.body.utf8), durationMilliseconds: 1
            )
        }
        throw LegadoError.network("UI 夹具未配置路由：\(url)")
    }
}
#endif
