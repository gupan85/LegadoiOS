import Foundation
import AVFoundation
import OSLog
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

// MARK: - 引擎协议

public enum TTSEngineEvent: Sendable, Equatable {
    case started
    case finished
    case failed(String)
    /// 底层朗读被系统取消/打断（非调用方主动 stop/pause/speak 触发），播放已中断但不应跳句。
    case interrupted
}

/// `AVSpeechSynthesizer` 的最小依赖抽象（便于单测注入可控假合成器）。
protocol SpeechSynthesizerClient: AnyObject {
    var isSpeaking: Bool { get }
    var isPaused: Bool { get }
    func speak(_ utterance: AVSpeechUtterance)
    @discardableResult func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool
    @discardableResult func pauseSpeaking(at boundary: AVSpeechBoundary) -> Bool
    @discardableResult func continueSpeaking() -> Bool
}

extension AVSpeechSynthesizer: SpeechSynthesizerClient {}

/// 朗读引擎协议：系统 TTS 与 HTTP TTS 均逐句调用 `speak`，通过事件驱动队列推进。
@MainActor
public protocol TTSEngine: AnyObject {
    var onEvent: ((TTSEngineEvent) -> Void)? { get set }
    func speak(_ text: String, rate: Double)
    func pause()
    func resume()
    func stop()
}

// MARK: - 系统 TTS 引擎（AVSpeechSynthesizer）

/// 系统 TTS：按段/句朗读（`AVSpeechSynthesizer`），`rate` 为倍率（0.5–2.0，默认 1.0）。
/// - 暂停/恢复不用 `pauseSpeaking`/`continueSpeaking`：外部音频 App 抢占会话时，底层暂停边界与 `didCancel`
///   回调存在随机竞态，`continueSpeaking` 可能只放出残留缓冲（<1s）后无声卡死且不回调。
/// - 这里改为 `stopSpeaking` 硬停 + 字位偏移记录（`willSpeakRange`）+ 新 utterance（及新合成器实例）续读，
///   并配合看门狗兜底「从未 didStart」与「中途进度停滞」两类无声假播放。
@MainActor
public final class SystemTTSEngine: NSObject, TTSEngine, @preconcurrency AVSpeechSynthesizerDelegate {
    private static let logger = Logger(subsystem: "app.legado.ios", category: "SystemTTS")
    public var onEvent: ((TTSEngineEvent) -> Void)?
    private var synthesizer: any SpeechSynthesizerClient
    private let synthesizerFactory: (() -> SpeechSynthesizerClient)?
    private var activeUtterance: AVSpeechUtterance?
    private var lastText: String?
    private var lastRate: Double = 1.0
    private var resumeOffset = 0
    private var utteranceBaseOffset = 0
    private var lastRangeLocation = 0
    private var lastProgressAt = Date()
    private var didReceiveProgress = false
    private var utteranceDidStart = false
    private var paused = false
    private var needsFreshSynthesizer = false
    private var generation = 0
    private var watchdogTask: Task<Void, Never>?

    public override convenience init() {
        self.init(synthesizerFactory: { AVSpeechSynthesizer() })
    }

    init(synthesizerFactory: @escaping () -> SpeechSynthesizerClient) {
        let synth = synthesizerFactory()
        self.synthesizer = synth
        self.synthesizerFactory = synthesizerFactory
        super.init()
        (synth as? AVSpeechSynthesizer)?.delegate = self
    }

    /// 测试用：固定注入同一个假合成器（`synthesizerFactory` 为 nil，不自动换实例）。
    init(synthesizer: any SpeechSynthesizerClient) {
        self.synthesizer = synthesizer
        self.synthesizerFactory = nil
        super.init()
        (synthesizer as? AVSpeechSynthesizer)?.delegate = self
    }

