import Foundation
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

/// 自动任务脚本返回的动作（对齐 Android `AutoTask`：仅支持 `refreshtoc` 与 `notify`）。
public enum AutoTaskAction: Sendable, Equatable, Hashable {
    /// 刷新指定书籍目录（`bookUrl` 为空表示无效动作）。
    case refreshToc(bookUrl: String)
    /// 发送通知；标题最多 200 字、正文最多 4000 字（超出截断）。
    case notify(title: String, content: String)

    public static let maxNotifyTitleLength = 200
    public static let maxNotifyContentLength = 4000

    /// 规范化通知标题/正文（截断到上限）。
    public static func normalizeNotify(title: String, content: String) -> (title: String, content: String) {
        (String(title.prefix(maxNotifyTitleLength)), String(content.prefix(maxNotifyContentLength)))
    }
}

public enum AutoTaskError: Error, LocalizedError, Sendable, Equatable {
    case emptyScript
    case invalidResult(String)
    case unsupportedAction(String)
    case missingBookUrl
    case emptyActions

    public var errorDescription: String? {
        switch self {
        case .emptyScript: return "自动任务脚本为空"
        case .invalidResult(let detail): return "自动任务脚本返回值无法解析：\(detail)"
        case .unsupportedAction(let type): return "不支持的自动任务动作：\(type)（仅支持 refreshtoc / notify）"
        case .missingBookUrl: return "refreshtoc 动作缺少 bookUrl"
        case .emptyActions: return "自动任务脚本未返回任何动作"
        }
    }
}

/// 解析自动任务脚本返回值：支持对象、数组、`{ "actions": [...] }` 包装与 JSON 字符串。
public enum AutoTaskActionParser {

    public static func parse(_ raw: Any?) throws -> [AutoTaskAction] {
        guard let raw else { throw AutoTaskError.emptyActions }
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "null", trimmed != "undefined" else { throw AutoTaskError.emptyActions }
            guard let data = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
                throw AutoTaskError.invalidResult(trimmed)
            }
            return try parse(object)
        }
        if raw is NSNull { throw AutoTaskError.emptyActions }
        if let array = raw as? [Any] {
            var actions: [AutoTaskAction] = []
            for item in array {
                if item is NSNull { continue }
                actions.append(contentsOf: try parse(item))
            }
            guard !actions.isEmpty else { throw AutoTaskError.emptyActions }
            return actions
        }
        if let dict = raw as? [String: Any] {
            // 包装形式：{ "actions": [...] } / { "list": [...] }
            if let nested = dict["actions"] as? [Any] {
                return try parse(nested)
            }
            if let nested = dict["list"] as? [Any] {
                return try parse(nested)
            }
            let typeRaw = (dict["type"] as? String) ?? (dict["action"] as? String) ?? (dict["name"] as? String) ?? ""
            let type = typeRaw.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
            switch type {
            case "refreshtoc":
                let url = ((dict["bookUrl"] as? String) ?? (dict["book_url"] as? String) ?? (dict["url"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !url.isEmpty else { throw AutoTaskError.missingBookUrl }
                return [.refreshToc(bookUrl: url)]
            case "notify":
                let title = stringValue(dict["title"]) ?? ""
                let content = stringValue(dict["content"]) ?? stringValue(dict["message"]) ?? stringValue(dict["text"]) ?? ""
                let normalized = AutoTaskAction.normalizeNotify(title: title, content: content)
                return [.notify(title: normalized.title, content: normalized.content)]
            default:
                throw AutoTaskError.unsupportedAction(typeRaw.isEmpty ? "\(dict.keys.sorted())" : typeRaw)
            }
        }
        throw AutoTaskError.invalidResult(String(describing: raw))
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        case let int as Int: return String(int)
        case let double as Double: return String(double)
        default: return nil
        }
    }
}

/// 自动任务脚本上下文：把任务字段构造成临时 `BookSource`（loginUrl/loginUi/loginCheckJs/header/jsLib/concurrentRate）。
public enum AutoTaskContext {
    public static func source(for task: AutoTaskRule) -> BookSource {
        BookSource(
            bookSourceUrl: "auto_task:\(task.id)",
            bookSourceName: task.name.isEmpty ? "自动任务" : task.name,
            jsLib: task.jsLib,
            concurrentRate: task.concurrentRate,
            header: task.header,
            loginUrl: task.loginUrl,
            loginUi: task.loginUi,
            loginCheckJs: task.loginCheckJs
        )
    }

    public static func taskDictionary(for task: AutoTaskRule) -> [String: Any] {
        var dict: [String: Any] = [
            "id": task.id,
            "name": task.name,
            "cron": task.cron,
            "script": task.script,
            "enabled": task.enabled
        ]
        if let loginUrl = task.loginUrl { dict["loginUrl"] = loginUrl }
        if let loginUi = task.loginUi { dict["loginUi"] = loginUi }
        if let loginCheckJs = task.loginCheckJs { dict["loginCheckJs"] = loginCheckJs }
        if let header = task.header { dict["header"] = header }
        if let jsLib = task.jsLib { dict["jsLib"] = jsLib }
        if let concurrentRate = task.concurrentRate { dict["concurrentRate"] = concurrentRate }
        return dict
    }

