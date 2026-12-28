import Foundation
import Observation
import LegadoCore

/// 朗读播放状态。
public enum ReadAloudPlaybackState: Sendable, Equatable {
    case idle
    case loading
    case playing
    case paused
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .playing, .paused, .loading: return true
        case .idle, .failed: return false
        }
    }
}

/// 朗读结束原因。
public enum ReadAloudStopReason: Sendable, Equatable {
    case user
    case timer
    case chapterTimer
    case endOfBook
    case error(String)
}

/// 朗读语速档位约束：内部整数档 0–15 对应倍率 0.5x–2.0x，每档 0.1x。
public enum ReadAloudSpeechRate {
    public static let min = 0
    public static let max = 15

    public static func clamp(_ value: Int) -> Int {
        Swift.min(Swift.max(value, min), max)
    }

    /// 整数档位 → 播放倍率（2.0x 对应 15）。
    public static func playbackRate(for rate: Int) -> Double {
        Double(clamp(rate) + 5) / 10.0
    }

    /// 倍率 → HTTP TTS `speakSpeed`（0–15，对齐 Legado `ttsSpeechRate` 变量）。
    public static func speakSpeed(for rate: Double) -> Int {
        clamp(Int((rate * 10 - 5).rounded()))
    }
}

/// 朗读控制器：驱动「句子切分 → 段落队列 → 逐句播放 → 章节推进」全流程。
/// - 状态通过 `Observation` 暴露给界面；高亮观察者驱动阅读页高亮/跟随翻页与 App 层进度落盘。
/// - `ChapterStopTimer` 按自然完成的章节数计时；分钟定时器独立倒计时。
/// - 手动翻页时由调用方 `detachForManualNavigation()` 脱离跟随；重新朗读或回到朗读位置恢复。
@MainActor
@Observable
public final class ReadAloudController {
    // MARK: Public state

    public private(set) var state: ReadAloudPlaybackState = .idle
    public private(set) var bookID: String = ""
    public private(set) var bookName: String = ""
    public private(set) var chapterIndex: Int = 0
    public private(set) var chapterTitle: String = ""
    public private(set) var totalChapters: Int = 0
    public private(set) var items: [SpeechItem] = []
    public private(set) var currentIndex: Int = 0
    public private(set) var highlight: ReadAloudHighlight?
    public private(set) var followState = SpeechFollowState()
    public private(set) var sleepMinutesRemaining: Int?
    public private(set) var chapterStopRemaining: Int = 0
    public private(set) var lastError: String?
    public private(set) var lastStopReason: ReadAloudStopReason?
    public private(set) var speechRate: Int = 5
    public private(set) var engineSelection: ReadAloudEngineSelection = .system

    /// 状态/进度变化通知（App 层用于更新 Now Playing 与控制中心）。
    public var onStateChange: (() -> Void)?
    /// 起播/恢复前激活音频会话的异步钩子（由 App 层系统桥注入；nil 时立即发声，便于纯逻辑单测）。
    public var audioSessionActivator: (@MainActor () async -> Bool)?

    // MARK: Non-observed internals

    @ObservationIgnored private var highlightObservers: [Int: (ReadAloudHighlight?) -> Void] = [:]
    @ObservationIgnored private var nextHighlightObserverToken = 0
    @ObservationIgnored private var engine: (any TTSEngine)?
    @ObservationIgnored private var chapterProvider: (@MainActor (Int) async -> SpeechChapter?)?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var minuteTimerTask: Task<Void, Never>?
    @ObservationIgnored private var chapterStopTimer = ChapterStopTimer()
    @ObservationIgnored private var runToken = 0
    @ObservationIgnored private var pauseDurationMs = 0
    @ObservationIgnored private var pauseTask: Task<Void, Never>?
    @ObservationIgnored private var sessionPrepTask: Task<Void, Never>?

    public init() {}

