import Foundation
import AVFoundation
import MediaPlayer
import OSLog
import UIKit
import LegadoCore
import LegadoPlayback

/// 系统听书桥：后台音频会话、锁屏 Now Playing、耳机/远程控制、来电/音频打断与耳机拔出处理。
/// 所有事件最终转成 `ReadAloudController` 的播放控制，控制器变更时反向刷新系统状态。
@MainActor
final class ReadAloudSystemBridge: NSObject, @unchecked Sendable {
    private let controller: ReadAloudController
    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var commandTokens: [(MPRemoteCommand, Any)] = []
    private var wasPlayingBeforeInterruption = false
    /// 最近一次中断处理动作（调试/测试用）：paused / resumed / stayedPaused。
    private(set) var lastInterruptionAction: String = ""
    /// 最近一次远程命令（调试/测试用）。
    private(set) var lastRemoteCommand: String = ""

    init(controller: ReadAloudController) {
        self.controller = controller
        super.init()
    }

    func activate() {
        controller.onStateChange = { [weak self] in
            self?.syncSystemState()
        }
        controller.audioSessionActivator = {
            await AudioSessionCoordinator.activatePlaybackAsync()
        }
        let center = NotificationCenter.default
        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                guard let self else { return }
                switch AVAudioSession.InterruptionType(rawValue: typeRaw) {
                case .began:
                    self.handleInterruptionBegan()
                case .ended:
                    let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
                    self.handleInterruptionEnded(shouldResume: shouldResume)
                default:
                    break
                }
            }
        }
        routeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                self?.handleRouteChange(reason: AVAudioSession.RouteChangeReason(rawValue: reasonRaw))
            }
        }
        installRemoteCommands()
        syncSystemState()
    }

    func deactivate() {
        controller.onStateChange = nil
        controller.audioSessionActivator = nil
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        interruptionObserver = nil
        routeObserver = nil
        for (command, token) in commandTokens { command.removeTarget(token) }
        commandTokens.removeAll()
    }

    // MARK: - Interruptions & route changes

    private static let logger = Logger(subsystem: "app.legado.ios", category: "ReadAloudBridge")

    /// 来电/其他音频打断开始：暂停朗读，记录是否需要在打断结束后恢复。
    func handleInterruptionBegan() {
        let active = controller.state == .playing || controller.state == .loading
        wasPlayingBeforeInterruption = active
        lastInterruptionAction = active ? "paused" : "ignored"
        Self.logger.log("interruption began: state=\(String(describing: self.controller.state), privacy: .public) active=\(active, privacy: .public)")
        if active {
            controller.pause()
        }
    }

    /// 打断结束：系统给出 shouldResume 且打断前正在播放时继续。
    func handleInterruptionEnded(shouldResume: Bool) {
        let target = wasPlayingBeforeInterruption && shouldResume && controller.state == .paused
        Self.logger.log("interruption ended: shouldResume=\(shouldResume, privacy: .public) wasPlaying=\(self.wasPlayingBeforeInterruption, privacy: .public) state=\(String(describing: self.controller.state), privacy: .public) -> target=\(target, privacy: .public)")
        wasPlayingBeforeInterruption = false
        if target {
            lastInterruptionAction = "resumed"
            controller.resume()
        } else {
            lastInterruptionAction = "stayedPaused"
        }
    }

    /// 耳机拔出（oldDeviceUnavailable）时暂停，避免外放。
    func handleRouteChange(reason: AVAudioSession.RouteChangeReason?) {
        guard reason == .oldDeviceUnavailable else { return }
        if controller.state == .playing || controller.state == .loading {
            controller.pause()
        }
    }

    // MARK: - Remote commands

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        // TTS 是句子队列，没有秒级时间戳：禁用系统 ±15s 跳过，避免图标语义与实际行为不符。
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        // 锁屏中央按钮应该是播放/暂停切换。不要启用 stopCommand，也不要把
        // Now Playing 标成直播流——iOS 对直播流会把暂停按钮强制画成停止。
        center.stopCommand.isEnabled = false
        commandTokens = [
            (center.playCommand, center.playCommand.addTarget(self, action: #selector(handlePlayCommand(_:)))),
            (center.pauseCommand, center.pauseCommand.addTarget(self, action: #selector(handlePauseCommand(_:)))),
            (center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget(self, action: #selector(handleToggleCommand(_:)))),
            (center.nextTrackCommand, center.nextTrackCommand.addTarget(self, action: #selector(handleNextTrackCommand(_:)))),
            (center.previousTrackCommand, center.previousTrackCommand.addTarget(self, action: #selector(handlePreviousTrackCommand(_:))))
        ]
    }

    @objc private func handlePlayCommand(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        lastRemoteCommand = "play"
        guard controller.isActive else { return .noActionableNowPlayingItem }
        if controller.state == .paused { controller.resume() }
        return .success
    }

    @objc private func handlePauseCommand(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        lastRemoteCommand = "pause"
        guard controller.isActive else { return .noActionableNowPlayingItem }
        controller.pause()
        return .success
    }

    @objc private func handleToggleCommand(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        lastRemoteCommand = "toggle"
        guard controller.isActive else { return .noActionableNowPlayingItem }
        controller.togglePlayPause()
        return .success
    }

    @objc private func handleNextTrackCommand(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        lastRemoteCommand = "nextTrack"
        guard controller.isActive else { return .noActionableNowPlayingItem }
        return controller.nextSentence() ? .success : .noSuchContent
    }

    @objc private func handlePreviousTrackCommand(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        lastRemoteCommand = "previousTrack"
        guard controller.isActive else { return .noActionableNowPlayingItem }
        return controller.previousSentence() ? .success : .noSuchContent
    }

    // MARK: - Audio session & Now Playing

    /// 控制器状态变化时同步：锁屏信息与远程控制事件在主线程即时刷新；
    /// 音频会话配置与激活/释放放到专用后台串行队列，避免主线程在会话激活时调用 `setCategory` 阻塞。
    func syncSystemState() {
        let center = MPNowPlayingInfoCenter.default()
        if controller.isActive {
            AudioSessionCoordinator.sync(activatePlayback: controller.state == .playing || controller.state == .loading)
            let rate: Double = controller.playbackRate
            let playbackRate: Double = controller.state == .playing ? rate : 0.0
            let isPlaying = controller.state == .playing
            var info: [String: Any] = [
                MPMediaItemPropertyTitle: controller.currentText.isEmpty ? controller.chapterTitle : controller.currentText,
                MPMediaItemPropertyArtist: controller.bookName.isEmpty ? "阅读" : controller.bookName,
                MPMediaItemPropertyAlbumTitle: controller.chapterTitle,
                MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
                MPNowPlayingInfoPropertyPlaybackRate: playbackRate,
                MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
            ]
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = 0.0
            center.nowPlayingInfo = info
            center.playbackState = isPlaying ? .playing : .paused
            UIApplication.shared.beginReceivingRemoteControlEvents()
        } else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            UIApplication.shared.endReceivingRemoteControlEvents()
            AudioSessionCoordinator.release()
        }
    }
}

/// 音频会话串行配置器：所有 `setCategory`/`setActive` 都在专用后台队列执行，主线程零阻塞；
/// 串行顺序保证快速连续播放/暂停/停止/切章时会话操作严格按序生效（先配 category，再 setActive）。
private enum AudioSessionCoordinator {
    private static let queue = DispatchQueue(label: "legado.readaloud.audio-session", qos: .userInitiated)
    private static let logger = Logger(subsystem: "app.legado.ios", category: "AudioSession")

    static func sync(activatePlayback: Bool) {
        queue.async {
            let session = AVAudioSession.sharedInstance()
            do {
                if session.category != .playback || session.mode != .spokenAudio || !session.categoryOptions.isEmpty {
                    try session.setCategory(.playback, mode: .spokenAudio, options: [])
                }
                if activatePlayback {
                    try session.setActive(true)
                }
            } catch {
                logger.error("sync(activate=\(activatePlayback, privacy: .public)) audio session failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    static func release() {
        queue.async {
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            } catch {
                logger.error("release audio session failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 在当前后台串行队列上完成会话配置与激活后再返回（与 `sync`/`release` 严格排队，避免先发声后激活）。
    static func activatePlaybackAsync() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let session = AVAudioSession.sharedInstance()
                do {
                    // 强制确保非混音 .playback + spokenAudio（避免残留其他选项导致与 Apple Music 混音或被其回抢）。
                    try session.setCategory(.playback, mode: .spokenAudio, options: [])
                    try session.setActive(true)
                    logger.log("activatePlaybackAsync succeeded")
                    continuation.resume(returning: true)
                    return
                } catch {
                    logger.error("activatePlaybackAsync attempt 1 failed: \(error.localizedDescription, privacy: .public)")
                }
                // 其他音频 App 让出会话可能需要短暂过渡，串行队列上退避重试（不阻塞主线程）。
                for attempt in 2...3 {
                    Thread.sleep(forTimeInterval: 0.2)
                    do {
                        try session.setActive(true)
                        logger.log("activatePlaybackAsync succeeded on attempt \(attempt, privacy: .public)")
                        continuation.resume(returning: true)
                        return
                    } catch {
                        logger.error("activatePlaybackAsync attempt \(attempt, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    }
                }
                continuation.resume(returning: false)
            }
        }
    }
}
