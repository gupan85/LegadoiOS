import Foundation
import Network
import LegadoReader

/// 阅读器页眉网络图标的进程内单一数据源：只监听网络路径并更新内存枚举，不主动触发页面刷新。
/// 阅读器在每次翻页落定后读取最新值（带防抖），避免快速连续翻页时重复重绘页眉。
@MainActor
final class ReaderNetworkMonitor {
    static let shared = ReaderNetworkMonitor()

    private(set) var kind: ReaderNetworkKind = .none

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private let queue = DispatchQueue(label: "app.legado.reader.network")
    @ObservationIgnored private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let next = ReaderNetworkKind.resolve(
                satisfied: path.status == .satisfied,
                usesWiFi: path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet),
                usesCellular: path.usesInterfaceType(.cellular)
            )
            Task { @MainActor [weak self] in
                guard let self, self.kind != next else { return }
                self.kind = next
            }
        }
        monitor.start(queue: queue)
    }
}
