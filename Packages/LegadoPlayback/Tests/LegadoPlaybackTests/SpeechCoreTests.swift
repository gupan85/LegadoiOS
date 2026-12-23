import Testing
import Foundation
@testable import LegadoPlayback
import LegadoCore

// MARK: - 句子切分与段落队列

@Suite("朗读切分、段落队列与预取")
struct SpeechChunkAndQueueTests {

    @Test("短段落保持完整，超长输入无损切分且不劈开代理对")
    func paragraphStaysWholeAndOversizedInputLosesNoCharacters() {
        let short = "跨页也要完整读养老院，不能按页面切开。"
        #expect(SpeechChunk.end(in: short, start: 0, limit: 4000) == (short as NSString).length)

        let text = String(repeating: "甲", count: 3999) + "😀" + String(repeating: "长段落没有空格", count: 900) + "。下一句继续。"
        let ns = text as NSString
        var start = 0
        var chunks: [String] = []
        while start < ns.length {
            let end = SpeechChunk.end(in: text, start: start, limit: 4000)
            #expect(end > start && end - start <= 4000)
            chunks.append(ns.substring(with: NSRange(location: start, length: end - start)))
            start = end
        }
        #expect(chunks.joined() == text)
        #expect(!chunks.contains { chunk in
            guard let first = chunk.utf16.first, let last = chunk.utf16.last else { return false }
            return (0xDC00...0xDFFF).contains(first) || (0xD800...0xDBFF).contains(last)
        })
        #expect(chunks.first?.utf16.count == 3999)
    }

    @Test("必须切分时优先取已有句子/单词边界")
    func requiredSplitPrefersExistingSentenceOrWordBoundary() {
        #expect(SpeechChunk.end(in: "hello world", start: 0, limit: 8) == 6)
        #expect(SpeechChunk.end(in: "第一句。下一句还没读完", start: 0, limit: 7) == 4)
    }

    @Test("不可朗读文本判定与整段清洗")
    func silentTextHandling() {
        #expect(SpeechChunk.isSilent(" 。！？…… "))
        #expect(!SpeechChunk.isSilent("的是"))
        #expect(SpeechChunk.stripNonSpeech("。。。") == "")
        #expect(SpeechChunk.stripNonSpeech("你好。") == "你好。")
    }

    @Test("混合内容保留显示项顺序与规范偏移")
    func mixedContentRetainsOrderAndOffsets() {
        let before = SpeechParagraph(id: "before", text: "图前文字", chapterPosition: 100)
        let image = SpeechParagraph(id: "image", text: "", chapterPosition: 104, isImage: true)
        let after = SpeechParagraph(id: "after", text: "图后文字", chapterPosition: 117)
        let queue = ParagraphSpeechQueue.build(items: [before, image, after], maxInputLength: Int.max)
        #expect(queue.map(\.itemID) == ["before", "after"])
        #expect(queue.map(\.canonicalPosition) == [100, 117])
    }

    @Test("超长段落优先按句切分并保留同一显示项")
    func chunksPreferSentenceEndAndRetainDisplayItem() {
        let item = SpeechParagraph(id: "long", text: "第一句。第二句很长很长很长。", chapterPosition: 50)
        let queue = ParagraphSpeechQueue.build(items: [item], maxInputLength: 7)
        #expect(queue.first?.text == "第一句。")
        #expect(queue.map(\.text).joined() == item.text)
        #expect(queue.allSatisfy { $0.text.utf16.count <= 7 && $0.itemID == "long" })
        #expect(queue.map(\.canonicalPosition) == [50, 54, 61])
    }

    @Test("切分不劈开代理对")
    func chunksNeverSplitSurrogatePairs() {
        let item = SpeechParagraph(id: "emoji", text: "甲😀乙😀丙", chapterPosition: 0)
        let queue = ParagraphSpeechQueue.build(items: [item], maxInputLength: 2)
        #expect(queue.map(\.text).joined() == item.text)
        #expect(queue.allSatisfy { $0.text.utf16.count <= 2 })
        #expect(!queue.contains { item in
            guard let first = item.text.utf16.first, let last = item.text.utf16.last else { return false }
            return (0xD800...0xDBFF).contains(last) || (0xDC00...0xDFFF).contains(first)
        })
    }

    @Test("图片、空白与纯标点分片不留下未朗读尾巴")
    func imagesAndPunctuationDoNotLeaveUnspokenTail() {
        let tail = SpeechParagraph(id: "tail", text: "正文。。。。。。。。", chapterPosition: 0)
        let queue = ParagraphSpeechQueue.build(items: [
            SpeechParagraph(id: "blank", text: "  ", chapterPosition: 0),
            SpeechParagraph(id: "symbols", text: "！！", chapterPosition: 2),
            tail
        ], maxInputLength: 4)
        #expect(queue.map(\.itemID) == ["tail"])
        #expect(queue.first?.text == "正文。。")
    }

    @Test("预取只统计可读显示段落并保持标题与混合内容顺序")
    func prefetchCountsReadableItemsAndKeepsOrder() {
        let title = SpeechParagraph(id: "title", text: "下一章标题", chapterPosition: 0, isTitle: true)
        let before = SpeechParagraph(id: "before", text: "图前文字", chapterPosition: 7)
        let after = SpeechParagraph(id: "after", text: "图后文字", chapterPosition: 29)
        let items = [
            title,
            SpeechParagraph(id: "blank", text: "  ", chapterPosition: 5),
            SpeechParagraph(id: "punctuation", text: "……！！！", chapterPosition: 5),
            before,
            SpeechParagraph(id: "image", text: "图片说明", chapterPosition: 11, isImage: true),
            after,
            SpeechParagraph(id: "excluded", text: "不在预下载范围内", chapterPosition: 33)
        ]
        let queue = ParagraphSpeechQueue.buildPrefetch(items: items, maxInputLength: 4, itemLimit: 3)
        #expect(queue.map(\.itemID).distinct() == ["title", "before", "after"])
        #expect(queue == ParagraphSpeechQueue.build(items: [title, before, after], maxInputLength: 4))
        #expect(queue.last?.text == "图后文字")
        #expect(queue.last?.canonicalPosition == 29)
    }

    @Test("预取保留第十个长段的全部切分而不包含第十一段")
    func prefetchRetainsAllChunksOfTenthItem() {
        let firstNine = (1...9).map { SpeechParagraph(id: "item\($0)", text: "第\($0)段正文", chapterPosition: $0 * 10) }
        let tenth = SpeechParagraph(id: "long", text: String(repeating: "长段正文", count: 15), chapterPosition: 100)
        let eleventh = SpeechParagraph(id: "eleventh", text: "下一段正文", chapterPosition: 200)
        let queue = ParagraphSpeechQueue.buildPrefetch(items: firstNine + [tenth, eleventh], maxInputLength: 4)
        #expect(queue.map(\.itemID).distinct().count == 10)
        #expect(!queue.contains { $0.itemID == "eleventh" })
        let longChunks = queue.filter { $0.itemID == "long" }
        #expect(longChunks.count > 10)
        #expect(longChunks.map(\.text).joined() == tenth.text)
        #expect(queue == ParagraphSpeechQueue.build(items: firstNine + [tenth], maxInputLength: 4))
    }

    @Test("短章预取与正常播放队列一致（含句子与代理对边界）")
    func prefetchMatchesPlaybackForShortChapter() {
        let items = [
            SpeechParagraph(id: "title", text: "短章标题", chapterPosition: 0, isTitle: true),
            SpeechParagraph(id: "body", text: "第一句。甲😀乙😀丙。第二句正文。", chapterPosition: 10),
            SpeechParagraph(id: "silent", text: "。。。", chapterPosition: 30),
            SpeechParagraph(id: "image", text: "", chapterPosition: 33, isImage: true)
        ]
        #expect(ParagraphSpeechQueue.buildPrefetch(items: items, maxInputLength: 7)
            == ParagraphSpeechQueue.build(items: items, maxInputLength: 7))
    }

    @Test("相邻段跳转跳过中间分片并从整段开头开始")
    func adjacentNavigationSkipsChunksAndStartsAtItemHead() {
        let items = [
            SpeechParagraph(id: "first", text: String(repeating: "甲段正文", count: 4), chapterPosition: 0),
            SpeechParagraph(id: "image", text: "", chapterPosition: 20, isImage: true),
            SpeechParagraph(id: "second", text: String(repeating: "乙段正文", count: 4), chapterPosition: 30),
            SpeechParagraph(id: "third", text: "丙段正文", chapterPosition: 60)
        ]
        let queue = ParagraphSpeechQueue.build(items: items, maxInputLength: 4)
        let middleOfSecond = queue.firstIndex { $0.itemID == "second" }! + 2
        let previous = ParagraphSpeechQueue.adjacentItemStart(items: queue, currentIndex: middleOfSecond, next: false)
        let next = ParagraphSpeechQueue.adjacentItemStart(items: queue, currentIndex: middleOfSecond, next: true)
        #expect(previous == 0)
        #expect(queue[previous!].itemID == "first")
        #expect(queue[previous!].textStart == 0)
        #expect(queue[next!].itemID == "third")
        #expect(queue[next!].textStart == 0)
        #expect(ParagraphSpeechQueue.adjacentItemStart(items: queue, currentIndex: 0, next: false) == nil)
        #expect(ParagraphSpeechQueue.adjacentItemStart(items: queue, currentIndex: queue.count - 1, next: true) == nil)
    }

    @Test("预取零上限与无朗读内容章节返回空队列")
    func prefetchZeroLimitAndUnreadableChapter() {
        #expect(ParagraphSpeechQueue.buildPrefetch(
            items: [SpeechParagraph(id: "body", text: "正文", chapterPosition: 0)],
            maxInputLength: 4, itemLimit: 0
        ).isEmpty)
        #expect(ParagraphSpeechQueue.buildPrefetch(items: [
            SpeechParagraph(id: "symbols", text: "。。。", chapterPosition: 0),
            SpeechParagraph(id: "image", text: "", chapterPosition: 4, isImage: true)
        ], maxInputLength: 4).isEmpty)
        #expect(ParagraphSpeechQueue.adjacentItemStart(items: [], currentIndex: 0, next: true) == nil)
    }
}

