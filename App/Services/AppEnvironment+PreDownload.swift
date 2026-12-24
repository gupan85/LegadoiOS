import Foundation
import LegadoCore
import LegadoStorage
import LegadoTransfer

/// 阅读时自动预下载（对齐 Android `ReadBook.preDownload` / `AppConfig.preDownloadNum`）。
///
/// Android 的语义：
/// - 当前章节 ±1 章在加载正文时一起加载；
/// - `preDownload()` 再补更远的范围：前向 `+2 ... +N`，后向 `-2 ... -min(5, N)`；
/// - `N < 2` 时只保留 ±1 的按需加载，不做额外预下载；默认 `N = 2`；
/// - 懒启动、并发 2、已缓存跳过、失败不阻塞当前章。
///
/// iOS 把当前章及 ±1 的正文/分页留在 `ReaderViewModel` 的内存缓存里，其余章节写入持久化章节缓存，
/// 这样长时间挂在后台后继续阅读也能命中缓存。
extension AppEnvironment {
    /// 计算当前章之外还要预下载的章节下标（不含 ±1，它们由阅读器的邻章预取负责）。
    nonisolated static func autoPreDownloadIndices(
        current: Int, chapterCount: Int, preDownloadNum: Int
    ) -> [Int] {
        guard preDownloadNum >= 2, chapterCount > 0, current >= 0, current < chapterCount else { return [] }
        var result: [Int] = []
        let forward = current + 2
        if forward <= chapterCount - 1 {
            for index in forward...min(current + preDownloadNum, chapterCount - 1) { result.append(index) }
        }
        let backEnd = max(0, current - min(5, preDownloadNum))
        if current - 2 >= backEnd {
            result.append(contentsOf: (backEnd...(current - 2)).reversed())
        }
        return result
    }

    /// 在章节加载/章节切换后调用。同一章重排不会重复发起任务。
    func scheduleAutoPreDownload(book: Book, chapters: [BookChapter], around current: Int) {
        guard settings.preDownloadNum >= 2, !book.isLocal, store != nil else { return }
        guard chapters.indices.contains(current) else { return }
        let targets = Self.autoPreDownloadIndices(
            current: current, chapterCount: chapters.count, preDownloadNum: settings.preDownloadNum
        ).filter { chapters.indices.contains($0) && !chapters[$0].isVolume }
        guard !targets.isEmpty else { return }
        let key = "\(book.bookUrl)#\(current)#\(settings.preDownloadNum)#\(chapters.count)"
        if key == autoPreDownloadKey, let task = autoPreDownloadTask, !task.isCancelled { return }

        let previousService = activeAutoPreDownloadService
        autoPreDownloadGeneration &+= 1
        let generation = autoPreDownloadGeneration
        autoPreDownloadTask?.cancel()
        if let previousService { Task { await previousService.cancel() } }
        autoPreDownloadKey = key
        autoPreDownloadTask = Task { [weak self] in
            guard let self else { return }
            await self.runAutoPreDownload(
                book: book, chapters: chapters, targets: targets, generation: generation
            )
        }
    }

    /// 离开阅读器时停止自动预下载；已写入的缓存保留。
    func cancelAutoPreDownload() {
        autoPreDownloadGeneration &+= 1
        autoPreDownloadTask?.cancel()
        autoPreDownloadTask = nil
        autoPreDownloadKey = nil
        if let service = activeAutoPreDownloadService {
            activeAutoPreDownloadService = nil
            Task { await service.cancel() }
        }
    }

    private func runAutoPreDownload(
        book: Book, chapters: [BookChapter], targets: [Int], generation: Int
    ) async {
        guard !Task.isCancelled, generation == autoPreDownloadGeneration else { return }
        guard let store else { return }
        let policy = ChapterCachePolicy(
            maxChaptersPerBook: settings.chapterCacheMaxChaptersPerBook,
            maxBytesPerBook: settings.chapterCacheMaxBytesPerBook,
            retryLimit: 2,
            concurrency: 2,
            refreshExisting: false
        )
        let service = ChapterCacheService(store: store, policy: policy) { [weak self] book, chapter, chapters in
            guard let self else { throw LegadoError.reader("应用状态已释放，无法预下载章节") }
            return try await self.readerContent(book: book, chapter: chapter, chapters: chapters, preferCache: false)
        }
        activeAutoPreDownloadService = service
        defer {
            if generation == autoPreDownloadGeneration {
                activeAutoPreDownloadService = nil
            }
        }

        // 连续下标合并成一个范围，和 Android 的前向/后向两段范围对应。
        var groups: [ClosedRange<Int>] = []
        for index in targets.sorted() {
            if let last = groups.last, last.upperBound + 1 == index {
                groups[groups.count - 1] = last.lowerBound...index
            } else {
                groups.append(index...index)
            }
        }
        var succeeded = 0
        for group in groups {
            if Task.isCancelled || generation != autoPreDownloadGeneration { break }
            let result = await service.cache(
                book: book, chapters: chapters, scope: .range(group), progress: nil
            )
            succeeded += result.succeeded
            if result.cancelled || Task.isCancelled || generation != autoPreDownloadGeneration { break }
        }
        if succeeded > 0 && generation == autoPreDownloadGeneration {
            await refreshChapterCacheState()
        }
    }

    /// 把阅读器已抓到的相邻章正文（±1）也落入章节缓存；不覆盖手动缓存的内容。
    func saveAutoPreDownloadedChapter(
        book: Book, chapter: BookChapter, title: String, content: String
    ) async {
        guard settings.preDownloadNum >= 2, !book.isLocal, let store else { return }
        guard (try? await store.cachedChapter(bookUrl: book.bookUrl, chapterIndex: chapter.index)) == nil else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cached = CachedChapter(
            bookUrl: book.bookUrl,
            chapterIndex: chapter.index,
            title: cleanTitle.isEmpty ? chapter.title : cleanTitle,
            content: content,
            updatedAt: Int64(Date().timeIntervalSince1970 * 1000)
        )
        do {
            try await store.saveCachedChapter(cached)
            _ = try? await store.trimChapterCache(
                bookUrl: book.bookUrl,
                maxChapters: settings.chapterCacheMaxChaptersPerBook,
                maxBytes: settings.chapterCacheMaxBytesPerBook
            )
            await refreshChapterCacheState()
        } catch {
            // 预缓存失败不影响当前章阅读，缺的章节会在翻到时正常加载。
        }
    }
}
