import Foundation

/// 书源内容形态，对应 Android `BookSourceType` / `BookType`。
public enum SourceType: Int, Codable, Sendable, CaseIterable, Identifiable {
    case text = 0
    case audio = 1
    case manga = 2
    case video = 3
    case image = 4

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .text: "文本"
        case .audio: "音频"
        case .manga: "漫画"
        case .video: "视频"
        case .image: "图片"
        }
    }

    public var systemImage: String {
        switch self {
        case .text: "text.book.closed"
        case .audio: "headphones"
        case .manga: "photo.on.rectangle.angled"
        case .video: "play.rectangle"
        case .image: "photo"
        }
    }
}

public enum SourceTypeCoding {
    /// Android 数据里偶见字符串或缺失值，统一转成 Int 再构造枚举。
    public static func decode<K: CodingKey>(_ container: KeyedDecodingContainer<K>, key: K) -> SourceType {
        if let int = try? container.decodeIfPresent(Int.self, forKey: key) {
            return SourceType(rawValue: int) ?? .text
        }
        if let string = try? container.decodeIfPresent(String.self, forKey: key), let int = Int(string) {
            return SourceType(rawValue: int) ?? .text
        }
        return .text
    }
}

// MARK: - Rule objects

/// 列表类规则（搜索 / 发现共用字段），对应 Android `BookListRule`。
public struct BookListRule: Codable, Sendable, Hashable {
    public var bookList: String?
    public var name: String?
    public var author: String?
    public var intro: String?
    public var kind: String?
    public var lastChapter: String?
    public var updateTime: String?
    public var bookUrl: String?
    public var coverUrl: String?
    public var wordCount: String?

    public init(
        bookList: String? = nil, name: String? = nil, author: String? = nil, intro: String? = nil,
        kind: String? = nil, lastChapter: String? = nil, updateTime: String? = nil,
        bookUrl: String? = nil, coverUrl: String? = nil, wordCount: String? = nil
    ) {
        self.bookList = bookList; self.name = name; self.author = author; self.intro = intro
        self.kind = kind; self.lastChapter = lastChapter; self.updateTime = updateTime
        self.bookUrl = bookUrl; self.coverUrl = coverUrl; self.wordCount = wordCount
    }
}

public struct SearchRule: Codable, Sendable, Hashable {
    public var checkKeyWord: String?
    public var bookList: String?
    public var name: String?
    public var author: String?
    public var intro: String?
    public var kind: String?
    public var lastChapter: String?
    public var updateTime: String?
    public var bookUrl: String?
    public var coverUrl: String?
    public var wordCount: String?

    public init(
        checkKeyWord: String? = nil, bookList: String? = nil, name: String? = nil, author: String? = nil,
        intro: String? = nil, kind: String? = nil, lastChapter: String? = nil, updateTime: String? = nil,
        bookUrl: String? = nil, coverUrl: String? = nil, wordCount: String? = nil
    ) {
        self.checkKeyWord = checkKeyWord; self.bookList = bookList; self.name = name; self.author = author
        self.intro = intro; self.kind = kind; self.lastChapter = lastChapter; self.updateTime = updateTime
        self.bookUrl = bookUrl; self.coverUrl = coverUrl; self.wordCount = wordCount
    }
}

public struct ExploreRule: Codable, Sendable, Hashable {
    public var bookList: String?
    public var name: String?
    public var author: String?
    public var intro: String?
    public var kind: String?
    public var lastChapter: String?
    public var updateTime: String?
    public var bookUrl: String?
    public var coverUrl: String?
    public var wordCount: String?

    public init(
        bookList: String? = nil, name: String? = nil, author: String? = nil, intro: String? = nil,
        kind: String? = nil, lastChapter: String? = nil, updateTime: String? = nil,
        bookUrl: String? = nil, coverUrl: String? = nil, wordCount: String? = nil
    ) {
        self.bookList = bookList; self.name = name; self.author = author; self.intro = intro
        self.kind = kind; self.lastChapter = lastChapter; self.updateTime = updateTime
        self.bookUrl = bookUrl; self.coverUrl = coverUrl; self.wordCount = wordCount
    }
}

