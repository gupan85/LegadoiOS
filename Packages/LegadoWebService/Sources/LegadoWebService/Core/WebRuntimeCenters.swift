import Foundation
import LegadoCore
import LegadoNetwork

/// 书源批量校验会话中心：同一时刻只允许一个校验会话；进度快照可供 MCP / Web 轮询。
public actor SourceCheckCenter {
    public struct SessionInfo: Sendable, Equatable {
        public let sessionToken: String
        public let sourceRevisions: [String: String]
    }

    public struct Progress: Sendable {
        public let running: Bool
        public let sessionToken: String?
        public let results: [String: SourceCheckResult]
        public let messages: [String: String]
    }

    private let processToken = UUID().uuidString
    private var currentToken: String?
    private var currentTask: Task<Void, Never>?
    private var results: [String: SourceCheckResult] = [:]
    private var messages: [String: String] = [:]

    public init() {}

    public var isRunning: Bool { currentToken != nil }
    public var runningToken: String? { currentToken }

    /// 启动校验会话；已有会话运行中时返回 nil。
    /// - Parameters:
    ///   - checker: 单个书源的校验函数。
    ///   - persist: 每个书源得到结果后的持久化回调（写 `bookSourceCheckStates` 与响应时间）。
    func start(
        sources: [BookSource],
        keyword: String?,
        checker: @escaping @Sendable (BookSource) async -> SourceCheckResult,
        persist: @escaping @Sendable (SourceCheckResult) async -> Void,
        onFinish: (@Sendable () async -> Void)? = nil
    ) -> SessionInfo? {
        guard currentToken == nil else { return nil }
        let token = "\(processToken):\(UUID().uuidString)"
        currentToken = token
        results = [:]
        messages = [:]
        let task = Task { [weak self] in
            for source in sources {
                if Task.isCancelled { break }
                let result = await checker(source)
                if Task.isCancelled { break }
                await persist(result)
                await self?.record(result, token: token)
            }
            await self?.finish(token: token)
            await onFinish?()
        }
        currentTask = task
        let revisions = Dictionary(uniqueKeysWithValues: sources.map { ($0.bookSourceUrl, Self.revision(of: $0)) })
        return SessionInfo(sessionToken: token, sourceRevisions: revisions)
    }

    private func record(_ result: SourceCheckResult, token: String) {
        guard currentToken == token else { return }
        results[result.bookSourceUrl] = result
    }

    private func finish(token: String) {
        guard currentToken == token else { return }
        currentToken = nil
        currentTask = nil
    }

    /// 按会话令牌停止校验；令牌不匹配返回 false。
    @discardableResult
    public func stop(sessionToken: String) -> Bool {
        guard currentToken == sessionToken, let task = currentTask else { return false }
        task.cancel()
        currentToken = nil
        currentTask = nil
        return true
    }

    public func stopAll() {
        currentTask?.cancel()
        currentTask = nil
        currentToken = nil
    }

    public func progress() -> Progress {
        Progress(running: currentToken != nil, sessionToken: currentToken, results: results, messages: messages)
    }

    public func snapshot() -> (token: String?, results: [String: SourceCheckResult], messages: [String: String]) {
        (currentToken, results, messages)
    }

    public static func revision(of source: BookSource) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(source)) ?? Data()
        return "\(data.count)-\(data.hashValue)"
    }
}

/// HTTP 日志数字编号目录：将环形缓冲中的 `UUID` 记录映射为稳定的整数 id（对齐 Android `getHttpLogs/getHttpLog`）。
public actor HTTPLogCatalog {
    private var ids: [UUID: Int64] = [:]
    private var entriesByID: [Int64: HTTPLogEntry] = [:]
    private var nextID: Int64 = 1

    public init() {}

    /// 为当前缓冲中的记录分配/读取编号（按时间从旧到新）。
    public func catalog(_ entries: [HTTPLogEntry]) -> [(id: Int64, entry: HTTPLogEntry)] {
        var alive: Set<Int64> = []
        var pairs: [(id: Int64, entry: HTTPLogEntry)] = []
        for entry in entries {
            let id: Int64
            if let existing = ids[entry.id] {
                id = existing
            } else {
                id = nextID
                nextID += 1
                ids[entry.id] = id
            }
            entriesByID[id] = entry
            alive.insert(id)
            pairs.append((id, entry))
        }
        for key in entriesByID.keys where !alive.contains(key) {
            entriesByID.removeValue(forKey: key)
        }
        if ids.count > 200 {
            let aliveUUIDs = Set(entries.map(\.id))
            ids = ids.filter { aliveUUIDs.contains($0.key) }
        }
        return pairs
    }

    public func entry(id: Int64) -> HTTPLogEntry? {
        entriesByID[id]
    }
}
