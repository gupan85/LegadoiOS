import Foundation

// MARK: - 章节停止定时器（对齐 Android ChapterStopTimer）

public let MAX_CHAPTER_STOP_COUNT = 99

public struct ChapterStopResult: Sendable, Equatable {
    public let remaining: Int
    public let shouldStop: Bool

    public init(remaining: Int, shouldStop: Bool) {
        self.remaining = remaining
        self.shouldStop = shouldStop
    }
}

public struct SleepTimerIncrement: Sendable, Equatable {
    public var minute: Int
    public var chapter: Int

    public init(minute: Int = 0, chapter: Int = 0) {
        self.minute = minute
        self.chapter = chapter
    }
}

public func normalizeChapterStopCount(_ count: Int) -> Int {
    min(max(0, count), MAX_CHAPTER_STOP_COUNT)
}

/// 通知栏/对话框的定时器递增规则（对齐 Android `nextSleepTimerIncrement`）。
public func nextSleepTimerIncrement(
    timeMinute: Int,
    chapterToStop: Int,
    preferChapter: Bool
) -> SleepTimerIncrement {
    let minute = min(max(0, timeMinute), 180)
    let chapter = normalizeChapterStopCount(chapterToStop)
    if chapter > 0 {
        return SleepTimerIncrement(chapter: min(chapter + 1, MAX_CHAPTER_STOP_COUNT))
    }
    if minute == 0 && preferChapter {
        return SleepTimerIncrement(chapter: 1)
    }
    if minute == 180 {
        return SleepTimerIncrement()
    }
    return SleepTimerIncrement(minute: min(minute + 10, 180))
}

/// 按章节数停止的计数器：每次自然完成一章消耗一次；为 0 或已用尽时不触发。
public struct ChapterStopTimer: Sendable {
    public private(set) var remaining: Int

    public init(initialCount: Int = 0) {
        remaining = normalizeChapterStopCount(initialCount)
    }

    @discardableResult
    public mutating func set(_ count: Int) -> Int {
        remaining = normalizeChapterStopCount(count)
        return remaining
    }

    public mutating func clear() {
        remaining = 0
    }

    /// 章节完成时调用；`remaining` 为 0 时返回 nil。
    public mutating func onChapterCompleted() -> ChapterStopResult? {
        guard remaining > 0 else { return nil }
        remaining -= 1
        return ChapterStopResult(remaining: remaining, shouldStop: remaining == 0)
    }
}

// MARK: - 朗读跟随状态（对齐 Android SpeechFollowState）

/// 朗读位置与当前页解耦：手动翻页/跳章后脱离朗读位置，启动新朗读会话或回到朗读位置时恢复跟随。
public struct SpeechFollowState: Sendable, Equatable {
    public private(set) var followReadAloudPosition: Bool = true

    public init() {}

    public var shouldSyncSpeechNavigation: Bool { followReadAloudPosition }

    /// 用户手动翻页/跳转/切换章节时调用：暂停自动跟随（不打断朗读）。
    public mutating func detachForManualNavigation() {
        followReadAloudPosition = false
    }

    /// 启动新的朗读会话（重新点朗读/从当前页朗读）时恢复跟随。
    public mutating func restoreForNewSpeechSession() {
        followReadAloudPosition = true
    }

    /// 快捷条「回到朗读位置」。
    public mutating func restoreFollow() {
        followReadAloudPosition = true
    }
}

// MARK: - HTTP TTS 段落间隔（对齐 Android HttpTtsPause 规则）

public let MAX_HTTP_TTS_PAUSE_MS = 10_000

public func normalizeHttpTtsPauseDuration(_ durationMs: Int) -> Int {
    min(max(0, durationMs), MAX_HTTP_TTS_PAUSE_MS)
}

/// 只在相邻显示段落之间插入停顿；同一段落的分片之间不插入。
public func shouldInsertParagraphPause(
    currentItemID: String,
    nextItemID: String?,
    durationMs: Int
) -> Bool {
    guard let nextItemID, nextItemID != currentItemID else { return false }
    return normalizeHttpTtsPauseDuration(durationMs) > 0
}

// MARK: - 跳过片头片尾策略（对齐 Android AudioSkipPolicy）

public let MIN_AUDIO_SKIP_REMAINING_MS: Int64 = 5_000

public struct AudioSkipWindow: Sendable, Equatable {
    public let introEndMs: Int64
    public let outroStartMs: Int64

    public init(introEndMs: Int64, outroStartMs: Int64) {
        self.introEndMs = introEndMs
        self.outroStartMs = outroStartMs
    }
}

/// 计算有效跳过窗口：总时长过短（剩余不足 5 秒）或参数无效时返回 nil。
public func resolveAudioSkipWindow(
    durationMs: Int64,
    introSeconds: Int,
    outroSeconds: Int
) -> AudioSkipWindow? {
    guard durationMs > 0 else { return nil }
    let introMs = Int64(max(0, introSeconds)) * 1_000
    let outroMs = Int64(max(0, outroSeconds)) * 1_000
    guard durationMs > introMs + outroMs + MIN_AUDIO_SKIP_REMAINING_MS else { return nil }
    return AudioSkipWindow(introEndMs: introMs, outroStartMs: durationMs - outroMs)
}

// MARK: - 手动翻页朗读策略（对齐 Android ReadAloudManualPagePolicy）

public enum ReadAloudManualPagePolicy {
    /// 开启「手动翻页跟随」且当前跟随朗读位置时，手动翻页后从可见页重新开始朗读；
    /// 否则（默认）仅脱离跟随、不打断朗读。
    public static func shouldRestartFromVisiblePage(
        isReadAloudRunning: Bool,
        speechDrivenNavigation: Bool,
        followManualPageTurns: Bool,
        followingReadAloudPosition: Bool
    ) -> Bool {
        isReadAloudRunning && !speechDrivenNavigation && followManualPageTurns && followingReadAloudPosition
    }
}