public struct BookInfoRule: Codable, Sendable, Hashable {
    public var initRule: String?
    public var name: String?
    public var author: String?
    public var intro: String?
    public var kind: String?
    public var lastChapter: String?
    public var updateTime: String?
    public var coverUrl: String?
    public var tocUrl: String?
    public var wordCount: String?
    public var canReName: String?
    public var downloadUrls: String?

    enum CodingKeys: String, CodingKey {
        case initRule = "init"
        case name, author, intro, kind, lastChapter, updateTime, coverUrl, tocUrl, wordCount, canReName, downloadUrls
    }

    public init(
        initRule: String? = nil, name: String? = nil, author: String? = nil, intro: String? = nil,
        kind: String? = nil, lastChapter: String? = nil, updateTime: String? = nil,
        coverUrl: String? = nil, tocUrl: String? = nil, wordCount: String? = nil,
        canReName: String? = nil, downloadUrls: String? = nil
    ) {
        self.initRule = initRule; self.name = name; self.author = author; self.intro = intro
        self.kind = kind; self.lastChapter = lastChapter; self.updateTime = updateTime
        self.coverUrl = coverUrl; self.tocUrl = tocUrl; self.wordCount = wordCount
        self.canReName = canReName; self.downloadUrls = downloadUrls
    }
}

public struct TocRule: Codable, Sendable, Hashable {
    public var preUpdateJs: String?
    public var chapterList: String?
    public var chapterName: String?
    public var chapterUrl: String?
    public var formatJs: String?
    public var isVolume: String?
    public var isVip: String?
    public var isPay: String?
    public var updateTime: String?
    public var nextTocUrl: String?

    public init(
        preUpdateJs: String? = nil, chapterList: String? = nil, chapterName: String? = nil,
        chapterUrl: String? = nil, formatJs: String? = nil, isVolume: String? = nil,
        isVip: String? = nil, isPay: String? = nil, updateTime: String? = nil, nextTocUrl: String? = nil
    ) {
        self.preUpdateJs = preUpdateJs; self.chapterList = chapterList; self.chapterName = chapterName
        self.chapterUrl = chapterUrl; self.formatJs = formatJs; self.isVolume = isVolume
        self.isVip = isVip; self.isPay = isPay; self.updateTime = updateTime; self.nextTocUrl = nextTocUrl
    }
}

public struct ContentRule: Codable, Sendable, Hashable {
    public var content: String?
    public var subContent: String?
    public var title: String?
    public var nextContentUrl: String?
    public var webJs: String?
    public var sourceRegex: String?
    public var replaceRegex: String?
    public var imageStyle: String?
    public var imageDecode: String?
    public var payAction: String?
    public var callBackJs: String?
    public var contentBatch: String?
    public var maxBatchSize: Int?

    public init(
        content: String? = nil, subContent: String? = nil, title: String? = nil,
        nextContentUrl: String? = nil, webJs: String? = nil, sourceRegex: String? = nil,
        replaceRegex: String? = nil, imageStyle: String? = nil, imageDecode: String? = nil,
        payAction: String? = nil, callBackJs: String? = nil, contentBatch: String? = nil,
        maxBatchSize: Int? = nil
    ) {
        self.content = content; self.subContent = subContent; self.title = title
        self.nextContentUrl = nextContentUrl; self.webJs = webJs; self.sourceRegex = sourceRegex
        self.replaceRegex = replaceRegex; self.imageStyle = imageStyle; self.imageDecode = imageDecode
        self.payAction = payAction; self.callBackJs = callBackJs; self.contentBatch = contentBatch
        self.maxBatchSize = maxBatchSize
    }
}

