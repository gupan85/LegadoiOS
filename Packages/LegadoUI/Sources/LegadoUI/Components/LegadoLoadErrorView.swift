import SwiftUI

/// 统一的加载失败空态（原生 `ContentUnavailableView`）：图标使用系统默认色，重试主按钮跟随主题 accent。
public struct LegadoLoadErrorView: View {
    @Environment(\.legadoTheme) private var theme

    let title: String
    let message: String
    let retry: () -> Void

    public init(title: String = "加载失败", message: String, retry: @escaping () -> Void) {
        self.title = title
        self.message = message
        self.retry = retry
    }

    public var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
                .textSelection(.enabled)
        } actions: {
            Button("重试", action: retry)
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
        }
    }
}
