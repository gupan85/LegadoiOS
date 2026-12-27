import SwiftUI

/// 管理型列表的共享 UI 构件：统一行内 Toggle、分组标签条、列表样式与脚注度量。
/// 所有管理页通过这里组合，避免各页复制修饰链导致样式漂移。

// MARK: - Row toggle

private struct OptionalAccessibility: ViewModifier {
    let label: String?
    let identifier: String?

    func body(content: Content) -> some View {
        content
            .modifier(OptionalLabelModifier(label: label))
            .modifier(OptionalIdentifierModifier(identifier: identifier))
    }
}

private struct OptionalLabelModifier: ViewModifier {
    let label: String?
    func body(content: Content) -> some View {
        if let label { content.accessibilityLabel(label) } else { content }
    }
}

private struct OptionalIdentifierModifier: ViewModifier {
    let identifier: String?
    func body(content: Content) -> some View {
        if let identifier { content.accessibilityIdentifier(identifier) } else { content }
    }
}

private struct LegadoManageToggleModifier: ViewModifier {
    @Environment(\.legadoTheme) private var theme
    let isOn: Binding<Bool>
    let label: String?
    let identifier: String?

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, LegadoManageMetrics.trailingAccessoryWidth)
            .overlay(alignment: .trailing) {
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .tint(theme.accent)
                    .modifier(OptionalAccessibility(label: label, identifier: identifier))
            }
    }
}

extension View {
    /// 将行内开关固定在卡片右缘并纵向居中，整行内容区自动避让。
    public func legadoManageToggle(
        isOn: Binding<Bool>,
        label: String? = nil,
        identifier: String? = nil
    ) -> some View {
        modifier(LegadoManageToggleModifier(
            isOn: isOn, label: label, identifier: identifier
        ))
    }
}

// MARK: - Group chip bar

/// 单个分组筛选胶囊，样式由主题与统一度量决定。
public struct LegadoManageChip: View {
    @Environment(\.legadoTheme) private var theme
    let title: String
    let selected: Bool
    let systemImage: String?
    let count: Int?
    let identifier: String?
    let action: () -> Void

    public init(
        _ title: String,
        selected: Bool,
        systemImage: String? = nil,
        count: Int? = nil,
        identifier: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.selected = selected
        self.systemImage = systemImage
        self.count = count
        self.identifier = identifier
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: LegadoManageMetrics.chipInnerSpacing) {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .lineLimit(1)
                if let count {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .opacity(0.7)
                }
            }
            .font(.footnote.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.white : theme.textPrimary)
            .padding(.horizontal, LegadoManageMetrics.chipHorizontalPadding)
            .padding(.vertical, LegadoManageMetrics.chipVerticalPadding)
            .frame(minHeight: LegadoManageMetrics.chipMinHeight)
            .background(selected ? theme.accent : theme.surfaceElevated, in: .capsule)
            .overlay(Capsule().strokeBorder(theme.separator, lineWidth: selected ? 0 : 0.5))
        }
        .buttonStyle(.plain)
        .modifier(OptionalIdentifierModifier(identifier: identifier))
    }
}

/// 分组筛选条：固定置于 List 之外，上下间距随 Dynamic Type 缩放。
public struct LegadoManageChipBar<Content: View>: View {
    @ScaledMetric(relativeTo: .footnote) private var topSpacingWithSearch: CGFloat = 4
    @ScaledMetric(relativeTo: .footnote) private var topSpacingWithoutSearch: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var bottomSpacing: CGFloat = 12

    let hasSearchBar: Bool
    let content: Content

    public init(hasSearchBar: Bool = false, @ViewBuilder content: () -> Content) {
        self.hasSearchBar = hasSearchBar
        self.content = content()
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LegadoManageMetrics.chipSpacing) {
                content
            }
            .padding(.horizontal, LegadoManageMetrics.rowHorizontalInset)
        }
        .padding(.top, hasSearchBar ? topSpacingWithSearch : topSpacingWithoutSearch)
        .padding(.bottom, bottomSpacing)
    }
}

// MARK: - List style

private struct LegadoManageListModifier: ViewModifier {
    let compactTop: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if compactTop {
            content
                .listStyle(.insetGrouped)
                .contentMargins(.top, 0, for: .scrollContent)
                .scrollContentBackground(.hidden)
        } else {
            content
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
        }
    }
}

extension View {
    /// 管理型列表样式；分组条外置时传 compactTop: true 以消除系统顶部留白。
    public func legadoManageList(compactTop: Bool = false) -> some View {
        modifier(LegadoManageListModifier(compactTop: compactTop))
    }
}
