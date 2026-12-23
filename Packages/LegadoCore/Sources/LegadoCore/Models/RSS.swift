import Foundation

// MARK: - RSS 文章 / 收藏 / 阅读记录（对齐 Android Room 实体）

/// 订阅文章（`rssArticles` 表）：主键等价 Android 复合主键 `origin + link + sort`。
public struct RssArticle: Codable, Sendable, Hashable, Identifiable {
    public var origin: String
    public var sort: String
    public var title: String
    public var order: Int64
    public var link: String
    public var pubDate: String?
    public var description: String?
    public var content: String?
    public var image: String?
    public var group: String
    public var read: Bool
    public var variable: String?
    public var type: Int
    public var durPos: Int
    /// iOS 扩展：写入缓存的时间（毫秒），用于 TTL / 超限裁剪；旧数据为 0 时回退到 `order`。
    public var savedAt: Int64

    public var id: String { "\(origin)|\(link)|\(sort)" }
    /// 收藏去重键（`rssStars` 主键：origin + link）。
    public var starKey: String { "\(origin)|\(link)" }

    /// 估算占用字节数（UTF-8 文本 + 固定开销），用于缓存总字节上限治理。
    public var cacheByteSize: Int {
        var total = 64
        total += title.utf8.count + link.utf8.count + origin.utf8.count + sort.utf8.count + group.utf8.count
        if let pubDate { total += pubDate.utf8.count }
        if let description { total += description.utf8.count }
        if let content { total += content.utf8.count }
        if let image { total += image.utf8.count }
        if let variable { total += variable.utf8.count }
        return total
    }

    public init(
        origin: String = "", sort: String = "", title: String = "", order: Int64 = 0, link: String = "",
        pubDate: String? = nil, description: String? = nil, content: String? = nil, image: String? = nil,
        group: String = "默认分组", read: Bool = false, variable: String? = nil, type: Int = 0,
        durPos: Int = 0, savedAt: Int64 = 0
    ) {
        self.origin = origin
        self.sort = sort
        self.title = title
        self.order = order
        self.link = link
        self.pubDate = pubDate
        self.description = description
        self.content = content
        self.image = image
        self.group = group
        self.read = read
        self.variable = variable
        self.type = type
        self.durPos = durPos
        self.savedAt = savedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        sort = try c.decodeIfPresent(String.self, forKey: .sort) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        order = try c.decodeIfPresent(Int64.self, forKey: .order) ?? 0
        link = try c.decodeIfPresent(String.self, forKey: .link) ?? ""
        pubDate = try c.decodeIfPresent(String.self, forKey: .pubDate)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        content = try c.decodeIfPresent(String.self, forKey: .content)
        image = try c.decodeIfPresent(String.self, forKey: .image)
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? "默认分组"
        read = try c.decodeIfPresent(Bool.self, forKey: .read) ?? false
        variable = try c.decodeIfPresent(String.self, forKey: .variable)
        type = try c.decodeIfPresent(Int.self, forKey: .type) ?? 0
        durPos = try c.decodeIfPresent(Int.self, forKey: .durPos) ?? 0
        savedAt = try c.decodeIfPresent(Int64.self, forKey: .savedAt) ?? 0
    }

    /// 转为收藏项。
    public func toStar(starTime: Int64 = 0) -> RssStar {
        RssStar(
            origin: origin, sort: sort, title: title, starTime: starTime, link: link,
            pubDate: pubDate, description: description, content: content, image: image,
            group: group, variable: variable, type: type, durPos: durPos
        )
    }

    /// 转为阅读记录。
    public func toRecord(readTime: Int64 = 0) -> RssReadRecord {
        RssReadRecord(
            record: link, title: title, readTime: readTime, read: true, origin: origin,
            sort: sort, image: image, type: type, durPos: durPos, pubDate: pubDate
        )
    }
}

/// 收藏文章（`rssStars` 表）：主键等价 Android `origin + link`。
public struct RssStar: Codable, Sendable, Hashable, Identifiable {
    public var origin: String
    public var sort: String
    public var title: String
    public var starTime: Int64
    public var link: String
    public var pubDate: String?
    public var description: String?
    public var content: String?
    public var image: String?
    public var group: String
    public var variable: String?
    public var type: Int
    public var durPos: Int

    public var id: String { "\(origin)|\(link)" }
    public var starKey: String { id }

