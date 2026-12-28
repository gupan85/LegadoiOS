import Testing
import Foundation
import AVFoundation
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
        #expect(controller.speechRate == 15)
        #expect(controller.playbackRate == 2.0)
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
        _ = controller.addHighlightObserver { changes.append($0) }
        let ch = chapter(index: 3, title: "章", paragraphs: ["第一段。", "第二段。", "第三段。"])
        controller.start(
            bookName: "样书", chapter: ch, totalChapters: 1, startPosition: 5,
            selection: .system, engine: engine, provider: { _ in nil }
        )
        // title [0,1)、p0 [0,4)、p1 [4,8)→位置 5 落在「第二段。」的第 2 个字「二」；从「二」起读而非回段首
        #expect(controller.currentIndex == 2)
        #expect(controller.highlight?.chapterIndex == 3)
        #expect(controller.highlight?.itemID == "p3-1")
        #expect(controller.highlight?.position == 5)
        #expect(controller.highlight?.length == 3)
        #expect(controller.highlight?.text == "二段。")
        #expect(engine.spoken.first?.text == "二段。")
        #expect(changes.last??.text == "二段。")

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

@Suite("朗读按页起播：页首裁剪与标点跳过")
@MainActor
struct ReadAloudPageStartSlicingTests {

    private func makeChapter(paragraphs: [String]) -> SpeechChapter {
        // 正文 plainText 用 \n 连接，段落偏移按 UTF-16 累加（与 ContentProcessor 一致）。
        var paras: [SpeechParagraph] = []
        var pos = 0
        for (i, text) in paragraphs.enumerated() {
            if i > 0 { pos += 1 } // \n
            paras.append(SpeechParagraph(id: "p\(i)", text: text, chapterPosition: pos))
            pos += text.utf16.count
        }
        return SpeechChapter(chapterIndex: 0, title: "", paragraphs: paras)
    }

    @Test("纯函数：段中定位裁掉前缀并跳过首标点，保留尾部与 itemID")
    func sliceKeepsTailAndSkipsLeadingPunctuation() {
        let para = "前页文字。”新页首字开始朗读，直到段末。"
        let base = 120
        let item = SpeechItem(itemID: "p0", text: para, textStart: 0, chapterPosition: base)
        let ns = para as NSString
        let periodOffset = ns.range(of: "。”").location

        // 页首刚好落在上一句的句号上 → 句号和右引号都跳过，从新页首字开始
        let trimmed = ParagraphSpeechQueue.slicingStart(item, atChapterOffset: base + periodOffset)
        #expect(trimmed?.text == "新页首字开始朗读，直到段末。")
        #expect(trimmed?.itemID == "p0")
        #expect(trimmed?.chapterPosition == base)
        let expectedTextStart = periodOffset + 2
        #expect(trimmed?.textStart == expectedTextStart)
        #expect(trimmed?.canonicalPosition == base + expectedTextStart)
        #expect((trimmed?.canonicalPosition ?? 0) + (trimmed?.utf16Length ?? 0) == base + ns.length)

        // 页首是普通汉字 → 严格从该字开始，不跳字
        let normalOffset = ns.range(of: "新").location
        let exact = ParagraphSpeechQueue.slicingStart(item, atChapterOffset: base + normalOffset)
        #expect(exact?.text == "新页首字开始朗读，直到段末。")
        #expect(exact?.canonicalPosition == base + normalOffset)

        // startPosition 早于 item 起点 → 原样保留
        let untouched = ParagraphSpeechQueue.slicingStart(item, atChapterOffset: base - 5)
        #expect(untouched == item)

        // 起点已在 item 之外 / 只剩标点 → nil
        #expect(ParagraphSpeechQueue.slicingStart(item, atChapterOffset: base + ns.length) == nil)
    }

    @Test("纯函数：代理对 emoji 不被切坏")
    func sliceSurrogateSafety() {
        let para = "前文😀后续。"
        let ns = para as NSString
        let emojiOffset = ns.range(of: "😀").location
        let item = SpeechItem(itemID: "p0", text: para, textStart: 0, chapterPosition: 50)
        // 故意把 chapterOffset 指向 emoji 的低代理上，结果仍应完整保留 emoji
        let sliced = ParagraphSpeechQueue.slicingStart(item, atChapterOffset: 50 + emojiOffset + 1)
        #expect(sliced?.text == "😀后续。")
        #expect(sliced?.canonicalPosition == 50 + emojiOffset)
    }

