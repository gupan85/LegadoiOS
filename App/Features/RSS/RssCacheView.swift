import SwiftUI
import LegadoCore
import LegadoUI

/// 订阅缓存管理：统计、上限/TTL 策略设置、立即裁剪（收藏优先保留）、手动清空。
struct RssCacheView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var stats = RssCacheStats()
    @State private var planMessage: String?
    @State private var alertMessage: String?
    @State private var isWorking = false
    @State private var showClearArticlesConfirm = false
    @State private var showClearRecordsConfirm = false

    var body: some View {
        List {
            statsSection
            policySection
            actionSection
            if let planMessage {
                Section("最近一次清理") {
                    Text(planMessage)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("rssCache.planMessage")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("订阅缓存")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .alert("清空全部文章缓存", isPresented: $showClearArticlesConfirm) {
            Button("清空 \(stats.articleCount) 篇缓存文章", role: .destructive) {
                Task { await clearArticles() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清空文章缓存，收藏与阅读记录保留；下次刷新会重新抓取最新文章。")
        }
        .alert("清空阅读记录", isPresented: $showClearRecordsConfirm) {
            Button("清空 \(stats.readRecordCount) 条阅读记录", role: .destructive) {
                Task { await clearRecords() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清空阅读记录，不影响已收藏的文章与文章缓存。")
        }
    }

    // MARK: - Sections

    private var statsSection: some View {
        Section {
            LabeledContent("缓存文章", value: "\(stats.articleCount) 篇")
            LabeledContent("正文占用估算", value: Self.byteText(stats.totalBytes))
            LabeledContent("收藏文章（永不裁剪）", value: "\(stats.starredCount) 篇")
            LabeledContent("阅读记录", value: "\(stats.readRecordCount) 条")
            if !stats.perSourceCounts.isEmpty {
                ForEach(stats.perSourceCounts.sorted { $0.key < $1.key }, id: \.key) { origin, count in
                    HStack {
                        Text(app.rssSource(for: origin)?.sourceName ?? origin)
                            .font(.footnote)
                            .lineLimit(1)
                        Spacer()
                        Text("\(count) 篇")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            }
        } header: {
            Text("当前占用")
        } footer: {
            Text("占用按文章标题/链接/摘要/正文/图片地址的 UTF-8 字节估算；正文抓取后计入。")
        }
    }

    private var policySection: some View {
        Section {
            Stepper(value: Binding(
                get: { app.settings.rssMaxArticlesPerSource },
                set: { newValue in app.updateSettings { $0.rssMaxArticlesPerSource = max(1, newValue) } }
            ), in: 10...5000, step: 10) {
                LabeledContent("每个订阅源最多保留", value: "\(app.settings.rssMaxArticlesPerSource) 篇")
            }
            .accessibilityIdentifier("rssCache.maxPerSource")
            Stepper(value: Binding(
                get: { app.settings.rssMaxArticlesTotal },
                set: { newValue in app.updateSettings { $0.rssMaxArticlesTotal = max(1, newValue) } }
            ), in: 50...20000, step: 50) {
                LabeledContent("全局最多保留", value: "\(app.settings.rssMaxArticlesTotal) 篇")
            }
            .accessibilityIdentifier("rssCache.maxTotal")
            Stepper(value: Binding(
                get: { app.settings.rssMaxCacheBytes / (1024 * 1024) },
                set: { newValue in app.updateSettings { $0.rssMaxCacheBytes = max(1, newValue) * 1024 * 1024 } }
            ), in: 5...500, step: 5) {
                LabeledContent("缓存总大小上限", value: "\(app.settings.rssMaxCacheBytes / (1024 * 1024)) MB")
            }
            .accessibilityIdentifier("rssCache.maxBytes")
            Stepper(value: Binding(
                get: { app.settings.rssCacheRetentionDays },
                set: { newValue in app.updateSettings { $0.rssCacheRetentionDays = max(1, newValue) } }
            ), in: 1...365, step: 1) {
                LabeledContent("文章保留天数（TTL）", value: "\(app.settings.rssCacheRetentionDays) 天")
            }
            .accessibilityIdentifier("rssCache.retentionDays")
        } header: {
            Text("上限与保留策略")
        } footer: {
            Text("刷新订阅源与每次自动清理时按顺序执行：TTL 过期 → 每源上限 → 全局上限 → 总字节上限；已收藏文章始终保留（仍计入数量与占用）。阅读记录另受 \(app.rssCachePolicy.maxReadRecords) 条 / \(app.rssCachePolicy.readRecordRetentionDays) 天限制。")
        }
    }

    private var actionSection: some View {
        Section("操作") {
            Button {
                Task { await pruneNow() }
            } label: {
                HStack {
                    Label("立即按策略清理", systemImage: "scissors")
                    if isWorking { Spacer(); ProgressView() }
                }
            }
            .disabled(isWorking)
            .accessibilityIdentifier("rssCache.prune")
            Button(role: .destructive) {
                showClearArticlesConfirm = true
            } label: {
                Label("清空全部文章缓存", systemImage: "trash")
            }
            .legadoInlineDestructiveAction()
            .disabled(isWorking || stats.articleCount == 0)
            .accessibilityIdentifier("rssCache.clearArticles")
            Button(role: .destructive) {
                showClearRecordsConfirm = true
            } label: {
                Label("清空阅读记录", systemImage: "clock.arrow.circlepath")
            }
            .legadoInlineDestructiveAction()
            .disabled(isWorking || stats.readRecordCount == 0)
            .accessibilityIdentifier("rssCache.clearRecords")
        }
    }

    // MARK: - Actions

    private func reload() async {
        await app.refreshRss()
        stats = await app.rssCacheStats()
    }

    private func pruneNow() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let plan = try await app.pruneRssCacheNow()
            planMessage = Self.describe(plan)
            stats = await app.rssCacheStats()
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func clearArticles() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let count = try await app.clearRssArticlesCache()
            planMessage = "已手动清空 \(count) 篇文章缓存（收藏与阅读记录保留）"
            stats = await app.rssCacheStats()
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func clearRecords() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let count = try await app.clearRssReadRecords()
            planMessage = "已清空 \(count) 条阅读记录"
            stats = await app.rssCacheStats()
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    static func describe(_ plan: RssCachePrunePlan) -> String {
        "清理文章 \(plan.articleIDsToRemove.count) 篇（释放 \(byteText(plan.removedBytes))）、阅读记录 \(plan.readRecordIDsToRemove.count) 条；剩余文章 \(plan.remainingArticleCount) 篇 / \(byteText(plan.remainingBytes))，保留收藏 \(plan.preservedStarredCount) 篇。"
    }

    static func byteText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

#Preview {
    NavigationStack {
        RssCacheView()
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
