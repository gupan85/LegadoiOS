import Foundation

/// 管理型列表（搜索框 + 分组标签 + 系统分组卡片行）的统一布局度量。
/// 用于书源管理、订阅源管理、高亮/替换/字典/目录/规则订阅等页面，
/// 保证不同页面间的标签边距、行内开关占位与标签样式一致。
public enum LegadoManageMetrics {
    /// 分组标签条的左右边距，与分组卡片边缘对齐。
    public static let rowHorizontalInset: CGFloat = 20
    /// 行内容区为纵向居中 Toggle 预留的宽度（开关宽度 + 与文字的留白）。
    public static let trailingAccessoryWidth: CGFloat = 76
    /// 分组标签之间的横向间距。
    public static let chipSpacing: CGFloat = 8
    /// 分组标签胶囊的内边距。
    public static let chipHorizontalPadding: CGFloat = 12
    public static let chipVerticalPadding: CGFloat = 6
}