private extension Array where Element == String {
    func distinct() -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for element in self where seen.insert(element).inserted { out.append(element) }
        return out
    }
}

// MARK: - 预取状态 / 定时器 / 跟随状态 / 停顿与跳过策略

@Suite("预取状态、章节定时与朗读策略")
struct SpeechTimersAndPolicyTests {

    @Test("预取状态机每个目标只允许一次尝试且加载互斥")
    func prefetchStateOneAttemptPerTarget() {
        var state = ParagraphPrefetchState<String>()
        state.arm("ch2")
        #expect(state.isPending("ch2"))
        #expect(!state.isPending("ch3"))
        let wrongLoad = state.claimLoad("ch3")
        #expect(!wrongLoad)
        let firstLoad = state.claimLoad("ch2")
        #expect(firstLoad)
        let secondLoad = state.claimLoad("ch2")
        #expect(!secondLoad)
        let firstAttempt = state.claimAttempt("ch2")   // 第一次尝试允许
        #expect(firstAttempt)
        let secondAttempt = state.claimAttempt("ch2")  // 第二次不允许
        #expect(!secondAttempt)
        #expect(!state.isPending("ch2"))
        state.arm("ch3")
        #expect(state.isPending("ch3"))
        let thirdAttempt = state.claimAttempt("ch3")
        #expect(thirdAttempt)
        state.clear()
        #expect(!state.isPending("ch3"))
        let clearedAttempt = state.claimAttempt("ch3")
        #expect(!clearedAttempt)
    }

