import SwiftUI
import Observation
import BackgroundTasks
import LegadoCore
import LegadoUI
import LegadoTransfer

@main
struct LegadoiOSApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.colorScheme) private var colorScheme
    @State private var app: AppEnvironment

    init() {
        let environment = AppEnvironment()
        _app = State(initialValue: environment)
        // 提前启动网络路径监听，避免冷启动首次进入阅读器时页眉网络图标因首次回调未到而暂缺。
        ReaderNetworkMonitor.shared.start()
        // BGTaskScheduler 必须在 App 启动完成前注册。后台任务只做本地到期检查：
        // 自动任务、到期备份、缓存上限维护，不依赖前台页面存活。
        for identifier in AutoTaskRunner.backgroundTaskIdentifiers {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
                let work = Task { @MainActor in
                    let didWork = await environment.handleBackgroundTask(identifier: identifier)
                    task.setTaskCompleted(success: didWork)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(app)
                .environment(DevicePosture.shared)
                .modifier(HingePostureObserver())
                .legadoTheme(app.theme(systemIsDark: colorScheme == .dark))
                .tint(app.theme(systemIsDark: colorScheme == .dark).accent)
                .preferredColorScheme(app.preferredColorScheme)
        }
    }
}

// MARK: - 全 App 横竖屏策略（用 hinge 判定 iPhone Duo：外屏与直板锁竖屏，内屏与 iPad 允许横屏）

/// 方向策略纯规则：只输出平台方向掩码，不参与任何布局几何计算。
enum InterfaceOrientationPolicy {
    static func mask(
        idiom: UIUserInterfaceIdiom,
        hingeAvailable: Bool,
        isFolded: Bool
    ) -> UIInterfaceOrientationMask {
        if idiom == .pad { return .all }
        // 有铰链且闭合 = iPhone Duo 外屏；无铰链 = 直板 iPhone：均锁竖屏。
        if hingeAvailable && !isFolded { return .allButUpsideDown }
        return .portrait
    }

    static func allowsLandscape(
        idiom: UIUserInterfaceIdiom,
        hingeAvailable: Bool,
        isFolded: Bool
    ) -> Bool {
        mask(idiom: idiom, hingeAvailable: hingeAvailable, isFolded: isFolded).contains(.landscapeLeft)
    }
}

/// 设备姿态单一数据源：由 iOS 27.1+ 的 `onHingeChange` 提供铰链存在性与开合状态，供方向掩码与阅读器外屏策略共用。
@MainActor
@Observable
final class DevicePosture {
    static let shared = DevicePosture()

    private(set) var hingeAvailable = false
    private(set) var isFolded = false

    /// 任意铰链形态（内屏或外屏）：阅读器隐藏系统状态栏并使用 App 自绘页眉页脚。
    var isHingedDevice: Bool { hingeAvailable }

    /// 有铰链且处于闭合状态 = iPhone Duo 外屏。
    var isOuterDisplay: Bool { hingeAvailable && isFolded }

    var supportedOrientations: UIInterfaceOrientationMask {
        InterfaceOrientationPolicy.mask(
            idiom: UIDevice.current.userInterfaceIdiom,
            hingeAvailable: hingeAvailable,
            isFolded: isFolded
        )
    }

    func apply(hingeAvailable: Bool, isFolded: Bool) {
        let nextFolded = hingeAvailable && isFolded
        let becameFolded = nextFolded && !self.isFolded
        guard hingeAvailable != self.hingeAvailable || nextFolded != self.isFolded else { return }
        self.hingeAvailable = hingeAvailable
        self.isFolded = nextFolded
        refreshOrientationSupport()
        if becameFolded { requestPortrait() }
    }

    /// 姿态变化后让 UIKit 重新查询方向掩码（AppDelegate 从本对象读取）。
    private func refreshOrientationSupport() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        }
    }

    /// 内屏横屏合盖切到外屏后窗口不会自动转回竖屏，主动请求竖屏几何更新。
    private func requestPortrait() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            guard scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else { continue }
            let orientation = scene.effectiveGeometry.interfaceOrientation
            guard orientation == .landscapeLeft || orientation == .landscapeRight else { continue }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { error in
                NSLog("锁定竖屏的方向请求失败：\(error.localizedDescription)")
            }
        }
    }
}

/// 在根视图观察铰链姿态：直板不会收到回调，默认保持「无铰链、锁竖屏」。
struct HingePostureObserver: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, context in
                let hinge = context.hinge
                DevicePosture.shared.apply(hingeAvailable: hinge != nil, isFolded: hinge?.status == .closed)
            }
        } else {
            content
        }
    }
}

@MainActor
final class AppDelegate: UIResponder, UIApplicationDelegate {
    /// iOS 26/27 的方向查询入口：直接返回当前铰链姿态推导的掩码。
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        DevicePosture.shared.supportedOrientations
    }
}
