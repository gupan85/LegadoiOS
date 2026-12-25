import SwiftUI
import BackgroundTasks
import LegadoCore
import LegadoUI
import LegadoTransfer

@main
struct LegadoiOSApp: App {
    @Environment(\.colorScheme) private var colorScheme
    @State private var app: AppEnvironment

    init() {
        let environment = AppEnvironment()
        _app = State(initialValue: environment)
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
                .legadoTheme(app.theme(systemIsDark: colorScheme == .dark))
                .tint(app.theme(systemIsDark: colorScheme == .dark).accent)
                .preferredColorScheme(app.preferredColorScheme)
        }
    }
}
