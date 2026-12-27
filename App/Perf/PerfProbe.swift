import Foundation
import UIKit
import QuartzCore
import LegadoCore
import LegadoReader
import LegadoRuleEngine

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

    // Q3 扩展压测计数（仅在 --perf-scenario 非空时记录）
    struct DocumentBuildRecord {
        let source: String
        let chapterIndex: Int
        let durationMs: Double
        let pageCount: Int
        let at: CFTimeInterval
    }
    private var documentBuildRecords: [DocumentBuildRecord] = []
    private var documentCacheHitCount = 0

    func noteDocumentBuild(source: String, chapterIndex: Int, durationMs: Double, pageCount: Int) {
        guard Self.scenario != nil, documentBuildRecords.count < 5000 else { return }
        documentBuildRecords.append(DocumentBuildRecord(
            source: source, chapterIndex: chapterIndex, durationMs: durationMs,
            pageCount: pageCount, at: CACurrentMediaTime()
        ))
    }

    func noteDocumentCacheHit(chapterIndex: Int) {
        guard Self.scenario != nil else { return }
        documentCacheHitCount += 1
    }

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
        if scenario.hasPrefix("q3") {
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
        do {
            let book = try await ensurePerfBook(app: app)
            switch scenario {
            case "firstscreen":
                await runFirstScreen(app: app, book: book)
            case "flips200":
                await runFlips(app: app, book: book, count: 200)
            case "q3longchapter":
                await runQ3LongChapter(app: app)
            case "q3flipslong":
                await runQ3FlipsLong(app: app)
            case "q3layout":
                await runQ3Layout(app: app)
            case "q3images":
                await runQ3Images(app: app)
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

// MARK: - Q3 扩展压测（数万字长章 / 翻页卡顿与低端代理 / 横屏双页与段评锚点 / 内联图片）

private final class Q3SendableBox<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

private extension PerfProbe {
    var activeWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.windows ?? []
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    func buildSummary(from index: Int = 0) -> [String: Any] {
        let slice = Array(documentBuildRecords.suffix(max(0, documentBuildRecords.count - index)))
        let pagesFor = slice.filter { $0.source == "pagesFor" }
        let displayMiss = slice.filter { $0.source == "displayMiss" }
        var byChapter: [String: Int] = [:]
        for item in slice { byChapter["\(item.chapterIndex)", default: 0] += 1 }
        return [
            "totalBuilds": slice.count,
            "pagesForCount": pagesFor.count,
            "displayMissCount": displayMiss.count,
            "cacheHits": documentCacheHitCount,
            "mainThreadBuildMsSum": slice.reduce(0) { $0 + $1.durationMs },
            "pagesForMs": stats(pagesFor.map(\.durationMs)),
            "displayMissMs": stats(displayMiss.map(\.durationMs)),
            "buildsByChapter": byChapter,
            "buildSequence": slice.prefix(80).map {
                ["source": $0.source, "chapter": $0.chapterIndex, "ms": $0.durationMs, "pages": $0.pageCount]
            },
        ]
    }

    func resetBuildStats() {
        documentBuildRecords.removeAll()
        documentCacheHitCount = 0
    }

    func waitReaderReady(_ model: ReaderViewModel, chapter: Int? = nil, timeout: TimeInterval = 40) async -> Bool {
        try? await Task.sleep(for: .milliseconds(30))
        let deadline = CACurrentMediaTime() + timeout
        while CACurrentMediaTime() < deadline {
            if model.state == .ready, !model.isPaginating,
               chapter == nil || model.chapterIndex == chapter {
                return true
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    func openFreshReader(app: AppEnvironment, book: Book, chapter: Int, pos: Int) async -> (model: ReaderViewModel?, openToReadyMs: Double, openToFirstFrameMs: Double) {
        if app.readerPresentation != nil {
            readerDisappearedFlag = false
            app.readerPresentation = nil
            let dismissDeadline = CACurrentMediaTime() + 5
            while !readerDisappearedFlag && CACurrentMediaTime() < dismissDeadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        resetBuildStats()
        markFirstScreenRequested()
        app.openReader(book, startChapterIndex: chapter, startChapterPos: pos)
        let deadline = CACurrentMediaTime() + 40
        while firstPageTime == nil && CACurrentMediaTime() < deadline {
            try? await Task.sleep(for: .milliseconds(4))
        }
        awaitingFirstScreen = false
        let start = openStartTime ?? CACurrentMediaTime()
        let ready = modelReadyTime.map { ($0 - start) * 1000 } ?? -1
        let first = firstPageTime.map { ($0 - start) * 1000 } ?? -1
        guard let m = model else { return (nil, ready, first) }
        _ = await waitReaderReady(m, chapter: chapter)
        return (m, ready, first)
    }

    func makeLongText(chapters count: Int, charsPerChapter: Int, bookName: String) -> String {
        let sentences = [
            "清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声，挑着担子的货郎沿街叫卖，声音在巷子深处回荡。",
            "少年站在书阁的廊下，抬头望着檐角垂下的风铃，秋风穿堂而过，铃音清脆，像是很远的地方传来的问候。",
            "老人把茶盏轻轻搁在桌上，目光越过窗外的竹林，缓缓说道：真正难的从来不是做出选择，而是选择之后日复一日的坚持。",
            "远处的钟声敲了三下，渡口的小船解开了缆绳，船夫撑着长篙，将一船旅人送往雾气弥漫的对岸。",
            "灯火次第亮起的时候，长街才真正热闹起来，卖糖人的摊子前围满了孩童，笑语声混着炊烟，在暮色里显得格外温暖。",
            "他沿着城墙走了很久，脚下是斑驳的石砖，风从垛口灌进来，吹得衣袍猎猎作响，远处的群山在夕阳下像一幅未干的水墨画。",
            "夜雨敲打着窗棂，桌上的油灯忽明忽暗，她翻开那本旧书，泛黄的纸页间夹着一片早已干枯的枫叶，脉络依然清晰。",
            "山道两旁古木参天，阳光穿过层层叠叠的枝叶，在地上洒下细碎的光斑，偶尔有山鸟惊起，扑棱棱飞向更深的林间。",
        ]
        let unit = sentences.joined()
        var lines = ["书名：\(bookName)", "作者：性能测试", ""]
        for chapter in 1...count {
            lines.append("第\(chapter)章 长章测试\(chapter)")
            var written = 0
            var paragraph = 0
            while written < charsPerChapter {
                let body = unit + "段落序号\(chapter)_\(paragraph)。"
                let line = "　　" + body
                lines.append(line)
                written += body.count
                paragraph += 1
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    func makeParagraphChapterText(targetChars: Int, title: String) -> String {
        let sentences = [
            "清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声，挑着担子的货郎沿街叫卖，声音在巷子深处回荡。",
            "少年站在书阁的廊下，抬头望着檐角垂下的风铃，秋风穿堂而过，铃音清脆，像是很远的地方传来的问候。",
            "老人把茶盏轻轻搁在桌上，目光越过窗外的竹林，缓缓说道：真正难的从来不是做出选择，而是选择之后日复一日的坚持。",
        ]
        var lines: [String] = []
        var written = 0
        var i = 0
        while written < targetChars {
            let body = String(repeating: sentences[i % sentences.count], count: 1 + (i % 3)) + "段尾序号\(i)。"
            lines.append("<p>" + body + "</p>")
            written += body.count
            i += 1
        }
        return lines.joined()
    }

    func bodyCropRect() -> CGRect {
        guard let win = activeWindow else { return CGRect(x: 0, y: 100, width: 440, height: 700) }
        let bodies = allSubviews(of: ReaderPageTextView.self, in: win).filter { $0.window != nil }
        guard let body = bodies.max(by: { $0.bounds.height < $1.bounds.height }) else {
            return CGRect(x: 0, y: 80, width: win.bounds.width, height: win.bounds.height - 120)
        }
        let f = body.convert(body.bounds, to: nil)
        let top = max(0, min(f.minY, body.convert(CGPoint(x: 0, y: -body.content.titleHeight), to: nil).y) - 4)
        let bottom = min(win.bounds.height - 24, max(f.maxY, body.convert(CGPoint(x: 0, y: body.content.bodyAvailableHeight), to: nil).y) + 2)
        return CGRect(x: 0, y: top, width: win.bounds.width, height: max(80, bottom - top))
    }

    func captureShot(name: String, baselineKey: String? = nil, overwriteBaseline: Bool = false, crop: CGRect? = nil) async -> [String: Any] {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return ["ok": false, "name": name, "error": "Documents 目录不可用"]
        }
        let dir = docs.appendingPathComponent("perf-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let vp = activeWindow?.bounds.size ?? CGSize(width: 440, height: 956)
        var req: [String: Any] = [
            "id": id, "name": name, "overwriteBaseline": overwriteBaseline,
            "viewportPt": [Double(vp.width), Double(vp.height)],
        ]
        if let baselineKey { req["baselineKey"] = baselineKey }
        let rect = crop ?? bodyCropRect()
        req["cropPt"] = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
        do {
            let data = try JSONSerialization.data(withJSONObject: req)
            try data.write(to: dir.appendingPathComponent("req-\(id).json"), options: .atomic)
        } catch {
            return ["ok": false, "name": name, "error": "\(error)"]
        }
        let respURL = dir.appendingPathComponent("resp-\(id).json")
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            if let data = try? Data(contentsOf: respURL),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                try? FileManager.default.removeItem(at: respURL)
                try? FileManager.default.removeItem(at: dir.appendingPathComponent("req-\(id).json"))
                return obj
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return ["ok": false, "name": name, "error": "截图请求超时（宿主监听未响应）"]
    }

    func allSubviews<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        var result: [T] = []
        if let match = root as? T { result.append(match) }
        for sub in root.subviews { result.append(contentsOf: allSubviews(of: type, in: sub)) }
        return result
    }

    // MARK: 通用帧采样窗口（翻页/跳章/旋转通用）

    func measureFrameWindow(label: String, work: @MainActor () async -> [String: Any]) async -> [String: Any] {
        transitionDurationsMs.removeAll()
        transitionAnimatedFlags.removeAll()
        transitionTimeline.removeAll()
        transitionCount = 0
        resetBuildStats()

        ticker.start()
        ticker.beginCollecting()
        try? await Task.sleep(for: .milliseconds(120))
        ticker.resetTimestamps()
        let phaseStart = CACurrentMediaTime()
        let extra = await work()
        let phaseEnd = CACurrentMediaTime()
        ticker.endCollecting()
        ticker.stop()

        let intervals = ticker.intervalsMs()
        let tickTimes = ticker.collectedTimestamps()
        let sorted = intervals.sorted()
        let median = percentile(sorted, 0.5)
        let target = median > 0 ? median : 16.667
        let hitchThreshold = target * 1.5
        let severeThreshold = target * 2

        func phaseStats(_ values: [Double]) -> [String: Any] {
            let s = values.sorted()
            return [
                "samples": values.count,
                "medianMs": percentile(s, 0.5),
                "p95Ms": percentile(s, 0.95),
                "p99Ms": percentile(s, 0.99),
                "maxMs": s.last ?? 0,
                "hitchFrames": values.filter { $0 > hitchThreshold }.count,
                "severeFrames": values.filter { $0 > severeThreshold }.count,
            ]
        }
        var curl: [Double] = [], chapterSwitch: [Double] = [], between: [Double] = []
        if tickTimes.count > 1 {
            for i in 1..<tickTimes.count {
                let t0 = tickTimes[i - 1], t1 = tickTimes[i]
                let ms = (t1 - t0) * 1000
                if transitionTimeline.contains(where: { $0.animated && t1 >= $0.start && t0 <= $0.end }) {
                    curl.append(ms)
                } else if transitionTimeline.contains(where: { !$0.animated && t1 >= $0.start - 0.15 && t0 <= $0.end + 0.15 }) {
                    chapterSwitch.append(ms)
                } else {
                    between.append(ms)
                }
            }
        }

        var result: [String: Any] = [
            "label": label,
            "wallMs": (phaseEnd - phaseStart) * 1000,
            "frame": [
                "samples": intervals.count,
                "targetIntervalMs": target,
                "medianIntervalMs": median,
                "p95IntervalMs": percentile(sorted, 0.95),
                "p99IntervalMs": percentile(sorted, 0.99),
                "maxIntervalMs": sorted.last ?? 0,
                "hitchThresholdMs": hitchThreshold,
                "severeThresholdMs": severeThreshold,
                "hitchFrames": intervals.filter { $0 > hitchThreshold }.count,
                "severeFrames": intervals.filter { $0 > severeThreshold }.count,
                "hitchRatio": intervals.isEmpty ? 0 : Double(intervals.filter { $0 > hitchThreshold }.count) / Double(intervals.count),
            ],
            "frameByPhase": [
                "curl": phaseStats(curl),
                "chapterSwitch": phaseStats(chapterSwitch),
                "between": phaseStats(between),
            ],
            "transitionMs": stats(transitionDurationsMs),
            "animatedTransitions": transitionAnimatedFlags.filter { $0 }.count,
            "instantTransitions": transitionAnimatedFlags.filter { !$0 }.count,
            "documentBuilds": buildSummary(),
        ]
        for (key, value) in extra { result[key] = value }
        return result
    }

    func driveFlips(_ model: ReaderViewModel, count: Int, pacingMs: Int = 30) async -> [String: Any] {
        var executed = 0, timeouts = 0, chapterChanges = 0
        for _ in 0..<count {
            let before = transitionCount
            let chapterBefore = model.chapterIndex
            let pageBefore = model.pageIndex
            model.goNextPage()
            let deadline = CACurrentMediaTime() + 8
            while transitionCount == before && CACurrentMediaTime() < deadline {
                try? await Task.sleep(for: .milliseconds(3))
            }
            if transitionCount == before {
                timeouts += 1
                if model.chapterIndex == chapterBefore && model.pageIndex == pageBefore { break }
            }
            if model.chapterIndex != chapterBefore { chapterChanges += 1 }
            executed += 1
            try? await Task.sleep(for: .milliseconds(pacingMs))
        }
        return ["executed": executed, "timeouts": timeouts, "chapterChanges": chapterChanges]
    }

    // MARK: 场景 1：数万字长章分页曲线、预取缓存覆盖、高亮触发重排

    func importLongBook(app: AppEnvironment, fallbackName: String, fallbackChapters: Int) async throws -> Book {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--perf-epub-path"), args.indices.contains(idx + 1) {
            let path = args[idx + 1]
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let fileName = "长章EPUB压测" + String(UUID().uuidString.prefix(6)) + ".epub"
            return try await app.importLocalBook(data: data, fileName: fileName)
        }
        let name = fallbackName + String(UUID().uuidString.prefix(4))
        let text = makeLongText(chapters: fallbackChapters, charsPerChapter: 50_000, bookName: name)
        return try await app.importLocalBook(data: Data(text.utf8), fileName: name + ".txt")
    }

    func runQ3LongChapter(app: AppEnvironment) async {
        do {
            let target = try await importLongBook(app: app, fallbackName: "长章压测书", fallbackChapters: 12)
            app.updateReaderConfig { $0 = ReadConfig() }
            let opened = await openFreshReader(app: app, book: target, chapter: 1, pos: 0)
            guard let model = opened.model else {
                finish(["scenario": "q3longchapter", "error": "阅读器模型未创建"])
                return
            }
            let chapterPagesInitial = model.pages.count
            let chapterInfoInitial = model.benchmarkCachedChapterInfo(model.chapterIndex) ?? [:]
            let tocCount = model.chapters.count
            let firstChapterTitles = model.chapters.prefix(5).map(\.title)

            // 预取相邻章节窗口：不重置计数（openFreshReader 已清零），完整保留从打开到预取完成的构建链
            try? await Task.sleep(for: .milliseconds(2500))
            let prefetchStats = buildSummary()

            var displayTimingsAfterPrefetch: [Double] = []
            resetBuildStats()
            for _ in 0..<5 {
                let t0 = CFAbsoluteTimeGetCurrent()
                _ = model.pageDisplayContents(forUnit: model.currentUnit, scheme: .light)
                displayTimingsAfterPrefetch.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
                try? await Task.sleep(for: .milliseconds(40))
            }
            let displayAfterPrefetchBuilds = buildSummary()

            // 引擎分页曲线（同几何单页）+ 横屏双页 5 万字分页曲线
            let livePlan = model.plan
            var curve: [[String: Any]] = []
            for targetChars in [5_000, 10_000, 20_000, 40_000, 60_000] {
                let html = makeParagraphChapterText(targetChars: targetChars, title: "长章曲线")
                let tProc = CFAbsoluteTimeGetCurrent()
                let processed = ContentProcessor.process(html: html, title: "长章曲线")
                let processMs = (CFAbsoluteTimeGetCurrent() - tProc) * 1000
                var times: [Double] = []
                var pages = 0
                for run in 0..<4 {
                    let t0 = CFAbsoluteTimeGetCurrent()
                    let doc = ReaderTextKitContentBuilder.build(processed: processed, chapterIndex: 0, plan: livePlan, images: [:])
                    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                    if run > 0 { times.append(ms) }
                    pages = doc.pages.count
                }
                curve.append([
                    "targetChars": targetChars,
                    "plainTextLength": (processed.plainText as NSString).length,
                    "paragraphs": processed.paragraphs.count,
                    "pages": pages,
                    "processMs": processMs,
                    "buildMsMin": times.min() ?? 0,
                    "buildMsMedian": percentile(times.sorted(), 0.5),
                    "buildMsMax": times.max() ?? 0,
                ])
            }

            // 横屏双页 plan 构建 5 万字（引擎层）
            let landscapePlan = ReaderLayoutPlan.resolve(
                config: app.readerConfig, pageSize: CGSize(width: 956, height: 440),
                insets: ReaderInsets(top: 20, bottom: 20, left: 32, right: 32),
                doublePage: true, scheme: .light
            )
            let longHTML = makeParagraphChapterText(targetChars: 50_000, title: "五万字")
            let longProcessed = ContentProcessor.process(html: longHTML, title: "五万字")
            var landscapeTimes: [Double] = []
            var landscapePages = 0
            for run in 0..<4 {
                let t0 = CFAbsoluteTimeGetCurrent()
                let doc = ReaderTextKitContentBuilder.build(processed: longProcessed, chapterIndex: 0, plan: landscapePlan, images: [:])
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                if run > 0 { landscapeTimes.append(ms) }
                landscapePages = doc.pages.count
            }

            // 连续翻 10 页（观察邻章 prefetch 后 textDocument 单槽缓存命中率）
            model.jumpToPage(0, persist: false)
            try? await Task.sleep(for: .milliseconds(300))
            let pageFlipWindow = await measureFrameWindow(label: "longChapter10Flips") {
                await self.driveFlips(model, count: 10)
            }

            // 截图基线 A 提前到高亮/toast 之前拍，避免「已添加标注」浮窗污染像素比对
            model.jumpToPage(0, persist: false)
            try? await Task.sleep(for: .milliseconds(600))
            let shotA = await captureShot(name: "long-page0-baseline", baselineKey: "q3-long-page0", overwriteBaseline: true)

            // 高亮叠加层重建是否触发整章重排（注释声称“不重新分页”）：直接测纯 rebuildHighlightOverlays 路径
            let plainLen = model.benchmarkCachedChapterInfo(model.chapterIndex)?["plainTextLength"] as? Int ?? 0
            let pagesBeforeHighlight = model.pages.count
            let imageVersionBefore = model.imageVersion
            let renderTokenBefore = model.renderToken(scheme: .light)
            resetBuildStats()
            let hlStart = CACurrentMediaTime()
            model.benchmarkRebuildHighlightOverlays()
            let rebuildCallMs = (CACurrentMediaTime() - hlStart) * 1000
            let renderTokenChanged = model.renderToken(scheme: .light) != renderTokenBefore
            let buildsDuringOverlayRebuild = buildSummary()
            resetBuildStats()
            let dispStart = CFAbsoluteTimeGetCurrent()
            _ = model.pageDisplayContents(forUnit: model.currentUnit, scheme: .light)
            let dispMsAfterHighlight = (CFAbsoluteTimeGetCurrent() - dispStart) * 1000
            let buildsOnDisplayAfterHighlight = buildSummary()

            // 真实完整添加标注路径（含 DB 持久化）对照
            let countBeforeRealApply = model.highlights.count
            resetBuildStats()
            let applyStart = CACurrentMediaTime()
            await model.applyNativeHighlight(range: NSRange(location: max(0, plainLen - 40), length: 8), style: .defaultManual, text: "压测")
            let realApplyMs = (CACurrentMediaTime() - applyStart) * 1000
            let realApplyHighlightsDelta = model.highlights.count - countBeforeRealApply
            resetBuildStats()
            _ = model.pageDisplayContents(forUnit: model.currentUnit, scheme: .light)
            let realApplyDisplayBuilds = buildSummary()

            // 离开再回来比对像素一致性：等待高亮 toast 消失，高亮偏移在章末不影响第 0 页
            try? await Task.sleep(for: .milliseconds(2600))
            model.jumpToPage(min(5, max(1, model.pages.count - 1)), persist: false)
            try? await Task.sleep(for: .milliseconds(700))
            model.jumpToPage(0, persist: false)
            try? await Task.sleep(for: .milliseconds(700))
            let shotB = await captureShot(name: "long-page0-repeat", baselineKey: "q3-long-page0", overwriteBaseline: false)

            finish([
                "scenario": "q3longchapter",
                "book": target.name,
                "tocChapterCount": tocCount,
                "firstChapterTitles": firstChapterTitles,
                "openedChapterInfo": chapterInfoInitial,
                "chapter1PageCount": chapterPagesInitial,
                "coldOpen": [
                    "openToReadyMs": opened.openToReadyMs,
                    "openToFirstFrameMs": opened.openToFirstFrameMs,
                ],
                "prefetch2sWindow": prefetchStats,
                "displayTimingsAfterPrefetchMs": displayTimingsAfterPrefetch,
                "displayAfterPrefetchBuilds": displayAfterPrefetchBuilds,
                "portraitEngineCurve": curve,
                "landscapeDoublePage50k": [
                    "plainTextLength": (longProcessed.plainText as NSString).length,
                    "pages": landscapePages,
                    "columnWidth": landscapePlan.geometry.columnWidth,
                    "buildMsMin": landscapeTimes.min() ?? 0,
                    "buildMsMedian": percentile(landscapeTimes.sorted(), 0.5),
                    "buildMsMax": landscapeTimes.max() ?? 0,
                ],
                "pageFlipWindow": pageFlipWindow,
                "highlightRepageCheck": [
                    "pagesBefore": pagesBeforeHighlight,
                    "pagesAfter": model.pages.count,
                    "imageVersionDelta": model.imageVersion - imageVersionBefore,
                    "renderTokenChanged": renderTokenChanged,
                    "overlayRebuildCallMs": rebuildCallMs,
                    "buildsDuringOverlayRebuild": buildsDuringOverlayRebuild,
                    "pageDisplayContentsMsAfterOverlayRebuild": dispMsAfterHighlight,
                    "buildsOnDisplayAfterOverlayRebuild": buildsOnDisplayAfterHighlight,
                    "realApplyNativeHighlight": [
                        "wallMs": realApplyMs,
                        "highlightsCountDelta": realApplyHighlightsDelta,
                        "displayMissBuildsOnNextRender": realApplyDisplayBuilds["displayMissCount"] as? Int ?? 0,
                    ],
                ],
                "screenshotBaseline": ["baselineSave": shotA, "repeatCompare": shotB],
            ])
        } catch {
            finish(["scenario": "q3longchapter", "error": "\(error)"])
        }
    }

    // MARK: 场景 2：长章翻页卡顿 + 低端 CPU 争用代理

    func runQ3FlipsLong(app: AppEnvironment) async {
        do {
            let target = try await importLongBook(app: app, fallbackName: "长章翻页压测书", fallbackChapters: 8)
            app.updateReaderConfig { $0 = ReadConfig() }
            let opened = await openFreshReader(app: app, book: target, chapter: 2, pos: 0)
            guard let model = opened.model else {
                finish(["scenario": "q3flipslong", "error": "阅读器模型未创建"])
                return
            }
            try? await Task.sleep(for: .milliseconds(1500))
            let pagesPerChapter = model.pages.count
            let chapterInfo = model.benchmarkCachedChapterInfo(model.chapterIndex) ?? [:]

            // 章内中段 60 次翻页
            model.jumpToPage(max(0, pagesPerChapter / 3), persist: false)
            try? await Task.sleep(for: .milliseconds(600))
            let within = await measureFrameWindow(label: "longWithin60") {
                await self.driveFlips(model, count: 60)
            }

            // 章末边界 + 跨章跳章（4 次未预取远章冷跳 + 章末 24 次连续翻页）
            model.jumpToPage(max(0, model.pages.count - 12), persist: false)
            try? await Task.sleep(for: .milliseconds(600))
            let crossChapter = await measureFrameWindow(label: "longCrossChapter") {
                var farJumps: [Double] = []
                for targetChapter in [5, 1, 6, 0] {
                    let start = CACurrentMediaTime()
                    model.jumpToChapter(targetChapter, position: 0)
                    _ = await self.waitReaderReady(model, chapter: targetChapter, timeout: 20)
                    try? await Task.sleep(for: .milliseconds(450))
                    farJumps.append((CACurrentMediaTime() - start) * 1000)
                }
                model.jumpToPage(max(0, model.pages.count - 10), persist: false)
                try? await Task.sleep(for: .milliseconds(400))
                var flips = await self.driveFlips(model, count: 24)
                flips["farChapterColdJumpMs"] = farJumps
                flips["endChapterIndex"] = model.chapterIndex
                return flips
            }

            // 低端机代理：3 个后台 CPU 满载自旋任务与主线程争用 CPU（明确非真实低端 SoC）
            let workerCount = 3
            let cpuTasks = (0..<workerCount).map { _ in
                Task.detached(priority: .userInitiated) {
                    var value: Double = 1.0001
                    while !Task.isCancelled {
                        for _ in 0..<5_000 {
                            value = (value * 1.0000007 + 0.13).truncatingRemainder(dividingBy: 83.0)
                        }
                        if value == 12345.6789 { NSLog("q3-unlikely") }
                    }
                }
            }
            model.jumpToPage(max(0, pagesPerChapter / 3), persist: false)
            try? await Task.sleep(for: .milliseconds(600))
            let cpuContended = await measureFrameWindow(label: "cpuContention60") {
                var flips = await self.driveFlips(model, count: 60)
                flips["syntheticCPUWorkers"] = workerCount
                return flips
            }
            for task in cpuTasks { task.cancel() }

            // 加强对照：GCD 3× 核数线程超订自旋（不受 Swift 协作池线程数上限约束），逼近多核抢占争用
            let saturatedWorkers = ProcessInfo.processInfo.activeProcessorCount * 3
            let stopFlag = PerfCPUStopFlag()
            for _ in 0..<saturatedWorkers {
                DispatchQueue.global(qos: .userInitiated).async {
                    var value: Double = 1.0001
                    while !stopFlag.isStopped() {
                        for _ in 0..<5_000 {
                            value = (value * 1.0000007 + 0.13).truncatingRemainder(dividingBy: 83.0)
                        }
                        if value == 12345.6789 { NSLog("q3-unlikely") }
                    }
                }
            }
            model.jumpToPage(max(0, pagesPerChapter / 2), persist: false)
            try? await Task.sleep(for: .milliseconds(600))
            let cpuSaturated = await measureFrameWindow(label: "cpuContentionSaturated60") {
                var flips = await self.driveFlips(model, count: 60)
                flips["syntheticCPUWorkers"] = saturatedWorkers
                return flips
            }
            stopFlag.markStopped()

            finish([
                "scenario": "q3flipslong",
                "pagesPerChapterApprox": pagesPerChapter,
                "openedChapterInfo": chapterInfo,
                "coldOpen": ["openToReadyMs": opened.openToReadyMs, "openToFirstFrameMs": opened.openToFirstFrameMs],
                "longWithin60": within,
                "longCrossChapter": crossChapter,
                "cpuContention60": cpuContended,
                "cpuContentionSaturated60": cpuSaturated,
                "hostActiveProcessorCount": ProcessInfo.processInfo.activeProcessorCount,
                "caveat": "模拟器在 Mac 主机 CPU 上运行，hitch 由 CADisplayLink 间隔代理统计；低端机以合成 CPU 争用（3 线程协作池 / 3×核数 GCD 超订）代理 CPU 抢占，不等价真实低端 SoC/GPU/内存带宽。",
            ])
        } catch {
            finish(["scenario": "q3flipslong", "error": "\(error)"])
        }
    }

    // MARK: 场景 3：竖屏/横屏双页、段评图标锚点精度与遮挡

    func requestInterfaceOrientation(_ mask: UIInterfaceOrientationMask) {
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            ws.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                NSLog("Q3 geometry update failed: \(error.localizedDescription)")
            }
            for window in ws.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        }
    }

    func makeReviewSummary(maxParagraph: Int = 1000) -> ReviewRuleParser.SummaryResult {
        var counts: [Int: Int] = [:]
        var keys: [Int: String] = [:]
        for p in 1...maxParagraph {
            counts[p] = (p * 7) % 90 + 1
            keys[p] = "q3-para-\(p)"
        }
        return ReviewRuleParser.SummaryResult(counts: counts, keys: keys)
    }

    func reviewAnchorReport(label: String, model: ReaderViewModel) -> [String: Any] {
        let iconSide = ReaderReviewLayout.iconSide(scale: model.config.reviewIconScale)
        let geometry = model.plan.geometry
        let anchors = model.reviewAnchors
        let pages = model.currentDisplayPages
        let bodies = activeWindow.map { allSubviews(of: ReaderPageTextView.self, in: $0) } ?? []
        let visibleBodies: [ReaderPageTextView] = bodies.compactMap { body in
            guard body.window != nil, let contentView = body.superview else { return nil }
            let f = contentView.convert(body.frame, to: nil)
            guard let win = activeWindow, f.minX >= -1, f.maxX <= win.bounds.width + 1 else { return nil }
            return body
        }

        // 收集所有可见文本行的窗口包围盒，用于检测图标是否与正文行碰撞。
        var lineBoxes: [CGRect] = []
        var lineBoxByParaPage: [String: CGRect] = [:]
        for body in visibleBodies {
            for page in pages where page.index == body.content.pageIndex {
                for line in page.lines where !line.isTitle && !line.isImage && line.charLength > 0 {
                    guard let local = body.content.localRange(forChapterRange: NSRange(location: line.chapterPosition, length: line.charLength)),
                          let s = body.position(from: body.beginningOfDocument, offset: local.location),
                          let e = body.position(from: s, offset: local.length),
                          let tr = body.textRange(from: s, to: e) else { continue }
                    var union = CGRect.null
                    for r in body.selectionRects(for: tr).map(\.rect) where !r.isNull && r.width > 0 {
                        let wr = body.convert(r, to: nil)
                        union = union.isNull ? wr : union.union(wr)
                    }
                    if !union.isNull && union.width > 0 {
                        lineBoxes.append(union)
                        lineBoxByParaPage["\(page.index):\(line.paragraphNum)"] = union
                    }
                }
            }
        }

        var yErrors: [Double] = []
        var gapsAfterLastGlyph: [Double] = []
        var overlapCount = 0
        var outsideScreenCount = 0
        var liveMatched = 0
        var samples: [[String: Any]] = []

        for anchor in anchors {
            // 找到该段所在的列与末行
            var found: (col: Int, page: TextPage, line: TextLine)?
            for (col, page) in pages.enumerated() {
                let lines = page.lines.filter { $0.paragraphNum == anchor.paraIndex && !$0.isTitle && !$0.isImage }
                if let last = lines.max(by: { $0.lineBottom < $1.lineBottom }) {
                    found = (col, page, last)
                    break
                }
            }
            guard let found else { continue }
            let content = geometry.contentRect(column: found.col)
            guard let body = visibleBodies.first(where: {
                $0.content.pageIndex == found.page.index && $0.content.column == found.col
            }), let bodySuper = body.superview else { continue }
            let bodyWinFrame = bodySuper.convert(body.frame, to: nil)
            let anchorWindow = CGPoint(
                x: bodyWinFrame.minX + (anchor.position.x - content.minX),
                y: bodyWinFrame.minY + (anchor.position.y - (content.minY + body.content.titleHeight))
            )
            if let win = activeWindow {
                let iconRect = CGRect(x: anchorWindow.x - iconSide / 2, y: anchorWindow.y - iconSide / 2, width: iconSide, height: iconSide)
                if !win.bounds.contains(iconRect) { outsideScreenCount += 1 }
            }
            guard let local = body.content.localRange(forChapterRange: NSRange(location: found.line.chapterPosition, length: max(1, found.line.charLength))),
                  local.length > 0,
                  let ls = body.position(from: body.beginningOfDocument, offset: local.location + local.length - 1),
                  let le = body.position(from: ls, offset: 1),
                  let lr = body.textRange(from: ls, to: le) else { continue }
            let lastGlyph = body.convert(body.firstRect(for: lr), to: nil)
            guard lastGlyph.width > 0 else { continue }
            liveMatched += 1
            let yErr = abs(anchorWindow.y - lastGlyph.midY)
            yErrors.append(yErr)
            let gap = (anchorWindow.x - iconSide / 2) - lastGlyph.maxX
            gapsAfterLastGlyph.append(gap)

            let iconWinRect = CGRect(x: anchorWindow.x - iconSide / 2 + 0.5, y: anchorWindow.y - iconSide / 2 + 0.5, width: iconSide - 1, height: iconSide - 1)
            let overlaps = lineBoxes.contains { $0.intersects(iconWinRect) }
            if overlaps { overlapCount += 1 }
            if samples.count < 10 {
                samples.append([
                    "paraIndex": anchor.paraIndex,
                    "column": found.col,
                    "pageIndex": found.page.index,
                    "position": [anchor.position.x, anchor.position.y],
                    "windowPosition": [anchorWindow.x, anchorWindow.y],
                    "yErrorPt": yErr,
                    "gapAfterLastGlyphPt": gap,
                    "overlapsTextLine": overlaps,
                    "lineBoxMinX": lineBoxByParaPage["\(found.page.index):\(anchor.paraIndex)"]?.minX ?? -1,
                    "lineBoxMaxX": lineBoxByParaPage["\(found.page.index):\(anchor.paraIndex)"]?.maxX ?? -1,
                ])
            }
        }

        let expectedByGeometry = ReaderReviewLayout.anchors(
            pages: pages, plan: model.plan, summary: model.review.summary, iconSide: iconSide
        ).count
        return [
            "label": label,
            "isDoublePage": model.isDoublePage,
            "unitStride": model.unitStride,
            "currentUnit": model.currentUnit,
            "displayedPageIndices": pages.map(\.index),
            "windowSize": [activeWindow.map { Double($0.bounds.width) } ?? -1, activeWindow.map { Double($0.bounds.height) } ?? -1],
            "pageSize": [Double(geometry.pageSize.width), Double(geometry.pageSize.height)],
            "columnWidth": Double(geometry.columnWidth),
            "gutter": Double(geometry.gutter),
            "contentRect0": [
                Double(geometry.contentRect(column: 0).minX), Double(geometry.contentRect(column: 0).minY),
                Double(geometry.contentRect(column: 0).width), Double(geometry.contentRect(column: 0).height),
            ],
            "contentRect1": [
                Double(geometry.contentRect(column: 1).minX), Double(geometry.contentRect(column: 1).minY),
                Double(geometry.contentRect(column: 1).width), Double(geometry.contentRect(column: 1).height),
            ],
            "modelAnchorCount": anchors.count,
            "geometryAnchorCount": expectedByGeometry,
            "hasSummary": model.review.hasSummary,
            "liveMatchedCount": liveMatched,
            "meanAbsYErrorPt": yErrors.isEmpty ? -1 : yErrors.reduce(0, +) / Double(yErrors.count),
            "maxAbsYErrorPt": yErrors.max() ?? -1,
            "minGapAfterLastGlyphPt": gapsAfterLastGlyph.min() ?? -1,
            "textOverlapCount": overlapCount,
            "outsideScreenCount": outsideScreenCount,
            "samples": samples,
        ]
    }

    func runQ3Layout(app: AppEnvironment) async {
        let name = "版式与段评压测书"
        do {
            let target: Book
            if let existing = app.books.first(where: { $0.name == name }) {
                target = existing
            } else {
                let sentences = [
                    "清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声，挑着担子的货郎沿街叫卖，声音在巷子深处回荡。",
                    "少年站在书阁的廊下，抬头望着檐角垂下的风铃，秋风穿堂而过，铃音清脆，像是很远的地方传来的问候。",
                    "老人把茶盏轻轻搁在桌上，目光越过窗外的竹林，缓缓说道：真正难的从来不是做出选择，而是选择之后日复一日的坚持。",
                ]
                var lines = ["书名：\(name)", "作者：压测", ""]
                for chapter in 1...4 {
                    lines.append("第\(chapter)章 版式段评\(chapter)")
                    for p in 0..<70 {
                        let text = String(repeating: sentences[(p + chapter) % sentences.count], count: 1 + (p % 3)) + "第\(chapter)章段\(p)尾。"
                        lines.append("　　\(text)")
                    }
                }
                target = try await app.importLocalBook(data: Data(lines.joined(separator: "\n").utf8), fileName: name + ".txt")
            }
            app.updateReaderConfig { $0 = ReadConfig() }
            let opened = await openFreshReader(app: app, book: target, chapter: 0, pos: 0)
            guard let model = opened.model else {
                finish(["scenario": "q3layout", "error": "阅读器模型未创建"])
                return
            }
            try? await Task.sleep(for: .milliseconds(800))
            model.review.injectSummaryForTesting(makeReviewSummary())
            try? await Task.sleep(for: .milliseconds(300))

            let portraitPages = model.pages.count
            let portraitIsDouble = model.isDoublePage
            let portraitReport = reviewAnchorReport(label: "portrait", model: model)
            let shotPA = await captureShot(name: "layout-portrait-review-a", baselineKey: "q3-layout-portrait-review", overwriteBaseline: true)

            // 离开第 0 页再回来，比对同页像素可重复性
            model.jumpToPage(min(2, max(1, model.pages.count - 1)), persist: false)
            try? await Task.sleep(for: .milliseconds(900))
            model.jumpToPage(0, persist: false)
            try? await Task.sleep(for: .milliseconds(900))
            model.review.injectSummaryForTesting(makeReviewSummary())
            try? await Task.sleep(for: .milliseconds(200))
            let shotPB = await captureShot(name: "layout-portrait-review-b", baselineKey: "q3-layout-portrait-review", overwriteBaseline: false)

            // 真实请求横屏旋转
            let landscapeWindow = await measureFrameWindow(label: "rotateToLandscapeDoublePage") {
                let beforeSize = self.activeWindow?.bounds.size ?? .zero
                self.requestInterfaceOrientation(.landscapeRight)
                let deadline = CACurrentMediaTime() + 10
                var settledSince: CFTimeInterval?
                var lastPages = -1
                while CACurrentMediaTime() < deadline {
                    let size = self.activeWindow?.bounds.size ?? .zero
                    if size.width > size.height, model.isDoublePage, !model.isPaginating {
                        if lastPages == model.pages.count {
                            if settledSince == nil { settledSince = CACurrentMediaTime() }
                            if CACurrentMediaTime() - (settledSince ?? 0) > 0.25 { break }
                        } else {
                            lastPages = model.pages.count
                            settledSince = nil
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                model.review.injectSummaryForTesting(self.makeReviewSummary())
                try? await Task.sleep(for: .milliseconds(200))
                let afterSize = self.activeWindow?.bounds.size ?? .zero
                return [
                    "windowBefore": [Double(beforeSize.width), Double(beforeSize.height)],
                    "windowAfter": [Double(afterSize.width), Double(afterSize.height)],
                    "isDoublePage": model.isDoublePage,
                    "unitStride": model.unitStride,
                    "pagesAfter": model.pages.count,
                    "rotated": afterSize.width > afterSize.height && model.isDoublePage,
                ]
            }
            try? await Task.sleep(for: .milliseconds(300))
            model.review.injectSummaryForTesting(makeReviewSummary())
            try? await Task.sleep(for: .milliseconds(200))
            let landscapeReport = reviewAnchorReport(label: "landscapeDoublePage", model: model)
            let shotLA = await captureShot(name: "layout-landscape-review-a", baselineKey: "q3-layout-landscape-review", overwriteBaseline: true)

            // 横屏翻一页再翻回第 0 单元，做同页基线比对
            model.jumpToPage(min(2, max(1, model.pages.count - 1)), persist: false)
            try? await Task.sleep(for: .milliseconds(900))
            model.jumpToPage(0, persist: false)
            try? await Task.sleep(for: .milliseconds(900))
            model.review.injectSummaryForTesting(makeReviewSummary())
            try? await Task.sleep(for: .milliseconds(200))
            let shotLB = await captureShot(name: "layout-landscape-review-b", baselineKey: "q3-layout-landscape-review", overwriteBaseline: false)

            let landscapeFlips = await measureFrameWindow(label: "landscapeDoublePage40Flips") {
                await self.driveFlips(model, count: 40)
            }

            // 恢复竖屏
            requestInterfaceOrientation(.portrait)
            let portraitRestoreDeadline = CACurrentMediaTime() + 8
            while CACurrentMediaTime() < portraitRestoreDeadline {
                let size = activeWindow?.bounds.size ?? .zero
                if size.height > size.width && !model.isDoublePage && !model.isPaginating { break }
                try? await Task.sleep(for: .milliseconds(30))
            }

            finish([
                "scenario": "q3layout",
                "coldOpen": ["openToReadyMs": opened.openToReadyMs, "openToFirstFrameMs": opened.openToFirstFrameMs],
                "portrait": [
                    "pageCount": portraitPages,
                    "isDoublePage": portraitIsDouble,
                    "anchors": portraitReport,
                    "baselineSave": shotPA,
                    "repeatCompare": shotPB,
                ],
                "landscape": [
                    "pageCountBeforeFlips": landscapeWindow["pagesAfter"] as? Int ?? model.pages.count,
                    "rotationWindow": landscapeWindow,
                    "anchors": landscapeReport,
                    "baselineSave": shotLA,
                    "repeatCompare": shotLB,
                    "flips40": landscapeFlips,
                ],
            ])
        } catch {
            finish(["scenario": "q3layout", "error": "\(error)"])
        }
    }

    // MARK: 场景 4：内联图片（本地图 + 网络图首次加载 / 缓存命中 / 宽高比拉伸）

    func makeLocalTestImage(path: String) -> Bool {
        let size = CGSize(width: 900, height: 600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 0.12, green: 0.45, blue: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.15, green: 0.75, blue: 0.35, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 420, width: 900, height: 180))
            UIColor(red: 1, green: 0.85, blue: 0.1, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 680, y: 60, width: 150, height: 150))
            UIColor.white.setFill()
            for i in 0..<6 { ctx.fill(CGRect(x: 40 + i * 140, y: 240, width: 70, height: 70)) }
        }
        guard let data = image.pngData() else { return false }
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func pageIndexForImageSrc(containing needle: String, in model: ReaderViewModel) -> Int? {
        for (index, page) in model.pages.enumerated() {
            for line in page.lines where line.isImage {
                for column in line.columns {
                    if case .image(let image) = column, image.src.contains(needle) { return index }
                }
            }
        }
        return nil
    }

    func attachmentMetrics(for model: ReaderViewModel) -> [[String: Any]] {
        // q3images 三张测试图的原始尺寸（按正文出现顺序）：本地 900×600、网络宽图 1200×800、网络竖图 800×1200
        let naturalSizes = [CGSize(width: 900, height: 600), CGSize(width: 1200, height: 800), CGSize(width: 800, height: 1200)]
        let paper = model.palette(for: .light).background
        var results: [[String: Any]] = []
        var order = 0
        for unit in 0..<model.unitCount {
            for content in model.pageDisplayContents(forUnit: unit, scheme: .light) {
                let body = content.bodyAttributed
                body.enumerateAttribute(.attachment, in: NSRange(location: 0, length: body.length), options: []) { value, range, _ in
                    guard let att = value as? NSTextAttachment, let image = att.image else { return }
                    let box = att.bounds.size
                    let natural = order < naturalSizes.count ? naturalSizes[order] : nil
                    order += 1
                    let scan = renderedContentRect(in: image, paper: paper)
                    let drawn = scan.rect
                    let naturalAspect = natural.map { Double($0.width / $0.height) } ?? 0
                    let drawnAspect = drawn.flatMap { $0.height > 0 ? Double($0.width / $0.height) : nil } ?? 0
                    var windowRect: [Double] = []
                    if let win = activeWindow,
                       let bodyView = allSubviews(of: ReaderPageTextView.self, in: win).first(where: {
                           $0.window != nil && $0.content.pageIndex == content.pageIndex && $0.content.column == content.column
                       }),
                       let s = bodyView.position(from: bodyView.beginningOfDocument, offset: range.location),
                       let e = bodyView.position(from: s, offset: 1),
                       let tr = bodyView.textRange(from: s, to: e) {
                        let r = bodyView.convert(bodyView.firstRect(for: tr), to: nil)
                        windowRect = [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
                    }
                    results.append([
                        "pageIndex": content.pageIndex,
                        "localIndex": range.location,
                        "boxPt": [Double(box.width), Double(box.height)],
                        "renderedImagePtSize": [Double(image.size.width), Double(image.size.height)],
                        "drawnRectPt": drawn.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] } ?? [],
                        "drawnAspect": drawnAspect,
                        "naturalAspect": naturalAspect,
                        "stretchRatio": naturalAspect > 0 ? drawnAspect / naturalAspect : 0,
                        "fittedScale": (drawn != nil && natural != nil) ? Double(drawn!.width / natural!.width) : 0,
                        "paperCornerMatches": scan.paperMatches,
                        "windowRectPt": windowRect,
                    ])
                }
            }
        }
        return results
    }

    /// 像素扫描附件渲染画布：返回非纸色内容包围盒（pt）及角落留白是否与页面纸色一致。
    func renderedContentRect(in image: UIImage, paper: ReaderRGBA) -> (rect: CGRect?, paperMatches: Bool) {
        guard let cg = image.cgImage else { return (nil, false) }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return (nil, false) }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        return pixels.withUnsafeMutableBytes { raw -> (rect: CGRect?, paperMatches: Bool) in
            guard let rawBase = raw.baseAddress else { return (nil, false) }
            let base = rawBase.assumingMemoryBound(to: UInt8.self)
            guard let ctx = CGContext(
                data: rawBase, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return (nil, false) }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            let paperRGB = (Int((paper.r * 255).rounded()), Int((paper.g * 255).rounded()), Int((paper.b * 255).rounded()))
            let corner = (Int(base[0]), Int(base[1]), Int(base[2]))
            let paperMatches = abs(corner.0 - paperRGB.0) <= 2 && abs(corner.1 - paperRGB.1) <= 2 && abs(corner.2 - paperRGB.2) <= 2
            var minX = w, minY = h, maxX = -1, maxY = -1
            for y in 0..<h {
                let row = y * w * 4
                for x in 0..<w {
                    let i = row + x * 4
                    if abs(Int(base[i]) - corner.0) > 16 || abs(Int(base[i + 1]) - corner.1) > 16 || abs(Int(base[i + 2]) - corner.2) > 16 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
            guard maxX >= minX, maxY >= minY else { return (nil, paperMatches) }
            let scale = CGFloat(w) / max(1, image.size.width)
            let rect = CGRect(
                x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
                width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale
            )
            return (rect, paperMatches)
        }
    }

    func runQ3Images(app: AppEnvironment) async {
        URLCache.shared.removeAllCachedResponses()
        let args = ProcessInfo.processInfo.arguments
        var port = 18765
        if let idx = args.firstIndex(of: "--perf-http-port"), args.indices.contains(idx + 1) {
            port = Int(args[idx + 1]) ?? port
        }
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            finish(["scenario": "q3images", "error": "Documents 不可用"])
            return
        }
        let localPath = docs.appendingPathComponent("q3_local_900x600.png").path
        _ = makeLocalTestImage(path: localPath)
        let runTag = String(UUID().uuidString.prefix(8))
        let name = "内联图片压测书\(runTag)"
        let wideURL = "http://127.0.0.1:\(port)/net_wide.png?r=\(runTag)"
        let portraitURL = "http://127.0.0.1:\(port)/net_portrait.png?r=\(runTag)"

        let text = """
        书名：\(name)
        作者：压测

        第1章 图文混排
        　　清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声。这一段用于检验本地 file 图片与正文混排的位置与比例。
        <img src="file://\(localPath)" alt="本地图">
        　　少年站在书阁的廊下，抬头望着檐角垂下的风铃，下面是网络宽图（首次加载有服务端延迟）。
        <img src="\(wideURL)" alt="网络宽图">
        　　老人把茶盏轻轻搁在桌上，下面是网络竖图（服务端延迟更长），用于检验宽高比是否拉伸。
        <img src="\(portraitURL)" alt="网络竖图">
        　　山道两旁古木参天，阳光穿过层层叠叠的枝叶，在地上洒下细碎的光斑。

        第2章 无图章节
        　　夜雨敲打着窗棂，桌上的油灯忽明忽暗，她翻开那本旧书。这一章没有图片，用于切走再切回验证内存缓存命中。
        """ + String(repeating: "　　夜雨敲打着窗棂，桌上的油灯忽明忽暗，泛黄的纸页间夹着一片早已干枯的枫叶。\n", count: 40)

        do {
            let book = try await app.importLocalBook(data: Data(text.utf8), fileName: name + ".txt")
            app.updateReaderConfig { $0 = ReadConfig() }
            let opened = await openFreshReader(app: app, book: book, chapter: 0, pos: 0)
            guard let model = opened.model else {
                finish(["scenario": "q3images", "error": "阅读器模型未创建"])
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            let initialImageVersion = model.imageVersion
            let widePage = pageIndexForImageSrc(containing: "net_wide.png", in: model)
            let portraitPage = pageIndexForImageSrc(containing: "net_portrait.png", in: model)

            // 在图片尚未返回前截占位图
            var placeholderShots: [[String: Any]] = []
            if let widePage {
                model.jumpToPage(widePage, persist: false)
                try? await Task.sleep(for: .milliseconds(350))
                placeholderShots.append(await captureShot(name: "image-placeholder-wide", baselineKey: "q3-image-placeholder-wide", overwriteBaseline: true))
            }
            if let portraitPage {
                model.jumpToPage(portraitPage, persist: false)
                try? await Task.sleep(for: .milliseconds(250))
                placeholderShots.append(await captureShot(name: "image-placeholder-portrait", baselineKey: "q3-image-placeholder-portrait", overwriteBaseline: false))
            }

            // 监听 imageVersion 每次变化（handleRemoteImageLoaded 每次都会递增并触发重建）
            resetBuildStats()
            let versionTrackStart = CACurrentMediaTime()
            var versionEvents: [[String: Any]] = []
            var lastVersion = initialImageVersion
            let loadDeadline = CACurrentMediaTime() + 20
            while CACurrentMediaTime() < loadDeadline {
                let v = model.imageVersion
                if v != lastVersion {
                    versionEvents.append([
                        "imageVersion": v,
                        "atMsSinceTrackStart": (CACurrentMediaTime() - versionTrackStart) * 1000,
                        "mainThreadBuildMsSoFar": documentBuildRecords.reduce(0) { $0 + $1.durationMs },
                    ])
                    lastVersion = v
                }
                if versionEvents.count >= 2 { break }
                try? await Task.sleep(for: .milliseconds(5))
            }
            try? await Task.sleep(for: .milliseconds(600))
            let buildsDuringRemoteLoad = buildSummary()

            // 检查所有附件 bounds 与真实图片宽高比
            let metrics = attachmentMetrics(for: model)

            // 进入加载完成后的页截图（与占位图同页对比）
            var loadedShots: [[String: Any]] = []
            if let widePage {
                model.jumpToPage(widePage, persist: false)
                try? await Task.sleep(for: .milliseconds(800))
                loadedShots.append(await captureShot(name: "image-loaded-wide-a", baselineKey: "q3-image-loaded-wide", overwriteBaseline: true))
            }
            if let portraitPage {
                model.jumpToPage(portraitPage, persist: false)
                try? await Task.sleep(for: .milliseconds(800))
                loadedShots.append(await captureShot(name: "image-loaded-portrait-a", baselineKey: "q3-image-loaded-portrait", overwriteBaseline: true))
            }

            // 切到第 2 章再切回第 1 章：ReaderImageLoader 内存缓存应命中（不再发网络请求，也不应再触发 imageVersion 重排）
            resetBuildStats()
            let versionBeforeRevisit = model.imageVersion
            let revisitStart = CACurrentMediaTime()
            model.jumpToChapter(1, position: 0)
            _ = await waitReaderReady(model, chapter: 1, timeout: 15)
            model.jumpToChapter(0, position: 0)
            _ = await waitReaderReady(model, chapter: 0, timeout: 15)
            if let widePage {
                model.jumpToPage(widePage, persist: false)
                try? await Task.sleep(for: .milliseconds(600))
            }
            let revisitMs = (CACurrentMediaTime() - revisitStart) * 1000
            let revisitBuilds = buildSummary()
            let revisitImageVersionDelta = model.imageVersion - versionBeforeRevisit
            let repeatShot = await captureShot(name: "image-loaded-wide-repeat", baselineKey: "q3-image-loaded-wide", overwriteBaseline: false)

            // 用阅读器视图坐标和 system UIGraphicsImageRenderer 渲染尺寸交叉验证
            let winSize = activeWindow?.bounds.size ?? .zero
            finish([
                "scenario": "q3images",
                "httpPort": port,
                "viewportPt": [Double(winSize.width), Double(winSize.height)],
                "openToFirstFrameMs": opened.openToFirstFrameMs,
                "widePageIndex": widePage ?? -1,
                "portraitPageIndex": portraitPage ?? -1,
                "placeholderImageVersion": initialImageVersion,
                "placeholderShots": placeholderShots,
                "remoteImageVersionEvents": versionEvents,
                "buildsDuringRemoteLoadWindow": buildsDuringRemoteLoad,
                "attachmentMetrics": metrics,
                "loadedShots": loadedShots,
                "revisitCacheCheck": [
                    "wallMs": revisitMs,
                    "imageVersionDelta": revisitImageVersionDelta,
                    "builds": revisitBuilds,
                    "repeatCompare": repeatShot,
                ],
            ])
        } catch {
            finish(["scenario": "q3images", "error": "\(error)"])
        }
    }
}

private final class PerfCPUStopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false

    func markStopped() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    func isStopped() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }
}
