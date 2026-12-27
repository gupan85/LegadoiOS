import SwiftUI

/// `tabViewBottomAccessory` 内批量操作条内容的共享排版度量：外框玻璃与位置由系统提供，
/// 这里统一容器内水平内边距、行间距、操作文字字号与最小点击高度，避免各业务批量条各写一套数值。
public enum LegadoAccessoryBarMetrics {
    public static let horizontalPadding: CGFloat = 16
    public static let rowSpacing: CGFloat = 12
    public static let minButtonHeight: CGFloat = 44
    public static let actionFont: Font = .subheadline
    public static let detailFont: Font = .subheadline
}
