import SwiftUI

public extension View {
    /// 让 List 的页面底、行底统一来自 `LegadoTheme`，避免只隐藏系统底却保留系统行底导致深底浅字/灰字不清。
    func legadoListStyle(_ theme: LegadoTheme) -> some View {
        scrollContentBackground(.hidden)
            .listRowBackground(theme.surface)
            .background(theme.background)
    }
}
