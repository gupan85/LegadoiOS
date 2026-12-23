import Foundation

public struct Bookmark: Codable, Sendable, Hashable, Identifiable {
    public var bookName: String
    public var bookAuthor: String
    public var chapterIndex: Int
    public var chapterPos: Int
    public var content: String
    public var time: Int64
    public var bookUrl: String?

    public var id: String { "\(bookUrl ?? bookName)|\(chapterIndex)|\(chapterPos)" }

    public init(
        bookName: String, bookAuthor: String = "", chapterIndex: Int, chapterPos: Int,
        content: String, time: Int64 = 0, bookUrl: String? = nil
    ) {
        self.bookName = bookName
        self.bookAuthor = bookAuthor
        self.chapterIndex = chapterIndex
        self.chapterPos = chapterPos
        self.content = content
        self.time = time
        self.bookUrl = bookUrl
    }
}

public struct BookHighlight: Codable, Sendable, Hashable, Identifiable {
    public var bookUrl: String
    public var bookName: String
    public var bookAuthor: String
    public var chapterIndex: Int
    public var chapterName: String?
    public var chapterUrl: String?
    public var chapterPos: Int
    public var chapterPosEnd: Int
    public var bookText: String
    public var style: String
    public var note: String?
    public var layoutTitleLength: Int?
    public var time: Int64
    public var id: String?

    public init(
        bookUrl: String, bookName: String, bookAuthor: String = "", chapterIndex: Int,
        chapterName: String? = nil, chapterUrl: String? = nil, chapterPos: Int, chapterPosEnd: Int,
        bookText: String, style: String = "", note: String? = nil, layoutTitleLength: Int? = nil,
        time: Int64 = 0, id: String? = nil
    ) {
        self.bookUrl = bookUrl
        self.bookName = bookName
        self.bookAuthor = bookAuthor
        self.chapterIndex = chapterIndex
        self.chapterName = chapterName
        self.chapterUrl = chapterUrl
        self.chapterPos = chapterPos
        self.chapterPosEnd = chapterPosEnd
        self.bookText = bookText
        self.style = style
        self.note = note
        self.layoutTitleLength = layoutTitleLength
        self.time = time
        self.id = id
    }
}

public struct BookMemo: Codable, Sendable, Hashable, Identifiable {
    public var bookUrl: String
    public var content: String
    public var updatedAt: Int64

    public var id: String { bookUrl }

    public init(bookUrl: String, content: String = "", updatedAt: Int64 = 0) {
        self.bookUrl = bookUrl
        self.content = content
        self.updatedAt = updatedAt
    }
}

// MARK: - Replace / Highlight rules

public struct ReplaceRule: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var name: String
    public var pattern: String
    public var replacement: String
    public var isRegex: Bool
    public var scope: String?
    public var scopeTitle: Bool
    public var scopeContent: Bool
    public var excludeScope: String?
    public var group: String?
    public var isEnabled: Bool
    public var timeoutMillisecond: Int64
    public var order: Int

    public init(
        id: Int64 = 0, name: String = "", pattern: String, replacement: String = "",
        isRegex: Bool = true, scope: String? = nil, scopeTitle: Bool = true, scopeContent: Bool = true,
        excludeScope: String? = nil, group: String? = nil, isEnabled: Bool = true,
        timeoutMillisecond: Int64 = 2000, order: Int = 0
    ) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.isRegex = isRegex
        self.scope = scope
        self.scopeTitle = scopeTitle
        self.scopeContent = scopeContent
        self.excludeScope = excludeScope
        self.group = group
        self.isEnabled = isEnabled
        self.timeoutMillisecond = timeoutMillisecond
        self.order = order
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        pattern = try c.decodeIfPresent(String.self, forKey: .pattern) ?? ""
        replacement = try c.decodeIfPresent(String.self, forKey: .replacement) ?? ""
        isRegex = try c.decodeIfPresent(Bool.self, forKey: .isRegex) ?? true
        scope = try c.decodeIfPresent(String.self, forKey: .scope)
        scopeTitle = try c.decodeIfPresent(Bool.self, forKey: .scopeTitle) ?? true
        scopeContent = try c.decodeIfPresent(Bool.self, forKey: .scopeContent) ?? true
        excludeScope = try c.decodeIfPresent(String.self, forKey: .excludeScope)
        group = try c.decodeIfPresent(String.self, forKey: .group)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        timeoutMillisecond = try c.decodeIfPresent(Int64.self, forKey: .timeoutMillisecond) ?? 2000
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
    }
}

