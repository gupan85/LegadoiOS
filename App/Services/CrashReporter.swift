import Foundation
import UIKit

/// 一条诊断日志（崩溃 / 未捕获异常 / 异常退出 / 非致命错误）。
struct CrashLogEntry: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let date: Date
    let kind: String
    let title: String
    let detail: String

    var kindLabel: String {
        switch kind {
        case "crash": "崩溃"
        case "abnormal-exit": "异常退出"
        case "error": "错误"
        default: kind
        }
    }
}

/// 崩溃与诊断日志（Phase 10）：写入 `Documents/Diagnostics/CrashLogs/*.log`（JSON），最多保留 20 条，仅本机。
/// - `install()` 注册 `NSSetUncaughtExceptionHandler`；
/// - `beginSession()` 写入会话标记；下次启动发现上次标记仍在则记录「异常退出」；`endSession()` 正常结束时清除标记；
/// - `recordError` 供非致命错误（如网络/导入失败）手工记录。
final class CrashReporter: @unchecked Sendable {
    static let shared = CrashReporter()
    static let maxEntries = 20

    let directory: URL
    private let fileManager = FileManager.default
    private let lock = NSLock()
    private var installed = false
    private let listenerTokens = ListenerTokens()

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = base.appendingPathComponent("Diagnostics/CrashLogs", isDirectory: true)
        }
    }

    var markerURL: URL { directory.appendingPathComponent("session.marker") }

    /// 注册未捕获异常处理器与生命周期观察者；重复调用安全。
    func install() {
        let shouldInstall: Bool = lock.withLock {
            if installed { return false }
            installed = true
            return true
        }
        guard shouldInstall else { return }
        NSSetUncaughtExceptionHandler(crashReporterExceptionHandler)
        let center = NotificationCenter.default
        let endHandler: @Sendable (Notification) -> Void = { [weak self] _ in self?.endSession() }
        let tokens = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: endHandler),
            center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main, using: endHandler)
        ]
        listenerTokens.set(tokens)
    }

    /// 记录会话开始；若上次会话标记未清除，写入一条「异常退出」记录。
    func beginSession(now: Date = Date()) {
        createDirectoryIfNeeded()
        if let data = try? Data(contentsOf: markerURL),
           let marker = try? JSONDecoder().decode(SessionMarker.self, from: data) {
            let formatter = ISO8601DateFormatter()
            append(
                kind: "abnormal-exit",
                title: "上次会话异常退出",
                detail: "上次会话开始于 \(formatter.string(from: marker.date))（版本 \(marker.version)），未正常结束（可能崩溃或被系统终止）。",
                date: now
            )
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        if let data = try? JSONEncoder().encode(SessionMarker(date: now, version: version)) {
            try? data.write(to: markerURL, options: .atomic)
        }
    }

    /// 清除会话标记（进入后台/正常退出时调用，避免下次启动误报异常退出）。
    func endSession() {
        try? fileManager.removeItem(at: markerURL)
    }

    func recordError(_ message: String, context: String = "", now: Date = Date()) {
        append(kind: "error", title: message, detail: context, date: now)
    }

    func recordCrash(name: String, reason: String, stack: String, date: Date = Date()) {
        let detail = reason.isEmpty ? stack : "\(reason)\n\(stack)"
        append(kind: "crash", title: name, detail: detail, date: date)
    }

    /// 全部诊断日志（最新在前，最多 `maxEntries` 条）。
    func entries() -> [CrashLogEntry] {
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let entries: [CrashLogEntry] = files
            .filter { $0.pathExtension == "log" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let entry = try? JSONDecoder().decode(CrashLogEntry.self, from: data) else { return nil }
                return entry
            }
            .sorted { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date > rhs.date }
                return lhs.id > rhs.id
            }
        return Array(entries.prefix(Self.maxEntries))
    }

    func clear() {
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "log" {
            try? fileManager.removeItem(at: url)
        }
    }

    // MARK: - Private

    private func createDirectoryIfNeeded() {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func append(kind: String, title: String, detail: String, date: Date) {
        createDirectoryIfNeeded()
        let id = "\(kind)-\(Self.fileStamp(date))-\(UUID().uuidString.prefix(6))"
        let clippedDetail = detail.count > 16_000 ? String(detail.prefix(16_000)) + "\n…" : detail
        let entry = CrashLogEntry(id: id, date: date, kind: kind, title: title, detail: clippedDetail)
        if let data = try? JSONEncoder().encode(entry) {
            try? data.write(to: directory.appendingPathComponent("\(id).log"), options: .atomic)
        }
        prune()
    }

    private func prune() {
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let logs = files.filter { $0.pathExtension == "log" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard logs.count > Self.maxEntries else { return }
        for url in logs.prefix(logs.count - Self.maxEntries) {
            try? fileManager.removeItem(at: url)
        }
    }

    private static func fileStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: date)
    }
}

private struct SessionMarker: Codable {
    let date: Date
    let version: String
}

private final class ListenerTokens: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []
    func set(_ values: [NSObjectProtocol]) {
        lock.withLock { tokens = values }
    }
}

/// `NSSetUncaughtExceptionHandler` 回调（C 函数指针）：写入共享崩溃日志目录。
private func crashReporterExceptionHandler(_ exception: NSException) {
    CrashReporter.shared.recordCrash(
        name: exception.name.rawValue,
        reason: exception.reason ?? "",
        stack: exception.callStackSymbols.joined(separator: "\n")
    )
}
