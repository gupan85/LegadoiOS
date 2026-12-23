import Testing
import Foundation
import LegadoCore
import LegadoStorage
import LegadoReader
import LegadoTransfer

private actor FetchTracker {
    var calls: [Int: Int] = [:]
    var failOnce: Set<Int> = []
    var alwaysFail: Set<Int> = []
    var delayMilliseconds: Int = 0

    func configure(failOnce: Set<Int> = [], alwaysFail: Set<Int> = [], delayMilliseconds: Int = 0) {
        self.failOnce = failOnce
        self.alwaysFail = alwaysFail
        self.delayMilliseconds = delayMilliseconds
    }

    func fetch(_ chapter: BookChapter) async throws -> (title: String, content: String) {
        calls[chapter.index, default: 0] += 1
        if delayMilliseconds > 0 {
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
        }
        if alwaysFail.contains(chapter.index) {
            throw LegadoError.network("章节 \(chapter.index) 拉取失败")
        }
        if failOnce.contains(chapter.index) {
            failOnce.remove(chapter.index)
            throw LegadoError.network("章节 \(chapter.index) 临时失败")
        }
        return ("\(chapter.title)（正文）", "正文\(chapter.index)")
    }

    func callCount(_ index: Int) -> Int { calls[index, default: 0] }
}

private func makeChapters(count: Int, bookUrl: String) -> [BookChapter] {
    (0..<count).map { BookChapter(bookUrl: bookUrl, index: $0, title: "第\($0 + 1)章 标题", url: "u\($0)") }
}

private let sampleTitles = ["第一章 起点", "第二章 风起", "第三章 归途"]
private let sampleContents = [
    "第一段内容。\n请收藏本站 www.example.com\n\n\n\n第二段内容\u{200B}结束。",
    "风起了，\nhttp://ad.example.com\n他继续向前走。",
    "归途漫漫，\n-----\n终见灯火。"
]

private func exportContent(_ chapter: BookChapter) -> ExportChapter {
    let title = sampleTitles[chapter.index % sampleTitles.count]
    let content = sampleContents[chapter.index % sampleContents.count]
    return ExportChapter(
        index: chapter.index,
        title: title,
        content: content,
        images: chapter.index == 0 ? [ExportImage(name: "pic.png", data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), mimeType: "image/png")] : []
    )
}

private func gb18030Encoding() -> String.Encoding {
    let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
    return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
}

@Suite("Phase 6 章节缓存与导出")
struct ChapterCacheAndExportTests {

    // MARK: - Chapter cache

    @Test("章节缓存：全本范围、并发、失败重试、LRU 上限淘汰与已缓存跳过")
    func chapterCacheRangeRetryAndTrim() async throws {
        let store = try LegadoStore.inMemory()
        let book = Book(bookUrl: "https://example.com/cache", origin: "s1", name: "缓存之书", author: "作者")
        try await store.saveBook(book)
        let chapters = makeChapters(count: 6, bookUrl: book.bookUrl)
        let tracker = FetchTracker()
        await tracker.configure(failOnce: [2])
        let policy = ChapterCachePolicy(maxChaptersPerBook: 4, maxBytesPerBook: 1_000_000, retryLimit: 2, concurrency: 2)
        let service = ChapterCacheService(store: store, policy: policy) { _, chapter, _ in
            try await tracker.fetch(chapter)
        }

        // 范围解析
        #expect(ChapterCacheScope.all.indices(in: chapters) == [0, 1, 2, 3, 4, 5])
        #expect(ChapterCacheScope.fromCurrent(3).indices(in: chapters) == [3, 4, 5])
        #expect(ChapterCacheScope.range(1...3).indices(in: chapters) == [1, 2, 3])

        let progressLog = ProgressRecorder()
        let result = await service.cache(book: book, chapters: chapters, scope: .all) { event in
            progressLog.record(event)
        }
        #expect(result.requested == 6)
        #expect(result.succeeded == 6)
        #expect(result.failed == 0)
        #expect(result.skipped == 0)
        #expect(result.cancelled == false)
        #expect(result.trimmed == 2, "超出每书 4 章上限应淘汰 2 章")
        #expect(result.bytesWritten > 0)
        #expect(await tracker.callCount(2) == 2, "第 3 章首次失败后应重试一次成功")
        #expect(await tracker.callCount(0) == 1)
        #expect(try await store.cachedChapters(bookUrl: book.bookUrl).count == 4)

        let events = progressLog.events
        #expect(events.first?.total == 6)
        #expect(events.last?.finished == true)
        #expect(events.last?.completed == 6)
        #expect(events.last?.succeeded == 6)

        // 已缓存章节默认跳过（不重复拉取）
        let skippedRun = await service.cache(book: book, chapters: chapters, scope: .range(4...5))
        #expect(skippedRun.skipped == 2)
        #expect(skippedRun.succeeded == 0)
        #expect(await tracker.callCount(4) == 1)
        #expect(await tracker.callCount(5) == 1)

        // 统计与摘要
        let stats = try await service.stats()
        #expect(stats.totalChapters == 4)
        #expect(stats.bookCount == 1)
        #expect(stats.maxChaptersPerBook == 4)
        #expect(stats.maxBytesPerBook == 1_000_000)
        let summary = try await store.chapterCacheSummaries().first
        #expect(summary?.bookName == "缓存之书")
        #expect(summary?.chapterCount == 4)
        #expect(try await store.searchCachedChapters("正文").count == 4)
    }

