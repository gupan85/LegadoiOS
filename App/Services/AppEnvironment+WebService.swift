import Foundation
import LegadoCore
import LegadoNetwork
import LegadoWebService

/// 一条带编号的 HTTP 日志快照（诊断页列表使用；编号与 MCP `get_http_logs` 语义一致，1 为最旧）。
struct HTTPLogSnapshot: Identifiable, Sendable {
    let id: Int64
    let entry: HTTPLogEntry
}

@MainActor
extension AppEnvironment {
    /// 数据库就绪后绑定 Web/MCP 服务依赖，并恢复上次保持的用户级开关（`bootstrap()` 末尾调用；重复调用安全）。
    func setupWebService() async {
        crashReporter.install()
        crashReporter.beginSession()
        guard let store else { return }
        await webHub.configure(store: store, webBook: webBook, ruleContext: ruleContext)
        await webHub.resumeIfNeeded()
    }

    /// 阅读记录统计（书架阅读进度 + `readRecord` 表）。
    func readingStatistics() async -> ReadingStatistics {
        guard let store else { return ReadingStatistics() }
        let books = (try? await store.books()) ?? []
        let records = (try? await store.loadJSON(ReadRecord.self, table: "readRecord")) ?? []
        return ReadingStatsCalculator.compute(books: books, readRecords: records)
    }

    /// HTTP 日志快照（最新在前，数字编号与环形缓冲内记录对应）。
    func httpLogSnapshots() async -> [HTTPLogSnapshot] {
        let entries = await httpLogStore.all()
        let catalog = HTTPLogCatalog()
        let pairs = await catalog.catalog(entries)
        return pairs.reversed().map { HTTPLogSnapshot(id: $0.id, entry: $0.entry) }
    }

    func clearHTTPLogs() async {
        await httpLogStore.clear()
    }

    func crashLogEntries() -> [CrashLogEntry] {
        crashReporter.entries()
    }

    func clearCrashLogs() {
        crashReporter.clear()
    }

    /// 当前安装包版本号（`CFBundleShortVersionString`）。
    var currentAppVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    /// 当前构建号（`CFBundleVersion`）。
    var currentBuildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }
}
