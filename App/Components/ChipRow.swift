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
        // 横向 ScrollView 放进分组头/固定头时默认会吃满可用高度；固定为内容理想高度。
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - 固定筛选胶囊头

/// 固定筛选胶囊头：作为根滚动视图内 `LazyVStack(pinnedViews: [.sectionHeaders])` 或 `List` 的 `Section` 头使用，
/// 内容从其下方滚过时保持可操作。自带主题背景与底部分隔线，避免滚动内容透出；多行胶囊间距随高度紧凑度收紧。
/// 不用 `.safeAreaInset`：iOS 26 起大标题挂在根滚动视图上，额外顶部安全区会把大标题顶出可视区（有状态栏的直板 iPhone 尤甚）。
struct PinnedFilterHeader<Content: View>: View {
    @Environment(\.legadoTheme) private var theme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let compact = verticalSizeClass == .compact
        VStack(spacing: compact ? 6 : 8) {
            content
        }
        .padding(.top, compact ? 6 : 8)
        .padding(.bottom, compact ? 12 : LegadoLayoutMetrics.pinnedFilterContentSpacing)
        .frame(maxWidth: .infinity)
        .background(theme.background)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.separator.opacity(0.6))
                .frame(height: 0.5)
        }
    }
}

extension View {
    /// 顶部导航栏与固定筛选胶囊统一为不透明主题底色：隐藏顶部滚动边缘玻璃效果，
    /// 避免上滑时「半透明导航栏 + 实色胶囊条」出现材质接缝（与 `PinnedFilterHeader` 的 `theme.background` 对齐）。
    func opaqueTopChrome(_ theme: LegadoTheme) -> some View {
        toolbarBackground(theme.background, for: .navigationBar)
            .scrollEdgeEffectHidden(true, for: .top)
    }

    /// 绑定滚动位置，并在 `trigger` 变化时滚回顶部（适用于 ScrollView / List）。
    func scrollToTop<Trigger: Equatable>(when trigger: Trigger, position: Binding<ScrollPosition>) -> some View {
        scrollPosition(position)
            .onChange(of: trigger) { _, _ in
                position.wrappedValue.scrollTo(edge: .top)
            }
    }
}