    public func speak(_ text: String, rate: Double) {
        generation += 1
        watchdogTask?.cancel()
        watchdogTask = nil
        paused = false
        activeUtterance = nil
        stopUnderlyingSynthesizer()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lastText = nil
            onEvent?(.failed("朗读文本为空"))
            return
        }
        lastText = text
        lastRate = rate
        resumeOffset = 0
        speakUtterance(fromOffset: 0)
    }

    public func pause() {
        guard !paused, lastText != nil else { return }
        paused = true
        generation += 1
        watchdogTask?.cancel()
        watchdogTask = nil
        let total = (lastText as NSString?)?.length ?? 0
        if activeUtterance != nil, total > 0 {
            let nextOffset = utteranceBaseOffset + lastRangeLocation
            resumeOffset = min(max(0, nextOffset), total - 1)
        }
        // 先置空 activeUtterance 再硬停：stopSpeaking 触发的迟到 didCancel 不会误报 interrupted。
        activeUtterance = nil
        Self.logger.log("pause -> hard stop, resumeOffset=\(self.resumeOffset, privacy: .public)")
        stopUnderlyingSynthesizer()
    }

    public func resume() {
        guard paused, lastText != nil else { return }
        paused = false
        Self.logger.log("resume -> fresh utterance from offset=\(self.resumeOffset, privacy: .public)")
        speakUtterance(fromOffset: resumeOffset)
    }

    public func stop() {
        generation += 1
        watchdogTask?.cancel()
        watchdogTask = nil
        activeUtterance = nil
        lastText = nil
        resumeOffset = 0
        paused = false
        Self.logger.log("stop engine")
        (synthesizer as? AVSpeechSynthesizer)?.delegate = nil
        stopUnderlyingSynthesizer()
    }

    /// 将倍率映射到系统语速（默认语速约 0.5，上限 1.0）。
    public nonisolated static func utteranceRate(for rate: Double) -> Float {
        let clamped = min(max(rate, 0.5), 2.0)
        let mapped = Float(AVSpeechUtteranceDefaultSpeechRate) * Float(clamped)
        return min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, mapped))
    }

    // MARK: Utterance construction & lifecycle

    private func stopUnderlyingSynthesizer() {
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
            needsFreshSynthesizer = true
        }
    }

    private func makeFreshSynthesizerIfAvailable() {
        guard needsFreshSynthesizer, let factory = synthesizerFactory else {
            (synthesizer as? AVSpeechSynthesizer)?.delegate = self
            return
        }
        (synthesizer as? AVSpeechSynthesizer)?.delegate = nil
        stopUnderlyingSynthesizer()
        let next = factory()
        synthesizer = next
        needsFreshSynthesizer = false
        (next as? AVSpeechSynthesizer)?.delegate = self
    }

    private func buildUtterance(text: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = Self.utteranceRate(for: lastRate)
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        utterance.postUtteranceDelay = 0
        utterance.preUtteranceDelay = 0
        return utterance
    }

    private func speakUtterance(fromOffset rawOffset: Int) {
        guard let fullText = lastText else { return }
        let ns = fullText as NSString
        var offset = max(0, min(rawOffset, ns.length))
        // 跳过断点处的空白/换行，避免续读先空一拍。
        let ws = CharacterSet.whitespacesAndNewlines
        while offset < ns.length {
            guard let scalar = UnicodeScalar(ns.character(at: offset)), ws.contains(scalar) else { break }
            offset += 1
        }
        var sub = offset < ns.length ? ns.substring(from: offset) : ""
        if SpeechChunk.isSilent(sub) {
            offset = 0
            sub = fullText
        }
        makeFreshSynthesizerIfAvailable()
        paused = false
        utteranceBaseOffset = offset
        lastRangeLocation = 0
        resumeOffset = offset
        lastProgressAt = Date()
        didReceiveProgress = false
        utteranceDidStart = false
        let utterance = buildUtterance(text: sub)
        activeUtterance = utterance
        Self.logger.log("speak offset=\(offset, privacy: .public) len=\(sub.utf16.count, privacy: .public)")
        synthesizer.speak(utterance)
        scheduleWatchdog(for: utterance)
    }

    // MARK: Watchdog（防止底层无回调地静默卡死，UI 永久停在「朗读中」）

    private func scheduleWatchdog(for initialUtterance: AVSpeechUtterance) {
        let token = generation
        watchdogTask = Task { [weak self] in
            var tracked = initialUtterance
            var startedAt = Date()
            var didStart = false
            var recoveries = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.generation == token, !self.paused, self.activeUtterance === tracked else { return }
                if self.utteranceDidStart { didStart = true }
                let now = Date()
                if !didStart {
                    // didStart 超时（8s）：换新合成器重试一次；再超时则转为暂停，绝不无限假播放。
                    guard now.timeIntervalSince(startedAt) >= 8 else { continue }
                    guard recoveries < 1 else {
                        Self.logger.log("watchdog: didStart timeout after retry -> interrupted")
                        self.reportStallAsInterrupted()
                        return
                    }
                    recoveries += 1
                    Self.logger.log("watchdog: didStart timeout -> fresh synthesizer retry")
                    let text = tracked.speechString
                    self.needsFreshSynthesizer = true
                    self.makeFreshSynthesizerIfAvailable()
                    let next = self.buildUtterance(text: text)
                    tracked = next
                    self.activeUtterance = next
                    startedAt = now
                    didStart = false
                    self.utteranceDidStart = false
                    self.synthesizer.speak(next)
                } else if self.didReceiveProgress, now.timeIntervalSince(self.lastProgressAt) >= 15 {
                    // 曾收到字位回调（说明当前音色支持 willSpeakRange）但 15s 无进展：从最后字位续读恢复一次，再失败转暂停。
                    guard recoveries < 1 else {
                        Self.logger.log("watchdog: progress stall after retry -> interrupted")
                        self.reportStallAsInterrupted()
                        return
                    }
                    recoveries += 1
                    let full = self.lastText ?? tracked.speechString
                    let ns = full as NSString
                    let offset = min(max(0, self.utteranceBaseOffset + self.lastRangeLocation), max(0, ns.length - 1))
                    Self.logger.log("watchdog: progress stall -> resume from offset=\(offset, privacy: .public)")
                    self.needsFreshSynthesizer = true
                    self.makeFreshSynthesizerIfAvailable()
                    let next = self.buildUtterance(text: ns.length > 0 ? ns.substring(from: offset) : full)
                    self.utteranceBaseOffset = offset
                    self.lastRangeLocation = 0
                    self.resumeOffset = offset
                    self.lastProgressAt = now
                    self.utteranceDidStart = false
                    tracked = next
                    self.activeUtterance = next
                    startedAt = now
                    didStart = false
                    self.synthesizer.speak(next)
                }
            }
        }
    }

    private func reportStallAsInterrupted() {
        generation += 1
        watchdogTask?.cancel()
        watchdogTask = nil
        activeUtterance = nil
        paused = true
        stopUnderlyingSynthesizer()
        onEvent?(.interrupted)
    }

    // MARK: AVSpeechSynthesizerDelegate

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard activeUtterance === utterance else { return }
        Self.logger.log("didFinish utterance len=\(utterance.speechString.utf16.count, privacy: .public)")
        activeUtterance = nil
        lastText = nil
        resumeOffset = 0
        watchdogTask?.cancel()
        watchdogTask = nil
        guard !paused else { return }
        onEvent?(.finished)
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard activeUtterance === utterance else { return }
        let total = (lastText as NSString?)?.length ?? 0
        if total > 0 {
            resumeOffset = min(max(0, utteranceBaseOffset + lastRangeLocation), total - 1)
        }
        activeUtterance = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        // speak/stop/pause 主动停前已置空 activeUtterance，走到这里的均为系统侧取消：上报 interrupted 停在当前句。
        paused = true
        Self.logger.log("didCancel (non-intentional) -> interrupted at resumeOffset=\(self.resumeOffset, privacy: .public)")
        onEvent?(.interrupted)
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        guard activeUtterance === utterance else { return }
        utteranceDidStart = true
        lastProgressAt = Date()
        Self.logger.log("didStart")
        onEvent?(.started)
    }

    public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        guard activeUtterance === utterance else { return }
        lastRangeLocation = characterRange.location
        didReceiveProgress = true
        lastProgressAt = Date()
    }
}