public struct HighlightRule: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var uuid: String
    public var name: String
    public var pattern: String
    public var isRegex: Bool
    public var scope: String?
    public var isEnabled: Bool
    public var style: String
    public var order: Int
    public var timeoutMillisecond: Int64
    public var group: String?
    public var applyToTitle: Bool
    public var applyToBody: Bool

    public init(
        id: Int64 = 0, uuid: String = UUID().uuidString, name: String = "", pattern: String,
        isRegex: Bool = true, scope: String? = nil, isEnabled: Bool = true, style: String = "",
        order: Int = 0, timeoutMillisecond: Int64 = 2000, group: String? = nil,
        applyToTitle: Bool = false, applyToBody: Bool = true
    ) {
        self.id = id
        self.uuid = uuid
        self.name = name
        self.pattern = pattern
        self.isRegex = isRegex
        self.scope = scope
        self.isEnabled = isEnabled
        self.style = style
        self.order = order
        self.timeoutMillisecond = timeoutMillisecond
        self.group = group
        self.applyToTitle = applyToTitle
        self.applyToBody = applyToBody
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        uuid = try c.decodeIfPresent(String.self, forKey: .uuid) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        pattern = try c.decodeIfPresent(String.self, forKey: .pattern) ?? ""
        isRegex = try c.decodeIfPresent(Bool.self, forKey: .isRegex) ?? true
        scope = try c.decodeIfPresent(String.self, forKey: .scope)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        style = try c.decodeIfPresent(String.self, forKey: .style) ?? ""
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
        timeoutMillisecond = try c.decodeIfPresent(Int64.self, forKey: .timeoutMillisecond) ?? 2000
        group = try c.decodeIfPresent(String.self, forKey: .group)
        applyToTitle = try c.decodeIfPresent(Bool.self, forKey: .applyToTitle) ?? false
        applyToBody = try c.decodeIfPresent(Bool.self, forKey: .applyToBody) ?? true
    }
}

// MARK: - TTS / RSS / Tasks / Misc

public struct HttpTTS: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var name: String
    public var url: String
    public var contentType: String?
    public var loginUrl: String?
    public var loginUi: String?
    public var loginCheckJs: String?
    public var header: String?
    public var jsLib: String?
    public var enabledCookieJar: Bool?
    public var concurrentRate: String?
    public var headerMap: [String: String]?
    public var pauseDuration: Int?
    /// 登录信息 JSON（`source.getLoginInfoMap()` 的内容；iOS 扩展字段，Android 存于源变量）。
    public var loginInfo: String?
    /// 登录头 JSON（`source.getLoginHeader()` 的内容；iOS 扩展字段）。
    public var loginHeader: String?

    public init(
        id: Int64 = 0, name: String, url: String, contentType: String? = "audio/mpeg",
        loginUrl: String? = nil, loginUi: String? = nil, loginCheckJs: String? = nil,
        header: String? = nil, jsLib: String? = nil, enabledCookieJar: Bool? = true,
        concurrentRate: String? = nil, headerMap: [String: String]? = nil, pauseDuration: Int? = 0,
        loginInfo: String? = nil, loginHeader: String? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.contentType = contentType
        self.loginUrl = loginUrl
        self.loginUi = loginUi
        self.loginCheckJs = loginCheckJs
        self.header = header
        self.jsLib = jsLib
        self.enabledCookieJar = enabledCookieJar
        self.concurrentRate = concurrentRate
        self.headerMap = headerMap
        self.pauseDuration = pauseDuration
        self.loginInfo = loginInfo
        self.loginHeader = loginHeader
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        contentType = try c.decodeIfPresent(String.self, forKey: .contentType) ?? "audio/mpeg"
        loginUrl = try c.decodeIfPresent(String.self, forKey: .loginUrl)
        loginUi = try c.decodeIfPresent(String.self, forKey: .loginUi)
        loginCheckJs = try c.decodeIfPresent(String.self, forKey: .loginCheckJs)
        header = try c.decodeIfPresent(String.self, forKey: .header)
        jsLib = try c.decodeIfPresent(String.self, forKey: .jsLib)
        enabledCookieJar = try c.decodeIfPresent(Bool.self, forKey: .enabledCookieJar) ?? true
        concurrentRate = try c.decodeIfPresent(String.self, forKey: .concurrentRate)
        headerMap = try c.decodeIfPresent([String: String].self, forKey: .headerMap)
        pauseDuration = try c.decodeIfPresent(Int.self, forKey: .pauseDuration) ?? 0
        loginInfo = try c.decodeIfPresent(String.self, forKey: .loginInfo)
        loginHeader = try c.decodeIfPresent(String.self, forKey: .loginHeader)
    }
}

