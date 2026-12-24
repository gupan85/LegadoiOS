import Foundation

// MARK: - Book

/// 书籍级覆盖配置，对应 Android `Book.ReadConfig`（与全局 `ReadConfig` 不是同一个对象）。
public struct BookReadConfig: Codable, Sendable, Hashable {
    public var reverseToc: Bool
    public var reverseTocDisplay: Bool
    public var tocExpanded: Bool
    public var pageAnim: Int?
    public var reSegment: Bool
    public var imageStyle: String?
    public var useReplaceRule: Bool?
    public var delTag: Int64
    public var ttsEngine: String?
    public var splitLongChapter: Bool
    public var readSimulating: Bool
    public var startChapter: Int?
    public var dailyChapters: Int
    public var openCredits: Int
    public var closeCredits: Int
    public var playMode: Int
    public var playSpeed: Float
    public var useGlobalAudioSkip: Bool
    public var manualReplaceRuleIds: [Int64]
    /// 本书独立排版配置开关（开启后使用 `independentReadConfig` 代替全局 `ReadConfig`）。
    public var useIndependentConfig: Bool
    /// 本书独立的完整排版配置快照（`useIndependentConfig == true` 时生效）。
    public var independentReadConfig: ReadConfig?

    public init(
        reverseToc: Bool = false, reverseTocDisplay: Bool = false, tocExpanded: Bool = true,
        pageAnim: Int? = nil, reSegment: Bool = false, imageStyle: String? = nil,
        useReplaceRule: Bool? = nil, delTag: Int64 = 0, ttsEngine: String? = nil,
        splitLongChapter: Bool = true, readSimulating: Bool = false, startChapter: Int? = nil,
        dailyChapters: Int = 3, openCredits: Int = 0, closeCredits: Int = 0,
        playMode: Int = 0, playSpeed: Float = 1.0, useGlobalAudioSkip: Bool = false,
        manualReplaceRuleIds: [Int64] = [],
        useIndependentConfig: Bool = false, independentReadConfig: ReadConfig? = nil
    ) {
        self.reverseToc = reverseToc
        self.reverseTocDisplay = reverseTocDisplay
        self.tocExpanded = tocExpanded
        self.pageAnim = pageAnim
        self.reSegment = reSegment
        self.imageStyle = imageStyle
        self.useReplaceRule = useReplaceRule
        self.delTag = delTag
        self.ttsEngine = ttsEngine
        self.splitLongChapter = splitLongChapter
        self.readSimulating = readSimulating
        self.startChapter = startChapter
        self.dailyChapters = dailyChapters
        self.openCredits = openCredits
        self.closeCredits = closeCredits
        self.playMode = playMode
        self.playSpeed = playSpeed
        self.useGlobalAudioSkip = useGlobalAudioSkip
        self.manualReplaceRuleIds = manualReplaceRuleIds
        self.useIndependentConfig = useIndependentConfig
        self.independentReadConfig = independentReadConfig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reverseToc = try c.decodeIfPresent(Bool.self, forKey: .reverseToc) ?? false
        reverseTocDisplay = try c.decodeIfPresent(Bool.self, forKey: .reverseTocDisplay) ?? false
        tocExpanded = try c.decodeIfPresent(Bool.self, forKey: .tocExpanded) ?? true
        pageAnim = try c.decodeIfPresent(Int.self, forKey: .pageAnim)
        reSegment = try c.decodeIfPresent(Bool.self, forKey: .reSegment) ?? false
        imageStyle = try c.decodeIfPresent(String.self, forKey: .imageStyle)
        useReplaceRule = try c.decodeIfPresent(Bool.self, forKey: .useReplaceRule)
        delTag = try c.decodeIfPresent(Int64.self, forKey: .delTag) ?? 0
        ttsEngine = try c.decodeIfPresent(String.self, forKey: .ttsEngine)
        splitLongChapter = try c.decodeIfPresent(Bool.self, forKey: .splitLongChapter) ?? true
        readSimulating = try c.decodeIfPresent(Bool.self, forKey: .readSimulating) ?? false
        startChapter = try c.decodeIfPresent(Int.self, forKey: .startChapter)
        dailyChapters = try c.decodeIfPresent(Int.self, forKey: .dailyChapters) ?? 3
        openCredits = try c.decodeIfPresent(Int.self, forKey: .openCredits) ?? 0
        closeCredits = try c.decodeIfPresent(Int.self, forKey: .closeCredits) ?? 0
        playMode = try c.decodeIfPresent(Int.self, forKey: .playMode) ?? 0
        playSpeed = try c.decodeIfPresent(Float.self, forKey: .playSpeed) ?? 1.0
        useGlobalAudioSkip = try c.decodeIfPresent(Bool.self, forKey: .useGlobalAudioSkip) ?? false
        manualReplaceRuleIds = try c.decodeIfPresent([Int64].self, forKey: .manualReplaceRuleIds) ?? []
        useIndependentConfig = try c.decodeIfPresent(Bool.self, forKey: .useIndependentConfig) ?? false
        independentReadConfig = try c.decodeIfPresent(ReadConfig.self, forKey: .independentReadConfig)
    }
}