public struct ReviewRule: Codable, Sendable, Hashable {
    public var reviewUrl: String?
    public var avatarRule: String?
    public var contentRule: String?
    public var postTimeRule: String?
    public var reviewQuoteUrl: String?
    public var voteUpUrl: String?
    public var voteDownUrl: String?
    public var postReviewUrl: String?
    public var postQuoteUrl: String?
    public var deleteUrl: String?
    public var enabled: Bool?
    public var reviewSummaryUrl: String?
    public var summaryListRule: String?
    public var summaryParagraphIndexRule: String?
    public var summaryParagraphDataRule: String?
    public var summaryCountRule: String?
    public var reviewDetailUrl: String?
    public var reviewDetailNextPageUrl: String?
    public var detailListRule: String?
    public var detailIdRule: String?
    public var detailAvatarRule: String?
    public var detailNameRule: String?
    public var detailBadgeRule: String?
    public var detailContentRule: String?
    public var replyListRule: String?
    public var replyIdRule: String?
    public var replyAvatarRule: String?
    public var replyNameRule: String?
    public var replyBadgeRule: String?
    public var replyContentRule: String?

    public init() {}
}

// MARK: - BookSource

public struct BookSource: Codable, Sendable, Hashable, Identifiable {
    public var bookSourceUrl: String
    public var bookSourceName: String
    public var bookSourceGroup: String?
    public var bookSourceType: SourceType
    public var bookUrlPattern: String?
    public var customOrder: Int
    public var enabled: Bool
    public var enabledExplore: Bool
    public var jsLib: String?
    public var enabledCookieJar: Bool?
    public var concurrentRate: String?
    public var header: String?
    public var loginUrl: String?
    public var loginUi: String?
    public var loginCheckJs: String?
    public var coverDecodeJs: String?
    public var bookSourceComment: String?
    public var variableComment: String?
    public var lastUpdateTime: Int64
    public var respondTime: Int64
    public var weight: Int
    public var exploreUrl: String?
    public var exploreScreen: String?
    public var ruleExplore: ExploreRule?
    public var searchUrl: String?
    public var ruleSearch: SearchRule?
    public var ruleBookInfo: BookInfoRule?
    public var ruleToc: TocRule?
    public var ruleContent: ContentRule?
    public var ruleReview: ReviewRule?
    public var mainJs: String?
    public var eventListener: Bool
    public var customButton: Bool

    public var id: String { bookSourceUrl }

