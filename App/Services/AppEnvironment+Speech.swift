import Foundation
import LegadoCore
import LegadoStorage
import LegadoPlayback
import LegadoReader

/// AppEnvironment 的听书 / 朗读扩展（Phase 5）：HTTP 引擎管理、导入导出、引擎创建与音频缓存统计。
extension AppEnvironment {

    // MARK: - HTTP TTS engines persistence

    func refreshHttpTTSEngines() async {
        guard let store else { return }
        httpTTSEngines = (try? await store.httpTTSEngines()) ?? []
    }

    @discardableResult
    func saveHttpTTS(_ engine: HttpTTS) async throws -> HttpTTS {
        let store = try requireStore()
        var target = engine
        if target.id <= 0 {
            target.id = (httpTTSEngines.map(\.id).max() ?? 0) + 1
        }
        try await store.saveHttpTTS(target)
        await refreshHttpTTSEngines()
        return target
    }

    func deleteHttpTTS(id: Int64) async throws {
        let store = try requireStore()
        try await store.deleteHttpTTS(id: id)
        await refreshHttpTTSEngines()
        if settings.ttsEngine == String(id) {
            updateSettings { $0.ttsEngine = "" }
        }
    }

    func httpTTSEngine(id: Int64) -> HttpTTS? {
        httpTTSEngines.first { $0.id == id }
    }

    // MARK: - Selection

    /// 当前全局朗读引擎选择（`settings.ttsEngine`：空或找不到对应 HTTP 引擎时回退系统 TTS）。
    func selectedSpeechEngine() -> ReadAloudEngineSelection {
        if let id = Int64(settings.ttsEngine), let engine = httpTTSEngine(id: id) {
            return .http(engine)
        }
        return .system
    }

    func selectSpeechEngine(_ selection: ReadAloudEngineSelection) {
        updateSettings { $0.ttsEngine = selection.engineID.map(String.init) ?? "" }
    }

    /// 按选择创建引擎实例（系统 TTS 或 HTTP TTS；HTTP 读取流式/缓存/登录设置）。
    func makeSpeechEngine(for selection: ReadAloudEngineSelection) -> any TTSEngine {
        switch selection {
        case .system:
            return SystemTTSEngine()
        case .http(let engine):
            return HTTPTTSEngine(
                engine: engine,
                http: httpClient,
                cache: audioCache,
                useStream: settings.ttsUseStream,
                cacheEnabled: settings.ttsCacheEnabled,
                loginState: HttpTTSRequestBuilder.defaultLoginState(for: engine)
            )
        }
    }

    // MARK: - Import / Export

    /// 解析导入的朗读引擎 JSON（数组或单个对象）；同 id 覆盖、缺失 id 自动分配。
    @discardableResult
    func importHttpTTSEngines(data: Data) async throws -> (imported: Int, updated: Int) {
        let store = try requireStore()
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw LegadoError.rule("不是有效的朗读引擎 JSON：\(error.localizedDescription)")
        }
        var itemData: [Data] = []
        if let array = object as? [Any] {
            for item in array {
                guard JSONSerialization.isValidJSONObject(item) else {
                    throw LegadoError.rule("朗读引擎条目不是 JSON 对象")
                }
                itemData.append(try JSONSerialization.data(withJSONObject: item))
            }
        } else if object is [String: Any] {
            itemData = [data]
        } else {
            throw LegadoError.rule("朗读引擎 JSON 顶层必须是数组或对象")
        }
        guard !itemData.isEmpty else { throw LegadoError.rule("没有可导入的朗读引擎") }
        let decoder = JSONDecoder()
        var engines: [HttpTTS] = []
        for data in itemData {
            do {
                engines.append(try decoder.decode(HttpTTS.self, from: data))
            } catch {
                throw LegadoError.rule("朗读引擎条目解析失败：\(error.localizedDescription)")
            }
        }
        let existing = Set(httpTTSEngines.map(\.id))
        var nextID = (httpTTSEngines.map(\.id).max() ?? 0) + 1
        var imported = 0
        var updated = 0
        for var engine in engines {
            if engine.id <= 0 {
                engine.id = nextID
                nextID += 1
            }
            if existing.contains(engine.id) || (httpTTSEngines.contains { $0.id == engine.id }) {
                updated += 1
            } else {
                imported += 1
            }
            try await store.saveHttpTTS(engine)
        }
        await refreshHttpTTSEngines()
        return (imported, updated)
    }

    /// 导出全部 HTTP 朗读引擎为 JSON 数据（prettyPrinted + sortedKeys）。
    func exportHttpTTSEnginesData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(httpTTSEngines)
    }

    // MARK: - Audio cache

    func audioCacheStats() async -> (count: Int, bytes: Int64) {
        let count = await audioCache.cachedFileCount()
        let bytes = await audioCache.totalBytes()
        return (count, bytes)
    }

    func clearAudioCache() async {
        await audioCache.clear()
    }

    // MARK: - System bridge

    func installReadAloudBridge() {
        guard readAloudBridge == nil else { return }
        let bridge = ReadAloudSystemBridge(controller: readAloud)
        readAloudBridge = bridge
        bridge.activate()
        let progressSaver = ReadAloudProgressSaver { [weak self] bookUrl, chapterIndex, chapterPos, chapterTitle in
            await self?.saveReadingProgress(
                bookUrl: bookUrl,
                chapterIndex: chapterIndex,
                chapterPos: chapterPos,
                chapterTitle: chapterTitle
            )
        }
        readAloudProgressSaver = progressSaver
        // 朗读位置落盘：阅读器打开且正在跟随时由 ReaderViewModel 落盘；
        // 阅读器未打开、或已脱离跟随（手动翻页浏览）时都以朗读位置为准，
        // 避免“手动翻页 + 长时间后台听书”让书架进度长期停在旧页。
        _ = readAloud.addHighlightObserver { [weak self] highlight in
            guard let self else { return }
            guard let highlight else {
                // 停止/清空高亮：冲刷挂起的最后进度，避免丢最后一段。
                Task { [weak self] in await self?.readAloudProgressSaver?.flush() }
                return
            }
            guard self.readAloud.isActive else { return }
            let bookUrl = self.readAloud.bookID
            let readerFollowingThisBook = self.readerPresentation?.book.bookUrl == bookUrl
                && self.readAloud.followReadAloudPosition
            guard !bookUrl.isEmpty, !readerFollowingThisBook else { return }
            progressSaver.record(
                bookUrl: bookUrl,
                chapterIndex: highlight.chapterIndex,
                chapterPos: highlight.position,
                chapterTitle: self.readAloud.chapterTitle
            )
        }
    }

    /// 立即冲刷挂起的朗读进度（退出阅读器/进后台时由阅读器调用）。
    func flushReadAloudProgress() async {
        await readAloudProgressSaver?.flush()
    }
}