    @Test("控制器：页首在段中时从新页起读且高亮落在页首，播完顺接后续段落")
    func controllerStartsAtPageTopWithoutRegressing() async throws {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        let paraA = "旧页结尾两句。前一句还在旧页。”新页第一行从这里读起。"
        let paraB = "紧接着的第二段完整内容。"
        let ch = makeChapter(paragraphs: [paraA, paraB])
        let pageTop = 100 + (paraA as NSString).range(of: "。”新").location
        // 让段落 chapterPosition 固定为 100，便于断言
        let adjusted = SpeechChapter(
            chapterIndex: 0, title: "",
            paragraphs: [
                SpeechParagraph(id: "p0", text: paraA, chapterPosition: 100),
                SpeechParagraph(id: "p1", text: paraB, chapterPosition: 100 + paraA.utf16.count + 1)
            ]
        )
        _ = ch
        controller.start(
            bookName: "书", chapter: adjusted, totalChapters: 1,
            startPosition: pageTop, selection: .system, engine: engine, provider: { _ in nil }
        )
        #expect(engine.spoken.count == 1)
        #expect(engine.spoken.first?.text == "新页第一行从这里读起。")
        let expectedStart = 100 + (paraA as NSString).range(of: "新页第一行").location
        #expect(controller.highlight?.position == expectedStart)
        #expect(controller.highlight?.length == "新页第一行从这里读起。".utf16.count)
        #expect(controller.followReadAloudPosition)
        #expect(controller.currentIndex == 0)

        // 播完裁剪后的首段 → 完整接第二段，不漏字不重字
        engine.finish()
        #expect(controller.currentIndex == 1)
        #expect(engine.spoken.last?.text == paraB)
        controller.stop()
    }

    @Test("控制器：页首落在段末最后一个句号上时顺延到下一段")
    func controllerAdvancesWhenOnlyTrailingPunctuationLeft() {
        let engine = StubTTSEngine()
        let controller = ReadAloudController()
        let paraA = "上一段最后一个字"
        let period = "。"
        let paraB = "下一段第一句从这里开始。"
        let adjusted = SpeechChapter(
            chapterIndex: 0, title: "",
            paragraphs: [
                SpeechParagraph(id: "p0", text: paraA + period, chapterPosition: 0),
                SpeechParagraph(id: "p1", text: paraB, chapterPosition: (paraA + period).utf16.count + 1)
            ]
        )
        let pageTop = paraA.utf16.count // 恰好是段末“。”的位置
        controller.start(
            bookName: "书", chapter: adjusted, totalChapters: 1,
            startPosition: pageTop, selection: .system, engine: engine, provider: { _ in nil }
        )
        #expect(controller.currentIndex == 1)
        #expect(engine.spoken.first?.text == paraB)
        #expect(controller.highlight?.position == adjusted.paragraphs[1].chapterPosition)
        controller.stop()
    }
}

/// 可控假 AVSpeechSynthesizer：记录调用与模拟底层状态变化，不真正发声。
private final class FakeSynthClient: SpeechSynthesizerClient {
    var isSpeaking = false
    var isPaused = false
    var utterances: [AVSpeechUtterance] = []
    var continueCount = 0
    var stopCount = 0
    var pauseCount = 0

    func speak(_ utterance: AVSpeechUtterance) {
        utterances.append(utterance)
        isSpeaking = true
        isPaused = false
    }
    func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool {
        stopCount += 1
        isSpeaking = false
        isPaused = false
        return true
    }
    func pauseSpeaking(at boundary: AVSpeechBoundary) -> Bool {
        pauseCount += 1
        if isSpeaking { isPaused = true }
        return true
    }
    func continueSpeaking() -> Bool {
        continueCount += 1
        if isPaused { isPaused = false }
        return true
    }
}

@Suite("听书音频中断与系统取消恢复")
@MainActor
struct AudioInterruptionRecoveryTests {

