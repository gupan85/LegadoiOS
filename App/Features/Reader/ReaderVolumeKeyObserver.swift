import AVFoundation
import Foundation

/// 音量键翻页监听：系统音量变化（按一次约 1/16）映射为上一页/下一页。
///
/// iOS 不提供公开的音量键事件，这里激活音频会话后通过 KVO 观察 `outputVolume`；
/// 仅在「音量键翻页」开启时启动，退出阅读器时停止。
final class ReaderVolumeKeyObserver {
    private var observation: NSKeyValueObservation?
    private var handler: (@Sendable (Bool) -> Void)?

    func start(onChange: @escaping @Sendable (Bool) -> Void) {
        guard observation == nil else { return }
        handler = onChange
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(true)
        let callback = onChange
        observation = session.observe(\.outputVolume, options: [.old, .new]) { _, change in
            guard let old = change.oldValue, let new = change.newValue, abs(new - old) > 0.001 else { return }
            let up = new > old
            DispatchQueue.main.async {
                callback(up)
            }
        }
    }

    func stop() {
        observation?.invalidate()
        observation = nil
        handler = nil
    }

    deinit {
        observation?.invalidate()
    }
}