public struct RssSource: Codable, Sendable, Hashable, Identifiable {
    public var sourceUrl: String
    public var sourceName: String
    public var sourceIcon: String?
    public var sourceGroup: String?
    public var sourceComment: String?
    public var enabled: Bool
    public var enableReadRecord: Bool
    public var jsLib: String?
    public var enabledCookieJar: Bool?
    public var concurrentRate: String?
    public var header: String?
    public var loginUrl: String?
    public var loginUi: String?
    public var loginCheckJs: String?
    public var sortUrl: String?
    public var singleUrl: Bool
    public var ruleArticles: String?
    public var ruleNextPage: String?
    public var ruleTitle: String?
    public var rulePubDate: String?
    public var ruleDescription: String?
    public var ruleImage: String?
    public var ruleLink: String?
    public var ruleContent: String?
    public var contentWhitelist: String?
    public var contentBlacklist: String?
    public var style: String?
    public var enableJs: Bool
    public var loadWithBaseUrl: Bool
    public var injectJs: String?
    public var preloadJs: String?
    public var startHtml: String?
    public var startStyle: String?
    public var startJs: String?
    public var showWebLog: Bool
    public var lastUpdateTime: Int64
    public var customOrder: Int
    public var type: Int
    public var preload: Bool
    public var cacheFirst: Bool
    public var searchUrl: String?
    public var articleStyle: Int
    public var coverDecodeJs: String?
    public var variableComment: String?
    public var shouldOverrideUrlLoading: String?
    public var nextContentUrl: String?

    public var id: String { sourceUrl }

