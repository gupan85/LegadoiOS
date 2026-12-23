import SwiftUI
import LegadoCore
import LegadoUI

/// 订阅：Phase 0 壳页面；Phase 7 接入订阅源、文章列表、收藏与阅读记录。
struct RSSView: View {
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("暂无订阅", systemImage: "dot.radiowaves.up.forward")
            } description: {
                Text("导入订阅源后，文章会出现在这里。")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.background)
            .navigationTitle("订阅")
        }
    }
}

#Preview {
    RSSView().legadoTheme(.light)
}
