import SwiftUI
import LegadoUI

// MARK: - 共享外框（遮罩 + 上下栏安全区定位）

/// 普通阅读器与 PDF 阅读器共用的菜单层外框：统一遮罩、水平 12pt 外边距与安全区贴合规则。
struct ReaderBarsScaffold<TopBar: View, BottomBar: View>: View {
    @Environment(\.legadoTheme) private var theme

    var showsScrim: Bool = true
    var scrimID: String? = nil
    var onScrimTap: (() -> Void)? = nil
    @ViewBuilder var topBar: () -> TopBar
    @ViewBuilder var bottomBar: () -> BottomBar

    @State private var safeInsets = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if showsScrim {
                    scrim
                }
                VStack(spacing: 0) {
                    topBar()
                    Spacer(minLength: 0)
                    bottomBar()
                }
                .padding(.horizontal, 12)
                .padding(.top, max(8, safeInsets.top))
                .padding(.bottom, max(10, safeInsets.bottom))
            }
            .onChange(of: proxy.size) { _, _ in syncSafeArea() }
        }
        .ignoresSafeArea()
        // 覆盖外层按书页明暗设置的 colorScheme，保证 Liquid Glass 与全局主题文字/图标同色阶。
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .onAppear { syncSafeArea() }
    }

    @ViewBuilder
    private var scrim: some View {
        let base = theme.textPrimary.opacity(0.16).ignoresSafeArea()
        if let onScrimTap {
            if let scrimID {
                base.onTapGesture { onScrimTap() }.accessibilityIdentifier(scrimID)
            } else {
                base.onTapGesture { onScrimTap() }
            }
        } else {
            // PDF 遮罩只负责统一压暗视觉，不拦截翻页、缩放与链接点击。
            base.allowsHitTesting(false)
        }
    }

    private func syncSafeArea() {
        let insets = ReaderViewModel.currentSafeAreaInsets()
        safeInsets = EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
    }
}

// MARK: - 共享底栏玻璃容器

/// 统一底栏玻璃内边距、行距（10pt）与 30pt 连续圆角。
struct ReaderBottomBarSurface<Content: View>: View {
    @ViewBuilder var content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        VStack(spacing: 10) {
            content()
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
    }
}

// MARK: - 共享信息行 + 原生 Slider

/// 统一底栏顶部标题/页码与原生进度滑杆：0 基页下标，拖动实时回调跳页，松手回调持久化。
struct ReaderBottomProgress: View {
    @Environment(\.legadoTheme) private var theme

    let title: String
    let pageIndex: Int
    let pageCount: Int
    let sliderID: String
    let sliderLabel: String
    var pageLabelID: String? = nil
    let onSeek: (Int) -> Void
    let onSeekEnded: () -> Void

    private var resolvedPageCount: Int { max(1, pageCount) }
    private var clampedIndex: Int { min(max(0, pageIndex), resolvedPageCount - 1) }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                let pageText = Text("\(clampedIndex + 1)/\(resolvedPageCount)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
                if let pageLabelID {
                    pageText.accessibilityIdentifier(pageLabelID)
                } else {
                    pageText
                }
            }

            Slider(
                value: Binding(
                    get: { Double(clampedIndex) },
                    set: { onSeek(Int($0.rounded())) }
                ),
                in: 0...Double(max(1, resolvedPageCount - 1)),
                step: 1,
                onEditingChanged: { editing in
                    if !editing { onSeekEnded() }
                }
            )
            .tint(theme.accent)
            .disabled(resolvedPageCount <= 1)
            .accessibilityLabel(sliderLabel)
            .accessibilityValue("\(clampedIndex + 1)/\(resolvedPageCount)")
            .accessibilityIdentifier(sliderID)
        }
    }
}

// MARK: - 共享工具行与按钮

/// 统一底栏工具行间距（4pt）。
struct ReaderToolRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        HStack(spacing: 4) {
            content()
        }
    }
}

/// 统一底栏工具按钮：20pt 图标槽 + 3pt 间距 + 12pt 标题 + 上下 5pt 内边距。
struct ReaderBottomToolButton<TopSlot: View>: View {
    @Environment(\.legadoTheme) private var theme

    let id: String
    let title: String
    let enabled: Bool
    let accessibilityLabel: String?
    let action: () -> Void
    @ViewBuilder let topSlot: TopSlot

    init(
        id: String,
        title: String,
        enabled: Bool = true,
        accessibilityLabel: String? = nil,
        action: @escaping () -> Void,
        @ViewBuilder topSlot: () -> TopSlot
    ) {
        self.id = id
        self.title = title
        self.enabled = enabled
        self.accessibilityLabel = accessibilityLabel
        self.action = action
        self.topSlot = topSlot()
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                // 默认给 SF Symbol 图标 17pt medium；自定义顶槽内部显式 .font 会覆盖此环境字体。
                topSlot
                    .font(.body.weight(.medium))
                    .frame(height: 20)
                Text(title)
                    .font(.caption)
            }
            .foregroundStyle(enabled ? theme.textPrimary : theme.textSecondary.opacity(0.45))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(accessibilityLabel ?? title)
        .accessibilityIdentifier(id)
    }
}

extension ReaderBottomToolButton where TopSlot == Image {
    init(
        _ title: String,
        systemImage: String,
        id: String,
        enabled: Bool = true,
        accessibilityLabel: String? = nil,
        action: @escaping () -> Void
    ) {
        self.init(id: id, title: title, enabled: enabled, accessibilityLabel: accessibilityLabel, action: action) {
            Image(systemName: systemImage)
        }
    }
}
