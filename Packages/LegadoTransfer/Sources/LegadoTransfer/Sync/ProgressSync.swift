import Foundation
import LegadoCore

/// 增强同步附带的书目元数据（对齐 Android `BookProgress` + 书籍信息）。
public struct BookProgressPlus: Codable, Sendable, Hashable {
    public var bookUrl: String?
    public var tocUrl: String?
    public var origin: String?
    public var originName: String?
    public var kind: String?
    public var coverUrl: String?
    public var intro: String?
    public var latestChapterTitle: String?
    public var wordCount: String?
    public var totalChapterNum: Int?
    public var type: Int?

    public init(
        bookUrl: String? = nil, tocUrl: String? = nil, origin: String? = nil, originName: String? = nil,
        kind: String? = nil, coverUrl: String? = nil, intro: String? = nil, latestChapterTitle: String? = nil,
        wordCount: String? = nil, totalChapterNum: Int? = nil, type: Int? = nil
    ) {
        self.bookUrl = bookUrl
        self.tocUrl = tocUrl
        self.origin = origin
        self.originName = originName
        self.kind = kind
        self.coverUrl = coverUrl
        self.intro = intro
        self.latestChapterTitle = latestChapterTitle
        self.wordCount = wordCount
        self.totalChapterNum = totalChapterNum
        self.type = type
    }

    public init(book: Book) {
        self.init(
            bookUrl: book.bookUrl, tocUrl: book.tocUrl, origin: book.origin, originName: book.originName,
            kind: book.kind, coverUrl: book.coverUrl, intro: book.intro,
            latestChapterTitle: book.latestChapterTitle, wordCount: book.wordCount,
            totalChapterNum: book.totalChapterNum, type: book.type
        )
    }
}

/// 单本书的同步记录（进度 + 可选增强元数据）。
public struct ProgressSyncRecord: Codable, Sendable, Hashable {
    public var key: String
    public var name: String
    public var author: String
    public var durChapterIndex: Int
    public var durChapterPos: Int
    public var durChapterTitle: String?
    public var durChapterTime: Int64
    public var bookUrl: String?
    public var plus: BookProgressPlus?

    public init(
        key: String? = nil, name: String, author: String, durChapterIndex: Int, durChapterPos: Int,
        durChapterTitle: String? = nil, durChapterTime: Int64, bookUrl: String? = nil, plus: BookProgressPlus? = nil
    ) {
        self.key = key ?? Self.key(name: name, author: author)
        self.name = name
        self.author = author
        self.durChapterIndex = durChapterIndex
        self.durChapterPos = durChapterPos
        self.durChapterTitle = durChapterTitle
        self.durChapterTime = durChapterTime
        self.bookUrl = bookUrl
        self.plus = plus
    }

    public init(book: Book, enhanced: Bool = false) {
        self.init(
            name: book.name, author: book.author,
            durChapterIndex: book.durChapterIndex, durChapterPos: book.durChapterPos,
            durChapterTitle: book.durChapterTitle, durChapterTime: book.durChapterTime,
            bookUrl: book.bookUrl, plus: enhanced ? BookProgressPlus(book: book) : nil
        )
    }

    public static func key(name: String, author: String) -> String {
        "\(name)|\(author)"
    }

    public var progress: BookProgress {
        BookProgress(
            name: name, author: author, durChapterIndex: durChapterIndex, durChapterPos: durChapterPos,
            durChapterTitle: durChapterTitle, durChapterTime: durChapterTime
        )
    }

    /// 仅比较阅读进度（忽略元数据与设备信息）。
    public func sameProgress(as other: ProgressSyncRecord) -> Bool {
        durChapterIndex == other.durChapterIndex && durChapterPos == other.durChapterPos
            && (durChapterTitle ?? "") == (other.durChapterTitle ?? "") && durChapterTime == other.durChapterTime
    }
}