    /// 生成单书更新任务（`book_update:` 协议：`refreshtoc` 指向指定书 URL）。
    public static func bookUpdateTask(for book: Book, cron: String = "0 8 * * *", id: Int64 = 0) -> AutoTaskRule {
        let escaped = jsonString(book.bookUrl)
        let script = "[{\"type\":\"refreshtoc\",\"bookUrl\":\(escaped)}]"
        let rule = AutoTaskRule(
            id: id,
            name: "更新《\(book.name)》",
            cron: cron,
            script: script,
            enabled: true
        )
        return rule
    }

    public static func bookUpdateTaskID(bookUrl: String) -> String {
        "book_update:\(bookUrl)"
    }

    static func jsonString(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
           let text = String(data: data, encoding: .utf8),
           text.count >= 2 {
            return String(text.dropFirst().dropLast())
        }
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

/// 自动任务调度策略：Cron 触发判断、下一次触发时间与前台补跑。
public enum AutoTaskSchedulePolicy {

    /// 任务是否到期：启用 + Cron 合法 + 从未运行或上次运行后的下一次触发时间不晚于 `now`。
    public static func isDue(task: AutoTaskRule, now: Date = Date(), calendar: Calendar = CronExpression.gregorian) -> Bool {
        guard task.enabled, let cron = try? CronExpression(task.cron) else { return false }
        let lastRun = Date(timeIntervalSince1970: Double(task.lastRunTime) / 1000)
        if task.lastRunTime <= 0 {
            // 从未运行：只要当前时间不早于「今天零点后的首个触发点」即视为到期。
            guard let startOfDay = calendar.date(from: calendar.dateComponents([.year, .month, .day], from: now)) else { return false }
            guard let first = cron.nextDate(after: startOfDay.addingTimeInterval(-1), calendar: calendar) else { return false }
            return first <= now
        }
        guard let next = cron.nextDate(after: lastRun, calendar: calendar) else { return false }
        return next <= now
    }

    /// 下一次触发时间（不早于 `now` 的下一个触发点）。
    public static func nextRunDate(for task: AutoTaskRule, after date: Date = Date(), calendar: Calendar = CronExpression.gregorian) -> Date? {
        guard task.enabled, let cron = try? CronExpression(task.cron) else { return nil }
        return cron.nextDate(after: date, calendar: calendar)
    }

    /// 前台补跑：找出在 `(lastCheck, now]` 区间内应当触发但尚未执行的任务（含从未运行且区间内存在触发点的任务）。
    public static func missedTasks(_ tasks: [AutoTaskRule], lastCheck: Date?, now: Date = Date(), calendar: Calendar = CronExpression.gregorian) -> [AutoTaskRule] {
        guard let lastCheck, lastCheck < now else { return [] }
        return tasks.filter { task in
            guard task.enabled, let cron = try? CronExpression(task.cron) else { return false }
            let lastRun = Date(timeIntervalSince1970: Double(task.lastRunTime) / 1000)
            // 区间内（lastCheck, now] 的第一个触发点
            guard let fire = cron.nextDate(after: lastCheck, calendar: calendar), fire <= now else { return false }
            return fire > lastRun
        }
    }
}

/// 自动任务执行结果（同时写入 `auto_task_logs` 与 `AutoTaskRule.lastLog`）。
public struct AutoTaskExecutionResult: Sendable, Equatable {
    public var taskId: Int64
    public var taskName: String
    public var success: Bool
    public var message: String
    public var log: String
    public var actions: [AutoTaskAction]
    public var ranAt: Int64
    public var durationMilliseconds: Int
}

/// 自动任务执行器：在任务字段构造的临时书源上下文中求值 JS 表达式，并执行 `refreshtoc` / `notify`。
public struct AutoTaskExecutor: Sendable {
    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    /// 仅求值脚本并解析动作（不产生副作用）。
    public func evaluate(script: String, task: AutoTaskRule, timeout: TimeInterval = 15) throws -> (actions: [AutoTaskAction], logs: [String]) {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AutoTaskError.emptyScript }
        let normalized: String
        if trimmed.hasPrefix("@js:") {
            normalized = String(trimmed.dropFirst(4))
        } else if trimmed.hasPrefix("<js>"), trimmed.hasSuffix("</js>") {
            normalized = String(trimmed.dropFirst(4).dropLast(5))
        } else {
            normalized = trimmed
        }
        let logs = JSLogCollector()
        let runtime = JSRuntime(http: http, source: AutoTaskContext.source(for: task), logs: logs)
        // 与书源一致：先执行 jsLib 定义公共函数，再求值任务脚本。
        if let jsLib = task.jsLib?.trimmingCharacters(in: .whitespacesAndNewlines), !jsLib.isEmpty {
            _ = runtime.evaluateSync(jsLib, timeout: timeout)
        }
        let result = try runtime.evaluate(normalized, bindings: ["task": AutoTaskContext.taskDictionary(for: task)], timeout: timeout)
        let actions = try AutoTaskActionParser.parse(result)
        return (actions, logs.snapshot())
    }
}
