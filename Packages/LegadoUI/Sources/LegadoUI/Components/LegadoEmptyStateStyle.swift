import SwiftUI

/// 原生空态 `List` 的共享样式与头行样式：标题说明以透明行呈现，操作按钮放紧随的原生 `Section` 行中。
public extension View {
    func legadoEmptyStateList(_ theme: LegadoTheme) -> some View {
        listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .legadoListStyle(theme)
            .tint(theme.accent)
    }

    func legadoClearEmptyRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}