/// 同步文档（WebDAV 上 `progress.json` / `progress_plus.json` 的内容）。
public struct ProgressSyncDocument: Codable, Sendable, Equatable {
    public var version: Int
    public var deviceId: String
    public var updatedAt: Int64
    public var enhanced: Bool
    public var records: [ProgressSyncRecord]

    public init(version: Int = 1, deviceId: String = "local", updatedAt: Int64 = 0, enhanced: Bool = false, records: [ProgressSyncRecord] = []) {
        self.version = version
        self.deviceId = deviceId
        self.updatedAt = updatedAt
        self.enhanced = enhanced
        self.records = records
    }
}

/// 冲突：本地与远端在基线之后都发生了不同修改。
public struct ProgressConflict: Sendable, Equatable {
    public var key: String
    public var local: ProgressSyncRecord
    public var remote: ProgressSyncRecord

    public init(key: String, local: ProgressSyncRecord, remote: ProgressSyncRecord) {
        self.key = key
        self.local = local
        self.remote = remote
    }
}

public enum ProgressConflictResolution: Sendable, Equatable {
    /// 保留本地进度。
    case keepLocal
    /// 采用远端进度。
    case useRemote
    /// 取最近阅读时间较新的一方（时间相同保留本地）。
    case keepLatest
}

public struct ProgressMergeResult: Sendable, Equatable {
    /// 合并后的记录（每个 key 一条）。
    public var merged: [ProgressSyncRecord]
    /// 需要用户裁决的冲突（`merged` 中暂按 `keepLatest` 处理）。
    public var conflicts: [ProgressConflict]
    /// 远端胜出的 key（本地书进度应更新为远端值）。
    public var remoteWonKeys: [String]
}

/// 阅读进度同步：构建文档、合并与冲突处理（普通同步 / 增强同步）。
public enum ProgressSync {

    public static func document(from books: [Book], deviceId: String = "local", enhanced: Bool = false, now: Date = Date()) -> ProgressSyncDocument {
        let records = books
            .filter { $0.durChapterTime > 0 || $0.durChapterIndex > 0 || $0.durChapterPos > 0 }
            .map { ProgressSyncRecord(book: $0, enhanced: enhanced) }
            .sorted { $0.key < $1.key }
        return ProgressSyncDocument(
            deviceId: deviceId,
            updatedAt: Int64(now.timeIntervalSince1970 * 1000),
            enhanced: enhanced,
            records: records
        )
    }