// MARK: - HTTP TTS 引擎

/// HTTP TTS：按 `HttpTTS` 规则构造请求（模板/JS/头/登录信息），
/// 流式模式（`useStream = true`）即下即播不落缓存；下载模式经 `AudioCacheService` 校验缓存并支持离线回放。
@MainActor
public final class HTTPTTSEngine: NSObject, TTSEngine {
    public var onEvent: ((TTSEngineEvent) -> Void)?
    public let engine: HttpTTS
    private let http: HTTPClient
    private let cache: AudioCacheService
    private let useStream: Bool
    private let cacheEnabled: Bool
    private let loginState: HttpTTSLoginState
    private var playbackTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var generation = 0
    private var paused = false

    public init(
        engine: HttpTTS,
        http: HTTPClient,
        cache: AudioCacheService,
        useStream: Bool = false,
        cacheEnabled: Bool = true,
        loginState: HttpTTSLoginState? = nil
    ) {
        self.engine = engine
        self.http = http
        self.cache = cache
        self.useStream = useStream
        self.cacheEnabled = cacheEnabled
        self.loginState = loginState ?? HttpTTSRequestBuilder.defaultLoginState(for: engine)
        super.init()
    }

    public func speak(_ text: String, rate: Double) {
        generation += 1
        let currentGeneration = generation
        playbackTask?.cancel()
        playbackTask = nil
        player?.stop()
        player = nil
        paused = false
        let stripped = SpeechChunk.stripNonSpeech(text)
        guard !stripped.isEmpty else {
            onEvent?(.failed("朗读文本为空"))
            return
        }
        let request: HTTPRequest
        do {
            request = try buildRequest(text: stripped, rate: rate)
        } catch {
            onEvent?(.failed(Self.message(for: error)))
            return
        }
        // 缓存键包含语速：同一文本在不同语速下的合成音频不同，避免复用到旧语速缓存。
        let keyText = "s\(Self.speakSpeed(for: rate))|\(text)"
        let engineID = engine.id
        let contentType = engine.contentType
        let usePersistentCache = cacheEnabled && !useStream
        let cacheRef = cache
        playbackTask = Task { [weak self] in
            do {
                let result = try await cacheRef.loadOrFetch(
                    engineID: engineID, text: keyText, request: request,
                    contentType: contentType, useCache: usePersistentCache
                )
                guard let self, !Task.isCancelled, self.generation == currentGeneration else { return }
                let player: AVAudioPlayer
                do {
                    player = try AVAudioPlayer(data: result.data)
                } catch {
                    self.onEvent?(.failed("音频解码失败：\(error.localizedDescription)"))
                    return
                }
                self.player = player
                if !self.paused {
                    guard player.play() else {
                        self.onEvent?(.failed("音频播放失败"))
                        return
                    }
                    self.onEvent?(.started)
                }
                // 轮询播放状态（避免 AVAudioPlayerDelegate 在严格并发下的跨隔离问题）
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(80))
                    guard self.generation == currentGeneration else { return }
                    if self.paused { continue }
                    if let current = self.player {
                        if current.isPlaying { continue }
                        // 尚未开始播放（刚进入 while 时可能还没来得及 play）也视为结束
                        self.player = nil
                        self.onEvent?(.finished)
                        return
                    }
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.generation == currentGeneration else { return }
                self.onEvent?(.failed(Self.message(for: error)))
            }
        }
    }

    public func pause() {
        paused = true
        player?.pause()
    }

    public func resume() {
        guard paused else { return }
        paused = false
        if let player, !player.isPlaying {
            _ = player.play()
        }
    }

    public func stop() {
        generation += 1
        playbackTask?.cancel()
        playbackTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        player?.stop()
        player = nil
        paused = false
    }

    /// 预取下一句音频（仅下载缓存模式）：当前句播放时调用，提前写入缓存。
    public func prefetch(_ text: String, rate: Double) {
        guard cacheEnabled, !useStream else { return }
        let stripped = SpeechChunk.stripNonSpeech(text)
        guard !stripped.isEmpty else { return }
        guard let request = try? buildRequest(text: stripped, rate: rate) else { return }
        prefetchTask?.cancel()
        let cacheRef = cache
        let engineID = engine.id
        let contentType = engine.contentType
        let keyText = "s\(Self.speakSpeed(for: rate))|\(text)"
        prefetchTask = Task {
            _ = try? await cacheRef.loadOrFetch(
                engineID: engineID, text: keyText, request: request,
                contentType: contentType, useCache: true
            )
        }
    }

    private func buildRequest(text: String, rate: Double) throws -> HTTPRequest {
        let runtime = JSRuntime(http: http)
        let speed = Self.speakSpeed(for: rate)
        return try HttpTTSRequestBuilder.makeRequest(
            engine: engine, speakText: text, speakSpeed: speed,
            loginState: loginState, runtime: runtime
        )
    }

    /// 倍率（0.5–2.0）映射为 `speakSpeed`（0–15，对齐 Legado `ttsSpeechRate` 变量，2.0x 对应 15）。
    public nonisolated static func speakSpeed(for rate: Double) -> Int {
        min(max(Int((rate * 10 - 5).rounded()), 0), 15)
    }

    /// `speakSpeed`（0–15）映射为倍率（0.5–2.0）。
    public nonisolated static func playbackRate(forSpeakSpeed speed: Int) -> Double {
        Double(min(max(speed, 0), 15) + 5) / 10.0
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