    @Test("章节缓存：持续失败达到重试上限、refreshExisting 覆盖刷新、移除与清空")
    func chapterCacheFailureAndRefresh() async throws {
        let store = try LegadoStore.inMemory()
        let book = Book(bookUrl: "https://example.com/fail", origin: "s1", name: "失败之书", author: "作者")
        try await store.saveBook(book)
        let chapters = makeChapters(count: 3, bookUrl: book.bookUrl)
        let tracker = FetchTracker()
        await tracker.configure(alwaysFail: [1])
        let service = ChapterCacheService(store: store, policy: ChapterCachePolicy(maxChaptersPerBook: 10, retryLimit: 1, concurrency: 1)) { _, chapter, _ in
            try await tracker.fetch(chapter)
        }
        let result = await service.cache(book: book, chapters: chapters, scope: .all)
        #expect(result.succeeded == 2)
        #expect(result.failed == 1)
        #expect(result.failures.count == 1)
        #expect(result.failures.first?.chapterIndex == 1)
        #expect(result.failures.first?.message.contains("拉取失败") == true)
        #expect(await tracker.callCount(1) == 2, "重试上限 1 → 共尝试 2 次")
        #expect(try await store.cachedChapter(bookUrl: book.bookUrl, chapterIndex: 1) == nil)

        // 恢复后 refreshExisting 覆盖已缓存章节
        await tracker.configure()
        let refreshed = await service.cache(book: book, chapters: chapters, scope: .range(0...0), progress: nil)
        #expect(refreshed.skipped == 1, "默认跳过已缓存")
        await service.updatePolicy(ChapterCachePolicy(maxChaptersPerBook: 10, retryLimit: 1, concurrency: 1, refreshExisting: true))
        let forced = await service.cache(book: book, chapters: chapters, scope: .range(0...0))
        #expect(forced.succeeded == 1)
        #expect(forced.skipped == 0)
        #expect(await tracker.callCount(0) == 2)

        let cached = try await store.cachedChapter(bookUrl: book.bookUrl, chapterIndex: 0)
        #expect(cached?.title == "第1章 标题（正文）")
        #expect(cached?.content == "正文0")
        #expect(cached?.sizeBytes == "正文0".utf8.count)

        try await service.remove(bookUrl: book.bookUrl)
        #expect(try await store.cachedChapters(bookUrl: book.bookUrl).isEmpty)
        _ = await service.cache(book: book, chapters: chapters, scope: .range(0...1))
        #expect(try await store.cachedChapters(bookUrl: book.bookUrl).count == 2)
        try await service.clear()
        #expect(try await service.stats().totalChapters == 0)
    }

    @Test("章节缓存：取消后不再写入剩余结果；空范围直接完成")
    func chapterCacheCancellation() async throws {
        let store = try LegadoStore.inMemory()
        let book = Book(bookUrl: "https://example.com/cancel", origin: "s1", name: "取消之书", author: "作者")
        try await store.saveBook(book)
        let chapters = makeChapters(count: 5, bookUrl: book.bookUrl)
        let tracker = FetchTracker()
        await tracker.configure(delayMilliseconds: 60)
        let service = ChapterCacheService(store: store, policy: ChapterCachePolicy(maxChaptersPerBook: 10, retryLimit: 0, concurrency: 2)) { _, chapter, _ in
            try await tracker.fetch(chapter)
        }
        let task = Task { await service.cache(book: book, chapters: chapters, scope: .all) }
        try await Task.sleep(for: .milliseconds(20))
        await service.cancel()
        let result = await task.value
        #expect(result.cancelled)
        #expect(result.succeeded == 0)
        #expect(try await store.cachedChapters(bookUrl: book.bookUrl).isEmpty)

        // 空范围
        let empty = await service.cache(book: book, chapters: chapters, scope: .range(100...200))
        #expect(empty.requested == 0)
        #expect(empty.succeeded == 0)

        // 默认策略
        let defaults = ChapterCachePolicy.default
        #expect(defaults.maxChaptersPerBook == 200)
        #expect(defaults.maxBytesPerBook == 20 * 1024 * 1024)
        #expect(defaults.retryLimit == 2)
        #expect(defaults.concurrency == 3)
        #expect(ChapterCachePolicy(maxChaptersPerBook: -5, concurrency: 99).concurrency == 8)
    }

