import SwiftUI
import LegadoCore
import LegadoTransfer
import LegadoUI

/// 书籍缓存与导出：章节缓存（全本 / 当前章后 / 指定范围）与 TXT / EPUB 导出。
struct BookCacheExportView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    let book: Book

    @State private var chapters: [BookChapter] = []
    @State private var loadError: String?
    @State private var rangeStart = 1
    @State private var rangeEnd = 20

    @State private var format: ExportFormat = .txt
    @State private var encoding: ExportEncoding = .utf8
    @State private var includeChapterTitle = true
    @State private var includeImages = true
    @State private var chaptersPerVolume = 0
    @State private var fileNameTemplate = "{{name}}-{{author}}"
    @State private var sanitize = true
    @State private var didPrepare = false

    private var currentIndex: Int {
        min(max(0, book.durChapterIndex), max(0, chapters.count - 1))
    }

    private var cachedCount: Int {
        app.chapterCacheSummaries.first(where: { $0.bookUrl == book.bookUrl })?.chapterCount ?? 0
    }

    var body: some View {
        List {
            Section {
                LabeledContent("书名", value: book.name)
                LabeledContent("章节数", value: chapters.isEmpty ? "加载中…" : "\(chapters.count) 章")
                LabeledContent("已缓存", value: "\(cachedCount) 章")
                LabeledContent("当前位置", value: chapters.isEmpty ? "—" : "第 \(currentIndex + 1) 章")
            } header: {
                Text("缓存")
            }

            Section {
                Button("缓存全本") {
                    Task { await app.cacheChapters(book: book, scope: .all) }
                }
                .disabled(chapters.isEmpty || app.chapterCacheRunning)
                .accessibilityIdentifier("cacheExport.cacheAll")
                Button("缓存当前章之后（含当前章）") {
                    Task { await app.cacheChapters(book: book, scope: .fromCurrent(currentIndex)) }
                }
                .disabled(chapters.isEmpty || app.chapterCacheRunning)
                .accessibilityIdentifier("cacheExport.cacheFromCurrent")
                Button("只缓存当前章") {
                    guard chapters.indices.contains(currentIndex) else { return }
                    Task { await app.cacheSingleChapter(book: book, chapter: chapters[currentIndex]) }
                }
                .disabled(chapters.isEmpty || app.chapterCacheRunning)

                Stepper("范围起点：第 \(rangeStart) 章", value: $rangeStart, in: 1...max(1, chapters.count))
                Stepper("范围终点：第 \(min(rangeEnd, max(1, chapters.count))) 章", value: $rangeEnd, in: 1...max(1, chapters.count))
                Button("缓存第 \(max(1, rangeStart)) – \(max(1, min(rangeEnd, max(1, chapters.count)))) 章") {
                    let upper = max(rangeStart, min(rangeEnd, max(1, chapters.count))) - 1
                    let lower = min(rangeStart, rangeEnd) - 1
                    Task { await app.cacheChapters(book: book, scope: .range(lower...upper)) }
                }
                .disabled(chapters.isEmpty || app.chapterCacheRunning)

                if let progress = app.chapterCacheProgress, app.chapterCacheRunning {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: progress.fraction)
                        Text("\(progress.completed)/\(progress.total) · \(progress.currentTitle)")
                            .font(.caption)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                        Button("取消缓存") { app.cancelChapterCaching() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            } header: {
                Text("章节缓存")
            } footer: {
                Text("缓存使用当前书源规则抓取正文并写入离线缓存；单本超限时自动按最久未使用淘汰。缓存后阅读优先使用离线内容。")
            }

            Section {
                Picker("导出格式", selection: $format) {
                    ForEach(ExportFormat.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                .pickerStyle(.segmented)

                if format == .txt {
                    Picker("编码", selection: $encoding) {
                        ForEach(ExportEncoding.allCases, id: \.self) { value in
                            Text(value.title).tag(value)
                        }
                    }
                }
                Toggle("包含章节标题", isOn: $includeChapterTitle)
                Toggle("包含图片（EPUB）", isOn: $includeImages)
                Toggle("正文净化（去广告行/零宽字符）", isOn: $sanitize)
                Stepper("分卷：每卷 \(chaptersPerVolume == 0 ? "不分卷" : "\(chaptersPerVolume) 章")", value: $chaptersPerVolume, in: 0...500, step: 10)
                TextField("文件名模板", text: $fileNameTemplate)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("cacheExport.fileNameTemplate")

                Button {
                    Task { await runExport() }
                } label: {
                    Label("导出\(format.title)", systemImage: "square.and.arrow.up")
                }
                .disabled(chapters.isEmpty || app.exportRunning)
                .accessibilityIdentifier("cacheExport.export")

                if app.exportRunning {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: app.exportProgress?.fraction ?? 0)
                        Text("导出中… \(app.exportProgress?.completed ?? 0)/\(app.exportProgress?.total ?? 0) \(app.exportProgress?.currentTitle ?? "")")
                            .font(.caption)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                if let error = app.exportError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
                if let result = app.exportResult {
                    Text("导出完成：\(result.exportedChapters) 章，\(result.files.count) 个文件，失败 \(result.failures.count) 章")
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                    ForEach(result.failures.prefix(5), id: \.chapterIndex) { failure in
                        Text("第 \(failure.chapterIndex + 1) 章：\(failure.message)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                ForEach(app.exportURLs, id: \.self) { url in
                    ShareLink(item: url) {
                        Label(url.lastPathComponent, systemImage: "doc")
                    }
                }
                if !app.exportURLs.isEmpty {
                    Button("清理导出文件", role: .destructive) { app.clearExportOutput() }
                }
            } header: {
                Text("导出")
            } footer: {
                Text("导出文件暂存在 App 临时目录的 LegadoExports 下；分享可用系统分享面板，退出前可在上方清理。")
            }

            if let message = app.transferMessage {
                Section {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("缓存与导出")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await app.refreshChapterCacheState()
            if !didPrepare {
                didPrepare = true
                do {
                    chapters = try await app.readingChapters(for: book)
                    rangeEnd = min(max(rangeEnd, rangeStart), max(1, chapters.count))
                } catch {
                    loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
        .overlay(alignment: .top) {
            if let loadError {
                Text(loadError)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(10)
            }
        }
    }

    private func runExport() async {
        var options = ExportOptions(
            format: format,
            encoding: format == .txt ? encoding : .utf8,
            includeChapterTitle: includeChapterTitle,
            includeImages: includeImages,
            splitVolumeBytes: 0,
            chaptersPerVolume: chaptersPerVolume,
            fileNameTemplate: fileNameTemplate,
            sanitize: sanitize,
            maxWorkers: 2
        )
        options.includeImages = includeImages
        _ = await app.exportBook(book: book, options: options)
    }
}