public struct Book: Codable, Sendable, Hashable, Identifiable {
    public var bookUrl: String
    public var tocUrl: String
    public var origin: String
    public var originName: String
    public var name: String
    public var author: String
    public var kind: String?
    public var customTag: String?
    public var coverUrl: String?
    public var customCoverUrl: String?
    public var intro: String?
    public var customIntro: String?
    public var charset: String?
    public var type: Int
    public var group: Int64
    public var latestChapterTitle: String?
    public var latestChapterTime: Int64
    public var lastCheckTime: Int64
    public var lastCheckCount: Int
    public var totalChapterNum: Int
    public var durChapterTitle: String?
    public var durChapterIndex: Int
    public var durVolumeIndex: Int
    public var chapterInVolumeIndex: Int
    public var durChapterPos: Int
    public var durChapterTime: Int64
    public var wordCount: String?
    public var canUpdate: Bool
    public var order: Int
    public var originOrder: Int
    public var variable: String?
    public var readConfig: BookReadConfig?
    public var syncTime: Int64
    public var persistedCoverUrl: String?
    public var infoHtml: String?
    public var tocHtml: String?
    public var downloadUrls: [String]?
    public var customCoverPath: String?

    public var id: String { bookUrl }
    public var sourceType: SourceType { SourceType(rawValue: type) ?? .text }
    public var displayCover: String? { customCoverPath ?? persistedCoverUrl ?? customCoverUrl ?? coverUrl }
    public var displayIntro: String? { customIntro ?? intro }
    public var isLocal: Bool { origin == "loc_book" || origin.hasPrefix("file://") }

    public static let localOrigin = "loc_book"

