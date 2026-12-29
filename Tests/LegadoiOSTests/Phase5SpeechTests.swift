import Testing
import Foundation
import MediaPlayer
import AVFoundation
@testable import LegadoiOS
import LegadoCore
import LegadoStorage
import LegadoReader
import LegadoPlayback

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

/// 模拟不响应任务取消的慢章节请求：只有测试显式 open 后才返回。
@MainActor
private final class ChapterContentGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var started = false
    private(set) var finished = false

    func wait() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        continuation?.resume()
        continuation = nil
    }

    func markFinished() { finished = true }
}

@Suite("Phase 5 听书与 TTS", .serialized)
@MainActor
struct Phase5SpeechTests {

    private func makeEnvironment() async throws -> (app: AppEnvironment, path: String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legado-phase5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("test.db").path
        let store = try LegadoStore(path: path)
        let app = AppEnvironment(store: store)
        await app.refreshBooks()
        return (app, path)
    }

    private func sampleBook(in app: AppEnvironment) async throws -> Book {
        try await app.importLocalBook(data: Data(LocalBookImporter.uiTestSampleText().utf8), fileName: "测试样书.txt")
    }

    private func waitUntil(timeout: TimeInterval = 8, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                Issue.record("等待条件超时")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - 设置 / 引擎管理

    @Test("朗读设置默认值、宽容解码与往返；HTTP 引擎 CRUD/选择/导入导出/删除")
    func settingsAndEngineManagement() async throws {
        let defaults = AppSettings()
        #expect(defaults.ttsEngine == "")
        #expect(defaults.ttsSpeechRate == 5)
        #expect(defaults.ttsUseStream == false)
        #expect(defaults.ttsCacheEnabled == true)
        #expect(defaults.ttsFollowManualPage == false)
        // 旧设置 JSON（无朗读字段）解码后使用默认值
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(legacy.ttsEngine == "")
        #expect(legacy.ttsSpeechRate == 5)
        #expect(legacy.ttsCacheEnabled)
        // 往返
        var custom = AppSettings()
        custom.ttsEngine = "42"
        custom.ttsSpeechRate = 8
        custom.ttsUseStream = true
        custom.ttsCacheEnabled = false
        custom.ttsFollowManualPage = true
        let roundTrip = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(custom))
        #expect(roundTrip == custom)

        let (app, path) = try await makeEnvironment()
        defer { app.updateSettings { $0 = AppSettings() } }
        #expect(app.httpTTSEngines.isEmpty)
        #expect(app.selectedSpeechEngine() == .system)

        var engine1 = HttpTTS(
            id: 0, name: "引擎一", url: "https://tts.example/one?text={{speakText}}",
            contentType: "audio/mpeg", header: "{\"A\":\"1\"}",
            jsLib: "function f(){}", pauseDuration: 200,
            loginInfo: "{\"token\":\"t\"}", loginHeader: "{\"X-L\":\"1\"}"
        )
        let saved1 = try await app.saveHttpTTS(engine1)
        #expect(saved1.id == 1)
        engine1 = saved1
        #expect(app.httpTTSEngines.count == 1)
        #expect(app.httpTTSEngines.first?.loginInfo == "{\"token\":\"t\"}")
        #expect(app.httpTTSEngines.first?.loginHeader == "{\"X-L\":\"1\"}")

        let saved2 = try await app.saveHttpTTS(HttpTTS(id: 0, name: "引擎二", url: "https://tts.example/two"))
        #expect(saved2.id == 2)
        #expect(app.httpTTSEngines.map(\.id) == [1, 2])

        // 更新已有引擎
        var updated = engine1
        updated.name = "引擎一改"
        updated.pauseDuration = 500
        _ = try await app.saveHttpTTS(updated)
        #expect(app.httpTTSEngines.first?.name == "引擎一改")
        #expect(app.httpTTSEngines.first?.pauseDuration == 500)

        // 持久化到新数据库连接读回
        let reopened = try LegadoStore(path: path)
        let stored = try await reopened.httpTTSEngines()
        #expect(stored.map(\.id) == [1, 2])
        #expect(stored.first?.name == "引擎一改")
        #expect(stored.first?.loginInfo == "{\"token\":\"t\"}")

        // 选择 HTTP 引擎并持久化到设置
        app.selectSpeechEngine(.http(updated))
        #expect(app.settings.ttsEngine == "1")
        #expect(app.selectedSpeechEngine().engineID == 1)
        app.updateSettings { $0.ttsSpeechRate = 9 }
        #expect(app.settings.ttsSpeechRate == 9)
        app.selectSpeechEngine(.system)
        #expect(app.settings.ttsEngine == "")
        #expect(app.selectedSpeechEngine() == .system)

        // 导出 / 导入（更新 1 个 + 新增 1 个）
        let exportData = try app.exportHttpTTSEnginesData()
        let exported = try JSONDecoder().decode([HttpTTS].self, from: exportData)
        #expect(exported.count == 2)
        let importJSON = """
        [
          {"id": 1, "name": "导入覆盖", "url": "https://tts.example/import1", "pauseDuration": 120},
          {"id": 5, "name": "导入新增", "url": "https://tts.example/import5"}
        ]
        """
        let summary = try await app.importHttpTTSEngines(data: Data(importJSON.utf8))
        #expect(summary.imported == 1)
        #expect(summary.updated == 1)
        #expect(app.httpTTSEngines.count == 3)
        #expect(app.httpTTSEngines.first { $0.id == 1 }?.name == "导入覆盖")
        #expect(app.httpTTSEngines.first { $0.id == 5 }?.name == "导入新增")
        let reopened2 = try LegadoStore(path: path)
        #expect(try await reopened2.httpTTSEngines().count == 3)

        // 单对象导入 & 非法 JSON
        let single = try await app.importHttpTTSEngines(data: Data("{\"id\": 6, \"name\": \"单个\", \"url\": \"https://tts.example/6\"}".utf8))
        #expect(single.imported == 1 && single.updated == 0)
        var invalidThrew = false
        do {
            _ = try await app.importHttpTTSEngines(data: Data("not-json".utf8))
        } catch {
            invalidThrew = true
        }
        #expect(invalidThrew)
        var numberThrew = false
        do {
            _ = try await app.importHttpTTSEngines(data: Data("123".utf8))
        } catch {
            numberThrew = true
        }
        #expect(numberThrew)

        // 选择后删除：设置回退系统引擎
        app.selectSpeechEngine(.http(app.httpTTSEngines.first { $0.id == 1 }!))
        #expect(app.settings.ttsEngine == "1")
        try await app.deleteHttpTTS(id: 1)
        #expect(app.httpTTSEngines.contains { $0.id == 1 } == false)
        #expect(app.settings.ttsEngine == "")
        #expect(app.selectedSpeechEngine() == .system)

        // 音频缓存统计与清理
        let stats = await app.audioCacheStats()
        #expect(stats.count >= 0)
        await app.clearAudioCache()
        let cleared = await app.audioCacheStats()
        #expect(cleared.count == 0 && cleared.bytes == 0)
    }