    // MARK: - Sanitizer & filename

    @Test("导出净化与文件名 JS 模板")
    func sanitizerAndFileName() {
        let raw = "第一段\u{200B}内容\r\n请收藏本站 www.example.com\nhttp://ad.example.com\n\n\n\n-----\n第二段\u{FEFF}内容  \n"
        let cleaned = ExportContentSanitizer.sanitize(raw)
        #expect(cleaned == "第一段内容\n\n第二段内容")
        #expect(!cleaned.contains("\u{200B}") && !cleaned.contains("请收藏本站") && !cleaned.contains("ad.example.com"))

        #expect(ExportFileName.render(template: "{{name}}-{{author}}", name: "测试书", author: "作者甲") == "测试书-作者甲")
        #expect(ExportFileName.render(template: "name + '-' + author", name: "测试书", author: "作者甲") == "测试书-作者甲")
        #expect(ExportFileName.render(template: "{{name}}（{{author}}）", name: "测试书", author: "作者甲") == "测试书（作者甲）")
        #expect(ExportFileName.render(template: "{{name.slice(0,1)}}_卷", name: "测试书", author: "作者甲") == "测_卷")
        #expect(ExportFileName.render(template: "{name}·{author}", name: "测试书", author: "作者甲") == "测试书·作者甲")
        #expect(ExportFileName.render(template: "", name: "测试书", author: "作者甲") == "测试书-作者甲")
        #expect(ExportFileName.render(template: "a/b:c", name: "测试书", author: "作者甲") == "a_b_c")
        #expect(ExportFileName.sanitize("  ..隐藏/文件:*?\"<>|  ") == "隐藏_文件_______")
        #expect(ExportFileName.sanitize(String(repeating: "长", count: 200)).count == 120)
    }

    // MARK: - TXT export

