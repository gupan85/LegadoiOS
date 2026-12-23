import Foundation
import os

/// 统一错误体系：规则/网络/存储/阅读各自包装，UI 只展示 `userMessage`。
public enum LegadoError: Error, LocalizedError, Sendable, Equatable {
    case network(String)
    case timeout(String)
    case parse(String)
    case rule(String)
    case js(String)
    case storage(String)
    case reader(String)
    case cancelled
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .network(let m): "网络错误：\(m)"
        case .timeout(let m): "请求超时：\(m)"
        case .parse(let m): "解析失败：\(m)"
        case .rule(let m): "规则错误：\(m)"
        case .js(let m): "脚本错误：\(m)"
        case .storage(let m): "数据错误：\(m)"
        case .reader(let m): "阅读错误：\(m)"
        case .cancelled: "已取消"
        case .unsupported(let m): "暂不支持：\(m)"
        }
    }

    public var userMessage: String { errorDescription ?? "未知错误" }
}

/// 轻量日志：同时写入 os.Logger 与内存环形缓冲，供调试页/日志页读取。
public final class LegadoLog: @unchecked Sendable {
    public struct Entry: Identifiable, Sendable {
        public let id = UUID()
        public let date: Date
        public let level: Level
        public let category: String
        public let message: String
    }

    public enum Level: String, Sendable {
        case debug = "D"
        case info = "I"
        case warning = "W"
        case error = "E"
    }

    public static let shared = LegadoLog()

    private let logger = Logger(subsystem: "app.legado.ios", category: "Legado")
    private let lock = NSLock()
    private var buffer: [Entry] = []
    private let capacity: Int

    public init(capacity: Int = 500) {
        self.capacity = capacity
    }

    public func log(_ level: Level, _ category: String, _ message: String) {
        let entry = Entry(date: Date(), level: level, category: category, message: message)
        lock.withLock {
            buffer.append(entry)
            if buffer.count > capacity {
                buffer.removeFirst(buffer.count - capacity)
            }
        }
        switch level {
        case .debug: logger.debug("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .info: logger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .warning: logger.warning("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .error: logger.error("[\(category, privacy: .public)] \(message, privacy: .public)")
        }
    }

    public func entries() -> [Entry] {
        lock.withLock { buffer }
    }

    public func clear() {
        lock.withLock { buffer.removeAll() }
    }
}

public func legadoLog(_ category: String, _ message: String, level: LegadoLog.Level = .info) {
    LegadoLog.shared.log(level, category, message)
}

public extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