    // MARK: - 阅读器朗读集成

    @Test("阅读器：开启朗读、引擎切换、上下句、跟随/脱离、定时与停止")
    func readerReadAloudIntegration() async throws {
        let (app, _) = try await makeEnvironment()
        defer { app.readAloud.stop() }
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        #expect(model.state == .ready)
        try await waitUntil { !model.isPaginating && model.pages.count > 1 }
        #expect(model.readAloudStateCode == 0)
        #expect(model.readAloudItemDisplayIndex == 0)
        #expect(!model.isReadAloudActive)
        #expect(!model.showsReadAloudReturnBar)

        // 从当前页开始朗读（默认系统引擎）
        model.startReadAloudFromCurrentPosition()
        try await waitUntil { model.isReadAloudActive && model.aloudHighlight != nil }
        let controller = app.readAloud
        #expect(controller.state == .playing)
        #expect(controller.bookID == book.bookUrl)
        #expect(controller.chapterIndex == 0)
        #expect(controller.items.count > 1)
        #expect(model.readAloudStateCode == 1)
        #expect(model.readAloudItemDisplayIndex == 1)
        #expect(model.aloudHighlight?.chapterIndex == 0)
        #expect(model.aloudHighlight?.isTitle == true)
        #expect((model.aloudHighlight?.length ?? 0) > 0)
        #expect(!model.showsReadAloudReturnBar)

        // 替换为桩引擎，保证后续索引断言不受系统 TTS 回调时序影响
        let stub = StubTTSEngine()
        controller.switchEngine(selection: .system, engine: stub)
        #expect(controller.state == .playing)
        #expect(stub.spoken.count == 1)

        // 下一句：高亮与探针索引同步
        #expect(controller.nextSentence())
        #expect(controller.currentIndex == 1)
        #expect(model.readAloudItemDisplayIndex == 2)
        #expect(model.aloudHighlight?.text == controller.currentItem?.text)
        #expect(model.aloudHighlight?.isTitle == false)
        #expect(model.aloudHighlight?.position == controller.currentItem?.canonicalPosition)
        #expect(stub.spoken.last?.text == controller.currentItem?.text)

        // 手动翻页（默认不跟随）：脱离跟随并出现快捷条
        let beforeFollowDetach = controller.followReadAloudPosition
        #expect(beforeFollowDetach)
        model.goNextPage()
        #expect(!controller.followReadAloudPosition)
        #expect(model.followReadAloud == false)
        #expect(model.showsReadAloudReturnBar)
        // 再次手动翻页仍保持脱离
        if model.pageIndex + 1 < model.pages.count {
            model.goNextPage()
            #expect(!controller.followReadAloudPosition)
        }

        // 回到朗读位置：恢复跟随并跳到高亮所在页
        model.returnToReadAloud()
        #expect(controller.followReadAloudPosition)
        #expect(!model.showsReadAloudReturnBar)
        if let highlight = model.aloudHighlight {
            let expected = model.pageIndex(forChapterPosition: highlight.position, in: model.pages)
            #expect(model.pageIndex == expected || model.pageIndex == (expected - (expected % 2)))
        }

        // 手动翻页跟随开启：手动翻页后从当前页重新开始（保持跟随）
        app.updateSettings { $0.ttsFollowManualPage = true }
        model.goNextPage()
        try await waitUntil { controller.isActive && controller.followReadAloudPosition }
        #expect(controller.followReadAloudPosition)
        app.updateSettings { $0.ttsFollowManualPage = false }
        // 重新换回桩引擎避免系统 TTS 干扰后续断言
        let stub2 = StubTTSEngine()
        controller.switchEngine(selection: .system, engine: stub2)

        // 语速与定时
        model.setReadAloudSpeechRate(8)
        #expect(app.settings.ttsSpeechRate == 8)
        #expect(controller.speechRate == 8)
        model.setReadAloudSpeechRate(99)
        #expect(app.settings.ttsSpeechRate == 15 && controller.speechRate == 15)
        model.setReadAloudSpeechRate(-3)
        #expect(app.settings.ttsSpeechRate == 0 && controller.speechRate == 0)

        model.setReadAloudTimer(.minutes30)
        #expect(controller.sleepMinutesRemaining == 30)
        #expect(controller.chapterStopRemaining == 0)
        #expect(model.readAloudTimerStatusText.contains("30"))
        model.setReadAloudTimer(.chapters1)
        #expect(controller.sleepMinutesRemaining == nil)
        #expect(controller.chapterStopRemaining == 1)
        #expect(model.readAloudTimerStatusText.contains("1"))
        model.setReadAloudTimer(.remainingChapters)
        #expect(controller.chapterStopRemaining == model.chapters.count - controller.chapterIndex)
        model.setReadAloudTimer(.off)
        #expect(controller.sleepMinutesRemaining == nil && controller.chapterStopRemaining == 0)
        #expect(model.readAloudTimerStatusText == "未设置定时")

        // 停止：清空高亮与探针
        model.stopReadAloud()
        #expect(controller.state == .idle)
        #expect(model.aloudHighlight == nil)
        #expect(model.readAloudStateCode == 0)
        #expect(model.readAloudItemDisplayIndex == 0)
        #expect(!model.showsReadAloudReturnBar)

        // 引擎选择切换写入设置
        _ = try await app.saveHttpTTS(HttpTTS(id: 0, name: "测试引擎", url: "https://tts.example/tts"))
        let httpEngine = try #require(app.httpTTSEngines.first)
        model.selectReadAloudEngine(.http(httpEngine))
        #expect(app.settings.ttsEngine == String(httpEngine.id))
        #expect(app.selectedSpeechEngine().engineID == httpEngine.id)
        model.selectReadAloudEngine(.system)
        #expect(app.settings.ttsEngine == "")
    }