    @Test("底层非主动 didCancel 上报 interrupted，resume 在底层非暂停态时重读本句而非空转")
    func systemCancelDoesNotLeaveFakePlayingState() throws {
        let fake = FakeSynthClient()
        let engine = SystemTTSEngine(synthesizer: fake)
        var events: [TTSEngineEvent] = []
        engine.onEvent = { events.append($0) }

        engine.speak("当前句正文。", rate: 1.2)
        #expect(fake.utterances.count == 1)
        guard let current = fake.utterances.last else { return }

        // 模拟被 Apple Music / 系统打断后底层直接取消 utterance（isPaused=false, isSpeaking=false）
        fake.isSpeaking = false
        fake.isPaused = false
        engine.speechSynthesizer(AVSpeechSynthesizer(), didCancel: current)
        #expect(events.last == .interrupted)

        engine.resume()
        // 底层已不在 isPaused，走重读兜底：重新 speak 同一文本，而不是调 continueSpeaking 空转
        #expect(fake.utterances.count == 2)
        #expect(fake.utterances.last?.speechString == "当前句正文。")
        #expect(fake.continueCount == 0)
    }

    @Test("暂停恢复不再走 continueSpeaking 而是新起 utterance；主动 stop/speak 的旧 didCancel 不触发中断")
    func intentionalStopDoesNotEmitInterruption() {
        let fake = FakeSynthClient()
        let engine = SystemTTSEngine(synthesizer: fake)
        var events: [TTSEngineEvent] = []
        engine.onEvent = { events.append($0) }

        engine.speak("第一句。", rate: 1.0)
        engine.pause()
        engine.resume()
        #expect(fake.continueCount == 0)
        #expect(fake.pauseCount == 0)
        #expect(fake.utterances.count == 2)
        #expect(fake.utterances.last?.speechString == "第一句。")

        // 主动停掉第一句并立刻说第二句：旧 utterance 的迟到 didCancel 不应打断新句
        let old = fake.utterances[0]
        engine.stop()
        let eventsBeforeCancel = events.count
        engine.speechSynthesizer(AVSpeechSynthesizer(), didCancel: old)
        #expect(events.count == eventsBeforeCancel)

        engine.speak("第二句。", rate: 1.0)
        engine.stop()
        let eventsAfterStop = events.count
        if let last = fake.utterances.last {
            engine.speechSynthesizer(AVSpeechSynthesizer(), didCancel: last)
        }
        #expect(events.count == eventsAfterStop)
    }

    @Test("控制器收到引擎 interrupted 时停在当前句转为暂停，恢复后重读同一句")
    func controllerHandlesEngineInterruptionByPausingCurrentItem() throws {
        let fake = FakeSynthClient()
        let sysEngine = SystemTTSEngine(synthesizer: fake)
        let controller = ReadAloudController()
        let chapter = SpeechChapter(
            chapterIndex: 0, title: "",
            paragraphs: [
                SpeechParagraph(id: "p0", text: "第一句内容。", chapterPosition: 0),
                SpeechParagraph(id: "p1", text: "第二句内容。", chapterPosition: 6)
            ]
        )
        controller.start(
            bookName: "书", chapter: chapter, totalChapters: 1,
            selection: .system, engine: sysEngine, provider: { _ in nil }
        )
        #expect(controller.state == .playing)
        #expect(controller.currentIndex == 0)
        // 取消掉首句 item（测试模拟引擎被打断后的推进或当前句取消）
        guard let u = fake.utterances.last else { return }
        fake.isSpeaking = false
        fake.isPaused = false
        sysEngine.speechSynthesizer(AVSpeechSynthesizer(), didCancel: u)
        #expect(controller.state == .paused)
        #expect(controller.currentIndex == 0) // 不跳下一句
        #expect(controller.lastError == nil)

        controller.resume()
        #expect(controller.state == .playing)
        #expect(fake.utterances.last?.speechString == "第一句内容。")
        #expect(fake.utterances.count == 2)
        controller.stop()
    }

