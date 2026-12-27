import SwiftUI
import UIKit
import LegadoUI

// MARK: - 顶底栏统一几何

/// 阅读器顶底栏的统一边距与宽度规则（仅阅读器内部使用，不影响外层系统 Tab 栏）：
/// - 左右边距 = max(档位最小边距, 安全区 + 16pt)：对齐外层导航胶囊/悬浮 Tab 栏的 20pt，同时避让刘海与摄像头。
/// - 底栏底距 = max(20pt, 安全区底 - 12pt)：直板机竖屏为 22pt，与系统悬浮 Tab 栏底距一致。
/// - 底栏在可用区居中，常规宽封顶 640pt，紧凑高度（横屏）封顶 520pt 避免过宽。
struct ReaderChromeMetrics: Equatable {
    static let barMaxWidth: CGFloat = 640
    static let compactBarMaxWidth: CGFloat = 520
    static let defaultCornerRadius: CGFloat = 34
    static let microCornerThreshold: CGFloat = 20

    struct CornerRadii: Equatable {
        var topLeading: CGFloat
        var topTrailing: CGFloat
        var bottomLeading: CGFloat
        var bottomTrailing: CGFloat

        static func uniform(_ radius: CGFloat) -> CornerRadii {
            CornerRadii(topLeading: radius, topTrailing: radius, bottomLeading: radius, bottomTrailing: radius)
        }
    }

    let top: CGFloat
    let bottom: CGFloat
    let leading: CGFloat
    let trailing: CGFloat
    let barWidth: CGFloat
    let barLeading: CGFloat
    let barTrailing: CGFloat

    static func minEdge(forWindowWidth width: CGFloat) -> CGFloat {
        width < 900 ? LegadoLayoutMetrics.contentHorizontalInset : 24
    }

    static func resolve(
        windowSize: CGSize,
        safeArea: UIEdgeInsets,
        compactHeight: Bool = false
    ) -> ReaderChromeMetrics {
        let minEdge = minEdge(forWindowWidth: windowSize.width)
        let leading = max(minEdge, safeArea.left + 16)
        let trailing = max(minEdge, safeArea.right + 16)
        let top = max(16, safeArea.top)
        let bottom = max(20, safeArea.bottom - 12)
        let available = max(0, windowSize.width - leading - trailing)
        let barWidth = min(available, compactHeight ? compactBarMaxWidth : barMaxWidth)
        let centeredInset = (available - barWidth) / 2
        return ReaderChromeMetrics(
            top: top,
            bottom: bottom,
            leading: leading,
            trailing: trailing,
            barWidth: barWidth,
            barLeading: leading + centeredInset,
            barTrailing: trailing + centeredInset
        )
    }

    /// 底栏四角默认 34pt；仅当屏幕对应下角本身是微圆角（<20pt）时跟随屏幕微圆角，避免直角或过度圆润。
    static func bottomBarCornerRadii(containerCorners: RectangleCornerInsets? = nil) -> CornerRadii {
        var radii = CornerRadii.uniform(defaultCornerRadius)
        if let containerCorners {
            radii.bottomLeading = bottomCornerRadius(containerCorners.bottomLeading.width)
            radii.bottomTrailing = bottomCornerRadius(containerCorners.bottomTrailing.width)
        }
        return radii
    }

    private static func bottomCornerRadius(_ containerRadius: CGFloat) -> CGFloat {
        containerRadius < microCornerThreshold ? max(2, containerRadius) : defaultCornerRadius
    }
}

private struct ReaderContainerCornersKey: EnvironmentKey {
    static let defaultValue: RectangleCornerInsets? = nil
}

private extension EnvironmentValues {
    var readerContainerCorners: RectangleCornerInsets? {
        get { self[ReaderContainerCornersKey.self] }
        set { self[ReaderContainerCornersKey.self] = newValue }
    }
}

// MARK: - 共享外框（遮罩 + 上下栏安全区定位）

