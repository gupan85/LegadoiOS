import SwiftUI

/// 清空祖先 `.tint(theme.accent)` 注入的环境 tint，让 `Button(role: .destructive)` 的
/// 系统原生染色覆盖 SF Symbol、swipeActions 背景与内联按钮文字，无需硬编码红色。
private struct LegadoDestructiveActionModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .tint(nil)
    }
}

public extension View {
    func legadoDestructiveAction() -> some View {
        modifier(LegadoDestructiveActionModifier())
    }
}