    public init(
        bookUrl: String,
        tocUrl: String = "",
        origin: String = Book.localOrigin,
        originName: String = "",
        name: String,
        author: String = "",
        kind: String? = nil,
        customTag: String? = nil,
        coverUrl: String? = nil,
        customCoverUrl: String? = nil,
        intro: String? = nil,
        customIntro: String? = nil,
        charset: String? = nil,
        type: Int = 0,
        group: Int64 = 0,
        latestChapterTitle: String? = nil,
        latestChapterTime: Int64 = 0,
        lastCheckTime: Int64 = 0,
        lastCheckCount: Int = 0,
        totalChapterNum: Int = 0,
        durChapterTitle: String? = nil,
        durChapterIndex: Int = 0,
        durVolumeIndex: Int = 0,
        chapterInVolumeIndex: Int = 0,
        durChapterPos: Int = 0,
        durChapterTime: Int64 = 0,
        wordCount: String? = nil,
        canUpdate: Bool = true,
        order: Int = 0,
        originOrder: Int = 0,
        variable: String? = nil,
        readConfig: BookReadConfig? = nil,
        syncTime: Int64 = 0,
        persistedCoverUrl: String? = nil,
        infoHtml: String? = nil,
        tocHtml: String? = nil,
        downloadUrls: [String]? = nil,
        customCoverPath: String? = nil
    ) {
        self.bookUrl = bookUrl
        self.tocUrl = tocUrl
        self.origin = origin
        self.originName = originName
        self.name = name
        self.author = author
        self.kind = kind
        self.customTag = customTag
        self.coverUrl = coverUrl
        self.customCoverUrl = customCoverUrl
        self.intro = intro
        self.customIntro = customIntro
        self.charset = charset
        self.type = type
        self.group = group
        self.latestChapterTitle = latestChapterTitle
        self.latestChapterTime = latestChapterTime
        self.lastCheckTime = lastCheckTime
        self.lastCheckCount = lastCheckCount
        self.totalChapterNum = totalChapterNum
        self.durChapterTitle = durChapterTitle
        self.durChapterIndex = durChapterIndex
        self.durVolumeIndex = durVolumeIndex
        self.chapterInVolumeIndex = chapterInVolumeIndex
        self.durChapterPos = durChapterPos
        self.durChapterTime = durChapterTime
        self.wordCount = wordCount
        self.canUpdate = canUpdate
        self.order = order
        self.originOrder = originOrder
        self.variable = variable
        self.readConfig = readConfig
        self.syncTime = syncTime
        self.persistedCoverUrl = persistedCoverUrl
        self.infoHtml = infoHtml
        self.tocHtml = tocHtml
        self.downloadUrls = downloadUrls
        self.customCoverPath = customCoverPath
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookUrl = try c.decodeIfPresent(String.self, forKey: .bookUrl) ?? ""
        tocUrl = try c.decodeIfPresent(String.self, forKey: .tocUrl) ?? ""
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? Book.localOrigin
        originName = try c.decodeIfPresent(String.self, forKey: .originName) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        customTag = try c.decodeIfPresent(String.self, forKey: .customTag)
        coverUrl = try c.decodeIfPresent(String.self, forKey: .coverUrl)
        customCoverUrl = try c.decodeIfPresent(String.self, forKey: .customCoverUrl)
        intro = try c.decodeIfPresent(String.self, forKey: .intro)
        customIntro = try c.decodeIfPresent(String.self, forKey: .customIntro)
        charset = try c.decodeIfPresent(String.self, forKey: .charset)
        type = try c.decodeIfPresent(Int.self, forKey: .type) ?? 0
        group = try c.decodeIfPresent(Int64.self, forKey: .group) ?? 0
        latestChapterTitle = try c.decodeIfPresent(String.self, forKey: .latestChapterTitle)
        latestChapterTime = try c.decodeIfPresent(Int64.self, forKey: .latestChapterTime) ?? 0
        lastCheckTime = try c.decodeIfPresent(Int64.self, forKey: .lastCheckTime) ?? 0
        lastCheckCount = try c.decodeIfPresent(Int.self, forKey: .lastCheckCount) ?? 0
        totalChapterNum = try c.decodeIfPresent(Int.self, forKey: .totalChapterNum) ?? 0
        durChapterTitle = try c.decodeIfPresent(String.self, forKey: .durChapterTitle)
        durChapterIndex = try c.decodeIfPresent(Int.self, forKey: .durChapterIndex) ?? 0
        durVolumeIndex = try c.decodeIfPresent(Int.self, forKey: .durVolumeIndex) ?? 0
        chapterInVolumeIndex = try c.decodeIfPresent(Int.self, forKey: .chapterInVolumeIndex) ?? 0
        durChapterPos = try c.decodeIfPresent(Int.self, forKey: .durChapterPos) ?? 0
        durChapterTime = try c.decodeIfPresent(Int64.self, forKey: .durChapterTime) ?? 0
        wordCount = try c.decodeIfPresent(String.self, forKey: .wordCount)
        canUpdate = try c.decodeIfPresent(Bool.self, forKey: .canUpdate) ?? true
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
        originOrder = try c.decodeIfPresent(Int.self, forKey: .originOrder) ?? 0
        variable = try c.decodeIfPresent(String.self, forKey: .variable)
        readConfig = try c.decodeIfPresent(BookReadConfig.self, forKey: .readConfig)
        syncTime = try c.decodeIfPresent(Int64.self, forKey: .syncTime) ?? 0
        persistedCoverUrl = try c.decodeIfPresent(String.self, forKey: .persistedCoverUrl)
        infoHtml = try c.decodeIfPresent(String.self, forKey: .infoHtml)
        tocHtml = try c.decodeIfPresent(String.self, forKey: .tocHtml)
        downloadUrls = try c.decodeIfPresent([String].self, forKey: .downloadUrls)
        customCoverPath = try c.decodeIfPresent(String.self, forKey: .customCoverPath)
    }
}

// MARK: - Chapter

public struct BookChapter: Codable, Sendable, Hashable, Identifiable {
    public var bookUrl: String
    public var index: Int
    public var title: String
    public var url: String
    public var baseUrl: String?
    public var isVip: Bool
    public var isPay: Bool
    public var isVolume: Bool
    public var wordCount: Int?
    public var start: Int?
    public var end: Int?
    public var variable: String?

    public var id: String { "\(bookUrl)#\(index)" }

