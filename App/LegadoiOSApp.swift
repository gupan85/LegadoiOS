import SwiftUI
import LegadoCore
import LegadoUI

@main
struct LegadoiOSApp: App {
    @State private var app = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(app)
                .preferredColorScheme(app.preferredColorScheme)
        }
    }
}