    // MARK: - 附属条朗读入口（方案 C）

    @Test("附属条进入动作：未激活先启动后跳句、已激活续播/直接跳句、退出继续播放且显式停止才停")
    func accessoryReadAloudActions() async throws {
        let (app, _) = try await makeEnvironment()
        defer { app.readAloud.stop() }
        let book = try await sampleBook(in: app)

        // 呈现请求携带动作；默认值不影响既有调用
        app.openReader(book)
        #expect(app.readerPresentation?.autoReadAloudAction == ReaderAutoReadAloudAction.none)
        app.openReader(book, autoReadAloudAction: .nextSentence)
        #expect(app.readerPresentation?.autoReadAloudAction == .nextSentence)
        #expect(app.readerPresentation?.book.bookUrl == book.bookUrl)
        app.readerPresentation = nil

        // 未激活 + .play：进入阅读器后从当前页开始朗读
        let playModel = ReaderViewModel(app: app, book: book, autoReadAloudAction: .play)
        await playModel.start()
        #expect(playModel.state == .ready)
        try await waitUntil { playModel.isReadAloudActive && playModel.aloudHighlight != nil }
        let controller = app.readAloud
        #expect(controller.state == .playing)
        #expect(controller.bookID == book.bookUrl)
        #expect(controller.currentIndex == 0)
        #expect(playModel.isReadAloudPlaying && playModel.isReadAloudActive)

        // 替换为桩引擎，避免系统 TTS 回调时序影响后续断言
        let stub = StubTTSEngine()
        controller.switchEngine(selection: .system, engine: stub)
        #expect(stub.spoken.count == 1)

        // 已激活 + .play：只恢复播放，不重启会话
        controller.pause()
        #expect(controller.state == .paused)
        let resumeModel = ReaderViewModel(app: app, book: book, autoReadAloudAction: .play)
        await resumeModel.start()
        #expect(controller.state == .playing)
        #expect(controller.currentIndex == 0)
        #expect(stub.resumeCount == 1)
        #expect(stub.spoken.count == 1)

        // 已激活 + .nextSentence：直接跳下一句，不重启会话
        let nextModel = ReaderViewModel(app: app, book: book, autoReadAloudAction: .nextSentence)
        await nextModel.start()
        #expect(controller.currentIndex == 1)
        #expect(stub.spoken.count == 2)
        #expect(stub.spoken.last?.text == controller.currentItem?.text)

        // 已激活 + .previousSentence：回到上一句
        let prevModel = ReaderViewModel(app: app, book: book, autoReadAloudAction: .previousSentence)
        await prevModel.start()
        #expect(controller.currentIndex == 0)
        #expect(stub.spoken.count == 3)

        // 退出阅读器：朗读继续（不随页面退出停止），由附属条接管控制
        nextModel.suspendForDismiss()
        #expect(controller.state == .playing)
        #expect(nextModel.isReadAloudActive && nextModel.isReadAloudPlaying)

        // 附属条停止：显式停止后才回到 idle，原因为 user，无错误残留
        controller.stop()
        #expect(controller.state == .idle)
        #expect(controller.lastStopReason == .user)
        #expect(controller.lastError == nil)
        #expect(!nextModel.isReadAloudActive && !nextModel.isReadAloudPlaying)

        // 未激活 + .nextSentence：启动会话后跳下一句
        let coldNextModel = ReaderViewModel(app: app, book: book, autoReadAloudAction: .nextSentence)
        await coldNextModel.start()
        try await waitUntil { coldNextModel.isReadAloudActive }
        let stub2 = StubTTSEngine()
        controller.switchEngine(selection: .system, engine: stub2)
        #expect(controller.currentIndex == 1)
        #expect(stub2.spoken.last?.text == controller.currentItem?.text)
        // 退出阅读器不打断朗读，需显式停止
        coldNextModel.suspendForDismiss()
        #expect(controller.state == .playing)
        controller.stop()
        #expect(controller.state == .idle)

        // 退出后才开始加载的阅读器：待执行的朗读动作不得启动播放
        let dismissedModel = ReaderViewModel(app: app, book: book, autoReadAloudAction: .play)
        dismissedModel.suspendForDismiss()
        await dismissedModel.start()
        try await Task.sleep(for: .milliseconds(120))
        #expect(controller.state == .idle)
    }

