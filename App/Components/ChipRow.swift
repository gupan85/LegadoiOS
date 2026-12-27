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
        // 横向 ScrollView 在 safeAreaInset 中默认会吃满可用高度；固定为内容理想高度。
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - 固定筛选胶囊头

/// 根滚动视图顶部的固定筛选胶囊头：配合 `.safeAreaInset(edge: .top)` 使用，内容从其下方滚过时保持可操作。
/// 自带主题背景与底部分隔线，避免滚动内容透出；多行胶囊间距随高度紧凑度收紧。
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
    /// 在根滚动视图（ScrollView / List）顶部固定筛选胶囊条，内容自动避让固定头高度。
    func pinnedFilterHeader<Content: View>(
        isPresented: Bool = true,
        @ViewBuilder content: () -> Content
    ) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            if isPresented {
                PinnedFilterHeader(content: content)
            }
        }
    }

    /// 绑定滚动位置，并在 `trigger` 变化时滚回顶部（适用于 ScrollView / List）。
    func scrollToTop<Trigger: Equatable>(when trigger: Trigger, position: Binding<ScrollPosition>) -> some View {
        scrollPosition(position)
            .onChange(of: trigger) { _, _ in
                position.wrappedValue.scrollTo(edge: .top)
            }
    }
}
