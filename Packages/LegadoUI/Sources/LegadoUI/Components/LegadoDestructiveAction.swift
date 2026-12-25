import SwiftUI

/// 破坏性按钮的共享配色：抵消全局 `.tint(theme.accent)` 对 SF Symbol 与滑动操作背景的染色，
/// 让图标、文字与滑动操作背景统一为系统 destructive 红。
private struct LegadoDestructiveActionModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .tint(.red)
            .foregroundStyle(.red)
    }
}

public extension View {
    func legadoDestructiveAction() -> some View {
        modifier(LegadoDestructiveActionModifier())
    }
}