    public init(
        sourceUrl: String = "", sourceName: String = "", sourceGroup: String? = nil,
        enabled: Bool = true, ruleArticles: String? = nil, ruleTitle: String? = nil,
        ruleLink: String? = nil, ruleContent: String? = nil, ruleImage: String? = nil,
        ruleDescription: String? = nil, rulePubDate: String? = nil, ruleNextPage: String? = nil
    ) {
        self.sourceUrl = sourceUrl
        self.sourceName = sourceName
        self.sourceIcon = nil
        self.sourceGroup = sourceGroup
        self.sourceComment = nil
        self.enabled = enabled
        self.enableReadRecord = true
        self.jsLib = nil
        self.enabledCookieJar = true
        self.concurrentRate = nil
        self.header = nil
        self.loginUrl = nil
        self.loginUi = nil
        self.loginCheckJs = nil
        self.sortUrl = nil
        self.singleUrl = false
        self.ruleArticles = ruleArticles
        self.ruleNextPage = ruleNextPage
        self.ruleTitle = ruleTitle
        self.rulePubDate = rulePubDate
        self.ruleDescription = ruleDescription
        self.ruleImage = ruleImage
        self.ruleLink = ruleLink
        self.ruleContent = ruleContent
        self.contentWhitelist = nil
        self.contentBlacklist = nil
        self.style = nil
        self.enableJs = true
        self.loadWithBaseUrl = true
        self.injectJs = nil
        self.preloadJs = nil
        self.startHtml = nil
        self.startStyle = nil
        self.startJs = nil
        self.showWebLog = false
        self.lastUpdateTime = 0
        self.customOrder = 0
        self.type = 0
        self.preload = false
        self.cacheFirst = false
        self.searchUrl = nil
        self.articleStyle = 0
        self.coverDecodeJs = nil
        self.variableComment = nil
        self.shouldOverrideUrlLoading = nil
        self.nextContentUrl = nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceUrl = try c.decodeIfPresent(String.self, forKey: .sourceUrl) ?? ""
        sourceName = try c.decodeIfPresent(String.self, forKey: .sourceName) ?? ""
        sourceIcon = try c.decodeIfPresent(String.self, forKey: .sourceIcon)
        sourceGroup = try c.decodeIfPresent(String.self, forKey: .sourceGroup)
        sourceComment = try c.decodeIfPresent(String.self, forKey: .sourceComment)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        enableReadRecord = try c.decodeIfPresent(Bool.self, forKey: .enableReadRecord) ?? true
        jsLib = try c.decodeIfPresent(String.self, forKey: .jsLib)
        enabledCookieJar = try c.decodeIfPresent(Bool.self, forKey: .enabledCookieJar) ?? true
        concurrentRate = try c.decodeIfPresent(String.self, forKey: .concurrentRate)
        header = try c.decodeIfPresent(String.self, forKey: .header)
        loginUrl = try c.decodeIfPresent(String.self, forKey: .loginUrl)
        loginUi = try c.decodeIfPresent(String.self, forKey: .loginUi)
        loginCheckJs = try c.decodeIfPresent(String.self, forKey: .loginCheckJs)
        sortUrl = try c.decodeIfPresent(String.self, forKey: .sortUrl)
        singleUrl = try c.decodeIfPresent(Bool.self, forKey: .singleUrl) ?? false
        ruleArticles = try c.decodeIfPresent(String.self, forKey: .ruleArticles)
        ruleNextPage = try c.decodeIfPresent(String.self, forKey: .ruleNextPage)
        ruleTitle = try c.decodeIfPresent(String.self, forKey: .ruleTitle)
        rulePubDate = try c.decodeIfPresent(String.self, forKey: .rulePubDate)
        ruleDescription = try c.decodeIfPresent(String.self, forKey: .ruleDescription)
        ruleImage = try c.decodeIfPresent(String.self, forKey: .ruleImage)
        ruleLink = try c.decodeIfPresent(String.self, forKey: .ruleLink)
        ruleContent = try c.decodeIfPresent(String.self, forKey: .ruleContent)
        contentWhitelist = try c.decodeIfPresent(String.self, forKey: .contentWhitelist)
        contentBlacklist = try c.decodeIfPresent(String.self, forKey: .contentBlacklist)
        style = try c.decodeIfPresent(String.self, forKey: .style)
        enableJs = try c.decodeIfPresent(Bool.self, forKey: .enableJs) ?? true
        loadWithBaseUrl = try c.decodeIfPresent(Bool.self, forKey: .loadWithBaseUrl) ?? true
        injectJs = try c.decodeIfPresent(String.self, forKey: .injectJs)
        preloadJs = try c.decodeIfPresent(String.self, forKey: .preloadJs)
        startHtml = try c.decodeIfPresent(String.self, forKey: .startHtml)
        startStyle = try c.decodeIfPresent(String.self, forKey: .startStyle)
        startJs = try c.decodeIfPresent(String.self, forKey: .startJs)
        showWebLog = try c.decodeIfPresent(Bool.self, forKey: .showWebLog) ?? false
        lastUpdateTime = try c.decodeIfPresent(Int64.self, forKey: .lastUpdateTime) ?? 0
        customOrder = try c.decodeIfPresent(Int.self, forKey: .customOrder) ?? 0
        type = try c.decodeIfPresent(Int.self, forKey: .type) ?? 0
        preload = try c.decodeIfPresent(Bool.self, forKey: .preload) ?? false
        cacheFirst = try c.decodeIfPresent(Bool.self, forKey: .cacheFirst) ?? false
        searchUrl = try c.decodeIfPresent(String.self, forKey: .searchUrl)
        articleStyle = try c.decodeIfPresent(Int.self, forKey: .articleStyle) ?? 0
        coverDecodeJs = try c.decodeIfPresent(String.self, forKey: .coverDecodeJs)
        variableComment = try c.decodeIfPresent(String.self, forKey: .variableComment)
        shouldOverrideUrlLoading = try c.decodeIfPresent(String.self, forKey: .shouldOverrideUrlLoading)
        nextContentUrl = try c.decodeIfPresent(String.self, forKey: .nextContentUrl)
    }
}

