import SwiftUI
import LegadoCore
import LegadoNetwork
import LegadoUI
import LegadoWebService

/// 「我的 → 日志与诊断」：HTTP 日志（脱敏环形缓冲）、阅读记录统计、崩溃与诊断日志。
struct DiagnosticsView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var stats = ReadingStatistics()
    @State private var crashEntries: [CrashLogEntry] = []
    @State private var httpLogCount = 0

    var body: some View {
        List {
            httpLogSection
            readingSection
            crashSection
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("日志与诊断")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    // MARK: - HTTP 日志

    private var httpLogSection: some View {
        Section {
            Toggle("记录 HTTP 日志", isOn: Binding(
                get: { app.settings.logHTTPRequests },
                set: { isOn in
                    Task { @MainActor in await app.webHub.setHTTPLogRecording(isOn) }
                }
            ))
            .accessibilityIdentifier("diagnostics.httpLogToggle")

            LabeledContent("缓冲条数", value: "\(httpLogCount) / \(HTTPLogStore.maxEntries)")
                .accessibilityIdentifier("diagnostics.httpLogCount")

            NavigationLink {
                HTTPLogListView()
            } label: {
                Label("查看 HTTP 日志", systemImage: "list.bullet.rectangle")
            }
            .accessibilityIdentifier("diagnostics.httpLogs")

            Button(role: .destructive) {
                Task { @MainActor in
                    await app.clearHTTPLogs()
                    httpLogCount = 0
                }
            } label: {
                Label("清空 HTTP 日志", systemImage: "trash")
            }
            .legadoInlineDestructiveAction()
            .accessibilityIdentifier("diagnostics.httpLogClear")
            .disabled(httpLogCount == 0)
        } header: {
            Text("HTTP 日志")
        } footer: {
            Text("仅记录开启后发起的请求；请求/响应头中的敏感字段（Authorization、Cookie、X-Legado-Token 等）与正文中的 password/token/cookie 字段先脱敏再截断至 8 KiB；最多保留 50 条，仅存于内存，App 重启清空。")
        }
    }

    // MARK: - 阅读记录

    private var readingSection: some View {
        Section {
            if stats.isEmpty {
                Text("暂无阅读记录")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("diagnostics.reading.empty")
            } else {
                statRow("藏书总数", "\(stats.totalBooks) 本", id: "diagnostics.stats.totalBooks")
                statRow("已开始阅读", "\(stats.startedBooks) 本", id: "diagnostics.stats.startedBooks")
                statRow("已读完", "\(stats.finishedBooks) 本", id: "diagnostics.stats.finishedBooks")
                statRow("累计到达章节", "\(stats.chaptersRead) 章", id: "diagnostics.stats.chaptersRead")
                statRow("阅读天数", "\(stats.readingDays) 天", id: "diagnostics.stats.readingDays")
                statRow("累计阅读时长", "\(stats.totalReadTimeMinutes) 分钟", id: "diagnostics.stats.readTime")
                statRow("最近阅读", Self.format(milliseconds: stats.lastReadAt), id: "diagnostics.stats.lastRead")
            }
            if !stats.recentBooks.isEmpty {
                ForEach(Array(stats.recentBooks.enumerated()), id: \.element.id) { index, book in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(book.name)
                            .font(.subheadline.weight(.medium))
                        Text(recentSubtitle(book))
                            .font(.caption)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("diagnostics.recent.\(index)")
                }
            }
        } header: {
            Text("阅读记录统计")
        } footer: {
            Text("由书架阅读进度与 readRecord 表计算：已读完表示到达最后一章且已读过最后一章内容；阅读天数取阅读记录与最近进度的去重自然日。")
        }
    }

    private func statRow(_ title: String, _ value: String, id: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(theme.textSecondary)
                .accessibilityIdentifier(id)
        }
    }

    private func recentSubtitle(_ book: ReadingBookStat) -> String {
        var parts: [String] = []
        if !book.chapterTitle.isEmpty { parts.append("读到：\(book.chapterTitle)") } else { parts.append("进度：第 \(book.chapterIndex + 1) 章") }
        if book.totalChapters > 0 { parts.append("\(min(book.chapterIndex + 1, book.totalChapters))/\(book.totalChapters) 章") }
        if book.finished { parts.append("已读完") }
        return parts.joined(separator: " · ")
    }

    // MARK: - 崩溃日志

    private var crashSection: some View {
        Section {
            if crashEntries.isEmpty {
                Text("暂无崩溃或错误日志")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("diagnostics.crashEmpty")
            } else {
                ForEach(Array(crashEntries.enumerated()), id: \.element.id) { index, entry in
                    NavigationLink {
                        CrashLogDetailView(entry: entry)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(entry.kindLabel)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(theme.surfaceElevated, in: .capsule)
                                    .foregroundStyle(theme.accent)
                                Text(entry.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                            }
                            Text(Self.format(date: entry.date))
                                .font(.caption)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("diagnostics.crash.row.\(index)")
                }
            }
            Button(role: .destructive) {
                app.clearCrashLogs()
                crashEntries = []
            } label: {
                Label("清空诊断日志", systemImage: "trash")
            }
            .legadoInlineDestructiveAction()
            .accessibilityIdentifier("diagnostics.crashClear")
            .disabled(crashEntries.isEmpty)
        } header: {
            Text("崩溃与诊断日志")
        } footer: {
            Text("记录未捕获异常、上次会话异常退出（未正常结束）与非致命错误，最多 20 条，仅保存本机 Documents/Diagnostics/CrashLogs，不会上传。")
        }
    }

    private func reload() async {
        stats = await app.readingStatistics()
        crashEntries = app.crashLogEntries()
        httpLogCount = await app.httpLogStore.all().count
    }

    static func format(date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    static func format(milliseconds: Int64?) -> String {
        guard let milliseconds, milliseconds > 0 else { return "暂无" }
        return format(date: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }
}

/// HTTP 日志列表（最新在前，编号与 MCP `get_http_logs` 一致）。
struct HTTPLogListView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    @State private var snapshots: [HTTPLogSnapshot] = []

    var body: some View {
        List {
            if snapshots.isEmpty {
                Text("暂无 HTTP 日志（开启记录后发起请求即可在此查看）")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("httpLogs.empty")
            }
            ForEach(snapshots) { snapshot in
                NavigationLink {
                    HTTPLogDetailView(snapshot: snapshot)
                } label: {
                    row(snapshot)
                }
                .accessibilityIdentifier("httpLogs.row.\(snapshot.id)")
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("HTTP 日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { @MainActor in snapshots = await app.httpLogSnapshots() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("httpLogs.refresh")
            }
        }
        .task { snapshots = await app.httpLogSnapshots() }
        .refreshable { snapshots = await app.httpLogSnapshots() }
    }

    private func row(_ snapshot: HTTPLogSnapshot) -> some View {
        let entry = snapshot.entry
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("#\(snapshot.id)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.accent)
                Text(entry.method)
                    .font(.caption.weight(.semibold))
                Text(entry.statusCode > 0 ? "\(entry.statusCode)" : "失败")
                    .font(.caption)
                    .foregroundStyle(entry.statusCode >= 200 && entry.statusCode < 400 ? theme.textSecondary : .red)
                Spacer()
                Text("\(entry.durationMilliseconds) ms")
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary)
            }
            Text(entry.url)
                .font(.footnote)
                .lineLimit(2)
                .foregroundStyle(theme.textPrimary)
            Text(DiagnosticsView.format(date: entry.date))
                .font(.caption2)
                .foregroundStyle(theme.textSecondary)
        }
    }
}

/// 单条 HTTP 日志详情：请求/响应头与正文均先脱敏再截断展示。
struct HTTPLogDetailView: View {
    @Environment(\.legadoTheme) private var theme
    let snapshot: HTTPLogSnapshot

    var body: some View {
        let entry = snapshot.entry
        let request = HTTPLogRecorder.redactHeaders(entry.requestHeaders)
        let response = HTTPLogRecorder.redactHeaders(entry.responseHeaders)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("#\(snapshot.id) \(DiagnosticsView.format(date: entry.date))")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("httpLog.detail.summary")
                Text("\(entry.method) \(entry.url) → \(entry.statusCode > 0 ? "HTTP \(entry.statusCode)" : "失败") · \(entry.durationMilliseconds) ms")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                block("请求头", Self.renderHeaders(request), id: "httpLog.detail.requestHeaders")
                block("请求正文", HTTPLogRecorder.clip(entry.requestBody).nilIfEmpty ?? "（空）", id: "httpLog.detail.requestBody")
                block("响应头", Self.renderHeaders(response), id: "httpLog.detail.responseHeaders")
                block("响应正文", HTTPLogRecorder.clip(entry.responseBody).nilIfEmpty ?? "（空）", id: "httpLog.detail.responseBody")
            }
            .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.background)
        .navigationTitle("HTTP 日志 #\(snapshot.id)")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func block(_ title: String, _ text: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.textSecondary)
            Text(text)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier(id)
        }
    }

    static func renderHeaders(_ headers: [String: String]) -> String {
        guard !headers.isEmpty else { return "（空）" }
        return headers.keys.sorted().map { "\($0): \(headers[$0] ?? "")" }.joined(separator: "\n")
    }
}

/// 崩溃/诊断日志详情。
struct CrashLogDetailView: View {
    @Environment(\.legadoTheme) private var theme
    let entry: CrashLogEntry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(entry.kindLabel) · \(DiagnosticsView.format(date: entry.date))")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                Text(entry.title)
                    .font(.headline)
                Text(entry.detail.isEmpty ? "（无详细信息）" : entry.detail)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier("crashLog.detail")
            }
            .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.background)
        .navigationTitle("诊断详情")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

#Preview {
    NavigationStack {
        DiagnosticsView().environment(AppEnvironment()).legadoTheme(.light)
    }
}
