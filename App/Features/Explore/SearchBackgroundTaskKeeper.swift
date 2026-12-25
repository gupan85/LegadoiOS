import UIKit

/// 多源搜索期间向系统申请的临时后台执行时间。
///
/// 普通 App 进入后台后会被系统挂起，`Task` / 定时器一起停住，搜索看起来就「暂停」了。
/// `beginBackgroundTask` 让搜索在切到后台后继续跑系统允许的一小段时间（通常约 30 秒）；
/// 额度用完后仍会挂起，但 `ExploreModel` 的 `searchTask` 不会被取消，回到前台会自动续跑。
@MainActor
final class SearchBackgroundTaskKeeper {
    typealias BeginHandler = @MainActor (_ name: String, _ expirationHandler: @escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier
    typealias EndHandler = @MainActor (UIBackgroundTaskIdentifier) -> Void

    private let beginHandler: BeginHandler
    private let endHandler: EndHandler
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    /// 曾经因为系统后台额度耗尽而释放过任务（用于调试/测试观察）。
    private(set) var expirationCount = 0

    var isActive: Bool { identifier != .invalid }

    init(
        begin: @escaping BeginHandler = SearchBackgroundTaskKeeper.systemBegin,
        end: @escaping EndHandler = SearchBackgroundTaskKeeper.systemEnd
    ) {
        self.beginHandler = begin
        self.endHandler = end
    }

    /// 幂等：同一段搜索重复调用不会重复申请。
    func start() {
        guard identifier == .invalid else { return }
        identifier = beginHandler("Legado.iOS.Search") { [weak self] in
            MainActor.assumeIsolated {
                self?.expire()
            }
        }
    }

    /// 搜索完成/取消后立即归还系统的后台执行时间。
    func stop() {
        guard identifier != .invalid else { return }
        let current = identifier
        identifier = .invalid
        endHandler(current)
    }

    /// 后台额度即将耗尽：按系统要求调用 endBackgroundTask，避免 App 被强杀。
    private func expire() {
        guard identifier != .invalid else { return }
        expirationCount += 1
        stop()
    }

    private static func systemBegin(_ name: String, _ expirationHandler: @escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expirationHandler)
    }

    private static func systemEnd(_ identifier: UIBackgroundTaskIdentifier) {
        UIApplication.shared.endBackgroundTask(identifier)
    }
}