public struct DictRule: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var name: String
    public var urlRule: String
    public var showRule: String
    public var enabled: Bool
    public var sortNumber: Int

    public init(id: Int64 = 0, name: String, urlRule: String, showRule: String, enabled: Bool = true, sortNumber: Int = 0) {
        self.id = id
        self.name = name
        self.urlRule = urlRule
        self.showRule = showRule
        self.enabled = enabled
        self.sortNumber = sortNumber
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        urlRule = try c.decodeIfPresent(String.self, forKey: .urlRule) ?? ""
        showRule = try c.decodeIfPresent(String.self, forKey: .showRule) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        sortNumber = try c.decodeIfPresent(Int.self, forKey: .sortNumber) ?? 0
    }
}

public struct TxtTocRule: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var name: String
    public var rule: String
    /// 命中标题后的二次处理（JS 表达式，`result` 为命中文本；空串表示不处理）。
    public var replacement: String
    public var example: String?
    public var enable: Bool
    public var serialNumber: Int

    public init(
        id: Int64 = 0, name: String, rule: String, example: String? = nil,
        enable: Bool = true, serialNumber: Int = -1, replacement: String = ""
    ) {
        self.id = id
        self.name = name
        self.rule = rule
        self.replacement = replacement
        self.example = example
        self.enable = enable
        self.serialNumber = serialNumber
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        rule = try c.decodeIfPresent(String.self, forKey: .rule) ?? ""
        replacement = try c.decodeIfPresent(String.self, forKey: .replacement) ?? ""
        example = try c.decodeIfPresent(String.self, forKey: .example)
        enable = try c.decodeIfPresent(Bool.self, forKey: .enable) ?? true
        serialNumber = try c.decodeIfPresent(Int.self, forKey: .serialNumber) ?? -1
    }
}

public struct AutoTaskRule: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var name: String
    public var cron: String
    public var script: String
    public var enabled: Bool
    public var lastRunTime: Int64
    public var lastLog: String?
    public var loginUrl: String?
    public var loginUi: String?
    public var loginCheckJs: String?
    public var header: String?
    public var jsLib: String?
    public var concurrentRate: String?

    public init(
        id: Int64 = 0, name: String, cron: String, script: String = "", enabled: Bool = true,
        lastRunTime: Int64 = 0, lastLog: String? = nil
    ) {
        self.id = id
        self.name = name
        self.cron = cron
        self.script = script
        self.enabled = enabled
        self.lastRunTime = lastRunTime
        self.lastLog = lastLog
        self.loginUrl = nil
        self.loginUi = nil
        self.loginCheckJs = nil
        self.header = nil
        self.jsLib = nil
        self.concurrentRate = nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        cron = try c.decodeIfPresent(String.self, forKey: .cron) ?? ""
        script = try c.decodeIfPresent(String.self, forKey: .script) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        lastRunTime = try c.decodeIfPresent(Int64.self, forKey: .lastRunTime) ?? 0
        lastLog = try c.decodeIfPresent(String.self, forKey: .lastLog)
        loginUrl = try c.decodeIfPresent(String.self, forKey: .loginUrl)
        loginUi = try c.decodeIfPresent(String.self, forKey: .loginUi)
        loginCheckJs = try c.decodeIfPresent(String.self, forKey: .loginCheckJs)
        header = try c.decodeIfPresent(String.self, forKey: .header)
        jsLib = try c.decodeIfPresent(String.self, forKey: .jsLib)
        concurrentRate = try c.decodeIfPresent(String.self, forKey: .concurrentRate)
    }
}

