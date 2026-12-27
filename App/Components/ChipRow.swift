import SwiftUI
import LegadoUI

/// 横向懒加载胶囊选择条：发现页（书源/分类）与榜单页（平台/榜单）共用；单个胶囊样式复用 `LegadoManageChip`。
struct ChipRow<Item: Identifiable>: View {
    let items: [Item]
    let title: (Item) -> String
    let isSelected: (Item) -> Bool
    var horizontalContentInset: CGFloat = 0
    let onSelect: (Item) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            // 源可达上千个：用 LazyHStack 只构建可见 chip，避免整排 eager 视图拖慢首屏与刷新。
            LazyHStack(spacing: LegadoManageMetrics.chipSpacing) {
                ForEach(items) { item in
                    LegadoManageChip(title(item), selected: isSelected(item)) {
                        onSelect(item)
                    }
                }
            }
        }
        .contentMargins(.horizontal, horizontalContentInset, for: .scrollContent)
    }
}
