import Foundation
import AVFoundation
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

// MARK: - 引擎协议

public enum TTSEngineEvent: Sendable, Equatable {
    case started
    case finished
    case failed(String)
}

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

/// 系统 TTS：按句朗读（`AVSpeechSynthesizer`），`rate` 为倍率（0.5–2.0，默认 1.0）。
@MainActor
public final class SystemTTSEngine: NSObject, TTSEngine, @preconcurrency AVSpeechSynthesizerDelegate {
    public var onEvent: ((TTSEngineEvent) -> Void)?
    private let synthesizer = AVSpeechSynthesizer()
    private var activeUtterance: AVSpeechUtterance?
    private var paused = false
    private var generation = 0

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    public func speak(_ text: String, rate: Double) {
        generation += 1
        activeUtterance = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        paused = false
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            onEvent?(.failed("朗读文本为空"))
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = Self.utteranceRate(for: rate)
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        utterance.postUtteranceDelay = 0
        utterance.preUtteranceDelay = 0
        activeUtterance = utterance
        synthesizer.speak(utterance)
        onEvent?(.started)
    }

    public func pause() {
        guard synthesizer.isSpeaking, !paused else { return }
        paused = true
        synthesizer.pauseSpeaking(at: .word)
    }

    public func resume() {
        guard paused else { return }
        paused = false
        if synthesizer.isPaused {
            synthesizer.continueSpeaking()
        }
    }

    public func stop() {
        generation += 1
        activeUtterance = nil
        paused = false
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    /// 将倍率映射到系统语速（默认语速约 0.5，上限 1.0）。
    public nonisolated static func utteranceRate(for rate: Double) -> Float {
        let clamped = min(max(rate, 0.5), 2.0)
        let mapped = Float(AVSpeechUtteranceDefaultSpeechRate) * Float(clamped)
        return min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, mapped))
    }

    // MARK: AVSpeechSynthesizerDelegate

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard activeUtterance === utterance else { return }
        activeUtterance = nil
        guard !paused else { return }
        onEvent?(.finished)
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        if activeUtterance === utterance {
            activeUtterance = nil
        }
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        // started 事件在 speak(_:rate:) 调用时已立即上报，避免调用方等待首字延迟。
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

    /// 倍率（0.5–1.5）映射为 `speakSpeed`（0–10，对齐 Android `ttsSpeechRate` 变量）。
    public nonisolated static func speakSpeed(for rate: Double) -> Int {
        min(max(Int((rate * 10 - 5).rounded()), 0), 10)
    }

    /// `speakSpeed`（0–10）映射为倍率（0.5–1.5）。
    public nonisolated static func playbackRate(forSpeakSpeed speed: Int) -> Double {
        Double(min(max(speed, 0), 10) + 5) / 10.0
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
