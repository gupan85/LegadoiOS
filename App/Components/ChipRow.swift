import SwiftUI
import LegadoUI

/// 横向懒加载胶囊选择条：发现页（书源/分类）与榜单页（平台/榜单）共用。
struct ChipRow<Item: Identifiable>: View {
    @Environment(\.legadoTheme) private var theme

    let items: [Item]
    let title: (Item) -> String
    let isSelected: (Item) -> Bool
    let onSelect: (Item) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            // 源可达上千个：用 LazyHStack 只构建可见 chip，避免整排 eager 视图拖慢首屏与刷新。
            LazyHStack(spacing: 8) {
                ForEach(items) { item in
                    let selected = isSelected(item)
                    Button {
                        onSelect(item)
                    } label: {
                        Text(title(item))
                            .font(.footnote.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.white : theme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selected ? theme.accent : theme.surfaceElevated, in: .capsule)
                            .overlay(Capsule().strokeBorder(theme.separator, lineWidth: selected ? 0 : 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