public struct Server: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var name: String
    public var url: String
    public var type: String
    public var username: String?
    public var password: String?

    public init(id: Int64 = 0, name: String, url: String, type: String = "webdav", username: String? = nil, password: String? = nil) {
        self.id = id
        self.name = name
        self.url = url
        self.type = type
        self.username = username
        self.password = password
    }
}

public struct CookieRecord: Codable, Sendable, Hashable {
    public var url: String
    public var cookie: String

    public init(url: String, cookie: String) {
        self.url = url
        self.cookie = cookie
    }
}

public struct RuleSub: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var name: String
    public var url: String
    /// 0 书源，1 订阅源，2 替换规则（对齐 Android `RuleSub.type`）。
    public var type: Int
    public var customOrder: Int
    public var autoUpdate: Bool
    public var update: Int64
    /// 自动更新间隔（小时；0 表示不按间隔跳过）。
    public var updateInterval: Int
    /// 静默更新：发现新版本直接写入，不弹确认。
    public var silentUpdate: Bool
    /// 访问链接前执行的 JS 规则。
    public var js: String?
    /// 显示规则（预留，对齐 Android 字段）。
    public var showRule: String?
    /// 绑定的源链接（可调用源变量/资源；预留）。
    public var sourceUrl: String?
    /// iOS 保留开关（Android 无此列；默认启用）。
    public var enabled: Bool

    public var idString: String { "\(id)" }

    public init(
        id: Int64 = 0, name: String, url: String, type: Int = 0, autoUpdate: Bool = false,
        enabled: Bool = true, customOrder: Int = 0, update: Int64 = 0, updateInterval: Int = 0,
        silentUpdate: Bool = false, js: String? = nil, showRule: String? = nil, sourceUrl: String? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.type = type
        self.customOrder = customOrder
        self.autoUpdate = autoUpdate
        self.update = update
        self.updateInterval = updateInterval
        self.silentUpdate = silentUpdate
        self.js = js
        self.showRule = showRule
        self.sourceUrl = sourceUrl
        self.enabled = enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        type = try c.decodeIfPresent(Int.self, forKey: .type) ?? 0
        customOrder = try c.decodeIfPresent(Int.self, forKey: .customOrder) ?? 0
        autoUpdate = try c.decodeIfPresent(Bool.self, forKey: .autoUpdate) ?? false
        update = try c.decodeIfPresent(Int64.self, forKey: .update) ?? 0
        updateInterval = try c.decodeIfPresent(Int.self, forKey: .updateInterval) ?? 0
        silentUpdate = try c.decodeIfPresent(Bool.self, forKey: .silentUpdate) ?? false
        js = try c.decodeIfPresent(String.self, forKey: .js)
        showRule = try c.decodeIfPresent(String.self, forKey: .showRule)
        sourceUrl = try c.decodeIfPresent(String.self, forKey: .sourceUrl)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    /// 是否到达自动更新间隔（小时）；`updateInterval <= 0` 视为未到期（避免每次启动都请求）。
    public func isDue(nowMillis: Int64) -> Bool {
        guard autoUpdate, enabled, updateInterval > 0 else { return false }
        return update + Int64(updateInterval) * 3_600_000 <= nowMillis
    }
}