/// 普通阅读器与 PDF 阅读器共用的菜单层外框：统一遮罩与顶底栏边距。
/// 顶栏左右贴安全边距，底栏按 `ReaderChromeMetrics` 封顶居中；`isVisible` 为 false 时整层移出层级。
struct ReaderBarsScaffold<TopBar: View, BottomBar: View>: View {
    @Environment(\.legadoTheme) private var theme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var showsScrim: Bool = true
    var scrimID: String? = nil
    var onScrimTap: (() -> Void)? = nil
    var isVisible: Bool = true
    @ViewBuilder var topBar: () -> TopBar
    @ViewBuilder var bottomBar: () -> BottomBar

    @State private var safeInsets = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)

    var body: some View {
        GeometryReader { proxy in
            let metrics = ReaderChromeMetrics.resolve(
                windowSize: proxy.size,
                safeArea: safeInsets,
                compactHeight: verticalSizeClass == .compact
            )
            ZStack {
                if showsScrim {
                    scrim
                }
                if isVisible {
                    VStack(spacing: 0) {
                        topBar()
                            .padding(.leading, metrics.leading)
                            .padding(.trailing, metrics.trailing)
                            .padding(.top, metrics.top)
                        Spacer(minLength: 0)
                        bottomBar()
                            .environment(\.readerContainerCorners, proxy.containerCornerInsets)
                            .padding(.leading, metrics.barLeading)
                            .padding(.trailing, metrics.barTrailing)
                            .padding(.bottom, metrics.bottom)
                    }
                    .transition(.opacity)
                }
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
            // 无点击回调时仅作纯视觉压暗，不拦截底层交互。
            base.allowsHitTesting(false)
        }
    }

    private func syncSafeArea() {
        safeInsets = ReaderViewModel.currentSafeAreaInsets()
    }
}

// MARK: - 顶栏玻璃按钮（圆形 / 胶囊）

/// 44×44 圆形玻璃按钮（返回等单按钮），图标与按压高亮默认跟随主题色。
struct ReaderGlassCircleButton: View {
    @Environment(\.legadoTheme) private var theme

    let systemImage: String
    let label: String
    let id: String
    var iconSize: CGFloat = 17
    var iconWeight: Font.Weight = .medium
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: iconWeight))
                .foregroundStyle(theme.accent)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: Circle())
                .tint(theme.accent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// 将两个 44×44 按钮合并为一整块胶囊玻璃。
struct ReaderGlassCapsule<Content: View>: View {
    @Environment(\.legadoTheme) private var theme
    @ViewBuilder var content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        HStack(spacing: 0) {
            content()
        }
        .glassEffect(.regular.interactive(), in: Capsule())
        .tint(theme.accent)
    }
}

/// 胶囊内的单个 44×44 按钮（不单独铺玻璃底）。
struct ReaderGlassCapsuleButton: View {
    @Environment(\.legadoTheme) private var theme

    let systemImage: String
    let label: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(theme.accent)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

// MARK: - 共享底栏玻璃容器

/// 统一底栏玻璃圆角与内边距；横屏高度紧凑时收紧内边距与行距。
struct ReaderBottomBarSurface<Content: View>: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.readerContainerCorners) private var containerCorners
    @ViewBuilder var content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        let compact = verticalSizeClass == .compact
        let radii = ReaderChromeMetrics.bottomBarCornerRadii(containerCorners: containerCorners)
        VStack(spacing: compact ? 6 : 10) {
            content()
        }
        .padding(.horizontal, compact ? 12 : 16)
        .padding(.top, compact ? 8 : 16)
        .padding(.bottom, compact ? 8 : 14)
        .glassEffect(
            .regular,
            in: UnevenRoundedRectangle(
                topLeadingRadius: radii.topLeading,
                bottomLeadingRadius: radii.bottomLeading,
                bottomTrailingRadius: radii.bottomTrailing,
                topTrailingRadius: radii.topTrailing,
                style: .continuous
            )
        )
    }
}

// MARK: - 共享信息行 + 原生 Slider