    // MARK: - 后台续播后重进阅读器

    @Test("后台跨章续播后重进：恢复跟随并对齐朗读页；目录显式跳章不被拉回；停止后清空高亮")
    func reopenAfterBackgroundReadAloudAlignsToSpeech() async throws {
        let (app, _) = try await makeEnvironment()
        defer { app.readAloud.stop() }
        app.installReadAloudBridge()
        let book = try await sampleBook(in: app)
        let model1 = ReaderViewModel(app: app, book: book)
        await model1.start()
        try await waitUntil { model1.state == .ready && !model1.isPaginating && model1.pages.count > 1 }
        model1.startReadAloudFromCurrentPosition()
        try await waitUntil { model1.isReadAloudActive && model1.aloudHighlight != nil }
        let controller = app.readAloud
        let stub = StubTTSEngine()
        controller.switchEngine(selection: .system, engine: stub)

        // 退出阅读器后在后台继续朗读并跨章
        model1.suspendForDismiss()
        var iterations = 0
        while controller.chapterIndex < 2, iterations < 6_000 {
            iterations += 1
            stub.finish()
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(controller.chapterIndex >= 2)
        // 模拟用户此前手动翻过页：脱离跟随
        controller.detachForManualNavigation()
        #expect(!controller.followReadAloudPosition)

        // 等待 App 层合并落盘（800ms 防抖 + 异步写库），按条件等待而非固定睡眠
        try await waitUntil {
            app.books.first { $0.bookUrl == book.bookUrl }?.durChapterIndex == controller.chapterIndex
        }
        let shelfBook = try #require(app.books.first { $0.bookUrl == book.bookUrl })
        #expect(shelfBook.durChapterIndex == controller.chapterIndex)

        // 重新打开：恢复跟随并落在当前朗读句所在章/页
        let reopened = ReaderViewModel(app: app, book: shelfBook)
        await reopened.start()
        try await waitUntil { reopened.state == .ready && !reopened.isPaginating }
        try await waitUntil { reopened.chapterIndex == controller.chapterIndex }
        #expect(controller.followReadAloudPosition)
        let highlight = try #require(controller.highlight)
        #expect(reopened.aloudHighlight?.chapterIndex == controller.chapterIndex)
        let expectedPage = reopened.pageIndex(forChapterPosition: highlight.position, in: reopened.pages)
        #expect(reopened.pageIndex == expectedPage)

        // 从目录显式跳章进入：保持用户选择并脱离跟随，不被朗读拉回
        let tocJump = ReaderViewModel(app: app, book: shelfBook, startChapterIndex: 0, startChapterPos: 0)
        await tocJump.start()
        try await waitUntil { tocJump.state == .ready && !tocJump.isPaginating }
        try await Task.sleep(for: .milliseconds(200))
        #expect(tocJump.chapterIndex == 0)
        #expect(!controller.followReadAloudPosition)

        // 停止：高亮清空
        reopened.stopReadAloud()
        #expect(reopened.aloudHighlight == nil)
        #expect(controller.state == .idle)
    }

    @Test("慢旧章未结束时切到新章：新章就绪即解除分页锁，旧章迟到结果不回灌")
    func supersededSlowChapterLoadDoesNotBlockNewChapter() async throws {
        let (app, _) = try await makeEnvironment()
        let book = try await sampleBook(in: app)
        let gate = ChapterContentGate()
        let model = ReaderViewModel(app: app, book: book, chapterContentLoader: { book, chapter, chapters in
            if chapter.index == 1 {
                await gate.wait()
                let result = try await app.readerContent(book: book, chapter: chapter, chapters: chapters)
                gate.markFinished()
                return result
            }
            return try await app.readerContent(book: book, chapter: chapter, chapters: chapters)
        })
        defer { model.suspendForDismiss() }
        await model.start()
        #expect(model.state == .ready)
        #expect(model.chapterIndex == 0)
        #expect(model.chapters.count > 2)

        model.jumpToChapter(1)
        try await waitUntil { gate.started && model.isPaginating }

        // 第 1 章仍卡在 loader（不响应取消）时跳到第 2 章；第 2 章就绪后 isPaginating 必须立即解除。
        model.jumpToChapter(2)
        try await waitUntil { model.chapterIndex == 2 && model.state == .ready && !model.isPaginating }
        #expect(!model.isCurlLocked)

        // 旧请求随后迟到返回，不能覆盖新章或重新置忙碌。
        gate.open()
        try await waitUntil { gate.finished }
        await Task.yield()
        #expect(model.chapterIndex == 2)
        #expect(!model.isPaginating)
        #expect(model.pages.allSatisfy { $0.chapterIndex == 2 })
    }

    // MARK: - 系统桥（中断 / 耳机 / Now Playing）

    @Test("系统桥：音频打断暂停与恢复、耳机拔出暂停、Now Playing 同步")
    func systemBridgeInterruptionAndNowPlaying() async throws {
        let controller = ReadAloudController()
        let stub = StubTTSEngine()
        let bridge = ReadAloudSystemBridge(controller: controller)
        bridge.activate()
        defer {
            controller.stop()
            bridge.deactivate()
        }
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)
        // 锁屏/控制中心：禁用 ±15s 跳过，上一首/下一首映射为句跳转
        let remote = MPRemoteCommandCenter.shared()
        #expect(!remote.skipForwardCommand.isEnabled)
        #expect(!remote.skipBackwardCommand.isEnabled)
        #expect(remote.nextTrackCommand.isEnabled)
        #expect(remote.previousTrackCommand.isEnabled)

        let paragraphs = [
            SpeechParagraph(id: "p0", text: "第一段正文。", chapterPosition: 0),
            SpeechParagraph(id: "p1", text: "第二段正文。", chapterPosition: 6)
        ]
        let chapter = SpeechChapter(chapterIndex: 0, title: "第一章", paragraphs: paragraphs)
        controller.start(
            bookName: "测试书", bookID: "local://book-1", chapter: chapter, totalChapters: 2,
            selection: .system, engine: stub, provider: { _ in nil }
        )
        #expect(controller.state == .playing)
        try await waitUntil { stub.spoken.count == 1 }
        #expect(stub.spoken.count == 1)
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        #expect((info?[MPMediaItemPropertyTitle] as? String) == "第一段正文。")
        #expect((info?[MPMediaItemPropertyArtist] as? String) == "测试书")
        #expect((info?[MPMediaItemPropertyAlbumTitle] as? String) == "第一章")
        #expect((info?[MPNowPlayingInfoPropertyPlaybackRate] as? Double) == 1.0)
        // 朗读不是直播流：标成 live 后 iOS 会把暂停键换成停止键（且进度条显示“直播”）。
        #expect((info?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool) != true)
        #expect(!MPRemoteCommandCenter.shared().stopCommand.isEnabled)
        // 暂停 → 播放速率 0
        controller.pause()
        #expect((MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double) == 0.0)
        controller.resume()

        // 来电/音频打断：开始暂停，结束时按 shouldResume 恢复
        bridge.handleInterruptionBegan()
        #expect(controller.state == .paused)
        #expect(bridge.lastInterruptionAction == "paused")
        bridge.handleInterruptionEnded(shouldResume: true)
        #expect(controller.state == .playing)
        #expect(bridge.lastInterruptionAction == "resumed")
        bridge.handleInterruptionEnded(shouldResume: false)
        #expect(controller.state == .playing)

        // 打断结束但未授权恢复：保持暂停
        bridge.handleInterruptionBegan()
        bridge.handleInterruptionEnded(shouldResume: false)
        #expect(controller.state == .paused)
        #expect(bridge.lastInterruptionAction == "stayedPaused")

        // 非播放状态下打断：忽略
        controller.stop()
        bridge.handleInterruptionBegan()
        #expect(bridge.lastInterruptionAction == "ignored")
        // 停止后 Now Playing 清空
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)

