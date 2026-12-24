import SwiftUI
import LegadoCore
import LegadoPlayback
import LegadoTransfer
import LegadoUI

/// 人类可读的字节数。
func transferByteText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// 缓存管理：音频缓存上限/统计/清理，章节缓存上限/按书统计/清理。
struct CacheManagementView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        List {
            Section {
                if let stats = app.audioCacheSnapshot {
                    LabeledContent("占用", value: transferByteText(stats.totalBytes))
                    LabeledContent("文件数", value: "\(stats.fileCount) 个")
                    LabeledContent("当前策略", value: "\(transferByteText(stats.policy.maxTotalBytes)) / \(stats.policy.maxFiles) 个")
                    if stats.isOverLimit {
                        Text("已超出上限：下次缓存写入或刷新时会按最久未使用自动回收")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("读取中…").foregroundStyle(theme.textSecondary)
                    }
                }
                Stepper(value: audioBytesBinding, in: 0...2048, step: 50) {
                    Text("总大小上限：\(app.settings.audioCacheMaxBytes / 1_048_576) MB")
                }
                .accessibilityIdentifier("cache.audio.maxBytes")
                Stepper(value: audioFilesBinding, in: 0...5000, step: 50) {
                    Text("文件数上限：\(app.settings.audioCacheMaxFiles)")
                }
                .accessibilityIdentifier("cache.audio.maxFiles")
                HStack {
                    Button("按上限回收") {
                        Task {
                            await app.syncAudioCachePolicy()
                            await app.refreshAudioCacheState()
                        }
                    }
                    .accessibilityIdentifier("cache.audio.enforce")
                    Spacer()
                    Button("清空音频缓存", role: .destructive) {
                        Task {
                            await app.audioCache.clear()
                            await app.refreshAudioCacheState()
                        }
                    }
                    .accessibilityIdentifier("cache.audio.clear")
                }
            } header: {
                Text("音频缓存")
            } footer: {
                Text("超出总字节数或文件数上限时，按最近最少使用淘汰（修改时间最早的文件先删）。上限修改后立即生效并回收超额文件。")
            }

            Section {
                if let stats = app.chapterCacheStats {
                    LabeledContent("已缓存章节", value: "\(stats.totalChapters) 章")
                    LabeledContent("占用", value: transferByteText(stats.totalBytes))
                    LabeledContent("涉及书籍", value: "\(stats.bookCount) 本")
                }
                Stepper(value: chapterCountBinding, in: 0...5000, step: 50) {
                    Text("单本章节上限：\(app.settings.chapterCacheMaxChaptersPerBook) 章")
                }
                .accessibilityIdentifier("cache.chapter.maxChapters")
                Stepper(value: chapterBytesBinding, in: 0...1024, step: 5) {
                    Text("单本大小上限：\(app.settings.chapterCacheMaxBytesPerBook / 1_048_576) MB")
                }
                .accessibilityIdentifier("cache.chapter.maxBytes")
                Stepper(value: preDownloadNumBinding, in: 0...20, step: 1) {
                    Text("预下载：\(app.settings.preDownloadNum) 章（默认 2）")
                }
                .accessibilityIdentifier("cache.chapter.preDownloadNum")
                Button("清空章节缓存", role: .destructive) {
                    Task { await app.clearChapterCache() }
                }
                .accessibilityIdentifier("cache.chapter.clear")
            } header: {
                Text("章节缓存")
            } footer: {
                Text("缓存正文供离线阅读。单本超限时按最久未使用章节淘汰；修改上限后可在各书详情页或下方列表按上限清理。阅读时自动预下载当前章前后章节：前 +2..+N、后 -2..-min(5,N)，±1 按需加载；N < 2 时关闭额外预下载。")
            }

            Section("按书缓存") {
                if app.chapterCacheSummaries.isEmpty {
                    Text("还没有缓存的章节")
                        .foregroundStyle(theme.textSecondary)
                } else {
                    ForEach(app.chapterCacheSummaries) { summary in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(summary.bookName.isEmpty ? summary.bookUrl : summary.bookName)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(summary.chapterCount) 章 · \(transferByteText(summary.totalBytes))")
                                    .font(.caption)
                                    .foregroundStyle(theme.textSecondary)
                            }
                            HStack(spacing: 12) {
                                Button("按上限清理") {
                                    Task { await app.trimChapterCache(bookUrl: summary.bookUrl) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Button("删除该书缓存", role: .destructive) {
                                    Task { await app.deleteChapterCache(bookUrl: summary.bookUrl) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .font(.caption)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("缓存管理")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await app.refreshAudioCacheState()
            await app.refreshChapterCacheState()
        }
    }

    private var audioBytesBinding: Binding<Int> {
        Binding(
            get: { Int(app.settings.audioCacheMaxBytes / 1_048_576) },
            set: { newValue in
                app.updateSettings { $0.audioCacheMaxBytes = Int64(newValue) * 1_048_576 }
                Task { await app.applyCacheLimitsFromSettings() }
            }
        )
    }

    private var audioFilesBinding: Binding<Int> {
        Binding(
            get: { app.settings.audioCacheMaxFiles },
            set: { newValue in
                app.updateSettings { $0.audioCacheMaxFiles = newValue }
                Task { await app.applyCacheLimitsFromSettings() }
            }
        )
    }

    private var chapterCountBinding: Binding<Int> {
        Binding(
            get: { app.settings.chapterCacheMaxChaptersPerBook },
            set: { newValue in
                app.updateSettings { $0.chapterCacheMaxChaptersPerBook = newValue }
            }
        )
    }

    private var chapterBytesBinding: Binding<Int> {
        Binding(
            get: { Int(app.settings.chapterCacheMaxBytesPerBook / 1_048_576) },
            set: { newValue in
                app.updateSettings { $0.chapterCacheMaxBytesPerBook = Int64(newValue) * 1_048_576 }
            }
        )
    }

    private var preDownloadNumBinding: Binding<Int> {
        Binding(
            get: { app.settings.preDownloadNum },
            set: { newValue in
                app.updateSettings { $0.preDownloadNum = newValue }
            }
        )
    }
}
