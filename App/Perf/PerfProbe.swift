import Foundation
import UIKit
import QuartzCore
import LegadoCore

/// 性能基线探针（仅在启动参数包含 `--perf-scenario <firstscreen|flips200>` 时启用；正常启动零开销）。
///
/// 说明：模拟器不支持 xctrace 的 `Animation Hitches` 模板（Hitches instrument 仅支持真机）。
/// 因此在模拟器上使用两类可量化的代理指标，同一套探针在真机上可原样复跑：
/// 1. 首屏：发起 `openReader`（fullScreenCover）→ 目录/分页完成（ready）→ 首张页位图首帧提交（`openToFirstFrameMs`）；
/// 2. 连续翻页：程序化驱动 200 次 `goNextPage()`，记录每次卷曲/切页耗时，并用 `CADisplayLink`
///    采样帧间隔，统计超过 1.5×/2× 目标帧间隔的卡顿帧（hitch 代理）。
@MainActor
final class PerfProbe {
    static let shared = PerfProbe()
    static let scenarioArgument = "--perf-scenario"
    private static let bookName = "性能测试书"

    /// 当前启用的场景（nil 表示正常运行，所有 hook 直接返回）。
    static var scenario: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: scenarioArgument), args.indices.contains(index + 1) else { return nil }
        return args[index + 1]
    }

    private weak var model: ReaderViewModel?

    // 首屏
    private var awaitingFirstScreen = false
    private var openStartTime: CFTimeInterval?
    private var attachTime: CFTimeInterval?
    private var modelReadyTime: CFTimeInterval?
    private var firstPageTime: CFTimeInterval?
    private var readerDisappearedFlag = false

    // 翻页
    private var transitionStart: CFTimeInterval?
    private var transitionAnimated = false
    private var transitionDurationsMs: [Double] = []
    private var transitionAnimatedFlags: [Bool] = []
    private var transitionCount = 0
    private var transitionTimeline: [(start: CFTimeInterval, end: CFTimeInterval, animated: Bool, durationMs: Double, isFirst: Bool)] = []

    private let ticker = FrameTicker()

    private init() {}

    // MARK: - Hooks（由阅读器在关键节点调用）

    func attach(model: ReaderViewModel) {
        self.model = model
        if awaitingFirstScreen, attachTime == nil { attachTime = CACurrentMediaTime() }
        perfLog("attach model=\(ObjectIdentifier(model).hashValue % 100000) awaiting=\(awaitingFirstScreen)")
    }

    private func perfLog(_ message: String) {
        guard Self.scenario != nil else { return }
        let ms = CACurrentMediaTime() * 1000
        print(String(format: "[perf] %.1f %@", ms.truncatingRemainder(dividingBy: 100000), message))
    }

    func markFirstScreenRequested() {
        awaitingFirstScreen = true
        openStartTime = CACurrentMediaTime()
        attachTime = nil
        modelReadyTime = nil
        firstPageTime = nil
        perfLog("request first screen")
    }

    func readerDisappeared(modelID: Int) {
        readerDisappearedFlag = true
        perfLog("reader disappeared model=\(modelID)")
    }

    /// 章节分页完成、状态切到 ready。
    func markModelReady() {
        perfLog("model ready awaiting=\(awaitingFirstScreen) already=\(modelReadyTime != nil)")
        guard awaitingFirstScreen, modelReadyTime == nil else { return }
        modelReadyTime = CACurrentMediaTime()
    }

    /// 阅读页视图首次出现；延后一个 runloop 记录首帧提交时间。
    func pageDidAppear() {
        guard awaitingFirstScreen, firstPageTime == nil else { return }
        perfLog("page did appear")
        DispatchQueue.main.async { [weak self] in
            guard let self, self.awaitingFirstScreen, self.firstPageTime == nil else { return }
            self.firstPageTime = CACurrentMediaTime()
            self.perfLog("first frame recorded")
        }
    }

    func transitionStarted(animated: Bool) {
        guard Self.scenario != nil else { return }
        transitionStart = CACurrentMediaTime()
        transitionAnimated = animated
    }

    func transitionCompleted() {
        guard Self.scenario != nil else { return }
        let now = CACurrentMediaTime()
        if let start = transitionStart {
            let duration = (now - start) * 1000
            transitionDurationsMs.append(duration)
            transitionAnimatedFlags.append(transitionAnimated)
            let isFirst = transitionTimeline.isEmpty
            transitionTimeline.append((start: start, end: now, animated: transitionAnimated, durationMs: duration, isFirst: isFirst))
        }
        transitionStart = nil
        transitionCount += 1
    }

    // MARK: - Scenario runner

    /// RootTabView bootstrap 之后调用；场景结束后写入 Documents/perf-result-<scenario>.json 并退出进程。
    func runIfNeeded(app: AppEnvironment) async {
        guard let scenario = Self.scenario else { return }
        for _ in 0..<300 where app.store == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard app.store != nil else {
            finish(["scenario": scenario, "error": "数据库未就绪"])
            return
        }
        // 固定为默认排版配置，避免上一次运行残留的设置影响基线。
        app.updateReaderConfig { $0 = ReadConfig() }
        do {
            let book = try await ensurePerfBook(app: app)
            switch scenario {
            case "firstscreen":
                await runFirstScreen(app: app, book: book)
            case "flips200":
                await runFlips(app: app, book: book, count: 200)
            default:
                finish(["scenario": scenario, "error": "未知场景"])
            }
        } catch {
            finish(["scenario": scenario, "error": "\(error)"])
        }
    }

    private func ensurePerfBook(app: AppEnvironment) async throws -> Book {
        if let existing = app.books.first(where: { $0.name == Self.bookName }) { return existing }
        let text = Self.perfText(chapters: 120, paragraphs: 10)
        return try await app.importLocalBook(data: Data(text.utf8), fileName: Self.bookName + ".txt")
    }

    // MARK: - Scenario: 首屏

    private func runFirstScreen(app: AppEnvironment, book: Book) async {
        let rounds = 5
        var runs: [[String: Any]] = []
        var dismissTimeouts = 0
        for round in 1...rounds {
            readerDisappearedFlag = false
            markFirstScreenRequested()
            let start = openStartTime ?? CACurrentMediaTime()
            app.openReader(book, startChapterIndex: 0, startChapterPos: 0)
            let deadline = CACurrentMediaTime() + 20
            while firstPageTime == nil && CACurrentMediaTime() < deadline {
                try? await Task.sleep(for: .milliseconds(2))
            }
            let attached = attachTime
            let ready = modelReadyTime
            let first = firstPageTime
            runs.append([
                "round": round,
                "openToAttachMs": attached.map { ($0 - start) * 1000 } ?? -1,
                "openToReadyMs": ready.map { ($0 - start) * 1000 } ?? -1,
                "openToFirstFrameMs": first.map { ($0 - start) * 1000 } ?? -1,
                "attachToReadyMs": (attached != nil && ready != nil) ? (ready! - attached!) * 1000 : -1,
                "readyToFirstFrameMs": (ready != nil && first != nil) ? (first! - ready!) * 1000 : -1,
            ])
            awaitingFirstScreen = false
            app.readerPresentation = nil
            perfLog("set presentation nil")
            // 等待全屏覆盖真正消失（关闭动画约 0.6~0.9s），避免下一轮呈现被复用或转场冲突。
            let dismissDeadline = CACurrentMediaTime() + 4
            while !readerDisappearedFlag && CACurrentMediaTime() < dismissDeadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            if !readerDisappearedFlag { dismissTimeouts += 1 }
            try? await Task.sleep(for: .milliseconds(150))
            perfLog("round \(round) done, dismissed=\(readerDisappearedFlag)")
        }
        let totals = runs.compactMap { $0["openToFirstFrameMs"] as? Double }.filter { $0 >= 0 }
        let readies = runs.compactMap { $0["openToReadyMs"] as? Double }.filter { $0 >= 0 }
        let attaches = runs.compactMap { $0["openToAttachMs"] as? Double }.filter { $0 >= 0 }
        let attachesToReady = runs.compactMap { $0["attachToReadyMs"] as? Double }.filter { $0 >= 0 }
        let readyToFrame = runs.compactMap { $0["readyToFirstFrameMs"] as? Double }.filter { $0 >= 0 }
        finish([
            "scenario": "firstscreen",
            "rounds": runs,
            "dismissTimeouts": dismissTimeouts,
            "openToFirstFrameMs": stats(totals),
            "openToAttachMs": stats(attaches),
            "openToReadyMs": stats(readies),
            "attachToReadyMs": stats(attachesToReady),
            "readyToFirstFrameMs": stats(readyToFrame),
            "config": configSnapshot(app),
        ])
    }

    // MARK: - Scenario: 200 次连续翻页

    private func runFlips(app: AppEnvironment, book: Book, count: Int) async {
        markFirstScreenRequested()
        app.openReader(book, startChapterIndex: 0, startChapterPos: 0)
        let openDeadline = CACurrentMediaTime() + 20
        while firstPageTime == nil && CACurrentMediaTime() < openDeadline {
            try? await Task.sleep(for: .milliseconds(4))
        }
        awaitingFirstScreen = false
        guard let model, model.state == .ready else {
            finish(["scenario": "flips200", "error": "阅读器未进入 ready"])
            return
        }
        // 等首屏预热（相邻页）任务完成，再开始计量。
        try? await Task.sleep(for: .milliseconds(700))

        transitionDurationsMs.removeAll()
        transitionAnimatedFlags.removeAll()
        transitionTimeline.removeAll()
        transitionCount = 0
        let startChapter = model.chapterIndex
        let startPage = model.pageIndex

        ticker.start()
        // 先拍一帧作为采样起点，再开始正式计量，避免首帧间隔失真。
        ticker.beginCollecting()
        try? await Task.sleep(for: .milliseconds(120))
        ticker.resetTimestamps()
        let phaseStart = CACurrentMediaTime()
        var executed = 0
        var timeouts = 0
        for _ in 0..<count {
            let before = transitionCount
            let beforeChapter = model.chapterIndex
            let beforePage = model.pageIndex
            model.goNextPage()
            let deadline = CACurrentMediaTime() + 6
            while transitionCount == before && CACurrentMediaTime() < deadline {
                try? await Task.sleep(for: .milliseconds(3))
            }
            if transitionCount == before {
                timeouts += 1
                // 章节加载中（跨章）或已到书末，无法继续翻页则停止。
                if model.state != .ready || model.chapterIndex == beforeChapter && model.pageIndex == beforePage {
                    break
                }
            }
            executed += 1
            // 模拟用户连续翻页的间隔（约 2 帧）。
            try? await Task.sleep(for: .milliseconds(30))
        }
        let phaseEnd = CACurrentMediaTime()
        ticker.endCollecting()
        ticker.stop()
        let intervals = ticker.intervalsMs()
        let tickTimes = ticker.collectedTimestamps()

        let durations = transitionDurationsMs
        let animatedDurations = zip(durations, transitionAnimatedFlags).filter { $0.1 }.map { $0.0 }
        let instantCount = transitionAnimatedFlags.filter { !$0 }.count
        let sortedIntervals = intervals.sorted()
        let medianInterval = percentile(sortedIntervals, 0.5)
        let target = medianInterval > 0 ? medianInterval : 16.667
        // 卡顿帧判定：帧间隔 > 1.5× 目标帧间隔（60Hz 约 25ms）；严重卡顿：> 2×（约 33.3ms）。
        let hitchThreshold = target * 1.5
        let severeThreshold = target * 2.0

        func frameStats(_ values: [Double]) -> [String: Any] {
            let sorted = values.sorted()
            let hitches = values.filter { $0 > hitchThreshold }.count
            let severe = values.filter { $0 > severeThreshold }.count
            return [
                "samples": values.count,
                "medianIntervalMs": percentile(sorted, 0.5),
                "p95IntervalMs": percentile(sorted, 0.95),
                "p99IntervalMs": percentile(sorted, 0.99),
                "maxIntervalMs": sorted.last ?? 0,
                "hitchFrames": hitches,
                "severeFrames": severe,
                "hitchRatio": values.isEmpty ? 0 : Double(hitches) / Double(values.count),
            ]
        }

        // 按翻页阶段归因：卷曲动画期间 / 跨章瞬时切换窗口（切换前后各 150ms）/ 其余。
        var animatedIntervals: [Double] = []
        var switchIntervals: [Double] = []
        var idleIntervals: [Double] = []
        for index in 1..<tickTimes.count {
            let t0 = tickTimes[index - 1]
            let t1 = tickTimes[index]
            let duration = (t1 - t0) * 1000
            let overlapsCurl = transitionTimeline.contains { $0.animated && t1 >= $0.start && t0 <= $0.end }
            let nearInstantSwitch = transitionTimeline.contains { !$0.animated && t1 >= $0.start - 0.15 && t0 <= $0.end + 0.15 }
            if overlapsCurl {
                animatedIntervals.append(duration)
            } else if nearInstantSwitch {
                switchIntervals.append(duration)
            } else {
                idleIntervals.append(duration)
            }
        }

        let frameStatsOverall: [String: Any] = [
            "samples": intervals.count,
            "targetIntervalMs": medianInterval,
            "effectiveHz": medianInterval > 0 ? 1000 / medianInterval : 0,
            "medianIntervalMs": medianInterval,
            "p95IntervalMs": percentile(sortedIntervals, 0.95),
            "p99IntervalMs": percentile(sortedIntervals, 0.99),
            "maxIntervalMs": sortedIntervals.last ?? 0,
            "hitchThresholdMs": hitchThreshold,
            "hitchFrames": intervals.filter { $0 > hitchThreshold }.count,
            "severeFrames": intervals.filter { $0 > severeThreshold }.count,
            "hitchRatio": intervals.isEmpty ? 0 : Double(intervals.filter { $0 > hitchThreshold }.count) / Double(intervals.count),
            "severeRatio": intervals.isEmpty ? 0 : Double(intervals.filter { $0 > severeThreshold }.count) / Double(intervals.count),
        ]
        let frameStatsByPhase: [String: Any] = [
            "curl": frameStats(animatedIntervals),
            "chapterSwitch": frameStats(switchIntervals),
            "between": frameStats(idleIntervals),
        ]

        finish([
            "scenario": "flips200",
            "requested": count,
            "executed": executed,
            "timeouts": timeouts,
            "startChapter": startChapter,
            "startPage": startPage,
            "endChapter": model.chapterIndex,
            "endPage": model.pageIndex,
            "pageCountOfEndChapter": model.pages.count,
            "wallMs": (phaseEnd - phaseStart) * 1000,
            "animatedTransitions": animatedDurations.count,
            "instantTransitions": instantCount,
            "transitionMs": stats(durations),
            "animatedTransitionMs": stats(animatedDurations),
            "frame": frameStatsOverall,
            "frameByPhase": frameStatsByPhase,
            "config": configSnapshot(app),
        ])
    }

    // MARK: - Helpers

    private func configSnapshot(_ app: AppEnvironment) -> [String: Any] {
        let c = app.readerConfig
        return [
            "textSize": c.textSize,
            "titleSize": c.titleSize,
            "lineSpacingExtra": c.lineSpacingExtra,
            "paragraphSpacing": c.paragraphSpacing,
            "letterSpacing": c.letterSpacing,
            "paddingLeft": c.paddingLeft,
            "paddingRight": c.paddingRight,
            "paddingTop": c.paddingTop,
            "paddingBottom": c.paddingBottom,
            "titleMode": c.titleMode,
            "splitChapterTitle": c.splitChapterTitle,
        ]
    }

    private func stats(_ values: [Double]) -> [String: Any] {
        guard !values.isEmpty else { return ["count": 0] }
        let sorted = values.sorted()
        let mean = values.reduce(0, +) / Double(values.count)
        return [
            "count": values.count,
            "minMs": sorted.first ?? 0,
            "medianMs": percentile(sorted, 0.5),
            "meanMs": mean,
            "p95Ms": percentile(sorted, 0.95),
            "p99Ms": percentile(sorted, 0.99),
            "maxMs": sorted.last ?? 0,
        ]
    }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = p * Double(sorted.count - 1)
        let lower = Int(rank.rounded(.down))
        let upper = Int(rank.rounded(.up))
        if lower == upper { return sorted[lower] }
        let weight = rank - Double(lower)
        return sorted[lower] * (1 - weight) + sorted[upper] * weight
    }

    private func finish(_ payload: [String: Any]) {
        var result = payload
        result["device"] = "\(UIDevice.current.name) (\(UIDevice.current.model))"
        result["system"] = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        #if targetEnvironment(simulator)
        result["simulator"] = true
        #else
        result["simulator"] = false
        #endif
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        result["app"] = "\(version) (\(build))"
        result["timestamp"] = ISO8601DateFormatter().string(from: Date())
        if let scenario = Self.scenario {
            result["scenario"] = result["scenario"] ?? scenario
        }

        let json: String
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]),
           let string = String(data: data, encoding: .utf8) {
            json = string
            if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                let name = "perf-result-\(Self.scenario ?? "unknown").json"
                let url = documents.appendingPathComponent(name)
                try? data.write(to: url)
                print("PERF_RESULT_PATH=\(url.path)")
            }
        } else {
            json = "{\"error\":\"encode_failed\"}"
        }
        print("PERF_RESULT_BEGIN")
        print(json)
        print("PERF_RESULT_END")
        // 留出 stdout 刷出时间后退出，便于 `simctl launch --console` 自动结束。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { exit(0) }
    }

    // MARK: - Deterministic perf book

    /// 120 章 × 10 段 × 4 句（每章约 1800 字），默认排版下每章约 3 页，足够连续翻 200 页并跨越多章。
    private static func perfText(chapters: Int, paragraphs: Int) -> String {
        let sentences = [
            "清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声，挑着担子的货郎沿街叫卖，声音在巷子深处回荡。",
            "少年站在书阁的廊下，抬头望着檐角垂下的风铃，秋风穿堂而过，铃音清脆，像是很远的地方传来的问候。",
            "老人把茶盏轻轻搁在桌上，目光越过窗外的竹林，缓缓说道：真正难的从来不是做出选择，而是选择之后日复一日的坚持。",
            "远处的钟声敲了三下，渡口的小船解开了缆绳，船夫撑着长篙，将一船旅人送往雾气弥漫的对岸。",
            "灯火次第亮起的时候，长街才真正热闹起来，卖糖人的摊子前围满了孩童，笑语声混着炊烟，在暮色里显得格外温暖。",
            "他沿着城墙走了很久，脚下是斑驳的石砖，风从垛口灌进来，吹得衣袍猎猎作响，远处的群山在夕阳下像一幅未干的水墨画。",
            "夜雨敲打着窗棂，桌上的油灯忽明忽暗，她翻开那本旧书，泛黄的纸页间夹着一片早已干枯的枫叶，脉络依然清晰。",
            "山道两旁古木参天，阳光穿过层层叠叠的枝叶，在地上洒下细碎的光斑，偶尔有山鸟惊起，扑棱棱飞向更深的林间。",
            "老人笑了笑，将手中的棋子落在棋盘上，说道：下棋和读书其实是一回事，急不得，也慢不得，心里要有整盘棋，眼里要有每一步。",
            "雪停之后，整座山城安静得只剩下屋檐滴水的声音，孩子们在院子里堆起雪人，红彤彤的脸蛋映着白茫茫的天地。",
        ]
        var lines: [String] = ["书名：\(bookName)", "作者：性能测试", ""]
        for chapter in 1...chapters {
            lines.append("第\(chapter)章 性能测试章节\(chapter)")
            for paragraph in 0..<paragraphs {
                let a = sentences[(chapter * 3 + paragraph) % sentences.count]
                let b = sentences[(chapter * 5 + paragraph * 2 + 1) % sentences.count]
                let c = sentences[(chapter * 7 + paragraph * 3 + 2) % sentences.count]
                let d = sentences[(chapter * 11 + paragraph * 5 + 3) % sentences.count]
                lines.append("　　\(a)\(b)\(c)\(d)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

/// CADisplayLink 帧间隔采样器（仅在主线程 run loop 使用）。
private final class FrameTicker: NSObject {
    private var link: CADisplayLink?
    private var timestamps: [CFTimeInterval] = []
    private var collecting = false

    func start() {
        guard link == nil else { return }
        let displayLink = CADisplayLink(target: self, selector: #selector(tick(_:)))
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
    }

    func beginCollecting() {
        timestamps.removeAll()
        collecting = true
    }

    func resetTimestamps() {
        timestamps.removeAll()
    }

    func collectedTimestamps() -> [CFTimeInterval] {
        timestamps
    }

    func endCollecting() {
        collecting = false
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard collecting else { return }
        timestamps.append(CACurrentMediaTime())
    }

    func intervalsMs() -> [Double] {
        guard timestamps.count > 1 else { return [] }
        var result: [Double] = []
        result.reserveCapacity(timestamps.count - 1)
        for index in 1..<timestamps.count {
            result.append((timestamps[index] - timestamps[index - 1]) * 1000)
        }
        return result
    }
}