    @Test("TXT 导出：净化、编码（UTF-8/UTF-16/GB18030）、章节名开关，应用解析器回读章节数与正文一致")
    func txtExportAndReadBack() async throws {
        let book = Book(bookUrl: "https://example.com/e1", origin: "s1", name: "测试书", author: "作者甲")
        let chapters = makeChapters(count: 3, bookUrl: book.bookUrl)
        let exporter = BookExporter()
        let progressLog = ProgressRecorder()
        let options = ExportOptions(format: .txt, encoding: .utf8, fileNameTemplate: "{{name}}-{{author}}", sanitize: true)
        let result = await exporter.export(book: book, chapters: chapters, options: options, content: { chapter in exportContent(chapter) }, progress: { progressLog.record($0) })
        #expect(result.files.count == 1)
        #expect(result.totalChapters == 3)
        #expect(result.exportedChapters == 3)
        #expect(result.failures.isEmpty)
        #expect(result.files[0].name == "测试书-作者甲.txt")
        #expect(result.files[0].chapterIndices == [0, 1, 2])
        #expect(result.totalBytes == result.files[0].data.count)

        let text = String(decoding: result.files[0].data, as: UTF8.self)
        #expect(text.contains("请收藏本站") == false)
        #expect(text.contains("http://ad.example.com") == false)
        #expect(text.contains("-----") == false)
        #expect(!text.contains("\u{200B}"))
        #expect(text.contains("第一段内容。"))
        #expect(text.contains("第二段内容结束。"))

        let parsed = try TxtBookParser.parse(data: result.files[0].data, fileName: result.files[0].name)
        #expect(parsed.chapters.count == 3)
        #expect(parsed.chapters.map(\.title) == sampleTitles)
        #expect(parsed.chapters[0].content.contains("第一段内容。"))
        #expect(parsed.chapters[0].content.contains("第二段内容结束。"))
        #expect(parsed.chapters[1].content.contains("风起了，"))
        #expect(parsed.chapters[1].content.contains("他继续向前走。"))
        #expect(parsed.chapters[2].content.contains("终见灯火。"))

        let events = progressLog.exportEvents
        #expect(events.first?.phase == "拉取章节")
        #expect(events.last?.finished == true)
        #expect(events.last?.phase == "完成")
        #expect(events.last?.completed == 3)

        // UTF-16LE（带 BOM）
        var utf16Options = options
        utf16Options.encoding = .utf16
        let utf16 = await exporter.export(book: book, chapters: chapters, options: utf16Options, content: { exportContent($0) })
        let utf16Data = utf16.files[0].data
        #expect(Array(utf16Data.prefix(2)) == [0xFF, 0xFE])
        #expect(TextEncodingDetector.decode(utf16Data).text.contains("第一段内容。"))
        let utf16Parsed = try TxtBookParser.parse(data: utf16Data, fileName: "utf16.txt")
        #expect(utf16Parsed.chapters.count == 3)

        // GB18030
        var gbOptions = options
        gbOptions.encoding = .gb18030
        let gb = await exporter.export(book: book, chapters: chapters, options: gbOptions, content: { exportContent($0) })
        let gbData = gb.files[0].data
        let gbText = String(data: gbData, encoding: gb18030Encoding())
        #expect(gbText?.contains("第一段内容。") == true)
        #expect(gbText?.contains("第三章 归途") == true)
        let gbParsed = try TxtBookParser.parse(data: gbData, fileName: "gb.txt")
        #expect(gbParsed.chapters.count == 3)

        // 不输出章节名
        var noTitleOptions = options
        noTitleOptions.includeChapterTitle = false
        noTitleOptions.fileNameTemplate = "name + '_' + author"
        let noTitle = await exporter.export(book: book, chapters: chapters, options: noTitleOptions, content: { exportContent($0) })
        #expect(noTitle.files[0].name == "测试书_作者甲.txt")
        let noTitleText = String(decoding: noTitle.files[0].data, as: UTF8.self)
        #expect(!noTitleText.contains("第一章 起点"))
        #expect(noTitleText.contains("第一段内容。"))
    }

    @Test("TXT 分卷：按每卷章节数与按字节上限；单章失败记录并继续")
    func txtVolumesAndFailures() async throws {
        let book = Book(bookUrl: "https://example.com/e2", origin: "s1", name: "分卷书", author: "作者乙")
        let chapters = makeChapters(count: 5, bookUrl: book.bookUrl)
        let exporter = BookExporter()

        var options = ExportOptions(format: .txt)
        options.chaptersPerVolume = 2
        let byCount = await exporter.export(book: book, chapters: chapters, options: options, content: { exportContent($0) })
        #expect(byCount.files.count == 3)
        #expect(byCount.files.map(\.name) == ["分卷书-作者乙-1.txt", "分卷书-作者乙-2.txt", "分卷书-作者乙-3.txt"])
        #expect(byCount.files.map(\.chapterIndices) == [[0, 1], [2, 3], [4]])
        let lastParsed = try TxtBookParser.parse(data: byCount.files[2].data, fileName: byCount.files[2].name)
        #expect(lastParsed.chapters.count == 1)
        #expect(lastParsed.chapters[0].title == sampleTitles[4 % sampleTitles.count])

        var byteOptions = ExportOptions(format: .txt)
        byteOptions.splitVolumeBytes = 40
        let byBytes = await exporter.export(book: book, chapters: chapters, options: byteOptions, content: { exportContent($0) })
        #expect(byBytes.files.count == 5, "每章均超过 40 字节上限 → 每章一卷")
        #expect(byBytes.files.flatMap(\.chapterIndices) == [0, 1, 2, 3, 4])

        // 单章失败
        let partial = await exporter.export(book: book, chapters: chapters, options: ExportOptions(format: .txt), content: { chapter in
            if chapter.index == 1 { throw LegadoError.reader("章节缺失") }
            return exportContent(chapter)
        })
        #expect(partial.failures.count == 1)
        #expect(partial.failures.first?.chapterIndex == 1)
        #expect(partial.failures.first?.message.contains("章节缺失") == true)
        #expect(partial.exportedChapters == 4)
        #expect(partial.files[0].chapterIndices == [0, 2, 3, 4])
    }

    // MARK: - EPUB export

