import Foundation

/// 管理型列表（搜索框 + 分组标签 + 系统分组卡片行）的统一布局度量。
/// 用于书源管理、订阅源管理、高亮/替换/字典/目录/规则订阅等页面，
/// 保证不同页面间的标签边距、行内开关占位与标签样式一致。
public enum LegadoManageMetrics {
    /// 分组标签条的左右边距，与全局页面水平边距及分组卡片边缘对齐。
    public static let rowHorizontalInset: CGFloat = LegadoLayoutMetrics.contentHorizontalInset
    /// 行内容区为纵向居中 Toggle 预留的宽度（开关宽度 + 与文字的留白）。
    public static let trailingAccessoryWidth: CGFloat = 76
    /// 分组标签之间的横向间距。
    public static let chipSpacing: CGFloat = 8
    /// 分组标签胶囊的内边距（字体统一 `.footnote`、形状统一 `Capsule`，保证各处胶囊高度与圆角一致）。
    public static let chipHorizontalPadding: CGFloat = 12
    public static let chipVerticalPadding: CGFloat = 6
    /// 分组标签胶囊的最小高度（随 Dynamic Type 内容自动撑高，不写死固定高）。
    public static let chipMinHeight: CGFloat = 32
    /// 胶囊内图标、标题与计数之间的间距。
    public static let chipInnerSpacing: CGFloat = 6
}