    /// 注册朗读片段变化观察者，返回用于移除的令牌（阅读器与 App 层进度落盘各自独立订阅）。
    public func addHighlightObserver(_ observer: @escaping (ReadAloudHighlight?) -> Void) -> Int {
        nextHighlightObserverToken += 1
        highlightObservers[nextHighlightObserverToken] = observer
        return nextHighlightObserverToken
    }

    /// 移除朗读片段变化观察者。
    public func removeHighlightObserver(_ token: Int) {
        highlightObservers.removeValue(forKey: token)
    }

    // MARK: Computed

    public var isPlaying: Bool { state == .playing }
    public var isActive: Bool { state.isActive }
    public var isPaused: Bool { state == .paused }
    public var followReadAloudPosition: Bool { followState.followReadAloudPosition }
    public var currentItem: SpeechItem? {
        items.indices.contains(currentIndex) ? items[currentIndex] : nil
    }
    /// 当前倍率（0.5–2.0，对应 `speechRate` 0–15）。
    public var playbackRate: Double { ReadAloudSpeechRate.playbackRate(for: speechRate) }
    public var progressFraction: Double {
        items.isEmpty ? 0 : Double(currentIndex + 1) / Double(items.count)
    }
    /// 面板展示用：当前句文本（截断）。
    public var currentText: String { highlight?.text ?? currentItem?.text ?? "" }
    public var canGoNextItem: Bool { currentIndex + 1 < items.count }
    public var canGoPrevItem: Bool { currentIndex > 0 }
    public var canGoNextParagraph: Bool {
        ParagraphSpeechQueue.adjacentItemStart(items: items, currentIndex: currentIndex, next: true) != nil
    }
    public var canGoPrevParagraph: Bool {
        ParagraphSpeechQueue.adjacentItemStart(items: items, currentIndex: currentIndex, next: false) != nil
    }
    public var canGoPrevChapter: Bool { isActive && chapterIndex > 0 }
    public var canGoNextChapter: Bool { isActive && chapterIndex + 1 < totalChapters }
    public var hasActiveMinuteTimer: Bool { sleepMinutesRemaining != nil }
    public var hasActiveChapterTimer: Bool { chapterStopRemaining > 0 }

    // MARK: Session lifecycle

    /// 开始新的朗读会话（清空定时器、恢复跟随）。
    /// - Parameters:
    ///   - bookName: 书名（Now Playing 展示）。
    ///   - chapter: 起始章节内容（含可选标题段）。
    ///   - totalChapters: 全书章节数（用于自动翻到下一章）。
    ///   - startPosition: 起始字符偏移（可取该位置之后第一个片段；nil 从头开始）。
    ///   - selection: 使用的引擎描述（仅用于记录）。
    ///   - engine: 已创建的引擎实例（系统/HTTP/测试桩）。
    ///   - speechRate: 语速 0–15（0.5x–2.0x，不传沿用当前值）。
    ///   - provider: 章节加载闭包（用于自然播完一章后自动加载下一章）。
    public func start(
        bookName: String,
        bookID: String = "",
        chapter: SpeechChapter,
        totalChapters: Int,
        startPosition: Int? = nil,
        selection: ReadAloudEngineSelection,
        engine: any TTSEngine,
        speechRate: Int? = nil,
        provider: @escaping @MainActor (Int) async -> SpeechChapter?
    ) {
        stopInternal(resetState: true)
        runToken += 1
        self.bookName = bookName
        self.bookID = bookID
        self.totalChapters = max(1, totalChapters)
        self.engineSelection = selection
        if let speechRate {
            self.speechRate = ReadAloudSpeechRate.clamp(speechRate)
        }
        self.chapterProvider = provider
        self.engine = engine
        engine.onEvent = { [weak self] event in
            self?.handleEngineEvent(event)
        }
        followState.restoreForNewSpeechSession()
        lastError = nil
        lastStopReason = nil
        pauseDurationMs = selection.http?.pauseDuration.map(normalizeHttpTtsPauseDuration) ?? 0
        configureChapter(chapter, startPosition: startPosition)
        guard !items.isEmpty else {
            finish(reason: .error("本章没有可朗读的内容"), state: .failed("本章没有可朗读的内容"))
            return
        }
        state = .playing
        updateHighlight()
        notifyState()
        speakCurrent()
    }

