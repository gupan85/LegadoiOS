import SwiftUI

/// 清空祖先 `.tint(theme.accent)` 注入的环境 tint，让 `Button(role: .destructive)` 的
/// 系统原生染色覆盖 `swipeActions` 背景与菜单项文字/图标（UIKit 原生按 role 渲染的场景）。
private struct LegadoDestructiveActionModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .tint(nil)
    }
}

/// 将 `Label` 还原为普通 HStack，避免列表按钮里的 `Label` 图标走单元格 tintColor 通道而不随角色染色。
private struct LegadoDestructiveLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
            configuration.title
        }
    }
}

/// 列表行 / HStack 内联按钮的破坏性样式：图标与文字同为系统红，禁用时同为中性次级灰。
private struct LegadoInlineDestructiveModifier: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .labelStyle(LegadoDestructiveLabelStyle())
            .foregroundStyle(isEnabled ? Color.red : Color.secondary)
    }
}

public extension View {
    /// 用于 Menu / contextMenu / swipeActions 中的 `Button(role: .destructive)`。
    func legadoDestructiveAction() -> some View {
        modifier(LegadoDestructiveActionModifier())
    }

    /// 用于 List 行或 HStack 中内联展示的 `Button(role: .destructive)`（图标与文字需同为红色的场景）。
    func legadoInlineDestructiveAction() -> some View {
        modifier(LegadoInlineDestructiveModifier())
    }
}
