import Foundation
import AVFoundation
import MediaPlayer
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
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        interruptionObserver = nil
        routeObserver = nil
        for (command, token) in commandTokens { command.removeTarget(token) }
        commandTokens.removeAll()
    }

    // MARK: - Interruptions & route changes

    /// 来电/其他音频打断开始：暂停朗读，记录是否需要在打断结束后恢复。
    func handleInterruptionBegan() {
        let active = controller.state == .playing || controller.state == .loading
        wasPlayingBeforeInterruption = active
        lastInterruptionAction = active ? "paused" : "ignored"
        if active {
            controller.pause()
        }
    }

    /// 打断结束：系统给出 shouldResume 且打断前正在播放时继续。
    func handleInterruptionEnded(shouldResume: Bool) {
        let target = wasPlayingBeforeInterruption && shouldResume && controller.state == .paused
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
        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [15]
        center.stopCommand.isEnabled = true
        commandTokens = [
            (center.playCommand, center.playCommand.addTarget(self, action: #selector(handlePlayCommand(_:)))),
            (center.pauseCommand, center.pauseCommand.addTarget(self, action: #selector(handlePauseCommand(_:)))),
            (center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget(self, action: #selector(handleToggleCommand(_:)))),
            (center.nextTrackCommand, center.nextTrackCommand.addTarget(self, action: #selector(handleNextTrackCommand(_:)))),
            (center.previousTrackCommand, center.previousTrackCommand.addTarget(self, action: #selector(handlePreviousTrackCommand(_:)))),
            (center.skipForwardCommand, center.skipForwardCommand.addTarget(self, action: #selector(handleSkipForwardCommand(_:)))),
            (center.skipBackwardCommand, center.skipBackwardCommand.addTarget(self, action: #selector(handleSkipBackwardCommand(_:)))),
            (center.stopCommand, center.stopCommand.addTarget(self, action: #selector(handleStopCommand(_:))))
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
        return controller.nextParagraph() ? .success : .noSuchContent
    }

    @objc private func handlePreviousTrackCommand(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        lastRemoteCommand = "previousTrack"
        guard controller.isActive else { return .noActionableNowPlayingItem }
        return controller.previousParagraph() ? .success : .noSuchContent
    }

    @objc private func handleSkipForwardCommand(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        lastRemoteCommand = "skipForward"
        guard controller.isActive else { return .noActionableNowPlayingItem }
        return controller.nextSentence() ? .success : .noSuchContent
    }

    @objc private func handleSkipBackwardCommand(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        lastRemoteCommand = "skipBackward"
        guard controller.isActive else { return .noActionableNowPlayingItem }
        return controller.previousSentence() ? .success : .noSuchContent
    }

    @objc private func handleStopCommand(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        lastRemoteCommand = "stop"
        guard controller.isActive else { return .noActionableNowPlayingItem }
        controller.stop()
        return .success
    }

    // MARK: - Audio session & Now Playing

    /// 控制器状态变化时同步：播放时激活 `.playback` 会话并刷新锁屏信息；空闲时清理并释放会话。
    func syncSystemState() {
        let center = MPNowPlayingInfoCenter.default()
        let session = AVAudioSession.sharedInstance()
        if controller.isActive {
            do {
                try session.setCategory(.playback, mode: .spokenAudio, options: [])
                if controller.state == .playing || controller.state == .loading {
                    Self.activateSession(session)
                }
            } catch {
                // 模拟器/音频会话不可用时忽略，不影响逻辑状态
            }
            let rate: Double = controller.playbackRate
            let playbackRate: Double = controller.state == .playing ? rate : 0.0
            let isPlaying = controller.state == .playing
            var info: [String: Any] = [
                MPMediaItemPropertyTitle: controller.currentText.isEmpty ? controller.chapterTitle : controller.currentText,
                MPMediaItemPropertyArtist: controller.bookName.isEmpty ? "阅读" : controller.bookName,
                MPMediaItemPropertyAlbumTitle: controller.chapterTitle,
                MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
                MPNowPlayingInfoPropertyPlaybackRate: playbackRate,
                MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
                MPNowPlayingInfoPropertyIsLiveStream: true
            ]
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = 0.0
            center.nowPlayingInfo = info
            center.playbackState = isPlaying ? .playing : .paused
            UIApplication.shared.beginReceivingRemoteControlEvents()
        } else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            UIApplication.shared.endReceivingRemoteControlEvents()
            Self.deactivateSession(session)
        }
    }

    /// 激活音频会话：iOS 27+ 使用异步 API 避免阻塞主线程；旧系统放到后台队列。
    private static func activateSession(_ session: AVAudioSession) {
        if #available(iOS 27.0, *) {
            session.activate(options: []) { _, _ in }
        } else {
            DispatchQueue.global(qos: .userInitiated).async {
                try? session.setActive(true)
            }
        }
    }

    /// 释放音频会话：iOS 27+ 使用异步 API；旧系统放到后台队列，不卡主线程。
    private static func deactivateSession(_ session: AVAudioSession) {
        if #available(iOS 27.0, *) {
            session.deactivate(options: [.notifyOthersOnDeactivation]) { _, _ in }
        } else {
            DispatchQueue.global(qos: .utility).async {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }
}
