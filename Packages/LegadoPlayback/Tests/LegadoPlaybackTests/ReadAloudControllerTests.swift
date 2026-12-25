import Testing
import Foundation
@testable import LegadoPlayback
import LegadoCore

@MainActor
private final class StubTTSEngine: TTSEngine {
    var onEvent: ((TTSEngineEvent) -> Void)?
    private(set) var spoken: [(text: String, rate: Double)] = []
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    private(set) var stopCount = 0

    func speak(_ text: String, rate: Double) {
        spoken.append((text, rate))
        onEvent?(.started)
    }

    func pause() { pauseCount += 1 }
    func resume() { resumeCount += 1 }
    func stop() { stopCount += 1 }

    func finish() { onEvent?(.finished) }
    func fail(_ message: String) { onEvent?(.failed(message)) }
}

@Suite("朗读控制器：队列、导航、定时与章节推进")
@MainActor
struct ReadAloudControllerTests {

    private func chapter(index: Int, title: String, paragraphs: [String]) -> SpeechChapter {
        var items: [SpeechParagraph] = []
        var position = 0
        if !title.isEmpty {
            items.append(SpeechParagraph(id: "title", text: title, chapterPosition: position, isTitle: true))
        }
        for (offset, text) in paragraphs.enumerated() {
            items.append(SpeechParagraph(id: "p\(index)-\(offset)", text: text, chapterPosition: position))
            position += text.utf16.count
        }
        return SpeechChapter(chapterIndex: index, title: title, paragraphs: items)
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                Issue.record("等待条件超时")
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @Test("队列构建、上下句/上下段、暂停恢复、语速与停止")
    func transportAndNavigation() {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        let longParagraph = String(repeating: "第一句。", count: 1100)  // 4400 UTF-16，切成 4000 + 400
        let ch = chapter(index: 0, title: "第一章 初遇", paragraphs: [longParagraph, "第二段。"])
        controller.start(
            bookName: "样书", chapter: ch, totalChapters: 2,
            selection: .system, engine: engine, provider: { _ in nil }
        )
        #expect(controller.state == .playing)
        #expect(controller.isPlaying)
        #expect(controller.items.count == 4)
        #expect(controller.speechRate == 5)
        #expect(controller.playbackRate == 1.0)
        #expect(controller.bookName == "样书")
        #expect(controller.chapterIndex == 0)
        #expect(controller.highlight?.text == "第一章 初遇")
        #expect(controller.highlight?.isTitle == true)
        #expect(engine.spoken.count == 1)
        #expect(engine.spoken.first?.text == "第一章 初遇")

        // 自然完成 → 下一句（同段分片）
        engine.finish()
        #expect(controller.currentIndex == 1)
        #expect(controller.highlight?.text == controller.items[1].text)
        #expect(engine.spoken.count == 2)
        #expect(engine.spoken.last?.text == controller.items[1].text)

        // 下一句、下一段
        #expect(controller.nextSentence())
        #expect(controller.currentIndex == 2)
        #expect(controller.highlight?.text == controller.items[2].text)
        #expect(controller.nextParagraph())
        #expect(controller.currentIndex == 3)
        #expect(controller.highlight?.itemID == "p0-1")
        #expect(controller.highlight?.text == "第二段。")
        #expect(engine.spoken.last?.text == "第二段。")
        #expect(!controller.canGoNextItem)
        #expect(!controller.nextSentence())
        #expect(!controller.nextParagraph())

        // 上一段从整段首分片开始；上一句到标题
        #expect(controller.previousParagraph())
        #expect(controller.currentIndex == 1)
        #expect(controller.previousSentence())
        #expect(controller.currentIndex == 0)
        #expect(!controller.previousSentence())
        #expect(!controller.previousParagraph())

        // 暂停 / 恢复
        controller.pause()
        #expect(controller.state == .paused)
        #expect(controller.isPaused)
        #expect(engine.pauseCount == 1)
        controller.resume()
        #expect(controller.state == .playing)
        #expect(engine.resumeCount == 1)
        controller.togglePlayPause()
        #expect(controller.state == .paused)
        controller.togglePlayPause()
        #expect(controller.state == .playing)

        // 语速：0–10 映射 0.5–1.5 倍，播放中按新倍率重读当前句
        controller.setSpeechRate(8)
        #expect(controller.speechRate == 8)
        #expect(abs(controller.playbackRate - 1.3) < 0.0001)
        #expect(engine.spoken.last?.rate == 1.3)
        #expect(engine.spoken.last?.text == controller.items[controller.currentIndex].text)
        controller.setSpeechRate(99)
        #expect(controller.speechRate == 10)
        controller.setSpeechRate(-5)
        #expect(controller.speechRate == 0)
        #expect(controller.playbackRate == 0.5)

        // 停止：清空队列与高亮，触发引擎 stop
        controller.stop()
        #expect(controller.state == .idle)
        #expect(!controller.isActive)
        #expect(controller.items.isEmpty)
        #expect(controller.highlight == nil)
        #expect(engine.stopCount >= 1)
        #expect(controller.lastStopReason == .user)
    }

    @Test("手动上一章/下一章跳到目标章开头、暂停中立即续播且遵守首末章边界")
    func manualChapterNavigation() async throws {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        let ch1 = chapter(index: 1, title: "第二章", paragraphs: ["第二章第一段。", "第二章第二段。"])
        let chapters = [
            chapter(index: 0, title: "第一章", paragraphs: ["第一章正文。"]),
            ch1,
            chapter(index: 2, title: "第三章", paragraphs: ["第三章正文。"])
        ]
        controller.start(
            bookName: "样书", chapter: ch1, totalChapters: 3, startPosition: 10,
            selection: .system, engine: engine,
            provider: { index in chapters.indices.contains(index) ? chapters[index] : nil }
        )
        #expect(controller.canGoPrevChapter)
        #expect(controller.canGoNextChapter)

        // 暂停中下一章：立即进入加载，加载完成后从头续播
        controller.pause()
        #expect(controller.state == .paused)
        let stopsBefore = engine.stopCount
        #expect(controller.nextChapter())
        #expect(controller.state == .loading)
        #expect(controller.isActive)
        try await waitUntil { controller.chapterIndex == 2 && controller.state == .playing }
        #expect(engine.stopCount > stopsBefore)
        #expect(controller.chapterIndex == 2)
        #expect(controller.chapterTitle == "第三章")
        #expect(controller.currentIndex == 0)
        #expect(engine.spoken.last?.text == "第三章")

        // 末章不能再往后
        #expect(!controller.canGoNextChapter)
        #expect(!controller.nextChapter())
        #expect(controller.chapterIndex == 2)

        // 回到中间章、再回第一章：均从目标章开头开始
        #expect(controller.previousChapter())
        try await waitUntil { controller.chapterIndex == 1 && controller.state == .playing }
        #expect(controller.currentIndex == 0)
        #expect(controller.highlight?.chapterIndex == 1)
        #expect(controller.previousChapter())
        try await waitUntil { controller.chapterIndex == 0 && controller.state == .playing }
        #expect(controller.chapterTitle == "第一章")
        #expect(controller.currentIndex == 0)
        #expect(!controller.canGoPrevChapter)
        #expect(!controller.previousChapter())
        #expect(controller.canGoNextChapter)

        // 停止会话后不再允许切章
        controller.stop()
        #expect(!controller.canGoPrevChapter)
        #expect(!controller.canGoNextChapter)
        #expect(!controller.nextChapter())
    }

    @Test("起始位置定位与高亮回调")
    func startPositionAndHighlightCallback() {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        var changes: [ReadAloudHighlight?] = []
        controller.onHighlightChange = { changes.append($0) }
        let ch = chapter(index: 3, title: "章", paragraphs: ["第一段。", "第二段。", "第三段。"])
        controller.start(
            bookName: "样书", chapter: ch, totalChapters: 1, startPosition: 5,
            selection: .system, engine: engine, provider: { _ in nil }
        )
        // title [0,1)、p0 [0,4)、p1 [4,8)→位置 5 落在「第二段。」；跳过标题与前一段
        #expect(controller.currentIndex == 2)
        #expect(controller.highlight?.chapterIndex == 3)
        #expect(controller.highlight?.itemID == "p3-1")
        #expect(controller.highlight?.position == 4)
        #expect(controller.highlight?.length == 4)
        #expect(controller.highlight?.text == "第二段。")
        #expect(engine.spoken.first?.text == "第二段。")
        #expect(changes.last??.text == "第二段。")

        // 超出末尾 → 最后一项
        let engine2 = StubTTSEngine()
        controller.start(
            bookName: "样书", chapter: ch, totalChapters: 1, startPosition: 999,
            selection: .system, engine: engine2, provider: { _ in nil }
        )
        #expect(controller.currentIndex == 3)
        #expect(controller.highlight?.text == "第三段。")

        controller.stop()
        #expect(changes.last == .some(nil))
    }

    @Test("自然播完自动加载下一章并在全书末尾停止")
    func autoAdvanceNextChapter() async throws {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        let ch0 = chapter(index: 0, title: "第一章", paragraphs: ["第一章正文。"])
        let ch1 = chapter(index: 1, title: "第二章", paragraphs: ["第二章正文。"])
        var requests: [Int] = []
        controller.start(
            bookName: "样书", chapter: ch0, totalChapters: 2,
            selection: .system, engine: engine
        ) { index in
            requests.append(index)
            return index == 1 ? ch1 : nil
        }
        #expect(controller.items.count == 2)
        engine.finish()  // 标题完 → 正文
        #expect(controller.currentIndex == 1)
        engine.finish()  // 本章完 → 加载第一章（index 1）
        try await waitUntil { controller.chapterIndex == 1 && controller.state == .playing }
        #expect(requests == [1])
        #expect(controller.chapterTitle == "第二章")
        #expect(controller.items.count == 2)
        #expect(controller.currentIndex == 0)
        #expect(engine.spoken.last?.text == "第二章")
        #expect(controller.highlight?.chapterIndex == 1)
        #expect(controller.highlight?.isTitle == true)

        engine.finish()
        engine.finish()  // 第二章完 → 最后一章
        #expect(controller.state == .idle)
        #expect(controller.lastStopReason == .endOfBook)
        #expect(controller.items.isEmpty)
    }

    @Test("按章节数定时在自然完成章节时消耗并停止")
    func chapterStopTimer() async throws {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        let ch0 = chapter(index: 0, title: "第一章", paragraphs: ["正文。"])
        let ch1 = chapter(index: 1, title: "第二章", paragraphs: ["正文。"])
        var requests: [Int] = []
        controller.start(
            bookName: "样书", chapter: ch0, totalChapters: 3,
            selection: .system, engine: engine
        ) { index in
            requests.append(index)
            return index == 1 ? ch1 : nil
        }
        controller.setChapterStop(count: 1)
        #expect(controller.chapterStopRemaining == 1)
        engine.finish()
        engine.finish()
        #expect(controller.state == .idle)
        #expect(controller.lastStopReason == .chapterTimer)
        #expect(requests.isEmpty)
        #expect(controller.chapterStopRemaining == 0)

        // 2 章：先进入下一章，再在第二章末尾停止
        let engine2 = StubTTSEngine()
        controller.start(
            bookName: "样书", chapter: ch0, totalChapters: 3,
            selection: .system, engine: engine2
        ) { index in
            requests.append(index)
            return index == 1 ? ch1 : nil
        }
        controller.setChapterStop(count: 2)
        engine2.finish()
        engine2.finish()
        try await waitUntil { controller.chapterIndex == 1 && controller.state == .playing }
        #expect(requests == [1])
        #expect(controller.chapterStopRemaining == 1)
        engine2.finish()
        engine2.finish()
        #expect(controller.state == .idle)
        #expect(controller.lastStopReason == .chapterTimer)
        #expect(requests == [1])

        // 按剩余章节：总 5 章、当前第 1 章（index 1）→ 4 章
        let engine3 = StubTTSEngine()
        controller.start(
            bookName: "样书", chapter: ch1, totalChapters: 5,
            selection: .system, engine: engine3, provider: { _ in nil }
        )
        controller.stopAfterRemainingChapters()
        #expect(controller.chapterStopRemaining == 4)
        controller.setChapterStop(count: 0)
        #expect(controller.chapterStopRemaining == 0)
    }

    @Test("分钟定时器倒计时到 0 停止")
    func minuteTimer() {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        let ch = chapter(index: 0, title: "", paragraphs: ["第一段。"])
        controller.start(
            bookName: "样书", chapter: ch, totalChapters: 1,
            selection: .system, engine: engine, provider: { _ in nil }
        )
        controller.startMinuteTimer(minutes: 2)
        #expect(controller.sleepMinutesRemaining == 2)
        #expect(controller.hasActiveMinuteTimer)
        controller.handleMinuteTick()
        #expect(controller.sleepMinutesRemaining == 1)
        #expect(controller.state == .playing)
        controller.handleMinuteTick()
        #expect(controller.sleepMinutesRemaining == nil)
        #expect(controller.state == .idle)
        #expect(controller.lastStopReason == .timer)
        #expect(engine.stopCount >= 1)

        controller.startMinuteTimer(minutes: 0)
        #expect(controller.sleepMinutesRemaining == nil)
        controller.setChapterStop(count: 3)
        controller.startMinuteTimer(minutes: 5)
        controller.clearTimers()
        #expect(controller.sleepMinutesRemaining == nil)
        #expect(controller.chapterStopRemaining == 0)
    }

    @Test("单句失败跳过下一句；空章与全书结束状态")
    func itemFailureAndEmptyChapter() {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        let ch = chapter(index: 0, title: "", paragraphs: ["第一段。", "第二段。"])
        controller.start(
            bookName: "样书", chapter: ch, totalChapters: 1,
            selection: .system, engine: engine, provider: { _ in nil }
        )
        #expect(controller.items.count == 2)
        engine.fail("网络错误")
        #expect(controller.lastError == "网络错误")
        #expect(controller.currentIndex == 1)
        #expect(controller.state == .playing)
        #expect(engine.spoken.last?.text == "第二段。")
        engine.finish()
        #expect(controller.state == .idle)
        #expect(controller.lastStopReason == .endOfBook)

        // 空章（仅标点）
        let emptyEngine = StubTTSEngine()
        let empty = chapter(index: 0, title: "", paragraphs: ["。。。", "  "])
        controller.start(
            bookName: "样书", chapter: empty, totalChapters: 1,
            selection: .system, engine: emptyEngine, provider: { _ in nil }
        )
        #expect(controller.state == .failed("本章没有可朗读的内容"))
        #expect(!controller.isActive)
        #expect(controller.items.isEmpty)
        #expect(emptyEngine.spoken.isEmpty)
    }

    @Test("跟随状态在手动翻页脱离、回位恢复、新会话重置")
    func followStateTransitions() {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        let ch = chapter(index: 0, title: "", paragraphs: ["第一段。"])
        #expect(controller.followReadAloudPosition)
        controller.detachForManualNavigation()
        #expect(!controller.followReadAloudPosition)
        controller.restoreFollow()
        #expect(controller.followReadAloudPosition)
        controller.detachForManualNavigation()
        #expect(!controller.followReadAloudPosition)
        controller.start(
            bookName: "样书", chapter: ch, totalChapters: 1,
            selection: .system, engine: engine, provider: { _ in nil }
        )
        #expect(controller.followReadAloudPosition)
    }

    @Test("切换引擎保持当前句重读")
    func switchEngineKeepsPosition() {
        let first = StubTTSEngine()
        let second = StubTTSEngine()
        let controller = ReadAloudController()
        let ch = chapter(index: 0, title: "", paragraphs: ["第一段。", "第二段。"])
        controller.start(
            bookName: "样书", chapter: ch, totalChapters: 1,
            selection: .system, engine: first, provider: { _ in nil }
        )
        #expect(first.spoken.count == 1)
        controller.switchEngine(selection: .system, engine: second)
        #expect(first.stopCount == 1)
        #expect(second.spoken.count == 1)
        #expect(second.spoken.first?.text == "第一段。")
        #expect(controller.state == .playing)
        #expect(controller.currentIndex == 0)
    }

    @Test("HTTP 引擎段落间隔：相邻段落间等待，分片间不等待")
    func httpParagraphPause() async throws {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        let httpEngine = HttpTTS(id: 9, name: "http", url: "https://tts.example", pauseDuration: 80)
        let ch = chapter(index: 0, title: "", paragraphs: ["第一段。", "第二段。"])
        controller.start(
            bookName: "样书", chapter: ch, totalChapters: 1,
            selection: .http(httpEngine), engine: engine, provider: { _ in nil }
        )
        #expect(engine.spoken.count == 1)
        engine.finish()  // 段落不同 → 先推进索引，等待 pauseDuration 后再 speak
        #expect(controller.currentIndex == 1)
        #expect(engine.spoken.count == 1)
        try await waitUntil(timeout: 2) { engine.spoken.count == 2 }
        #expect(engine.spoken.last?.text == "第二段。")
        #expect(controller.state == .playing)
        controller.stop()
    }
}