        // 耳机拔出（旧设备不可用）暂停
        controller.start(
            bookName: "测试书", bookID: "local://book-1", chapter: chapter, totalChapters: 2,
            selection: .system, engine: stub, provider: { _ in nil }
        )
        #expect(controller.state == .playing)
        bridge.handleRouteChange(reason: .oldDeviceUnavailable)
        #expect(controller.state == .paused)
        bridge.handleRouteChange(reason: .routeConfigurationChange)
        #expect(controller.state == .paused)
        controller.resume()
        // 新设备可用不暂停
        bridge.handleRouteChange(reason: .newDeviceAvailable)
        #expect(controller.state == .playing)
    }

    @Test("手动翻页跟随：页首在段中且带跨页标点残留时，从新页首字起读且不翻回前一页")
    func manualPageFollowStartsAtExactPageTop() async throws {
        let (app, _) = try await makeEnvironment()
        defer { app.readAloud.stop() }
        let book = try await sampleBook(in: app)
        let model = ReaderViewModel(app: app, book: book)
        await model.start()
        try await waitUntil { !model.isPaginating && model.pages.count > 1 }
        #expect(model.state == .ready)

        // 独立计算本章正文段落区间，挑一个页首严格落在段内的页（跨页段）
        let raw = try await app.readerContent(book: book, chapter: model.chapters[0], chapters: model.chapters)
        let processed = ContentProcessor.processDetailed(
            html: raw.content, title: raw.title,
            options: ContentProcessor.Options(
                reSegment: book.readConfig?.reSegment ?? false,
                removeDuplicateTitle: true,
                replaceRules: app.bookUsesReplaceRule(book) ? app.replaceRules(for: book) : [],
                bookName: book.name, bookAuthor: book.author
            )
        ).content
        let paras = processed.paragraphs.filter { $0.isText }
        func paragraph(containing pos: Int) -> ContentParagraph? {
            paras.first { p in
                pos >= p.utf16Offset && pos < p.utf16Offset + (p.text as NSString).length
            }
        }
        let targetIdx = model.pages.indices.dropFirst().first { i in
            guard let p = paragraph(containing: model.pages[i].chapterPosition) else { return false }
            return model.pages[i].chapterPosition > p.utf16Offset
        }
        let idx = try #require(targetIdx, "样书应存在页首落在段中的页面")

        model.startReadAloudFromCurrentPosition()
        try await waitUntil { model.isReadAloudActive && app.readAloud.state == .playing }
        app.updateSettings { $0.ttsFollowManualPage = true }

        // 模拟翻页容器手动翻到该跨页段所在的页
        model.containerDidChangePage(idx)
        let controller = app.readAloud
        try await waitUntil {
            guard let h = controller.highlight, controller.isActive else { return false }
            let pageEnd = model.pages[idx].chapterPositionEnd
            return h.chapterIndex == 0 && h.position >= model.pages[idx].chapterPosition
                && (pageEnd <= model.pages[idx].chapterPosition || h.position < pageEnd)
        }

        let stub = StubTTSEngine()
        controller.switchEngine(selection: .system, engine: stub)
        #expect(stub.spoken.count == 1)
        let spoken = stub.spoken[0].text
        try? await Task.sleep(for: .milliseconds(250))
        #expect(model.pageIndex == idx)
        #expect(controller.followReadAloudPosition)

        let item = try #require(controller.currentItem)
        #expect(spoken == item.text)
        #expect(!spoken.isEmpty)
        let para = try #require(paragraph(containing: model.pages[idx].chapterPosition))
        #expect(para.text.hasSuffix(spoken))
        if let firstScalar = spoken.unicodeScalars.first {
            #expect(!CharacterSet.punctuationCharacters.contains(firstScalar))
            #expect(!CharacterSet.whitespacesAndNewlines.contains(firstScalar))
        }

        let h = try #require(controller.highlight)
        let ns = processed.plainText as NSString
        #expect(h.position >= model.pages[idx].chapterPosition)
        #expect(h.position + h.length <= ns.length)
        if h.position + h.length <= ns.length {
            #expect(ns.substring(with: NSRange(location: h.position, length: h.length)) == spoken)
        }
    }
}