    public init(
        origin: String = "", sort: String = "", title: String = "", starTime: Int64 = 0, link: String = "",
        pubDate: String? = nil, description: String? = nil, content: String? = nil, image: String? = nil,
        group: String = "默认分组", variable: String? = nil, type: Int = 0, durPos: Int = 0
    ) {
        self.origin = origin
        self.sort = sort
        self.title = title
        self.starTime = starTime
        self.link = link
        self.pubDate = pubDate
        self.description = description
        self.content = content
        self.image = image
        self.group = group
        self.variable = variable
        self.type = type
        self.durPos = durPos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        sort = try c.decodeIfPresent(String.self, forKey: .sort) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        starTime = try c.decodeIfPresent(Int64.self, forKey: .starTime) ?? 0
        link = try c.decodeIfPresent(String.self, forKey: .link) ?? ""
        pubDate = try c.decodeIfPresent(String.self, forKey: .pubDate)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        content = try c.decodeIfPresent(String.self, forKey: .content)
        image = try c.decodeIfPresent(String.self, forKey: .image)
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? "默认分组"
        variable = try c.decodeIfPresent(String.self, forKey: .variable)
        type = try c.decodeIfPresent(Int.self, forKey: .type) ?? 0
        durPos = try c.decodeIfPresent(Int.self, forKey: .durPos) ?? 0
    }

    public func toArticle() -> RssArticle {
        RssArticle(
            origin: origin, sort: sort, title: title, link: link, pubDate: pubDate,
            description: description, content: content, image: image, group: group,
            read: false, variable: variable, type: type, durPos: durPos
        )
    }
}

/// 阅读记录（`rssReadRecords` 表）：主键 `record`（即文章链接）。
public struct RssReadRecord: Codable, Sendable, Hashable, Identifiable {
    public var record: String
    public var title: String?
    public var readTime: Int64?
    public var read: Bool
    public var origin: String
    public var sort: String
    public var image: String?
    public var type: Int
    public var durPos: Int
    public var pubDate: String?

    public var id: String { record }

    public init(
        record: String, title: String? = nil, readTime: Int64? = nil, read: Bool = true,
        origin: String = "", sort: String = "", image: String? = nil, type: Int = 0,
        durPos: Int = 0, pubDate: String? = nil
    ) {
        self.record = record
        self.title = title
        self.readTime = readTime
        self.read = read
        self.origin = origin
        self.sort = sort
        self.image = image
        self.type = type
        self.durPos = durPos
        self.pubDate = pubDate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        record = try c.decodeIfPresent(String.self, forKey: .record) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title)
        readTime = try c.decodeIfPresent(Int64.self, forKey: .readTime)
        read = try c.decodeIfPresent(Bool.self, forKey: .read) ?? true
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        sort = try c.decodeIfPresent(String.self, forKey: .sort) ?? ""
        image = try c.decodeIfPresent(String.self, forKey: .image)
        type = try c.decodeIfPresent(Int.self, forKey: .type) ?? 0
        durPos = try c.decodeIfPresent(Int.self, forKey: .durPos) ?? 0
        pubDate = try c.decodeIfPresent(String.self, forKey: .pubDate)
    }

    public func toArticle() -> RssArticle {
        RssArticle(
            origin: origin, sort: sort, title: title ?? "", link: record, pubDate: pubDate,
            image: image, read: read, type: type, durPos: durPos
        )
    }
}

// MARK: - RSS 缓存治理策略

/// 文章缓存上限策略（对应 `AppSettings` 中 4 个可配置项 + 阅读记录上限）。
public struct RssCachePolicy: Sendable, Hashable {
    /// 每个订阅源最多保留文章数（默认 200）。
    public var maxArticlesPerSource: Int
    /// 全局最多保留文章数（默认 2000）。
    public var maxArticlesTotal: Int
    /// 全部文章缓存总字节上限（默认 50 MB）。
    public var maxTotalBytes: Int
    /// 文章保留天数（默认 30 天）。
    public var retentionDays: Int
    /// 阅读记录最多保留条数（默认 500）。
    public var maxReadRecords: Int
    /// 阅读记录保留天数（默认 90 天）。
    public var readRecordRetentionDays: Int