    /// 切换朗读引擎（播放中保持当前句重新朗读；暂停中仅替换引擎，恢复时用新引擎）。
    public func switchEngine(selection: ReadAloudEngineSelection, engine: any TTSEngine) {
        engineSelection = selection
        pauseDurationMs = selection.http?.pauseDuration.map(normalizeHttpTtsPauseDuration) ?? 0
        guard state.isActive else {
            self.engine = engine
            engine.onEvent = { [weak self] event in self?.handleEngineEvent(event) }
            notifyState()
            return
        }
        self.engine?.onEvent = nil
        self.engine?.stop()
        let wasPlaying = state == .playing || state == .loading
        self.engine = engine
        engine.onEvent = { [weak self] event in
            self?.handleEngineEvent(event)
        }
        if wasPlaying, currentItem != nil {
            state = .playing
            notifyState()
            speakCurrent()
        } else {
            notifyState()
        }
    }

    // MARK: Transport controls

    public func pause() {
        guard state == .playing || state == .loading else { return }
        sessionPrepTask?.cancel()
        sessionPrepTask = nil
        engine?.pause()
        state = .paused
        notifyState()
    }

    public func resume() {
        guard state == .paused else { return }
        state = .playing
        lastError = nil
        if let activator = audioSessionActivator {
            notifyState()
            sessionPrepTask?.cancel()
            let token = runToken
            sessionPrepTask = Task { [weak self] in
                let activated = await activator()
                guard let self, !Task.isCancelled, self.runToken == token, self.state == .playing, let engine = self.engine else { return }
                guard activated else {
                    // 会话被其他音频 App 独占激活失败：落回暂停而不是无声假播放。
                    self.handleSessionActivationFailure()
                    return
                }
                engine.resume()
            }
        } else {
            engine?.resume()
            notifyState()
        }
    }

    public func togglePlayPause() {
        if state == .playing || state == .loading {
            pause()
        } else if state == .paused {
            resume()
        }
    }

    public func stop() {
        finish(reason: .user, state: .idle)
    }

    /// 下一句：末尾时返回 false（不自动跨章，自然播完才跨章）。
    @discardableResult
    public func nextSentence() -> Bool {
        guard items.indices.contains(currentIndex + 1) else { return false }
        seek(to: currentIndex + 1)
        return true
    }

    /// 上一句：第一句时返回 false。
    @discardableResult
    public func previousSentence() -> Bool {
        guard currentIndex > 0 else { return false }
        seek(to: currentIndex - 1)
        return true
    }

    /// 下一段：跳到下一个显示段落的第一个分片。
    @discardableResult
    public func nextParagraph() -> Bool {
        guard let index = ParagraphSpeechQueue.adjacentItemStart(items: items, currentIndex: currentIndex, next: true) else {
            return false
        }
        seek(to: index)
        return true
    }

    /// 上一段：跳到上一个显示段落的第一个分片。
    @discardableResult
    public func previousParagraph() -> Bool {
        guard let index = ParagraphSpeechQueue.adjacentItemStart(items: items, currentIndex: currentIndex, next: false) else {
            return false
        }
        seek(to: index)
        return true
    }

    /// 上一章：切到上一章开头朗读（暂停中手动切章也立即续播，与跳句一致）。首章返回 false。
    @discardableResult
    public func previousChapter() -> Bool {
        guard canGoPrevChapter else { return false }
        startChapter(at: chapterIndex - 1)
        return true
    }

    /// 下一章：切到下一章开头朗读（暂停中手动切章也立即续播）。最后一章返回 false。
    @discardableResult
    public func nextChapter() -> Bool {
        guard canGoNextChapter else { return false }
        startChapter(at: chapterIndex + 1)
        return true
    }