    @Test("EPUB 导出：mimetype 首条目 stored、应用解析器回读标题/章节/正文/图片，图片开关与分卷")
    func epubExportAndReadBack() async throws {
        let book = Book(bookUrl: "https://example.com/e3", origin: "s1", name: "测试书", author: "作者甲")
        let chapters = makeChapters(count: 3, bookUrl: book.bookUrl)
        let exporter = BookExporter()
        let options = ExportOptions(format: .epub, includeChapterTitle: true, includeImages: true, fileNameTemplate: "{{name}}")
        let result = await exporter.export(book: book, chapters: chapters, options: options, content: { exportContent($0) })
        #expect(result.files.count == 1)
        #expect(result.files[0].name == "测试书.epub")
        #expect(result.files[0].chapterIndices == [0, 1, 2])

        let archive = try ZipArchive(data: result.files[0].data)
        #expect(archive.entries.first?.path == "mimetype")
        #expect(archive.entries.first?.method == 0)
        #expect(try archive.string(for: "mimetype") == "application/epub+zip")
        #expect(archive.contains("META-INF/container.xml"))
        #expect(archive.contains("OEBPS/content.opf"))
        #expect(archive.contains("OEBPS/nav.xhtml"))
        #expect(archive.contains("OEBPS/toc.ncx"))
        #expect(archive.paths.contains { $0.hasPrefix("OEBPS/images/") })

        let parsed = try EpubBookParser.parse(data: result.files[0].data)
        #expect(parsed.title == "测试书")
        #expect(parsed.author == "作者甲")
        #expect(parsed.kind == "epub")
        #expect(parsed.chapters.count == 3)
        #expect(parsed.chapters.map(\.title) == sampleTitles)
        #expect(parsed.chapters[0].content.contains("第一段内容。"))
        #expect(parsed.chapters[0].content.contains("第二段内容结束。"))
        #expect(parsed.chapters[0].content.contains("<img"))
        #expect(parsed.chapters[1].content.contains("他继续向前走。"))
        #expect(parsed.chapters[2].content.contains("终见灯火。"))
        #expect(!parsed.chapters[0].content.contains("请收藏本站"))
        #expect(parsed.resources.count == 1)
        #expect(parsed.resources.values.first == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))

        // 不打包图片
        var noImages = options
        noImages.includeImages = false
        let plain = await exporter.export(book: book, chapters: chapters, options: noImages, content: { exportContent($0) })
        let plainParsed = try EpubBookParser.parse(data: plain.files[0].data)
        #expect(plainParsed.resources.isEmpty)
        #expect(!plainParsed.chapters[0].content.contains("<img"))
        #expect(plainParsed.chapters.count == 3)

        // 不输出标题
        var noTitle = options
        noTitle.includeChapterTitle = false
        let untitled = await exporter.export(book: book, chapters: chapters, options: noTitle, content: { exportContent($0) })
        let untitledArchive = try ZipArchive(data: untitled.files[0].data)
        let chapterHTML = try untitledArchive.string(for: "OEBPS/text/chapter_0001.xhtml") ?? ""
        #expect(!chapterHTML.contains("<h2>"))
        let untitledParsed = try EpubBookParser.parse(data: untitled.files[0].data)
        #expect(untitledParsed.chapters.map(\.title) == sampleTitles, "标题仍可从导航目录读取")

        // 分卷：每卷 2 章 → 2 个 EPUB
        var volume = options
        volume.chaptersPerVolume = 2
        let volumes = await exporter.export(book: book, chapters: chapters, options: volume, content: { exportContent($0) })
        #expect(volumes.files.count == 2)
        #expect(volumes.files.map(\.name) == ["测试书-1.epub", "测试书-2.epub"])
        let vol1 = try EpubBookParser.parse(data: volumes.files[0].data)
        let vol2 = try EpubBookParser.parse(data: volumes.files[1].data)
        #expect(vol1.chapters.count == 2)
        #expect(vol2.chapters.count == 1)
        #expect(vol1.title == "测试书（第 1 卷）")
        #expect(vol2.title == "测试书（第 2 卷）")
        #expect(vol2.chapters[0].title == sampleTitles[2])
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ChapterCacheProgress] = []
    private var exportStorage: [ExportProgress] = []

    func record(_ event: ChapterCacheProgress) { lock.withLock { storage.append(event) } }
    func record(_ event: ExportProgress) { lock.withLock { exportStorage.append(event) } }
    var events: [ChapterCacheProgress] { lock.withLock { storage } }
    var exportEvents: [ExportProgress] { lock.withLock { exportStorage } }
}
