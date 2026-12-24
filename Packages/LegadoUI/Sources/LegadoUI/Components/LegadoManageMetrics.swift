import Foundation

/// 管理型列表（搜索框 + 分组标签 + 分组卡片行）的统一布局度量。
/// 用于书源管理、订阅源管理等页面，保证不同页面间的边距与行内开关占位一致。
public enum LegadoManageMetrics {
    /// 分组标签条的左右边距，与分组卡片边缘对齐。
    public static let rowHorizontalInset: CGFloat = 20
    /// 行内容区为纵向居中 Toggle 预留的宽度（开关宽度 + 与文字的留白）。
    public static let trailingAccessoryWidth: CGFloat = 76
}