    /// 手动跨章：立即停旧章发声并经 `chapterProvider` 加载目标章，从头开始播放。
    private func startChapter(at target: Int) {
        guard let provider = chapterProvider else { return }
        let token = runToken
        pauseTask?.cancel()
        pauseTask = nil
        engine?.stop()
        playbackTask?.cancel()
        state = .loading
        notifyState()
        playbackTask = Task { [weak self] in
            guard let self else { return }
            let loaded = await provider(target)
            guard !Task.isCancelled, self.runToken == token else { return }
            guard let loaded else {
                self.finish(reason: .error("章节加载失败"), state: .failed("章节加载失败"))
                return
            }
            self.configureChapter(loaded, startPosition: nil)
            guard !self.items.isEmpty else {
                self.finish(reason: .error("目标章节没有可朗读的内容"), state: .failed("目标章节没有可朗读的内容"))
                return
            }
            self.state = .playing
            self.updateHighlight()
            self.notifyState()
            self.speakCurrent()
        }
    }

    /// 定位到章节内指定字符偏移（取包含或位于其后的第一个片段）。
    @discardableResult
    public func seekToPosition(_ position: Int) -> Bool {
        guard !items.isEmpty else { return false }
        let target = max(0, position)
        if let index = items.firstIndex(where: { $0.canonicalPosition + $0.utf16Length > target }) {
            seek(to: index)
            return true
        }
        seek(to: items.count - 1)
        return true
    }

    /// 语速调整（0–15，每级 0.1 倍，0.5–2.0x 对应 0–15）；播放中系统引擎会按新语速重读当前句。
    public func setSpeechRate(_ value: Int) {
        let clamped = ReadAloudSpeechRate.clamp(value)
        guard clamped != speechRate else { return }
        speechRate = clamped
        if state == .playing, currentItem != nil {
            speakCurrent()
        }
        notifyState()
    }

    // MARK: Timers

    /// 按章节数停止：0 关闭；自然完成一章消耗一次，用尽后停止。
    public func setChapterStop(count: Int) {
        chapterStopRemaining = chapterStopTimer.set(count)
        notifyState()
    }

    /// 按「剩余章节」停止：从当前章算起到本书最后一章。
    public func stopAfterRemainingChapters() {
        let remaining = max(1, totalChapters - chapterIndex)
        setChapterStop(count: remaining)
    }