    @Test("章节停止计数有上限并在归零时触发停止")
    func chapterStopTimerBoundedAndCompletesAtZero() {
        var timer = ChapterStopTimer(initialCount: Int.max)
        #expect(timer.remaining == MAX_CHAPTER_STOP_COUNT)
        for _ in 0..<(MAX_CHAPTER_STOP_COUNT - 1) {
            let result = timer.onChapterCompleted()
            #expect(result?.shouldStop == false)
        }
        let final = timer.onChapterCompleted()
        #expect(final?.shouldStop == true)
        #expect(final?.remaining == 0)
        let afterExhausted = timer.onChapterCompleted()
        #expect(afterExhausted == nil)
    }

    @Test("非正计数关闭章节定时")
    func chapterStopTimerNonPositiveDisables() {
        var timer = ChapterStopTimer(initialCount: -1)
        #expect(timer.remaining == 0)
        let noneResult = timer.onChapterCompleted()
        #expect(noneResult == nil)
    }

    @Test("通知栏定时递增保持激活模式并遵循空闲偏好")
    func sleepTimerIncrementRules() {
        #expect(nextSleepTimerIncrement(timeMinute: 20, chapterToStop: 0, preferChapter: true)
            == SleepTimerIncrement(minute: 30))
        #expect(nextSleepTimerIncrement(timeMinute: 0, chapterToStop: 2, preferChapter: false)
            == SleepTimerIncrement(chapter: 3))
        #expect(nextSleepTimerIncrement(timeMinute: 0, chapterToStop: 0, preferChapter: true)
            == SleepTimerIncrement(chapter: 1))
        #expect(nextSleepTimerIncrement(timeMinute: 0, chapterToStop: 0, preferChapter: false)
            == SleepTimerIncrement(minute: 10))
        #expect(nextSleepTimerIncrement(timeMinute: 180, chapterToStop: 0, preferChapter: false)
            == SleepTimerIncrement())
        #expect(nextSleepTimerIncrement(timeMinute: 0, chapterToStop: MAX_CHAPTER_STOP_COUNT, preferChapter: false)
            == SleepTimerIncrement(chapter: MAX_CHAPTER_STOP_COUNT))
    }

    @Test("朗读跟随可脱离并在新会话恢复")
    func followStateDetachAndRestore() {
        var state = SpeechFollowState()
        #expect(state.followReadAloudPosition)
        #expect(state.shouldSyncSpeechNavigation)
        state.detachForManualNavigation()
        #expect(!state.followReadAloudPosition)
        #expect(!state.shouldSyncSpeechNavigation)
        state.restoreForNewSpeechSession()
        #expect(state.followReadAloudPosition)
        #expect(state.shouldSyncSpeechNavigation)
        state.detachForManualNavigation()
        state.restoreFollow()
        #expect(state.followReadAloudPosition)
    }

    @Test("HTTP TTS 段落间隔限制在安全范围且只插在段落之间")
    func httpTtsPauseRules() {
        #expect(normalizeHttpTtsPauseDuration(-1) == 0)
        #expect(normalizeHttpTtsPauseDuration(500) == 500)
        #expect(normalizeHttpTtsPauseDuration(Int.max) == MAX_HTTP_TTS_PAUSE_MS)
        #expect(!shouldInsertParagraphPause(currentItemID: "p1", nextItemID: "p1", durationMs: 300))
        #expect(shouldInsertParagraphPause(currentItemID: "p1", nextItemID: "p2", durationMs: 300))
        #expect(!shouldInsertParagraphPause(currentItemID: "p1", nextItemID: "p2", durationMs: 0))
        #expect(!shouldInsertParagraphPause(currentItemID: "p1", nextItemID: nil, durationMs: 300))
        #expect(!shouldInsertParagraphPause(currentItemID: "p1", nextItemID: "p2", durationMs: -50))
    }

    @Test("手动翻页跟随策略：仅运行中、手动、开启且当前跟随时重读")
    func manualPagePolicy() {
        #expect(ReadAloudManualPagePolicy.shouldRestartFromVisiblePage(
            isReadAloudRunning: true, speechDrivenNavigation: false,
            followManualPageTurns: true, followingReadAloudPosition: true
        ))
        #expect(!ReadAloudManualPagePolicy.shouldRestartFromVisiblePage(
            isReadAloudRunning: true, speechDrivenNavigation: false,
            followManualPageTurns: false, followingReadAloudPosition: true
        ))
        #expect(!ReadAloudManualPagePolicy.shouldRestartFromVisiblePage(
            isReadAloudRunning: true, speechDrivenNavigation: true,
            followManualPageTurns: true, followingReadAloudPosition: true
        ))
        #expect(!ReadAloudManualPagePolicy.shouldRestartFromVisiblePage(
            isReadAloudRunning: false, speechDrivenNavigation: false,
            followManualPageTurns: true, followingReadAloudPosition: true
        ))
        #expect(!ReadAloudManualPagePolicy.shouldRestartFromVisiblePage(
            isReadAloudRunning: true, speechDrivenNavigation: false,
            followManualPageTurns: true, followingReadAloudPosition: false
        ))
    }

    @Test("跳过片头片尾窗口保证剩余至少 5 秒")
    func audioSkipWindowRules() {
        #expect(resolveAudioSkipWindow(durationMs: 0, introSeconds: 5, outroSeconds: 10) == nil)
        #expect(resolveAudioSkipWindow(durationMs: 60_000, introSeconds: 5, outroSeconds: 10)
            == AudioSkipWindow(introEndMs: 5_000, outroStartMs: 50_000))
        // 总时长不足 intro + outro + 5 秒时不返回窗口
        #expect(resolveAudioSkipWindow(durationMs: 20_000, introSeconds: 5, outroSeconds: 10) == nil)
        #expect(resolveAudioSkipWindow(durationMs: 20_001, introSeconds: 5, outroSeconds: 10)
            == AudioSkipWindow(introEndMs: 5_000, outroStartMs: 10_001))
        #expect(resolveAudioSkipWindow(durationMs: 30_000, introSeconds: -3, outroSeconds: 0)
            == AudioSkipWindow(introEndMs: 0, outroStartMs: 30_000))
    }
}