    public init(
        bookUrl: String, index: Int, title: String, url: String, baseUrl: String? = nil,
        isVip: Bool = false, isPay: Bool = false, isVolume: Bool = false,
        wordCount: Int? = nil, start: Int? = nil, end: Int? = nil, variable: String? = nil
    ) {
        self.bookUrl = bookUrl
        self.index = index
        self.title = title
        self.url = url
        self.baseUrl = baseUrl
        self.isVip = isVip
        self.isPay = isPay
        self.isVolume = isVolume
        self.wordCount = wordCount
        self.start = start
        self.end = end
        self.variable = variable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookUrl = try c.decodeIfPresent(String.self, forKey: .bookUrl) ?? ""
        index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl)
        isVip = try c.decodeIfPresent(Bool.self, forKey: .isVip) ?? false
        isPay = try c.decodeIfPresent(Bool.self, forKey: .isPay) ?? false
        isVolume = try c.decodeIfPresent(Bool.self, forKey: .isVolume) ?? false
        wordCount = try c.decodeIfPresent(Int.self, forKey: .wordCount)
        start = try c.decodeIfPresent(Int.self, forKey: .start)
        end = try c.decodeIfPresent(Int.self, forKey: .end)
        variable = try c.decodeIfPresent(String.self, forKey: .variable)
    }
}

// MARK: - Search / Explore result

public struct SearchBook: Codable, Sendable, Hashable, Identifiable {
    public var bookUrl: String
    public var origin: String
    public var originName: String
    public var name: String
    public var author: String
    public var kind: String?
    public var intro: String?
    public var coverUrl: String?
    public var lastChapter: String?
    public var updateTime: String?
    public var wordCount: String?
    /// 搜索跨源合并后的来源（Web 书源 URL）。空数组代表只有 `origin` 这一个来源。
    public var origins: [String] = []

    public var id: String { "\(origin)|\(bookUrl)" }
    public var originCount: Int { max(1, origins.count) }

    public init(
        bookUrl: String, origin: String, originName: String, name: String, author: String = "",
        kind: String? = nil, intro: String? = nil, coverUrl: String? = nil,
        lastChapter: String? = nil, updateTime: String? = nil, wordCount: String? = nil,
        origins: [String] = []
    ) {
        self.bookUrl = bookUrl
        self.origin = origin
        self.originName = originName
        self.name = name
        self.author = author
        self.kind = kind
        self.intro = intro
        self.coverUrl = coverUrl
        self.lastChapter = lastChapter
        self.updateTime = updateTime
        self.wordCount = wordCount
        self.origins = origins
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookUrl = try c.decodeIfPresent(String.self, forKey: .bookUrl) ?? ""
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        originName = try c.decodeIfPresent(String.self, forKey: .originName) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        intro = try c.decodeIfPresent(String.self, forKey: .intro)
        coverUrl = try c.decodeIfPresent(String.self, forKey: .coverUrl)
        lastChapter = try c.decodeIfPresent(String.self, forKey: .lastChapter)
        updateTime = try c.decodeIfPresent(String.self, forKey: .updateTime)
        wordCount = try c.decodeIfPresent(String.self, forKey: .wordCount)
        origins = try c.decodeIfPresent([String].self, forKey: .origins) ?? []
    }
}

// MARK: - Group / Progress / Record

public struct BookGroup: Codable, Sendable, Hashable, Identifiable {
    public var groupId: Int64
    public var groupName: String
    public var order: Int
    public var show: Bool
    public var enableRefresh: Bool
    public var onlyUpdateRead: Bool
    public var cover: String?
    public var bookSort: Int

    public var id: Int64 { groupId }

    public init(
        groupId: Int64, groupName: String, order: Int = 0, show: Bool = true,
        enableRefresh: Bool = true, onlyUpdateRead: Bool = false, cover: String? = nil, bookSort: Int = 0
    ) {
        self.groupId = groupId
        self.groupName = groupName
        self.order = order
        self.show = show
        self.enableRefresh = enableRefresh
        self.onlyUpdateRead = onlyUpdateRead
        self.cover = cover
        self.bookSort = bookSort
    }
}

public struct BookProgress: Codable, Sendable, Hashable {
    public var name: String
    public var author: String
    public var durChapterIndex: Int
    public var durChapterPos: Int
    public var durChapterTitle: String?
    public var durChapterTime: Int64

    public init(
        name: String, author: String, durChapterIndex: Int, durChapterPos: Int,
        durChapterTitle: String? = nil, durChapterTime: Int64 = 0
    ) {
        self.name = name
        self.author = author
        self.durChapterIndex = durChapterIndex
        self.durChapterPos = durChapterPos
        self.durChapterTitle = durChapterTitle
        self.durChapterTime = durChapterTime
    }
}

public struct ReadRecord: Codable, Sendable, Hashable, Identifiable {
    public var bookName: String
    public var deviceId: String
    public var lastRead: Int64
    public var readTime: Int64

    public var id: String { "\(deviceId)|\(bookName)" }

    public init(bookName: String, deviceId: String = "local", lastRead: Int64 = 0, readTime: Int64 = 0) {
        self.bookName = bookName
        self.deviceId = deviceId
        self.lastRead = lastRead
        self.readTime = readTime
    }
}