    public init(
        maxArticlesPerSource: Int = 200, maxArticlesTotal: Int = 2000,
        maxTotalBytes: Int = 50 * 1024 * 1024, retentionDays: Int = 30,
        maxReadRecords: Int = 500, readRecordRetentionDays: Int = 90
    ) {
        self.maxArticlesPerSource = maxArticlesPerSource
        self.maxArticlesTotal = maxArticlesTotal
        self.maxTotalBytes = maxTotalBytes
        self.retentionDays = retentionDays
        self.maxReadRecords = maxReadRecords
        self.readRecordRetentionDays = readRecordRetentionDays
    }

    public static let `default` = RssCachePolicy()

    public static func from(settings: AppSettings) -> RssCachePolicy {
        RssCachePolicy(
            maxArticlesPerSource: settings.rssMaxArticlesPerSource,
            maxArticlesTotal: settings.rssMaxArticlesTotal,
            maxTotalBytes: settings.rssMaxCacheBytes,
            retentionDays: settings.rssCacheRetentionDays
        )
    }
}

/// 文章缓存统计（缓存管理页展示与单测断言）。
public struct RssCacheStats: Sendable, Hashable {
    public var articleCount: Int
    public var totalBytes: Int
    public var readRecordCount: Int
    public var starredCount: Int
    public var perSourceCounts: [String: Int]

    public init(
        articleCount: Int = 0, totalBytes: Int = 0, readRecordCount: Int = 0,
        starredCount: Int = 0, perSourceCounts: [String: Int] = [:]
    ) {
        self.articleCount = articleCount
        self.totalBytes = totalBytes
        self.readRecordCount = readRecordCount
        self.starredCount = starredCount
        self.perSourceCounts = perSourceCounts
    }
}

/// 一次裁剪的计划结果（纯值，便于单测断言）。
public struct RssCachePrunePlan: Sendable, Hashable {
    public var articleIDsToRemove: [String]
    public var readRecordIDsToRemove: [String]
    public var removedBytes: Int
    public var remainingArticleCount: Int
    public var remainingBytes: Int
    public var remainingReadRecordCount: Int
    public var preservedStarredCount: Int

    public init(
        articleIDsToRemove: [String] = [], readRecordIDsToRemove: [String] = [],
        removedBytes: Int = 0, remainingArticleCount: Int = 0, remainingBytes: Int = 0,
        remainingReadRecordCount: Int = 0, preservedStarredCount: Int = 0
    ) {
        self.articleIDsToRemove = articleIDsToRemove
        self.readRecordIDsToRemove = readRecordIDsToRemove
        self.removedBytes = removedBytes
        self.remainingArticleCount = remainingArticleCount
        self.remainingBytes = remainingBytes
        self.remainingReadRecordCount = remainingReadRecordCount
        self.preservedStarredCount = preservedStarredCount
    }
}

/// 纯逻辑裁剪器：TTL → 每源上限 → 全局上限 → 总字节上限；收藏文章（`starredKeys`）永不裁剪。
public enum RssCachePruner {
    public static let dayMillis: Int64 = 86_400_000

    /// 文章缓存时间戳：优先 `savedAt`，旧数据回退 `order`。
    public static func timestamp(of article: RssArticle) -> Int64 {
        article.savedAt > 0 ? article.savedAt : max(0, article.order)
    }

