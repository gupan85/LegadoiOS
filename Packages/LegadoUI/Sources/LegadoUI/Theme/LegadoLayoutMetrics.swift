import SwiftUI

/// 全局页面级水平边距（与 iOS 26 原生分组列表卡片、原生搜索栏对齐为 20pt）。
/// 仅用于页面外层容器与阅读器顶底栏 chrome 的左右边距，不用于组件内部内边距或阅读器正文页边距。
public enum LegadoLayoutMetrics {
    public static let contentHorizontalInset: CGFloat = 20
    /// 固定筛选胶囊头到首行内容的统一间距（含分隔线下方留白），书架/榜单/发现共用。
    public static let pinnedFilterContentSpacing: CGFloat = 16
}