    /// 分钟定时器：0/nil 关闭；到点停止朗读。
    public func startMinuteTimer(minutes: Int) {
        minuteTimerTask?.cancel()
        minuteTimerTask = nil
        guard minutes > 0 else {
            sleepMinutesRemaining = nil
            notifyState()
            return
        }
        let capped = min(minutes, 180)
        sleepMinutesRemaining = capped
        notifyState()
        minuteTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                guard let self else { return }
                self.handleMinuteTick()
                if self.sleepMinutesRemaining == nil { return }
            }
        }
    }

    /// 供定时任务与测试调用：消耗一分钟，到 0 时停止。
    func handleMinuteTick() {
        guard let remaining = sleepMinutesRemaining, remaining > 0 else { return }
        let next = remaining - 1
        sleepMinutesRemaining = next
        if next == 0 {
            finish(reason: .timer, state: .idle)
        } else {
            notifyState()
        }
    }

    public func clearTimers() {
        minuteTimerTask?.cancel()
        minuteTimerTask = nil
        sleepMinutesRemaining = nil
        chapterStopTimer.clear()
        chapterStopRemaining = 0
        notifyState()
    }

    // MARK: Follow state

    /// 用户手动翻页/跳转/切章：脱离朗读位置跟随（不打断后台朗读）。
    public func detachForManualNavigation() {
        guard followState.followReadAloudPosition else { return }
        followState.detachForManualNavigation()
        notifyState()
    }

    /// 快捷条「回到朗读位置」/ 重启会话。
    public func restoreFollow() {
        guard !followState.followReadAloudPosition else { return }
        followState.restoreFollow()
        notifyState()
    }

    // MARK: Engine events

    private func handleEngineEvent(_ event: TTSEngineEvent) {
        switch event {
        case .started:
            if state == .loading {
                state = .playing
                notifyState()
            }
        case .finished:
            handleItemFinished()
        case .failed(let message):
            handleItemFailed(message)
        case .interrupted:
            // 底层被系统取消而非自然完成：停在当前句并转为暂停，绝不继续显示假「朗读中」。
            guard state == .playing || state == .loading else { return }
            sessionPrepTask?.cancel()
            sessionPrepTask = nil
            state = .paused
            notifyState()
        }
    }

    private func handleItemFinished() {
        guard state == .playing || state == .loading else { return }
        lastError = nil
        guard currentIndex + 1 < items.count else {
            chapterDidComplete()
            return
        }
        let current = items[currentIndex]
        let next = items[currentIndex + 1]
        let shouldPause = engineSelection.http != nil
            && shouldInsertParagraphPause(
                currentItemID: current.itemID, nextItemID: next.itemID, durationMs: pauseDurationMs
            )
        currentIndex += 1
        lastError = nil
        updateHighlight()
        state = .playing
        notifyState()
        if shouldPause {
            let token = runToken
            let delay = pauseDurationMs
            pauseTask?.cancel()
            pauseTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, self.runToken == token, self.state == .playing else { return }
                self.speakCurrent()
            }
        } else {
            speakCurrent()
        }
    }

    /// 某句失败时记录错误并自动尝试下一句（对齐「失败自动重试下一段」的队列语义）。
    private func handleItemFailed(_ message: String) {
        guard state == .playing || state == .loading || state == .paused else { return }
        lastError = message
        if currentIndex + 1 < items.count {
            currentIndex += 1
            state = .playing
            updateHighlight()
            notifyState()
            speakCurrent()
        } else {
            chapterDidComplete(forceFinish: true)
        }
    }

    /// 自然播完一整章：先消耗章节停止计数，再自动加载下一章继续。
    private func chapterDidComplete(forceFinish: Bool = false) {
        if !forceFinish, let result = chapterStopTimer.onChapterCompleted() {
            chapterStopRemaining = result.remaining
            if result.shouldStop {
                finish(reason: .chapterTimer, state: .idle)
                return
            }
        }
        guard chapterIndex + 1 < totalChapters, let provider = chapterProvider else {
            finish(reason: lastError == nil ? .endOfBook : .error(lastError ?? ""), state: lastError == nil ? .idle : .failed(lastError ?? "朗读失败"))
            return
        }
        let nextChapter = chapterIndex + 1
        let token = runToken
        state = .loading
        notifyState()
        playbackTask?.cancel()
        playbackTask = Task { [weak self] in
            guard let self else { return }
            let loaded = await provider(nextChapter)
            guard self.runToken == token else { return }
            guard let loaded else {
                self.finish(reason: .error("下一章加载失败"), state: .failed("下一章加载失败"))
                return
            }
            self.configureChapter(loaded, startPosition: nil)
            guard !self.items.isEmpty else {
                self.finish(reason: .error("下一章没有可朗读的内容"), state: .failed("下一章没有可朗读的内容"))
                return
            }
            if self.state == .paused {
                self.updateHighlight()
                self.notifyState()
            } else {
                self.state = .playing
                self.updateHighlight()
                self.notifyState()
                self.speakCurrent()
            }
        }
    }

    // MARK: Internals

    private func configureChapter(_ chapter: SpeechChapter, startPosition: Int?) {
        chapterIndex = chapter.chapterIndex
        chapterTitle = chapter.title
        items = ParagraphSpeechQueue.build(
            items: chapter.paragraphs, maxInputLength: SpeechChunk.defaultMaxInputLength
        )
        if let startPosition, !items.isEmpty {
            if let index = items.firstIndex(where: { $0.canonicalPosition + $0.utf16Length > startPosition }) {
                if let trimmed = ParagraphSpeechQueue.slicingStart(items[index], atChapterOffset: startPosition) {
                    // 页首在段中时只裁掉段首前缀，使朗读与高亮起点都落在页首，避免高亮把页码拉回上一页。
                    items[index] = trimmed
                    currentIndex = index
                } else {
                    // 页首落在该段末尾的标点/空白上，跳过已读完部分后顺延到下一条完整 item。
                    currentIndex = min(index + 1, items.count - 1)
                }
            } else {
                currentIndex = items.count - 1
            }
        } else {
            currentIndex = 0
        }
        pauseTask?.cancel()
        pauseTask = nil
    }

    private func seek(to index: Int) {
        guard items.indices.contains(index) else { return }
        pauseTask?.cancel()
        pauseTask = nil
        currentIndex = index
        lastError = nil
        state = .playing
        updateHighlight()
        notifyState()
        speakCurrent()
    }

    private func speakCurrent() {
        guard let item = currentItem, let engine else { return }
        state = .playing
        if let activator = audioSessionActivator {
            // 等待音频会话在后台串行队列真正 setActive(true) 后再起播，避免会话未激活时发声被吞或秒断。
            sessionPrepTask?.cancel()
            let token = runToken
            let index = currentIndex
            sessionPrepTask = Task { [weak self] in
                let activated = await activator()
                guard let self, !Task.isCancelled, self.runToken == token,
                      self.currentIndex == index, self.state == .playing, let engine = self.engine else { return }
                guard activated else {
                    self.handleSessionActivationFailure()
                    return
                }
                self.speakNow(item, with: engine)
            }
        } else {
            speakNow(item, with: engine)
        }
    }

    private func handleSessionActivationFailure() {
        state = .paused
        lastError = "音频会话被其他应用占用，请稍后重试"
        notifyState()
    }

    private func speakNow(_ item: SpeechItem, with engine: any TTSEngine) {
        engine.speak(item.text, rate: playbackRate)
        if currentIndex + 1 < items.count, let httpEngine = engine as? HTTPTTSEngine {
            httpEngine.prefetch(items[currentIndex + 1].text, rate: playbackRate)
        }
    }

    private func updateHighlight() {
        let next: ReadAloudHighlight?
        if let item = currentItem {
            next = ReadAloudHighlight(
                chapterIndex: chapterIndex,
                position: item.canonicalPosition,
                length: item.utf16Length,
                text: item.text,
                itemID: item.itemID,
                isTitle: item.isTitle
            )
        } else {
            next = nil
        }
        if next != highlight {
            highlight = next
            notifyHighlightChange(next)
        }
    }

    private func notifyHighlightChange(_ next: ReadAloudHighlight?) {
        for observer in highlightObservers.values { observer(next) }
    }

    private func notifyState() {
        onStateChange?()
    }

    private func finish(reason: ReadAloudStopReason, state finalState: ReadAloudPlaybackState) {
        stopInternal(resetState: true)
        state = finalState
        lastStopReason = reason
        if case .error(let message) = reason {
            lastError = message
        }
        notifyState()
    }

    /// 停止引擎与所有任务并清空队列状态（保留语速与引擎选择）。
    private func stopInternal(resetState: Bool) {
        runToken += 1
        engine?.onEvent = nil
        engine?.stop()
        engine = nil
        playbackTask?.cancel()
        playbackTask = nil
        pauseTask?.cancel()
        pauseTask = nil
        sessionPrepTask?.cancel()
        sessionPrepTask = nil
        minuteTimerTask?.cancel()
        minuteTimerTask = nil
        chapterStopTimer.clear()
        chapterStopRemaining = 0
        sleepMinutesRemaining = nil
        if resetState {
            items = []
            currentIndex = 0
            chapterProvider = nil
            if highlight != nil {
                highlight = nil
                notifyHighlightChange(nil)
            }
            state = .idle
        }
    }
}

private extension ReadAloudEngineSelection {
    var http: HttpTTS? {
        if case .http(let engine) = self { return engine }
        return nil
    }
}
