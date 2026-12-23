import Foundation

/// 分页缓存键构造。
public enum ReaderPaginationKey {
    /// 章节正文指纹（标题 + 纯文本）。
    public static func contentFingerprint(_ processed: ProcessedContent) -> String {
        ReaderFingerprint.fnv1a("\(processed.titleLength)|\(processed.title)|\(processed.plainText.utf16.count)|\(processed.plainText)")
    }

    public static func chapter(bookUrl: String, chapterIndex: Int, contentFingerprint: String, layoutKey: String) -> String {
        "\(ReaderFingerprint.fnv1a(bookUrl))#\(chapterIndex)#\(contentFingerprint)#\(layoutKey)"
    }
}

/// 分页结果 LRU 缓存（actor 串行访问；容量按章节数计，默认 6 章）。
public actor PaginationCache {
    private var storage: [String: [TextPage]] = [:]
    private var order: [String] = []
    public let capacity: Int
    public private(set) var hits = 0
    public private(set) var misses = 0

    public init(capacity: Int = 6) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { storage.count }
    public var keys: [String] { order }

    public func pages(for key: String) -> [TextPage]? {
        guard let pages = storage[key] else {
            misses += 1
            return nil
        }
        hits += 1
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
            order.append(key)
        }
        return pages
    }

    public func store(_ pages: [TextPage], for key: String) {
        storage[key] = pages
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
        }
        order.append(key)
        while order.count > capacity, let oldest = order.first {
            order.removeFirst()
            storage.removeValue(forKey: oldest)
        }
    }

    public func removeAll() {
        storage.removeAll()
        order.removeAll()
    }
}