    public static func encode(_ document: ProgressSyncDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    public static func decode(_ data: Data) throws -> ProgressSyncDocument {
        try JSONDecoder().decode(ProgressSyncDocument.self, from: data)
    }

    /// 合并本地与远端记录。
    /// - Parameters:
    ///   - local: 本地记录。
    ///   - remote: 远端记录。
    ///   - base: 上次同步的基线（用于判断哪一侧发生修改）；nil 时按 `durChapterTime` 新者胜出。
    public static func merge(local: [ProgressSyncRecord], remote: [ProgressSyncRecord], base: [ProgressSyncRecord]? = nil) -> ProgressMergeResult {
        let localMap = Dictionary(local.map { ($0.key, $0) }, uniquingKeysWith: { _, new in new })
        let remoteMap = Dictionary(remote.map { ($0.key, $0) }, uniquingKeysWith: { _, new in new })
        let baseMap = base.map { Dictionary($0.map { ($0.key, $0) }, uniquingKeysWith: { _, new in new }) }
        let keys = Set(localMap.keys).union(remoteMap.keys).sorted()

        var merged: [ProgressSyncRecord] = []
        var conflicts: [ProgressConflict] = []
        var remoteWon: [String] = []

        for key in keys {
            switch (localMap[key], remoteMap[key]) {
            case (let local?, nil):
                merged.append(local)
            case (nil, let remote?):
                merged.append(remote)
                remoteWon.append(key)
            case (let local?, let remote?):
                if local.sameProgress(as: remote) {
                    // 进度一致：增强元数据优先取远端（可能含完整书籍信息），否则本地
                    var record = local
                    if let plus = remote.plus, local.plus == nil { record.plus = plus }
                    merged.append(record)
                    continue
                }
                if let baseMap {
                    let baseRecord = baseMap[key]
                    let localChanged = baseRecord.map { !local.sameProgress(as: $0) } ?? true
                    let remoteChanged = baseRecord.map { !remote.sameProgress(as: $0) } ?? true
                    if localChanged && remoteChanged {
                        conflicts.append(ProgressConflict(key: key, local: local, remote: remote))
                        if remote.durChapterTime > local.durChapterTime {
                            merged.append(remote)
                            remoteWon.append(key)
                        } else {
                            merged.append(local)
                        }
                    } else if remoteChanged {
                        merged.append(remote)
                        remoteWon.append(key)
                    } else {
                        merged.append(local)
                    }
                } else {
                    let localNewer = local.durChapterTime > remote.durChapterTime
                    let remoteNewer = remote.durChapterTime > local.durChapterTime
                    if localNewer {
                        merged.append(local)
                    } else if remoteNewer {
                        merged.append(remote)
                        remoteWon.append(key)
                    } else {
                        // 时间相同但进度不同：冲突，默认保留本地
                        conflicts.append(ProgressConflict(key: key, local: local, remote: remote))
                        merged.append(local)
                    }
                }
            default:
                break
            }
        }
        return ProgressMergeResult(merged: merged, conflicts: conflicts, remoteWonKeys: remoteWon)
    }

    private static func latest(_ local: ProgressSyncRecord, _ remote: ProgressSyncRecord) -> ProgressSyncRecord {
        remote.durChapterTime > local.durChapterTime ? remote : local
    }

    /// 按用户选择裁决单个冲突。
    public static func resolve(conflict: ProgressConflict, choice: ProgressConflictResolution) -> ProgressSyncRecord {
        switch choice {
        case .keepLocal: return conflict.local
        case .useRemote: return conflict.remote
        case .keepLatest: return latest(conflict.local, conflict.remote)
        }
    }

    /// 把远端胜出的记录应用到本地书籍列表（按 bookUrl 或 书名+作者 匹配；增强同步可为缺失书籍补全元数据）。
    public static func applyRemote(_ records: [ProgressSyncRecord], to books: [Book]) -> (books: [Book], updated: [String]) {
        var result = books
        var updated: [String] = []
        for record in records {
            guard let index = result.firstIndex(where: { book in
                if let url = record.bookUrl, !url.isEmpty, book.bookUrl == url { return true }
                return book.name == record.name && book.author == record.author
            }) else { continue }
            var book = result[index]
            book.durChapterIndex = record.durChapterIndex
            book.durChapterPos = record.durChapterPos
            book.durChapterTitle = record.durChapterTitle
            book.durChapterTime = record.durChapterTime
            if let plus = record.plus {
                if let kind = plus.kind, !kind.isEmpty { book.kind = kind }
                if let coverUrl = plus.coverUrl, !coverUrl.isEmpty { book.coverUrl = coverUrl }
                if let intro = plus.intro, !intro.isEmpty { book.intro = intro }
                if let latest = plus.latestChapterTitle, !latest.isEmpty { book.latestChapterTitle = latest }
                if let wordCount = plus.wordCount, !wordCount.isEmpty { book.wordCount = wordCount }
                if let total = plus.totalChapterNum, total > 0 { book.totalChapterNum = total }
                if let origin = plus.origin, !origin.isEmpty, book.origin.isEmpty { book.origin = origin }
                if let originName = plus.originName, !originName.isEmpty, book.originName.isEmpty { book.originName = originName }
                if let tocUrl = plus.tocUrl, !tocUrl.isEmpty, book.tocUrl.isEmpty { book.tocUrl = tocUrl }
            }
            result[index] = book
            updated.append(book.bookUrl)
        }
        return (result, updated)
    }
}