/// 统一底栏顶部标题/页码与原生进度滑杆：0 基页下标，拖动实时回调跳页，松手回调持久化。
/// 滑杆两侧通过 `leading` / `trailing` 插入上一章/下一章（或上一页/下一页）按钮，滑杆随之缩短。
struct ReaderBottomProgress<Leading: View, Trailing: View>: View {
    @Environment(\.legadoTheme) private var theme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    let title: String
    let pageIndex: Int
    let pageCount: Int
    let sliderID: String
    let sliderLabel: String
    let pageLabelID: String?
    let titleID: String?
    let onSeek: (Int) -> Void
    let onSeekEnded: () -> Void
    let leading: Leading
    let trailing: Trailing

    init(
        title: String,
        pageIndex: Int,
        pageCount: Int,
        sliderID: String,
        sliderLabel: String,
        pageLabelID: String? = nil,
        titleID: String? = nil,
        onSeek: @escaping (Int) -> Void,
        onSeekEnded: @escaping () -> Void,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.pageIndex = pageIndex
        self.pageCount = pageCount
        self.sliderID = sliderID
        self.sliderLabel = sliderLabel
        self.pageLabelID = pageLabelID
        self.titleID = titleID
        self.onSeek = onSeek
        self.onSeekEnded = onSeekEnded
        self.leading = leading()
        self.trailing = trailing()
    }

    private var resolvedPageCount: Int { max(1, pageCount) }
    private var clampedIndex: Int { min(max(0, pageIndex), resolvedPageCount - 1) }

    var body: some View {
        if verticalSizeClass == .compact {
            HStack(spacing: 8) {
                titleText
                    .frame(maxWidth: 84, alignment: .leading)
                leading
                slider
                trailing
                pageText.fixedSize()
            }
            .frame(height: 40)
        } else {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    titleText
                    Spacer(minLength: 8)
                    pageText
                }
                HStack(spacing: 8) {
                    leading
                    slider
                    trailing
                }
            }
        }
    }

    private var titleText: some View {
        let font: Font = verticalSizeClass == .compact ? .footnote.weight(.medium) : .subheadline.weight(.medium)
        let base = Text(title)
            .font(font)
            .foregroundStyle(theme.textPrimary)
            .lineLimit(1)
        return Group {
            if let titleID {
                base.accessibilityIdentifier(titleID)
            } else {
                base
            }
        }
    }

    private var pageText: some View {
        let text = Text("\(clampedIndex + 1)/\(resolvedPageCount)")
            .font(.footnote.monospacedDigit())
            .foregroundStyle(theme.textSecondary)
        return Group {
            if let pageLabelID {
                text.accessibilityIdentifier(pageLabelID)
            } else {
                text
            }
        }
    }

    private var slider: some View {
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

/// 进度条两侧的翻章/翻页按钮：竖屏 40×48、紧凑高度 40×40 点击区，禁用态弱化。
struct ReaderProgressStepButton: View {
    @Environment(\.legadoTheme) private var theme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    let systemImage: String
    let label: String
    let id: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(enabled ? theme.textPrimary : theme.textSecondary.opacity(0.45))
                .frame(width: 40, height: verticalSizeClass == .compact ? 40 : 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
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

/// 统一底栏工具按钮：竖屏 20pt 图标槽 + 12pt 标题；紧凑高度固定 40pt 高、小一号图标与标题。
struct ReaderBottomToolButton<TopSlot: View>: View {
    @Environment(\.legadoTheme) private var theme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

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
        let compact = verticalSizeClass == .compact
        Button(action: action) {
            VStack(spacing: compact ? 2 : 3) {
                // 自定义顶槽内部显式 .font 会覆盖此环境字体。
                topSlot
                    .font(compact ? .callout.weight(.medium) : .body.weight(.medium))
                    .frame(height: compact ? 18 : 20)
                Text(title)
                    .font(compact ? .caption2 : .caption)
            }
            .foregroundStyle(enabled ? theme.textPrimary : theme.textSecondary.opacity(0.45))
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 0 : 5)
            .frame(height: compact ? 40 : nil)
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
