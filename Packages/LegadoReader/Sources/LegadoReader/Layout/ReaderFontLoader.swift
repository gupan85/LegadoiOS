import CoreText
import Foundation

/// 字体按需激活进度（宋体 / 楷体 / 圆体首次使用时走苹果字体下载，与「图书」App 同机制）。
public enum ReaderFontActivationState: Sendable, Equatable {
    /// 正在准备/下载，`progress` 为 0...1（已缓存时可能不经过该状态）。
    case downloading(progress: Double)
    /// 字体已激活，可在当前进程内按名称创建。
    case finished
    /// 下载或激活失败，附带可展示的错误信息。
    case failed(String)
}

/// 苹果系统字体的按需激活/下载器（CoreText `CTFontDescriptorMatchFontDescriptorsWithProgressHandler`）。
///
/// 说明：
/// - 苹方随系统内置，`isActive` 直接为真；
/// - 宋体 / 楷体 / 圆体属于可下载字体目录，首次调用会联网下载，之后命中本地缓存；
/// - 按需下载的字体仅对当前进程可见，下一次启动需重新调用 `activate`（已缓存时通常百余毫秒）。
public enum ReaderFontLoader {
    /// 该字体当前是否已可直接使用。
    public static func isActive(_ postScriptName: String) -> Bool {
        ReaderFontCatalog.isFontActive(postScriptName)
    }

    /// 激活指定 PostScript 名的字体；已激活时立即返回 `true`。
    @discardableResult
    public static func activate(
        postScriptName: String,
        onState: @escaping @Sendable (ReaderFontActivationState) -> Void
    ) async -> Bool {
        guard !postScriptName.isEmpty else {
            onState(.finished)
            return true
        }
        if isActive(postScriptName) {
            onState(.finished)
            return true
        }

        let descriptor = CTFontDescriptorCreateWithNameAndSize(postScriptName as CFString, 20)
        let gate = ResumeGate()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let started = CTFontDescriptorMatchFontDescriptorsWithProgressHandler(
                [descriptor] as CFArray,
                nil
            ) { state, progress in
                let info = progress as NSDictionary
                switch state {
                case .didBegin, .willBeginQuerying, .willBeginDownloading, .stalled:
                    onState(.downloading(progress: 0))
                case .downloading:
                    let percent = (info[kCTFontDescriptorMatchingPercentage as String] as? Double) ?? 0
                    onState(.downloading(progress: min(1, max(0, percent / 100))))
                case .didFinish:
                    if isActive(postScriptName) {
                        onState(.finished)
                        if gate.claim() { continuation.resume(returning: true) }
                    } else {
                        let message = "字体未能激活"
                        onState(.failed(message))
                        if gate.claim() { continuation.resume(returning: false) }
                    }
                case .didFailWithError:
                    let error = info[kCTFontDescriptorMatchingError as String] as? NSError
                    let message = error?.localizedDescription ?? "字体下载失败"
                    onState(.failed(message))
                    if gate.claim() { continuation.resume(returning: false) }
                default:
                    break
                }
                return true
            }
            if !started, gate.claim() {
                onState(.failed("无法发起字体下载"))
                continuation.resume(returning: false)
            }
        }
    }
}

/// 保证 continuation 只恢复一次（下载回调可能多次触发失败/完成状态）。
private final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