    @Test("注入音频会话激活钩子后，起播与恢复都等钩子完成才发声，中途暂停会取消待发任务")
    func controllerGatesSpeechOnAudioSessionActivator() async throws {
        let gateLog = GateLog()
        let stub = StubTTSEngine()
        let controller = ReadAloudController()
        controller.audioSessionActivator = {
            gateLog.begin += 1
            do {
                try await Task.sleep(for: .milliseconds(60))
            } catch {
                return false // 任务被取消：直接返回，不计入完成次数
            }
            gateLog.end += 1
            return gateLog.shouldSucceed
        }

        let chapter = SpeechChapter(
            chapterIndex: 0, title: "",
            paragraphs: [
                SpeechParagraph(id: "p0", text: "第一段正文。", chapterPosition: 0),
                SpeechParagraph(id: "p1", text: "第二段正文。", chapterPosition: 6)
            ]
        )
        controller.start(
            bookName: "书", chapter: chapter, totalChapters: 1,
            selection: .system, engine: stub, provider: { _ in nil }
        )
        // start 返回的瞬间，会话钩子尚未完成 → 引擎还没收到 speak
        #expect(stub.spoken.isEmpty)
        #expect(controller.state == .playing)

        let deadline = Date().addingTimeInterval(2)
        while stub.spoken.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(stub.spoken.count == 1)
        #expect(gateLog.end >= 1)

        // 恢复场景：暂停后 resume 同样等会话激活后再调用引擎 resume
        controller.pause()
        #expect(controller.state == .paused)
        let stubResumeBefore = stub.resumeCount
        controller.resume()
        #expect(stub.resumeCount == stubResumeBefore) // 未立即 resume
        #expect(controller.state == .playing)
        try await Task.sleep(for: .milliseconds(120))
        #expect(stub.resumeCount == stubResumeBefore + 1)

        // 暂停打断等待中的激活：任务被取消，恢复暂停后绝不漏声或补发声
        controller.pause()
        controller.start(
            bookName: "书", chapter: chapter, totalChapters: 1,
            selection: .system, engine: stub, provider: { _ in nil }
        )
        controller.pause()
        try await Task.sleep(for: .milliseconds(120))
        #expect(controller.state == .paused)
        #expect(gateLog.begin > gateLog.end) // 有任务被中途取消未完成
        controller.stop()
    }

    @Test("被打断但未回调 didCancel（底层仍卡 isPaused）时，暂停恢复不用 continueSpeaking，而在新实例按字位续读")
    func interruptedStuckPausedSynthResumesOnFreshInstanceFromSpokenOffset() {
        let box = SynthListBox()
        let engine = SystemTTSEngine(synthesizerFactory: {
            let fake = FakeSynthClient()
            box.items.append(fake)
            return fake
        })
        #expect(box.items.count == 1)
        let first = box.items[0]
        let text = "前半句已经读过了，后半句从这里继续。"
        engine.speak(text, rate: 1.0)
        #expect(first.utterances.count == 1) // 干净未用实例直接复用
        guard let utterance = first.utterances.first else { return }

        // 模拟已经念到「后半句」起点
        let resumeCharOffset = (text as NSString).range(of: "后").location
        engine.speechSynthesizer(AVSpeechSynthesizer(), didStart: utterance)
        engine.speechSynthesizer(AVSpeechSynthesizer(), willSpeakRangeOfSpeechString: NSRange(location: resumeCharOffset, length: 2), utterance: utterance)

        // Apple Music 抢占打断：外部通知先走 pause（硬停），底层处于被抢占状态
        engine.pause()
        #expect(first.stopCount >= 1)
        #expect(first.pauseCount == 0)
        // 模拟部分系统版本中打断结束后合成器异常残留 isPaused = true 的竞态
        first.isPaused = true

        engine.resume()
        #expect(first.continueCount == 0) // 绝不 continueSpeaking
        #expect(box.items.count == 2) // 换了一个全新的底层合成器
        let second = box.items[1]
        #expect(second.utterances.count == 1)
        #expect(second.utterances.first?.speechString == "后半句从这里继续。")
    }

    @Test("音频会话激活返回 false 时控制器落回暂停且不发声，不报假 playing")
    func controllerPausesInsteadOfFakePlayingWhenSessionActivationFails() async throws {
        let stub = StubTTSEngine()
        let controller = ReadAloudController()
        controller.audioSessionActivator = { false }
        let chapter = SpeechChapter(
            chapterIndex: 0, title: "",
            paragraphs: [SpeechParagraph(id: "p0", text: "第一句正文内容。", chapterPosition: 0)]
        )
        controller.start(
            bookName: "书", chapter: chapter, totalChapters: 1,
            selection: .system, engine: stub, provider: { _ in nil }
        )
        let deadline = Date().addingTimeInterval(1)
        while controller.state == .playing, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.state == .paused)
        #expect(stub.spoken.isEmpty)
        #expect(controller.lastError != nil)
    }
}

@MainActor
private final class GateLog {
    var shouldSucceed = true
    var begin = 0
    var end = 0
}

@MainActor
private final class SynthListBox {
    var items: [FakeSynthClient] = []
}