/// 退出阅读器后的朗读进度落盘器：合并连续片段切换，停止朗读时立即冲刷。
@MainActor
final class ReadAloudProgressSaver {
    private struct Pending {
        let bookUrl: String
        let chapterIndex: Int
        let chapterPos: Int
        let chapterTitle: String
    }

    private let save: @MainActor (_ bookUrl: String, _ chapterIndex: Int, _ chapterPos: Int, _ chapterTitle: String) async -> Void
    private var pending: Pending?
    private var flushTask: Task<Void, Never>?

    init(save: @escaping @MainActor (_ bookUrl: String, _ chapterIndex: Int, _ chapterPos: Int, _ chapterTitle: String) async -> Void) {
        self.save = save
    }

    /// 记录最新位置并延迟合并写库；连续片段切换只保留最后一条。
    func record(bookUrl: String, chapterIndex: Int, chapterPos: Int, chapterTitle: String) {
        pending = Pending(bookUrl: bookUrl, chapterIndex: chapterIndex, chapterPos: chapterPos, chapterTitle: chapterTitle)
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    /// 立即写入挂起进度（停止朗读时冲刷）。
    func flush() async {
        flushTask?.cancel()
        flushTask = nil
        guard let pending else { return }
        self.pending = nil
        await save(pending.bookUrl, pending.chapterIndex, pending.chapterPos, pending.chapterTitle)
    }
}

/// 朗读章节来源：只持有 App 层数据（书、目录快照、内容管线），不依赖 `ReaderViewModel`。
/// 朗读控制器持有该 source 的闭包，退出阅读器后仍可加载上一章/下一章/自然续章。
@MainActor
struct ReadAloudChapterSource {
    let app: AppEnvironment
    let book: Book
    let chapters: [BookChapter]

    func speechChapter(at index: Int) async -> SpeechChapter? {
        guard chapters.indices.contains(index) else { return nil }
        guard let raw = try? await app.readerContent(book: book, chapter: chapters[index], chapters: chapters) else { return nil }
        let useReplace = app.bookUsesReplaceRule(book)
        let rules = useReplace ? app.replaceRules(for: book) : []
        let options = ContentProcessor.Options(
            reSegment: book.readConfig?.reSegment ?? false,
            removeDuplicateTitle: true,
            replaceRules: rules,
            bookName: book.name,
            bookAuthor: book.author
        )
        // 替换净化正则内部可能阻塞，放到后台队列执行，避免后台续章卡主线程。
        let result = await app.runEngineWork {
            ContentProcessor.processDetailed(html: raw.content, title: raw.title, options: options)
        }
        if !result.replace.timedOutRuleIDs.isEmpty {
            await app.autoDisableReplaceRules(ids: result.replace.timedOutRuleIDs)
        }
        return Self.makeSpeechChapter(
            from: result.content,
            chapterIndex: index,
            fallbackTitle: chapters[index].title
        )
    }

    /// 净化后的章节内容 → 朗读片段（标题段 + 正文段），阅读器与后台续章共用同一构造逻辑。
    static func makeSpeechChapter(from processed: ProcessedContent, chapterIndex index: Int, fallbackTitle: String) -> SpeechChapter {
        var paragraphs: [SpeechParagraph] = []
        if !processed.title.isEmpty {
            paragraphs.append(SpeechParagraph(id: "title", text: processed.title, chapterPosition: 0, isTitle: true))
        }
        for (offset, paragraph) in processed.paragraphs.enumerated() {
            guard paragraph.isText else { continue }
            paragraphs.append(SpeechParagraph(
                id: "p\(offset)", text: paragraph.text,
                chapterPosition: paragraph.utf16Offset, isTitle: false, isImage: false
            ))
        }
        let title = processed.title.isEmpty ? fallbackTitle : processed.title
        return SpeechChapter(chapterIndex: index, title: title, paragraphs: paragraphs)
    }
}