    public init(
        bookSourceUrl: String = "",
        bookSourceName: String = "",
        bookSourceGroup: String? = nil,
        bookSourceType: SourceType = .text,
        bookUrlPattern: String? = nil,
        customOrder: Int = 0,
        enabled: Bool = true,
        enabledExplore: Bool = true,
        jsLib: String? = nil,
        enabledCookieJar: Bool? = true,
        concurrentRate: String? = nil,
        header: String? = nil,
        loginUrl: String? = nil,
        loginUi: String? = nil,
        loginCheckJs: String? = nil,
        coverDecodeJs: String? = nil,
        bookSourceComment: String? = nil,
        variableComment: String? = nil,
        lastUpdateTime: Int64 = 0,
        respondTime: Int64 = 180_000,
        weight: Int = 0,
        exploreUrl: String? = nil,
        exploreScreen: String? = nil,
        ruleExplore: ExploreRule? = nil,
        searchUrl: String? = nil,
        ruleSearch: SearchRule? = nil,
        ruleBookInfo: BookInfoRule? = nil,
        ruleToc: TocRule? = nil,
        ruleContent: ContentRule? = nil,
        ruleReview: ReviewRule? = nil,
        mainJs: String? = nil,
        eventListener: Bool = false,
        customButton: Bool = false
    ) {
        self.bookSourceUrl = bookSourceUrl
        self.bookSourceName = bookSourceName
        self.bookSourceGroup = bookSourceGroup
        self.bookSourceType = bookSourceType
        self.bookUrlPattern = bookUrlPattern
        self.customOrder = customOrder
        self.enabled = enabled
        self.enabledExplore = enabledExplore
        self.jsLib = jsLib
        self.enabledCookieJar = enabledCookieJar
        self.concurrentRate = concurrentRate
        self.header = header
        self.loginUrl = loginUrl
        self.loginUi = loginUi
        self.loginCheckJs = loginCheckJs
        self.coverDecodeJs = coverDecodeJs
        self.bookSourceComment = bookSourceComment
        self.variableComment = variableComment
        self.lastUpdateTime = lastUpdateTime
        self.respondTime = respondTime
        self.weight = weight
        self.exploreUrl = exploreUrl
        self.exploreScreen = exploreScreen
        self.ruleExplore = ruleExplore
        self.searchUrl = searchUrl
        self.ruleSearch = ruleSearch
        self.ruleBookInfo = ruleBookInfo
        self.ruleToc = ruleToc
        self.ruleContent = ruleContent
        self.ruleReview = ruleReview
        self.mainJs = mainJs
        self.eventListener = eventListener
        self.customButton = customButton
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookSourceUrl = try c.decodeIfPresent(String.self, forKey: .bookSourceUrl) ?? ""
        bookSourceName = try c.decodeIfPresent(String.self, forKey: .bookSourceName) ?? ""
        bookSourceGroup = try c.decodeIfPresent(String.self, forKey: .bookSourceGroup)
        bookSourceType = SourceTypeCoding.decode(c, key: .bookSourceType)
        bookUrlPattern = try c.decodeIfPresent(String.self, forKey: .bookUrlPattern)
        customOrder = try c.decodeIfPresent(Int.self, forKey: .customOrder) ?? 0
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        enabledExplore = try c.decodeIfPresent(Bool.self, forKey: .enabledExplore) ?? true
        jsLib = try c.decodeIfPresent(String.self, forKey: .jsLib)
        enabledCookieJar = try c.decodeIfPresent(Bool.self, forKey: .enabledCookieJar) ?? true
        concurrentRate = try c.decodeIfPresent(String.self, forKey: .concurrentRate)
        header = try c.decodeIfPresent(String.self, forKey: .header)
        loginUrl = try c.decodeIfPresent(String.self, forKey: .loginUrl)
        loginUi = try c.decodeIfPresent(String.self, forKey: .loginUi)
        loginCheckJs = try c.decodeIfPresent(String.self, forKey: .loginCheckJs)
        coverDecodeJs = try c.decodeIfPresent(String.self, forKey: .coverDecodeJs)
        bookSourceComment = try c.decodeIfPresent(String.self, forKey: .bookSourceComment)
        variableComment = try c.decodeIfPresent(String.self, forKey: .variableComment)
        lastUpdateTime = try c.decodeIfPresent(Int64.self, forKey: .lastUpdateTime) ?? 0
        respondTime = try c.decodeIfPresent(Int64.self, forKey: .respondTime) ?? 180_000
        weight = try c.decodeIfPresent(Int.self, forKey: .weight) ?? 0
        exploreUrl = try c.decodeIfPresent(String.self, forKey: .exploreUrl)
        exploreScreen = try c.decodeIfPresent(String.self, forKey: .exploreScreen)
        ruleExplore = try c.decodeIfPresent(ExploreRule.self, forKey: .ruleExplore)
        searchUrl = try c.decodeIfPresent(String.self, forKey: .searchUrl)
        ruleSearch = try c.decodeIfPresent(SearchRule.self, forKey: .ruleSearch)
        ruleBookInfo = try c.decodeIfPresent(BookInfoRule.self, forKey: .ruleBookInfo)
        ruleToc = try c.decodeIfPresent(TocRule.self, forKey: .ruleToc)
        ruleContent = try c.decodeIfPresent(ContentRule.self, forKey: .ruleContent)
        ruleReview = try c.decodeIfPresent(ReviewRule.self, forKey: .ruleReview)
        mainJs = try c.decodeIfPresent(String.self, forKey: .mainJs)
        eventListener = try c.decodeIfPresent(Bool.self, forKey: .eventListener) ?? false
        customButton = try c.decodeIfPresent(Bool.self, forKey: .customButton) ?? false
    }

    /// 多个分组以 Android 约定的分隔符切分（`,` `;` `&` `&&` 均可作为分隔）。
    public var groups: [String] {
        guard let raw = bookSourceGroup, !raw.isEmpty else { return [] }
        let separators = CharacterSet(charactersIn: ",;&")
        return raw.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public var isJsSource: Bool {
        (mainJs?.isEmpty == false) && ruleSearch == nil && ruleToc == nil
    }

    public var hasExplore: Bool {
        enabledExplore && !(exploreUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
