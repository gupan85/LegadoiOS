import Foundation
import LegadoCore
import LegadoStorage
import LegadoNetwork
import LegadoRuleEngine

/// 自动任务运行器：求值脚本 → 执行动作（刷新目录 / 通知）→ 回写 `lastRunTime/lastLog` 并追加执行日志。
public actor AutoTaskRunner {
    /// 刷新目录动作的实现：返回可读的结果摘要；抛错视为失败。
    public typealias RefreshTocHandler = @Sendable (String) async throws -> String
    /// 通知动作的实现（标题、正文均已按上限截断）。
    public typealias NotifyHandler = @Sendable (String, String) async -> Void

    public static let backgroundTaskIdentifiers = [
        "app.legado.ios.autotask",
        "app.legado.ios.backup",
        "app.legado.ios.cache"
    ]

    private let store: LegadoStore
    private let executor: AutoTaskExecutor
    private let refreshToc: RefreshTocHandler
    private let notify: NotifyHandler

    public init(
        store: LegadoStore,
        http: HTTPClient,
        refreshToc: @escaping RefreshTocHandler,
        notify: @escaping NotifyHandler
    ) {
        self.store = store
        self.executor = AutoTaskExecutor(http: http)
        self.refreshToc = refreshToc
        self.notify = notify
    }

    /// 立即执行单个任务（无论是否到期），写回任务与日志。
    @discardableResult
    public func run(task: AutoTaskRule, now: Date = Date()) async -> AutoTaskExecutionResult {
        let started = Date()
        let ranAt = Int64(now.timeIntervalSince1970 * 1000)
        var actions: [AutoTaskAction] = []
        var logLines: [String] = []
        var success = true
        var message = ""
        do {
            let evaluated = try executor.evaluate(script: task.script, task: task)
            actions = evaluated.actions
            logLines.append(contentsOf: evaluated.logs)
            var refreshed = 0
            var notified = 0
            for action in actions {
                switch action {
                case .refreshToc(let bookUrl):
                    do {
                        let detail = try await refreshToc(bookUrl)
                        refreshed += 1
                        logLines.append("refreshtoc \(bookUrl)：\(detail)")
                    } catch {
                        success = false
                        logLines.append("refreshtoc \(bookUrl) 失败：\(Self.describe(error))")
                        message = "刷新目录失败：\(Self.describe(error))"
                    }
                case .notify(let title, let content):
                    await notify(title, content)
                    notified += 1
                    logLines.append("notify [\(title)] \(content.prefix(120))")
                }
            }
            if message.isEmpty {
                message = "执行 \(actions.count) 个动作（刷新目录 \(refreshed)，通知 \(notified)）"
            }
        } catch {
            success = false
            message = Self.describe(error)
            logLines.append("执行失败：\(message)")
        }
        let duration = Int(Date().timeIntervalSince(started) * 1000)
        let logText = String(logLines.joined(separator: "\n").prefix(4000))
        var updated = task
        updated.lastRunTime = ranAt
        updated.lastLog = logText
        try? await store.saveAutoTaskRule(updated)
        let entry = AutoTaskLog(
            taskId: task.id, taskName: task.name, success: success,
            message: message, log: logText, runAt: ranAt
        )
        _ = try? await store.appendAutoTaskLog(entry)
        return AutoTaskExecutionResult(
            taskId: task.id, taskName: task.name, success: success, message: message,
            log: logText, actions: actions, ranAt: ranAt, durationMilliseconds: duration
        )
    }

    /// 执行所有到期任务（前台补跑/后台触发共用）；返回本次执行结果。
    public func runDue(now: Date = Date()) async -> [AutoTaskExecutionResult] {
        guard let tasks = try? await store.autoTaskRules() else { return [] }
        var results: [AutoTaskExecutionResult] = []
        for task in tasks where AutoTaskSchedulePolicy.isDue(task: task, now: now) {
            let result = await run(task: task, now: now)
            results.append(result)
        }
        return results
    }

    private static func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }
}