    public static func plan(
        articles: [RssArticle],
        starredKeys: Set<String>,
        readRecords: [RssReadRecord] = [],
        policy: RssCachePolicy,
        nowMillis: Int64
    ) -> RssCachePrunePlan {
        // 同 id 去重：保留较新的一条
        var byID: [String: RssArticle] = [:]
        var idOrder: [String] = []
        for article in articles {
            if let existing = byID[article.id] {
                if timestamp(of: article) >= timestamp(of: existing) { byID[article.id] = article }
            } else {
                byID[article.id] = article
                idOrder.append(article.id)
            }
        }
        let unique = idOrder.compactMap { byID[$0] }
        func isProtected(_ article: RssArticle) -> Bool {
            starredKeys.contains(article.starKey)
        }
        func evictionSort(_ a: RssArticle, _ b: RssArticle) -> Bool {
            let ta = timestamp(of: a), tb = timestamp(of: b)
            if ta != tb { return ta < tb }
            return a.id < b.id
        }

        var removed: [String: RssArticle] = [:]
        var remaining = unique
        var preservedStarred = remaining.filter(isProtected).count

        func evict(_ article: RssArticle) {
            removed[article.id] = article
            remaining.removeAll { $0.id == article.id }
        }

        // 1) TTL：仅清理非收藏文章；时间戳未知（0）的旧数据保留到容量裁剪阶段。
        if policy.retentionDays > 0 {
            let cutoff = nowMillis - Int64(policy.retentionDays) * dayMillis
            let expired = remaining
                .filter { !isProtected($0) && timestamp(of: $0) > 0 && timestamp(of: $0) < cutoff }
                .sorted(by: evictionSort)
            for article in expired { evict(article) }
        }

        // 2) 每源上限（收藏文章计入数量但不可裁剪）
        if policy.maxArticlesPerSource > 0 {
            let grouped = Dictionary(grouping: remaining, by: \.origin)
            for (_, group) in grouped where group.count > policy.maxArticlesPerSource {
                let excess = group.count - policy.maxArticlesPerSource
                let candidates = group.filter { !isProtected($0) }.sorted(by: evictionSort)
                for article in candidates.prefix(excess) { evict(article) }
            }
        }

        // 3) 全局上限
        if policy.maxArticlesTotal > 0, remaining.count > policy.maxArticlesTotal {
            let excess = remaining.count - policy.maxArticlesTotal
            let candidates = remaining.filter { !isProtected($0) }.sorted(by: evictionSort)
            for article in candidates.prefix(excess) { evict(article) }
        }

        // 4) 总字节上限（收藏文章永不裁剪）
        if policy.maxTotalBytes > 0 {
            var totalBytes = remaining.reduce(0) { $0 + $1.cacheByteSize }
            if totalBytes > policy.maxTotalBytes {
                let candidates = remaining.filter { !isProtected($0) }.sorted(by: evictionSort)
                for article in candidates {
                    if totalBytes <= policy.maxTotalBytes { break }
                    totalBytes -= article.cacheByteSize
                    evict(article)
                }
            }
        }

        // 5) 阅读记录：TTL + 条数上限（保留最新）
        var removedRecords: [String] = []
        var keptRecords = readRecords
        if policy.readRecordRetentionDays > 0 {
            let cutoff = nowMillis - Int64(policy.readRecordRetentionDays) * dayMillis
            let expired = keptRecords.filter { record in
                guard let time = record.readTime, time > 0 else { return false }
                return time < cutoff
            }
            if !expired.isEmpty {
                let expiredIDs = Set(expired.map(\.id))
                removedRecords.append(contentsOf: expired.map(\.id))
                keptRecords.removeAll { expiredIDs.contains($0.id) }
            }
        }
        if policy.maxReadRecords > 0, keptRecords.count > policy.maxReadRecords {
            let sorted = keptRecords.sorted { a, b in
                let ta = a.readTime ?? 0, tb = b.readTime ?? 0
                if ta != tb { return ta > tb }
                return a.id < b.id
            }
            let keepIDs = Set(sorted.prefix(policy.maxReadRecords).map(\.id))
            let dropped = keptRecords.filter { !keepIDs.contains($0.id) }
            removedRecords.append(contentsOf: dropped.map(\.id))
            keptRecords.removeAll { !keepIDs.contains($0.id) }
        }

        let removedArticles = Array(removed.values)
        let removedBytes = removedArticles.reduce(0) { $0 + $1.cacheByteSize }
        let remainingBytes = remaining.reduce(0) { $0 + $1.cacheByteSize }
        preservedStarred = remaining.filter(isProtected).count
        return RssCachePrunePlan(
            articleIDsToRemove: removedArticles.map(\.id).sorted(),
            readRecordIDsToRemove: removedRecords.sorted(),
            removedBytes: removedBytes,
            remainingArticleCount: remaining.count,
            remainingBytes: remainingBytes,
            remainingReadRecordCount: keptRecords.count,
            preservedStarredCount: preservedStarred
        )
    }
}

// MARK: - RssSource helpers

public extension RssSource {
    /// 分组列表（按逗号/`&&` 分隔去重）。
    var groups: [String] {
        guard let sourceGroup else { return [] }
        var seen: Set<String> = []
        var result: [String] = []
        for part in sourceGroup.components(separatedBy: CharacterSet(charactersIn: ",，&")) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    var displayNameGroup: String {
        if let group = sourceGroup?.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty {
            return "\(sourceName) (\(group))"
        }
        return sourceName
    }
}
